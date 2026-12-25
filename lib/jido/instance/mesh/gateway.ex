defmodule Jido.Instance.Mesh.Gateway do
  @moduledoc false
  @behaviour Jido.Persistence.Store
  alias Jido.Agent.Address
  alias Jido.Instance.Mesh
  alias Jido.Persistence.{AgentBackend, ContinuationStore, Ecto, Record, Store}
  alias Jido.Persistence.Ecto.ExecutionRow

  @impl true
  def validate_options(authority: pid) when is_pid(pid), do: :ok
  def validate_options(_), do: {:error, :invalid_authority}

  @impl true
  def get(key, authority: pid, legacy_modules: modules),
    do: request([authority: pid], key, {:upgrade_read, modules})

  def get(key, opts), do: request(opts, key, :read)

  @impl true
  def compare_and_swap(key, condition, value, opts), do: request(opts, key, {:swap, condition, value})

  @impl true
  def delete(key, opts), do: request(opts, key, :delete)

  defp request([authority: pid], key, op), do: Mesh.request(pid, {:store, key, op})

  # Only an Agent's current owner can send native execution operations.
  # Match the run to this exact Turn before accepting any child row IDs.
  @spec execution(map(), node(), term(), non_neg_integer() | nil, term(), term()) ::
          :ok | {:ok, term()} | {:error, term()}
  def execution(
        %{config: %{execution_layout: :native, store: {Ecto, opts}}} = s,
        host,
        {:jido_execution, ns, part, agent, turn} = id,
        expected,
        op,
        request
      )
      when is_binary(agent) and is_binary(turn) and op in [:read, :write] do
    with {:ok, address} <- Address.new(namespace: ns, partition: part, id: agent),
         {:ok, ^host, epoch} <- Mesh.grant(s, address, op),
         true <- is_nil(expected) or expected == epoch do
      native_request(opts, id, epoch, expected, op, request)
    else
      _ -> denied(op)
    end
  end

  def execution(_, _, _, _, op, _), do: denied(op)

  defp native_request(opts, id, epoch, _, :read, :root) do
    with {:ok, row} <- Ecto.execution(opts, ExecutionRow.key(id), :read, :root),
         do: {:ok, Map.put(row, :epoch, epoch)}
  end

  defp native_request(opts, id, _, _, :write, {:insert, row} = request) when is_map(row) do
    if Map.take(row, Map.keys(ExecutionRow.identity(id))) == ExecutionRow.identity(id),
      do: Ecto.execution(opts, ExecutionRow.key(id), :write, request),
      else: denied(:write)
  end

  defp native_request(opts, id, epoch, epoch, op, request) do
    key = ExecutionRow.key(id)

    with {:ok, root} <- Ecto.execution(opts, key, :read, :root),
         true <- belongs?(op, request, root.run_id) do
      Ecto.execution(opts, key, op, request)
    else
      _ -> denied(op)
    end
  end

  defp native_request(_, _, _, _, op, _), do: denied(op)

  defp belongs?(:read, {:snapshot, run, _}, run), do: true
  defp belongs?(:read, {:fact, run, _, _}, run), do: true
  defp belongs?(:read, {:receipt, run, _}, run), do: true
  defp belongs?(:read, {:confirm, run, _, _, _}, run), do: true
  defp belongs?(:write, {:delete, %{run_id: run}}, run), do: true
  defp belongs?(:write, {:save_receipt, run, _}, run), do: true

  defp belongs?(:write, {:append, %{run_id: run}, fields, %{run_id: run}, facts, waits}, run)
       when is_map(fields) and is_list(facts) and is_list(waits) do
    allowed = [:revision, :write_token, :status, :next_wake_at, :result, :error, :updated_at, :completed_at]

    Map.drop(fields, allowed) == %{} and not List.improper?(facts) and not List.improper?(waits) and
      Enum.all?(facts ++ waits, &match?(%{run_id: ^run}, &1))
  end

  defp belongs?(_, _, _), do: false

  # Called only by the authority. Never give peers the underlying store options.
  @spec execute(map(), node(), Store.key(), term()) ::
          :ok | {:ok, Store.value(), Store.token()} | {:error, term()}
  def execute(s, _node, "jido:namespace:v3:" <> _ = key, :read), do: read(s, key, 0)
  def execute(s, _node, "jido:wake:v3:" <> _ = key, :read), do: read(s, key, 0)

  def execute(%{config: %{execution_layout: :native}}, _, "jido:execution:v3:" <> _, op), do: denied(op)

  def execute(s, host, key, op) do
    # A draining owner may compare its waiting checkpoint, but may no longer write.
    with {:ok, address} <- address(s, key),
         {:ok, ^host, epoch} <- Mesh.grant(s, address, op) do
      perform(s, key, op, epoch)
    else
      _ -> denied(op)
    end
  end

  defp denied({:upgrade_read, _}), do: denied(:read)
  defp denied(:read), do: {:error, :cluster_not_home}
  defp denied(_), do: {:error, {:rejected, :cluster_not_home}}

  defp address(_, "jido:execution:v3:" <> suffix), do: ContinuationStore.execution_address(suffix)
  defp address(s, key), do: Map.fetch(s.keys, key)

  defp perform(s, key, :read, epoch), do: read(s, key, epoch)

  defp perform(s, key, {:upgrade_read, modules}, epoch) do
    if match?("jido:agent:v3:" <> _, key) and is_list(modules) and not List.improper?(modules) and
         Enum.all?(modules, &(is_atom(&1) and String.starts_with?(Atom.to_string(&1), "Elixir."))),
       do: read(s, key, epoch, legacy_modules: modules),
       else: {:error, {:invalid_persistence_option, :legacy_modules}}
  end

  defp perform(%{config: %{store: {Ecto, _}}}, "jido:agent:v3:" <> _, :delete, _),
    do: {:error, {:rejected, :agent_tombstone_required}}

  defp perform(s, key, :delete, _), do: Store.delete(s.config.store, key)
  defp perform(s, key, {:swap, :not_found, value}, _), do: swap(s, key, :not_found, value)

  defp perform(s, key, {:swap, expected, value}, epoch) do
    with {:ok, condition} <- condition(s, key),
         true <- expected == {:token, token(key, epoch, condition)} do
      swap(s, key, condition, value)
    else
      false -> {:error, :conflict}
      {:error, :not_found} -> {:error, :conflict}
      {:error, reason} -> {:error, {:rejected, reason}}
    end
  end

  defp condition(%{config: %{store: {Ecto, _}} = config}, "jido:agent:v3:" <> _ = key),
    do: Ecto.Agents.condition(config, key)

  defp condition(s, key) do
    with {:ok, _bytes, condition} <- Store.read(s.config.store, key), do: {:ok, condition}
  end

  defp read(s, key, epoch, opts \\ []) do
    with {:ok, value, condition} <- fetch(s, key, opts) do
      {:ok, value, token(key, epoch, condition)}
    end
  end

  # Mesh peers exchange bytes. Only the authority knows the SQL repo and
  # converts the wire record while keeping the row's CAS condition.
  defp fetch(%{config: %{store: {Ecto, _}} = config} = s, "jido:agent:v3:" <> _ = key, opts) do
    with {:ok, record, condition} <- AgentBackend.read(config, Map.fetch!(s.keys, key), opts),
         {:ok, bytes} <- Record.encode(record, config) do
      {:ok, bytes, condition}
    end
  end

  defp fetch(s, key, _opts), do: Store.read(s.config.store, key)

  defp swap(%{config: %{store: {Ecto, _}} = config} = s, "jido:agent:v3:" <> _ = key, condition, value) do
    address = Map.fetch!(s.keys, key)

    with {:ok, %{agent_module: module} = record} <- Record.decode(value, config),
         :ok <- Record.validate(record, address, module),
         {:ok, fields} <- Ecto.Agents.prepare(config, address, condition, record) do
      Ecto.Agents.write(config, address, condition, fields)
    else
      {:error, {:rejected, _}} = error -> error
      {:error, reason} -> {:error, {:rejected, reason}}
      _ -> {:error, {:rejected, :invalid_persistence_record}}
    end
  end

  defp swap(s, key, condition, value), do: Store.compare_and_swap(s.config.store, key, condition, value)

  defp token(key, epoch, condition), do: :crypto.hash(:sha256, :erlang.term_to_binary({self(), key, epoch, condition}))
end
