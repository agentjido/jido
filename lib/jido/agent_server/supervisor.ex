defmodule Jido.AgentServer.Supervisor do
  @moduledoc false
  use Supervisor
  alias Jido.AgentServer.Worker, as: Server
  alias Runic.Runner

  @doc false
  @spec start_spec(keyword(), map() | nil) :: {module(), :start_link, [term()]}
  def start_spec(opts, parent \\ nil),
    do: {__MODULE__, :start_link, [opts, parent, :atomics.new(1, [])]}

  @spec start_link(keyword(), map() | nil, :atomics.atomics_ref()) :: Supervisor.on_start()
  def start_link(opts, parent \\ nil, lifetime \\ :atomics.new(1, [])) do
    with :ok <- managed_start(opts),
         {:ok, opts} <- Server.activation_options(opts) do
      Supervisor.start_link(__MODULE__, {opts, parent, lifetime}) |> finish_start(parent)
    end
  end

  defp managed_start(opts) do
    if Keyword.keyword?(opts), do: Jido.Instance.Cluster.require_managed_activation(opts[:jido]), else: :ok
  end

  defp finish_start({:ok, root} = result, parent) do
    case record_child(parent, root) do
      :ok ->
        result

      error ->
        Supervisor.stop(root)
        error
    end
  end

  defp finish_start({:error, {:shutdown, {:activation_registration_failed, reason}}}, _parent),
    do: {:error, reason}

  defp finish_start(error, _parent), do: error

  @impl true
  def init({opts, parent, lifetime}) do
    state = :ets.new(__MODULE__, [:public])
    activation_id = Jido.Id.uuid7()

    :ets.insert(state, [
      {:parent, parent},
      {:checkpoint, opts[:agent], 0},
      {:agent_revision, 0},
      {:durable_lifetime, lifetime},
      {:activation_id, activation_id}
    ])

    opts = opts |> Keyword.put(:activation_state, state) |> Keyword.put(:activation_id, activation_id)

    case register_activation(opts, activation_id) do
      :ok ->
        children = [
          %{
            id: Jido.AgentServer.PluginSupervisor,
            start: {Jido.AgentServer.PluginSupervisor, :start_link, [[]]},
            restart: :permanent,
            type: :supervisor,
            shutdown: :infinity
          },
          %{
            id: Server,
            start: {__MODULE__, :start_worker, [opts, self()]},
            restart: :transient,
            significant: true,
            shutdown: 10_000
          }
        ]

        Supervisor.init(children,
          strategy: :rest_for_one,
          auto_shutdown: :any_significant,
          max_restarts: 3,
          max_seconds: 5
        )

      {:error, reason} ->
        exit({:shutdown, {:activation_registration_failed, reason}})
    end
  end

  defp register_activation(opts, activation_id) do
    case opts[:jido] do
      nil ->
        :ok

      jido ->
        key = Jido.AgentServer.RegistrationGuard.registry_key(opts[:agent].id, opts[:partition])
        registry = Jido.Instance.Names.registry(jido)

        with :ok <- Jido.Instance.Cluster.require_managed_activation(jido),
             :ok <- Jido.AgentServer.RegistrationGuard.claim(jido, key, self(), self()),
             {:ok, _owner} <- Registry.register(registry, key, {:activation, activation_id}) do
          :ok
        end
    end
  catch
    :exit, _reason -> {:error, :instance_unavailable}
  end

  # The checkpoint is the canonical Agent and revision, not a serialized
  # runtime map. Local state rules apply; portable save/export is separate.
  @doc false
  @spec start_worker(keyword(), pid() | nil) :: {:ok, pid()} | :ignore | {:error, term()}
  def start_worker(opts, activation) do
    state = Keyword.fetch!(opts, :activation_state)
    persistence = opts[:persistence]
    # The recovery group has stopped its owned DynamicSupervisor. Its children
    # are not checkpoints; keep only independent relationships across recovery.
    :ets.match_delete(state, {{:child, :_}, %{placement: :owned}})

    checkpoint =
      case restore_checkpoint(state, opts[:agent]) do
        {:ok, _agent, revision} = restored when revision > 0 -> restored
        _ when persistence in [nil, false] -> restore_checkpoint(state, opts[:agent])
        _ -> {:ok, opts[:agent], 0}
      end

    with {:ok, agent, revision} <- checkpoint,
         agent_revision = runtime_agent_revision(state),
         opts =
           Keyword.merge(opts,
             agent: agent,
             state_version: revision,
             agent_revision: agent_revision
           ),
         {:ok, pid} <- Server.start_worker(opts, activation) do
      :ets.insert(state, {:worker, pid})
      {:ok, pid}
    end
  end

  defp restore_checkpoint(state, initial) do
    with [{:checkpoint, agent, revision}] <- :ets.lookup(state, :checkpoint),
         true <- is_integer(revision) and revision >= 0,
         {:ok, agent} <- Jido.Agent.Validation.validate_instance(agent),
         true <- agent.id == initial.id do
      {:ok, agent, revision}
    else
      _ -> {:error, :invalid_local_checkpoint}
    end
  end

  @doc false
  @spec publish_checkpoint(:ets.tid() | nil, Jido.Agent.t(), non_neg_integer(), non_neg_integer()) ::
          :ok | {:error, :checkpoint_conflict | :checkpoint_unavailable}
  def publish_checkpoint(nil, _agent, _revision, _agent_revision), do: :ok

  def publish_checkpoint(state, agent, revision, agent_revision) do
    match_spec = [
      {{:checkpoint, :_, revision - 1}, [], [{:const, {:checkpoint, agent, revision}}]}
    ]

    case :ets.select_replace(state, match_spec) do
      1 ->
        :ets.insert(state, {:agent_revision, agent_revision})
        :ok

      0 ->
        {:error, :checkpoint_conflict}
    end
  rescue
    ArgumentError -> {:error, :checkpoint_unavailable}
  end

  defp runtime_agent_revision(state) do
    case :ets.lookup(state, :agent_revision) do
      [{:agent_revision, revision}] when is_integer(revision) and revision >= 0 -> revision
      _ -> 0
    end
  end

  @spec worker(Supervisor.supervisor()) :: pid() | nil
  def worker(activation) do
    case List.keyfind(Supervisor.which_children(activation), Server, 0) do
      {Server, pid, :worker, _} when is_pid(pid) -> pid
      _ -> nil
    end
  end

  @spec plugin_supervisor(Supervisor.supervisor()) :: pid() | nil
  def plugin_supervisor(activation) do
    case List.keyfind(Supervisor.which_children(activation), Jido.AgentServer.PluginSupervisor, 0) do
      {Jido.AgentServer.PluginSupervisor, pid, :supervisor, _modules} when is_pid(pid) -> pid
      _other -> nil
    end
  end

  @doc false
  @spec start_activation(Supervisor.supervisor(), Supervisor.child_spec()) ::
          {:ok, pid()} | {:ok, pid(), term()} | :ignore | {:error, term()}
  def start_activation(supervisor, spec) do
    with {:ok, root} <- DynamicSupervisor.start_child(supervisor, spec) do
      worker = live_worker(root)

      if is_pid(worker) and Process.alive?(worker) do
        {:ok, worker}
      else
        discard_failed_activation(supervisor, root)
      end
    end
  end

  defp discard_failed_activation(supervisor, root) do
    DynamicSupervisor.terminate_child(supervisor, root)

    case Jido.AgentServer.Lifecycle.start_failure(root) do
      {:ok, reason} -> {:error, reason}
      :error -> {:error, :worker_unavailable}
    end
  end

  @doc false
  @spec live_worker(pid()) :: pid() | nil
  def live_worker(root) do
    if Process.alive?(root), do: worker(root)
  catch
    :exit, _ -> nil
  end

  @spec execution(:ets.tid() | nil) :: {:execution, module(), term(), pid()} | nil
  def execution(nil), do: nil
  def execution(state), do: :ets.lookup(state, :execution) |> List.first()

  @spec remember_execution(:ets.tid() | nil, module(), term(), pid()) ::
          :ok | {:error, :ownership_scope_unavailable}
  def remember_execution(nil, _runner, _id, _worker), do: :ok

  def remember_execution(state, runner, id, worker) do
    case Registry.lookup(Module.concat(runner, Registry), {Runic.TaskScope, worker}) do
      [{scope, _}] ->
        :ets.insert(state, {:execution, runner, id, scope})
        :ok

      [] ->
        {:error, :ownership_scope_unavailable}
    end
  end

  @spec forget_execution(:ets.tid() | nil) :: :ok
  def forget_execution(nil), do: :ok

  def forget_execution(state) do
    :ets.delete(state, :execution)
    :ok
  end

  @spec close_execution(:ets.tid() | nil) :: :ok | {:error, term()}
  def close_execution(state) do
    case execution(state) do
      nil ->
        :ok

      {:execution, runner, id, scope} = execution ->
        # Owner DOWN and supervisor recovery have separate recipients. Keep
        # admission closed until the old scope has stopped its native work,
        # even when its Worker has already left the Runner registry.
        result =
          case Runner.lookup(runner, id) do
            nil -> close_scope(scope)
            _worker -> Runner.cancel(runner, id)
          end

        if result == :ok, do: :ets.delete_object(state, execution)
        result
    end
  end

  defp close_scope(scope) do
    case Runic.TaskScope.confirm_close(scope) do
      {:error, {:ownership_scope_failed, :noproc}} -> :ok
      result -> result
    end
  end

  @spec parent(:ets.tid()) :: map() | nil
  def parent(state), do: :ets.lookup_element(state, :parent, 2)

  @spec records(:ets.tid()) :: [{{:child, term()}, map()}]
  def records(state), do: :ets.match_object(state, {{:child, :_}, :_})

  @spec reserve(:ets.tid(), term(), reference(), pid()) :: :ok | {:error, :tag_in_use}
  def reserve(state, tag, token, caller) do
    case :ets.lookup(state, {:child, tag}) do
      [] -> :ok
      [{_, %{root: _root}}] -> throw(:tag_in_use)
      [{_, %{caller: owner}}] -> if Process.alive?(owner), do: throw(:tag_in_use)
    end

    :ets.insert(state, {{:child, tag}, %{token: token, caller: caller}})
    :ok
  catch
    :tag_in_use -> {:error, :tag_in_use}
  end

  @spec release(:ets.tid(), term(), reference()) :: :ok
  def release(state, tag, token) do
    case :ets.lookup(state, {:child, tag}) do
      [{_, %{token: ^token}}] ->
        :ets.delete(state, {:child, tag})
        [{:worker, owner}] = :ets.lookup(state, :worker)
        send(owner, {:child_released, tag, token})

      _ ->
        :ok
    end

    :ok
  rescue
    ArgumentError -> :ok
  end

  @spec record_child(map() | nil, pid(), boolean()) :: :ok | {:error, :parent_changed}
  def record_child(parent, root, restart? \\ true)
  def record_child(nil, _root, _restart?), do: :ok

  def record_child(parent, root, restart?) do
    key = {:child, parent.tag}
    restart = Map.get(parent, :restart, :transient)

    record = %{
      token: parent.token,
      root: root,
      restart?: restart? and restart != :temporary,
      restart: restart,
      placement: parent.placement
    }

    match_spec = [{{key, %{token: parent.token}}, [], [{:const, {key, record}}]}]

    case :ets.select_replace(parent.state, match_spec) do
      1 ->
        [{:worker, owner}] = :ets.lookup(parent.state, :worker)
        send(owner, {:child_registered, parent.tag, parent.token, root})
        :ok

      0 ->
        {:error, :parent_changed}
    end
  rescue
    ArgumentError ->
      if Process.alive?(parent.activation), do: {:error, :parent_changed}, else: :ok
  end

  @spec child_supervisor(Supervisor.supervisor()) :: Supervisor.on_start_child()
  def child_supervisor(activation) do
    spec = %{
      id: :owned_agents,
      start: {DynamicSupervisor, :start_link, [[]]},
      type: :supervisor
    }

    case Supervisor.start_child(activation, spec) do
      {:error, {:already_started, pid}} -> {:ok, pid}
      result -> result
    end
  end
end
