defmodule Jido.Instance.RuntimeStore do
  @moduledoc false

  use GenServer

  @call_timeout Application.compile_env(:jido, :runtime_store_timeout, 5_000)
  @instance_config_hive :jido_instance_config
  @claim_hive :jido_process_claim
  @namespace_lock Module.concat(__MODULE__, NamespaceAdmission)
  @namespace_claim Module.concat(__MODULE__, NamespaceClaim)

  @type hive :: term()
  @type key :: term()
  @type value :: term()
  @type state :: %{table: atom()}

  @doc false
  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts) do
    name = Keyword.fetch!(opts, :name)

    %{super(opts) | id: name}
  end

  @doc false
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    name = Keyword.fetch!(opts, :name)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc false
  @spec claim_namespace(String.t() | nil) :: :ok | {:error, Jido.Error.ValidationError.t()}
  def claim_namespace(nil), do: :ok

  def claim_namespace(namespace) do
    lock = acquire_namespace_lock()

    try do
      if Enum.any?(:ets.all(), &namespace_claim?(&1, namespace)) do
        {:error,
         Jido.Error.validation_error("Jido instance namespace is already bound",
           kind: :config,
           subject: namespace,
           details: %{code: :jido_namespace_already_bound, namespace: namespace}
         )}
      else
        # The Instance owns the claim. ETS removes it even after a failed or killed start.
        table = :ets.new(@namespace_claim, [:protected])
        true = :ets.insert(table, {namespace})
        :ok
      end
    after
      :ets.delete(lock)
    end
  end

  # ETS admits one creator for the named table. The lock covers only the scan and insert.
  defp acquire_namespace_lock do
    :ets.new(@namespace_lock, [:named_table, :private])
  rescue
    ArgumentError ->
      Process.sleep(1)
      acquire_namespace_lock()
  end

  defp namespace_claim?(table, namespace) do
    :ets.info(table, :name) == @namespace_claim and :ets.member(table, namespace)
  rescue
    ArgumentError -> false
  end

  @doc false
  @spec ensure_table(atom()) :: :ok
  def ensure_table(table) when is_atom(table) do
    case :ets.whereis(table) do
      :undefined ->
        _ =
          :ets.new(table, [
            :named_table,
            :set,
            :public,
            read_concurrency: true,
            write_concurrency: true
          ])

        :ok

      _tid ->
        :ok
    end
  rescue
    ArgumentError -> :ok
  end

  @doc false
  @spec put_instance_namespace(atom(), String.t() | nil) :: :ok
  def put_instance_namespace(table, namespace) do
    true = :ets.insert(table, {{@instance_config_hive, :namespace}, namespace})
    :ok
  end

  @doc false
  @spec instance_namespace(term()) :: String.t() | nil
  def instance_namespace(instance) when is_atom(instance) do
    table = :ets.whereis(Jido.Instance.Names.runtime_store(instance))

    with owner when is_pid(owner) <- Process.whereis(instance),
         ^owner <- :ets.info(table, :owner),
         [{_, namespace}] <- :ets.lookup(table, {@instance_config_hive, :namespace}) do
      namespace
    else
      _missing -> nil
    end
  rescue
    ArgumentError -> nil
  end

  def instance_namespace(_instance), do: nil

  @doc false
  @spec put_instance_config(atom(), term(), keyword(), false | map(), map()) :: :ok
  def put_instance_config(table, persistence, agent_server, cluster \\ false, turn_timeouts \\ %{})
      when is_atom(table) do
    # The instance owns one namespace. Index each override separately so
    # an activation never copies the timeout map for all Agents.
    limits =
      for {address, timeout} <- turn_timeouts do
        {{@instance_config_hive, {:turn_timeout, {address.partition, address.id}}}, timeout}
      end

    true =
      :ets.insert(table, [
        {{@instance_config_hive, :persistence}, persistence},
        {{@instance_config_hive, :agent_server}, agent_server},
        {{@instance_config_hive, :cluster}, cluster}
        | limits
      ])

    :ok
  end

  @doc false
  @spec instance_cluster(atom()) :: false | :unavailable | {pid(), map()}
  def instance_cluster(instance) when is_atom(instance) do
    case Process.whereis(instance) do
      nil -> false
      owner -> cluster_entry(Jido.Instance.Names.runtime_store(instance), owner)
    end
  end

  defp cluster_entry(name, owner) do
    table = :ets.whereis(name)

    with ^owner <- :ets.info(table, :owner),
         [{_, cluster}] <- :ets.lookup(table, {@instance_config_hive, :cluster}) do
      case cluster do
        false -> false
        %{home: _, namespace: _, generation: _, rpc_timeout: _} -> {owner, cluster}
        _ -> :unavailable
      end
    else
      _ -> :unavailable
    end
  rescue
    ArgumentError -> :unavailable
  end

  @doc false
  def mark_wake_ready(instance) do
    true = :ets.insert(Jido.Instance.Names.runtime_store(instance), {{@instance_config_hive, :wake_ready}, self()})
    :ok
  end

  @doc false
  def wake_ready?(instance) do
    table = Jido.Instance.Names.runtime_store(instance)
    wake = Process.whereis(Jido.Instance.Names.wake(instance))

    is_pid(wake) and
      :ets.lookup(table, {@instance_config_hive, :wake_ready}) == [{{@instance_config_hive, :wake_ready}, wake}]
  rescue
    ArgumentError -> false
  end

  @doc false
  @spec instance_persistence(atom()) :: term()
  def instance_persistence(instance) when is_atom(instance) do
    table = Jido.Instance.Names.runtime_store(instance)

    case :ets.lookup(table, {@instance_config_hive, :persistence}) do
      [{{@instance_config_hive, :persistence}, persistence}] -> persistence
      [] -> nil
    end
  rescue
    ArgumentError -> nil
  end

  @doc false
  @spec instance_agent_server_options(atom()) :: keyword()
  @spec instance_agent_server_options(atom(), {String.t() | nil, String.t()} | nil) :: keyword()
  def instance_agent_server_options(instance, agent_key \\ nil) when is_atom(instance) do
    table = Jido.Instance.Names.runtime_store(instance)
    defaults = :ets.lookup_element(table, {@instance_config_hive, :agent_server}, 2, [])

    case :ets.lookup(table, {@instance_config_hive, {:turn_timeout, agent_key}}) do
      [{_, limit}] -> Keyword.put(defaults, :turn_timeout, limit)
      [] -> defaults
    end
  rescue
    ArgumentError -> []
  end

  @doc false
  @spec get(atom(), hive(), key(), value()) :: value()
  def get(instance, hive, key, default \\ nil) when is_atom(instance) do
    case fetch(instance, hive, key) do
      {:ok, value} -> value
      _unavailable_or_missing -> default
    end
  end

  @doc false
  @spec fetch(atom(), hive(), key()) ::
          {:ok, value()} | :error | {:error, :not_running | :timeout}
  def fetch(instance, hive, key) when is_atom(instance) do
    call(instance, {:fetch, hive, key}, {:error, :not_running}, {:error, :timeout})
  end

  @doc false
  @spec put(atom(), hive(), key(), value()) :: :ok | {:error, term()}
  def put(instance, hive, key, value) when is_atom(instance) do
    call(instance, {:put, hive, key, value}, {:error, :not_running}, {:error, :timeout})
  end

  @doc false
  @spec delete(atom(), hive(), key()) :: :ok | {:error, term()}
  def delete(instance, hive, key) when is_atom(instance) do
    call(instance, {:delete, hive, key}, {:error, :not_running}, {:error, :timeout})
  end

  @doc false
  def delete_owned(instance, hive, key, owner) do
    call(instance, {:delete_owned, hive, key, owner}, {:error, :not_running}, {:error, :timeout})
  end

  @doc false
  def compare_and_swap_owned(instance, hive, key, owner, current, next) do
    call(
      instance,
      {:compare_and_swap_owned, hive, key, owner, current, next},
      {:error, :not_running},
      {:error, :timeout}
    )
  end

  @doc false
  @spec list(atom(), hive()) :: [{key(), value()}]
  def list(instance, hive) when is_atom(instance) do
    case fetch_all(instance, hive) do
      {:ok, entries} -> entries
      {:error, _reason} -> []
    end
  end

  @doc false
  @spec fetch_all(atom(), hive()) :: {:ok, [{key(), value()}]} | {:error, :not_running | :timeout}
  def fetch_all(instance, hive) when is_atom(instance) do
    case call(instance, {:list, hive}, {:error, :not_running}, {:error, :timeout}) do
      entries when is_list(entries) -> {:ok, entries}
      {:error, _reason} = error -> error
    end
  end

  @doc false
  def claim(instance, key, role), do: claim_call(instance, {:claim, key, role})

  @doc false
  def release(instance, key), do: claim_call(instance, {:release, key})

  defp claim_call(instance, request) do
    GenServer.call(Jido.Instance.Names.runtime_store(instance), request, :infinity)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  @impl true
  def init(opts) do
    table = Keyword.fetch!(opts, :name)

    case :ets.whereis(table) do
      :undefined ->
        {:stop, {:runtime_store_table_missing, table}}

      _tid ->
        # The Instance owns the table. Rebuild monitors if this worker restarts.
        for {key, {role, pid, _ref}} <- :ets.match_object(table, {{@claim_hive, :_}, :_}) do
          monitor_claim(table, key, role, pid)
        end

        {:ok, %{table: table}}
    end
  end

  @impl true
  def handle_call({:fetch, hive, key}, _from, %{table: table} = state) do
    reply =
      case :ets.lookup(table, {hive, key}) do
        [{{^hive, ^key}, value}] -> {:ok, value}
        [] -> :error
      end

    {:reply, reply, state}
  end

  def handle_call({:put, hive, key, value}, _from, %{table: table} = state) do
    true = :ets.insert(table, {{hive, key}, value})
    {:reply, :ok, state}
  end

  def handle_call({:delete, hive, key}, _from, %{table: table} = state) do
    true = :ets.delete(table, {hive, key})
    {:reply, :ok, state}
  end

  def handle_call({:delete_owned, hive, key, owner}, _from, %{table: table} = state) do
    :ets.match_delete(table, {{hive, key}, {owner, :_}})
    {:reply, :ok, state}
  end

  def handle_call({:compare_and_swap_owned, hive, key, owner, current, next}, _from, %{table: table} = state) do
    reply =
      case :ets.lookup(table, {hive, key}) do
        [{{^hive, ^key}, {^owner, ^current}}] ->
          true = :ets.insert(table, {{hive, key}, {owner, next}})
          :ok

        [{{^hive, ^key}, {^owner, _changed}}] ->
          {:error, :conflict}

        _missing_or_replaced ->
          {:error, :execution_owner_replaced}
      end

    {:reply, reply, state}
  end

  def handle_call({:list, hive}, _from, %{table: table} = state) do
    entries =
      :ets.select(table, [
        {{{:"$1", :"$2"}, :"$3"}, [{:"=:=", :"$1", {:const, hive}}], [{{:"$2", :"$3"}}]}
      ])

    {:reply, entries, state}
  end

  def handle_call({:claim, key, role}, {pid, _tag}, %{table: table} = state) do
    key = {@claim_hive, key}

    reply =
      case :ets.lookup(table, key) do
        [{^key, {current_role, owner, ref}}] ->
          if Process.alive?(owner) do
            {:error, current_role}
          else
            Process.demonitor(ref, [:flush])
            monitor_claim(table, key, role, pid)
          end

        [] ->
          monitor_claim(table, key, role, pid)
      end

    {:reply, reply, state}
  end

  def handle_call({:release, key}, {pid, _tag}, %{table: table} = state) do
    key = {@claim_hive, key}

    with [{^key, {_role, ^pid, ref}}] <- :ets.lookup(table, key) do
      Process.demonitor(ref, [:flush])
      :ets.delete(table, key)
    end

    {:reply, :ok, state}
  end

  @impl true
  def handle_info({{@claim_hive, key}, ref, :process, pid, _reason}, %{table: table} = state) do
    :ets.match_delete(table, {key, {:_, pid, ref}})
    {:noreply, state}
  end

  defp monitor_claim(table, key, role, owner) do
    ref = :erlang.monitor(:process, owner, [{:tag, {@claim_hive, key}}])
    true = :ets.insert(table, {key, {role, owner, ref}})
    :ok
  end

  defp call(instance, request, fallback, timeout_fallback) do
    server = Jido.Instance.Names.runtime_store(instance)

    try do
      GenServer.call(server, request, @call_timeout)
    catch
      :exit, {:noproc, _} -> fallback
      :exit, {:normal, _} -> fallback
      :exit, {:timeout, {GenServer, :call, _details}} -> timeout_fallback
    end
  end
end
