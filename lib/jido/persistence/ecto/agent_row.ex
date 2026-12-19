defmodule Jido.Persistence.Ecto.AgentRow do
  @moduledoc false

  alias Jido.Agent.Address
  alias Jido.Persistence.{Config, Record, Snapshot}
  alias Jido.Persistence.Ecto.AgentState

  @version 1
  @max_revision 9_223_372_036_854_775_807
  @columns [:namespace, :partition, :agent_id, :rev, :agent_rev]
  @invalid {:error, :invalid_persistence_record}

  @spec dump(map(), Config.t()) :: {:ok, map()} | {:error, term()}
  def dump(%{rev: revision}, _config) when is_integer(revision) and revision > @max_revision,
    do: {:error, {:rejected, :revision_out_of_range}}

  def dump(record, config) do
    with {:ok, _address} <- validate(record),
         {:ok, state, shape, rest} <- extract_state(Map.drop(record, @columns)),
         {:ok, recovery} <- Config.encode(config, {@version, rest, shape}) do
      {:ok, Map.merge(columns(record), %{state: state, recovery: recovery})}
    end
  end

  @spec load(map(), Config.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def load(row, config, opts) do
    # Load the private shape tags before safe term decoding on a cold node.
    _ = Code.ensure_loaded?(AgentState)

    with {:ok, {@version, rest, shape}} when is_map(rest) <- Record.decode(row.recovery, config, opts),
         true <- Map.take(rest, @columns) == %{},
         {:ok, record} <- restore_state(rest, row.state, shape),
         record <- restore_columns(row, record),
         {:ok, address} <- validate(record),
         true <- matches_row?(row, record, address) do
      {:ok, record}
    else
      {:error, {:unavailable_persistence_module, _}} = error -> error
      _ -> @invalid
    end
  rescue
    _ in [KeyError, ArgumentError, FunctionClauseError, BadMapError, Protocol.UndefinedError] -> @invalid
  end

  defp validate(%{namespace: ns, partition: partition, agent_id: id, agent_module: module} = record)
       when is_atom(module) do
    with {:ok, address} <- Address.new(namespace: ns, partition: partition, id: id),
         :ok <- Record.validate(record, address, module),
         true <- matches_checkpoint?(record) do
      {:ok, address}
    else
      false -> @invalid
      {:error, _reason} = error -> error
    end
  end

  defp validate(_), do: @invalid

  defp matches_checkpoint?(%{kind: :tombstone}), do: true

  defp matches_checkpoint?(%{checkpoint: snapshot} = record) do
    Snapshot.envelope(snapshot) == :ok and snapshot.agent.id == record.agent_id and
      snapshot.agent.module == record.agent_module and snapshot.agent.vsn === record.vsn
  end

  defp extract_state(%{kind: :tombstone} = record), do: {:ok, nil, nil, record}

  defp extract_state(%{checkpoint: %{agent: %Jido.Agent{state: state}}} = record) when is_map(state) do
    {json, shape} = AgentState.dump(state)
    {:ok, json, shape, put_in(record.checkpoint.agent.state, nil)}
  end

  defp extract_state(_), do: @invalid

  defp restore_state(%{kind: :tombstone} = record, nil, nil), do: {:ok, record}

  defp restore_state(%{kind: :active, checkpoint: %{agent: %Jido.Agent{state: nil}}} = record, json, shape) do
    with {:ok, state} <- AgentState.load(json, shape) do
      {:ok, put_in(record.checkpoint.agent.state, state)}
    end
  end

  defp restore_state(_, _, _), do: @invalid

  defp columns(record) do
    turn = Map.get(record, :server_turn)

    %{
      namespace: text(record.namespace),
      partition: text(record.partition),
      agent_id: text(record.agent_id),
      revision: record.rev,
      agent_revision: record.agent_rev,
      agent_module: if(record.agent_module, do: inspect(record.agent_module)),
      record_kind: Atom.to_string(record.kind),
      state_format: if(record.kind == :active, do: Atom.to_string(record.checkpoint.state_format)),
      turn_id: if(turn, do: text(turn.id)),
      turn_status: if(turn, do: Atom.to_string(turn.status))
    }
  end

  defp restore_columns(row, record) do
    Map.merge(record, %{
      namespace: original(row.namespace),
      partition: original(row.partition),
      agent_id: original(row.agent_id),
      rev: row.revision,
      agent_rev: row.agent_revision
    })
  end

  defp matches_row?(row, record, address) do
    key = Record.agent_key(address)

    Map.get(row, :key, key) == key and
      Enum.all?(columns(record), fn {field, value} -> Map.fetch!(row, field) === value end)
  end

  # The identity contract allows arbitrary binaries. Reserve a prefix for
  # values PostgreSQL cannot represent as text and escape literal prefixes.
  @spec text(binary() | nil) :: binary() | nil
  def text(nil), do: nil

  def text(value) do
    cond do
      not AgentState.text?(value) -> "~b64:" <> Base.url_encode64(value, padding: false)
      String.starts_with?(value, "~") -> "~" <> value
      true -> value
    end
  end

  @spec original(binary() | nil) :: binary() | nil
  def original("~b64:" <> encoded), do: Base.url_decode64!(encoded, padding: false)
  def original("~~" <> rest), do: "~" <> rest
  def original(value), do: value
end
