defmodule Jido.Persistence.Ecto.ExecutionRow do
  @moduledoc false

  alias Jido.Persistence.Codec.Term
  alias Jido.Persistence.Config
  alias Jido.Persistence.Ecto.{AgentRow, AgentState}

  @invalid {:error, :invalid_execution_checkpoint}

  # The text columns support SQL queries. The exact binary key includes the
  # distinction between standalone executions and Agent Turns.
  @spec identity(Jido.Persistence.ContinuationStore.execution_id()) :: %{
          namespace: binary() | nil,
          execution_kind: String.t(),
          execution_id: binary() | nil,
          agent_id: binary() | nil,
          partition: binary() | nil
        }
  def identity({:jido_execution, ns, :durable, :flow, id}) do
    %{
      namespace: AgentRow.text(ns),
      execution_kind: "direct",
      execution_id: AgentRow.text(id),
      agent_id: nil,
      partition: nil
    }
  end

  def identity({:jido_execution, ns, partition, agent, turn}) do
    %{
      namespace: AgentRow.text(ns),
      execution_kind: "turn",
      execution_id: AgentRow.text(turn),
      agent_id: AgentRow.text(agent),
      partition: AgentRow.text(partition)
    }
  end

  @spec root(Config.t(), Jido.Persistence.ContinuationStore.execution_id(), map()) :: {:ok, map()} | {:error, term()}
  def root(config, id, metadata) do
    {input, rest} = split_input(metadata)
    {json, shape} = AgentState.dump(input)
    now = DateTime.utc_now()
    run = token()

    with {:ok, bytes} <- encode(config, {1, shape, rest}) do
      {:ok,
       Map.merge(columns(id, metadata), %{
         run_id: run,
         revision: 0,
         write_token: run,
         status: "prepared",
         input: json,
         recovery: bytes,
         digest: digest({id, metadata}),
         inserted_at: now,
         updated_at: now
       })}
    end
  end

  @spec metadata(Config.t(), Jido.Persistence.ContinuationStore.execution_id(), map()) ::
          {:ok, map()} | {:error, :invalid_execution_checkpoint}
  def metadata(config, id, row) do
    with <<_::128>> <- row.run_id,
         <<_::128>> <- row.write_token,
         true <- valid_cursor?(row),
         {:ok, {1, shape, rest}} <- decode(config, row.recovery),
         {:ok, input} <- AgentState.load(row.input, shape),
         metadata = restore_input(rest, input),
         true <- digest({id, metadata}) == row.digest,
         true <- Enum.all?(columns(id, metadata), fn {k, v} -> Map.fetch!(row, k) === v end) do
      {:ok, metadata}
    else
      _ -> @invalid
    end
  rescue
    _ in [ArgumentError, KeyError, FunctionClauseError, BadMapError] -> @invalid
  end

  defp valid_cursor?(%{revision: 0, write_token: token, run_id: run}), do: token == run

  defp valid_cursor?(%{revision: revision, write_token: token, run_id: run}),
    do: is_integer(revision) and revision > 0 and token != run

  defp columns(id, metadata) do
    target =
      case metadata do
        %{instruction: %{target: module}} when is_atom(module) -> inspect(module)
        %{instruction: %{target: %{name: name}}} when is_binary(name) -> AgentRow.text(name)
        _ -> nil
      end

    Map.merge(identity(id), %{flow_module: target, flow_fingerprint: Map.get(metadata, :fingerprint)})
  end

  defp split_input(%{instruction: %{params: params}} = metadata) when is_map(params),
    do: {params, {:instruction, put_in(metadata.instruction.params, nil)}}

  defp split_input(%{signal: %{data: data}} = metadata) when is_map(data),
    do: {data, {:signal, put_in(metadata.signal.data, nil)}}

  defp split_input(metadata), do: {%{}, {:other, metadata}}

  defp restore_input({:instruction, metadata}, params), do: put_in(metadata.instruction.params, params)
  defp restore_input({:signal, metadata}, data), do: put_in(metadata.signal.data, data)
  defp restore_input({:other, metadata}, _), do: metadata

  @spec fact(Config.t(), binary(), pos_integer(), term(), term(), map()) :: {:ok, map()} | {:error, term()}
  def fact(config, run, revision, hash, value, kind) do
    with :ok <- portable(value),
         {:ok, json, recovery} <- split(config, value) do
      row = %{
        run_id: run,
        revision: revision,
        fact_hash: key(hash),
        value: json,
        recovery: recovery,
        digest: digest(value)
      }

      {:ok, Map.merge(row, kind)}
    end
  end

  @spec value(Config.t(), map()) :: {:ok, term()} | {:error, :invalid_execution_checkpoint}
  def value(config, row) do
    with {:ok, value} <- restore(config, row.value, row.recovery),
         true <- digest(value) == row.digest,
         true <- wait_matches?(row, value) do
      {:ok, value}
    else
      _ -> @invalid
    end
  end

  defp wait_matches?(%{wait_id: _} = row, value),
    do: Enum.all?(wait(value), fn {k, v} -> Map.fetch!(row, k) === v end)

  defp wait_matches?(_, _), do: true

  @spec wait(map()) :: map()
  def wait(%{type: :jido_wait_request} = request) do
    deadline = Jido.Exec.Wait.next_deadline([Jido.Exec.Wait.from_record!(request)])
    wait_fields("request", request.id, deadline, nil, nil)
  end

  def wait(%{type: :jido_wait_input, input: input} = record),
    do: wait_fields("input", input.wait_id, nil, input.id, record.accepted_at)

  def wait(%{type: :jido_wait_resolution} = record),
    do: wait_fields("resolution", record.wait_id, nil, record.input_id, record.accepted_at)

  defp wait_fields(kind, id, deadline, signal, accepted) do
    %{
      kind: kind,
      wait_id: AgentRow.text(id),
      deadline: deadline,
      signal_id: AgentRow.text(signal),
      accepted_at: accepted
    }
  end

  @spec tool(Config.t(), term(), binary(), {map(), list()}) :: {:ok, map()} | {:error, term()}
  def tool(config, slot, signature, {%{normalized: _} = output, effects} = result) do
    with :ok <- portable(result),
         {:ok, json, recovery} <- split(config, %{output: output, effects: effects}) do
      {:ok,
       %{
         slot: key(slot),
         signature: signature,
         result: json,
         recovery: recovery,
         digest: digest({slot, signature, result}),
         inserted_at: DateTime.utc_now()
       }}
    end
  end

  @spec tool_result(Config.t(), term(), binary(), map()) ::
          {:ok, {map(), list()}} | {:error, :invalid_execution_checkpoint | :tool_call_changed_on_replay}
  def tool_result(config, slot, signature, %{signature: signature} = row) do
    with {:ok, %{output: %{normalized: normalized} = output, effects: effects}}
         when is_map(normalized) and is_list(effects) <- restore(config, row.result, row.recovery),
         :ok <- portable({output, effects}),
         true <- digest({slot, signature, {output, effects}}) == row.digest do
      {:ok, {output, effects}}
    else
      _ -> @invalid
    end
  end

  def tool_result(_, _, _, _), do: {:error, :tool_call_changed_on_replay}

  defp portable(value) do
    if Jido.Codec.Term.valid?(value), do: :ok, else: {:error, :non_portable_flow_output}
  end

  # Use the same JSON and private type representation as the Agent backend.
  # A top-level list or scalar needs a map wrapper for Ecto's :map type.
  defp split(config, value) do
    {boxed, map} = box(value)
    {json, shape} = AgentState.dump(map)
    with {:ok, recovery} <- encode(config, {1, boxed, shape}), do: {:ok, json, recovery}
  end

  defp restore(config, json, recovery) do
    with {:ok, {1, boxed, shape}} <- decode(config, recovery),
         {:ok, map} <- AgentState.load(json, shape) do
      case {boxed, map} do
        {false, value} -> {:ok, value}
        {true, %{value: value}} -> {:ok, value}
        _ -> @invalid
      end
    end
  end

  @spec json(term()) :: map()
  def json(value), do: value |> box() |> elem(1) |> AgentState.dump() |> elem(0)

  defp box(value) when is_map(value) and not is_struct(value), do: {false, value}
  defp box(value), do: {true, %{value: value}}

  @spec encode(Config.t(), term()) :: {:ok, binary()} | {:error, term()}
  def encode(%Config{codec: Term, execution_compression: true}, value), do: Term.encode_compact(value)
  def encode(config, value), do: Config.encode(config, value)

  @spec decode(Config.t(), binary()) :: {:ok, term()} | {:error, term()}
  def decode(config, bytes), do: Config.decode(config, bytes, trusted: true)
  @spec key(term()) :: binary()
  def key(value), do: :erlang.term_to_binary(value, [:deterministic])
  @spec digest(term()) :: binary()
  def digest(value), do: :crypto.hash(:sha256, key(value))
  @spec token() :: binary()
  def token, do: :crypto.strong_rand_bytes(16)
end
