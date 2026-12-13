defmodule Jido do
  use Supervisor

  alias Jido.Agent.Address
  alias Jido.AgentOwnership
  alias Jido.AgentServer
  alias Jido.Durable.Continuation
  alias Jido.Instance.{Cluster, Mesh}
  alias Jido.Instance.{Names, Options, Ownership, RuntimeStore}

  @shutdown_timeout_ms 10_000

  @moduledoc """
  Jido is an Elixir SDK for durable OTP actors and Agents. This module starts
  Jido instances and manages live Agent activations.

  ## Quick Start

  Create a Jido supervisor in your application:

      defmodule MyApp.Jido do
        use Jido,
          otp_app: :my_app,
          namespace: "my-app/primary"
      end

  Add to your supervision tree:

      children = [MyApp.Jido]

  Start and manage Agents:

      {:ok, pid} = Jido.start_agent(MyApp.Jido, MyAgent, id: "agent-1")
      pid = Jido.whereis_agent(MyApp.Jido, "agent-1")
      agents = Jido.list_agents(MyApp.Jido)
      :ok = Jido.stop_agent(MyApp.Jido, "agent-1")

  ## Core Concepts

  Declare an Agent definition with its data schema, routes, Plugins, and
  metadata. Then instantiate it with an identity and initial state. Jido Agents
  are immutable data structures. The core operation is `cmd/2`:

      {:ok, agent, directives} = MyAgent.cmd(agent, signal)

  - **Agent definitions** — Declarative descriptions with no identity or state
  - **Agent instances** — Immutable values updated through Signals
  - **Actions** — Functions that transform Agent state and may perform work
  - **Directives** — Runtime-owned external effects (signals, processes, etc.)

  Jido keeps Agent decision logic pure. Actions may be pure or effectful.
  Directives are for effects you want the runtime to own. If a step needs a
  result back now to continue reasoning or update state, an effectful action is
  acceptable; if delivery should belong to the runtime or an integration layer,
  return a directive.

  ## Observe Runtime Work

  Use `Jido.AgentServer.snapshot/2` for the committed Agent. Use
  `Jido.AgentServer.status/2` for the revision and current runtime work.

  `Jido.Telemetry` is the system-wide observation contract. Its semantic event
  catalog supplies Telemetry events, standard metrics, bounded logs, and
  optional OpenTelemetry spans. `Jido.Telemetry.set_debug/2` changes semantic
  log detail for one instance.

  See [Status and Snapshots](status-and-history.html) and
  [Observe Agent Turns](observe-agent-turns.html).

  ## For Tests

  Start a unique Jido instance in runtime tests:

      defmodule MyAgentTest do
        use ExUnit.Case, async: true

        setup do
          jido = :"jido_test_#{System.unique_integer([:positive])}"
          {:ok, jido_pid} = start_supervised({Jido, name: jido})
          {:ok, jido: jido, jido_pid: jido_pid}
        end

        test "Agent works", %{jido: jido} do
          {:ok, pid} = Jido.start_agent(jido, MyAgent)
          # ...
        end
      end
  """

  @doc """
  Creates a Jido supervisor module.

  ## Options

    - `:otp_app` - Required. Your application name (e.g., `:my_app`).
    - `:namespace` - Nonempty binary for stable Agent Address operations.
      Required for persistent Agents.
      One exact namespace can be bound to one live local instance per node.
    - `:persistence` - Optional persistence profile. A Store declaration uses
      the compact Term codec. A profile can select the opt-in JSON codec.
      The default is no durable persistence.

  ## Example

      defmodule MyApp.Jido do
        use Jido, otp_app: :my_app, namespace: "my-app/primary"
      end

  Then add to your supervision tree in `lib/my_app/application.ex`:

      children = [MyApp.Jido]

  Optionally configure in `config/config.exs` to customize defaults:

      config :my_app, MyApp.Jido,
        max_tasks: 2000
  """
  defmacro __using__(opts) do
    opts = Options.validate_definition!(opts)
    otp_app = Keyword.fetch!(opts, :otp_app)
    persistence = Keyword.get(opts, :persistence)
    namespace = Keyword.get(opts, :namespace)

    quote location: :keep do
      @otp_app unquote(otp_app)

      @doc false
      @spec __jido_persistence__() :: Jido.Persistence.Config.t() | nil
      def __jido_persistence__, do: Jido.Persistence.Config.normalize(unquote(persistence))

      @doc false
      def __jido_compiled_store__, do: Jido.Instance.Options.compiled_store?(unquote(persistence))

      @doc false
      @spec child_spec(term()) :: Supervisor.child_spec()
      def child_spec(init_arg \\ []) do
        Jido.child_spec(__jido_instance_options__(init_arg))
      end

      @doc false
      @spec start_link(term()) :: Supervisor.on_start()
      def start_link(init_arg \\ []) do
        Jido.start_link(__jido_instance_options__(init_arg))
      end

      @doc """
      Returns the runtime config for this Jido instance.

      Configuration is loaded from `config :#{@otp_app}, #{inspect(__MODULE__)}` and
      overridden by any runtime options passed in.
      """
      @spec config(term()) :: term()
      def config(overrides \\ []) do
        Jido.Instance.Options.merge_definition(
          Application.get_env(@otp_app, __MODULE__, []),
          overrides
        )
      end

      @doc false
      def __jido_cluster_configured__ do
        Jido.Instance.Cluster.configured?(config())
      end

      defoverridable config: 1

      defp __jido_instance_options__(init_arg) do
        Jido.Instance.Options.materialize(
          config(init_arg),
          __MODULE__,
          @otp_app,
          unquote(namespace),
          unquote(persistence)
        )
      end
    end
  end

  @type partition :: term()

  # Default instance name for scripts/Livebook
  @default_instance Jido.Default

  # ---------------------------------------------------------------------------
  # Generated instance configuration
  # ---------------------------------------------------------------------------

  # ---------------------------------------------------------------------------
  # Default instance
  # ---------------------------------------------------------------------------

  @doc """
  Start the default Jido instance for scripts and Livebook.

  This is an idempotent convenience function - safe to call multiple times
  (returns `{:ok, pid}` even if already started).
  Options apply only to the first successful start. A later call returns the
  running instance PID and does not change its namespace, persistence source,
  Task limit, or other configuration. Stop the instance before starting it
  with new options.

  ## Examples

      # In a script or Livebook
      {:ok, _} = Jido.start()
      {:ok, pid} = Jido.start_agent(Jido.Default, MyAgent)

      # With custom options
      {:ok, _} = Jido.start(max_tasks: 2000)

  ## Options

  Same as `start_link/1`, but `:name` defaults to `Jido.Default`.

  Follow [Start a Jido Instance](start-a-jido-instance.html) for script and
  supervised application examples.
  """
  @spec start(term()) :: {:ok, pid()} | {:error, term()}
  def start(opts \\ []) do
    opts =
      if is_list(opts) and Keyword.keyword?(opts),
        do: Keyword.put_new(opts, :name, @default_instance),
        else: opts

    start_or_await(opts, true)
  end

  defp start_or_await(opts, retry?) do
    case start_link(opts) do
      {:error, {:already_started, pid}} ->
        name = Keyword.fetch!(opts, :name)

        case await_existing_instance(name, pid) do
          :ok -> {:ok, pid}
          {:error, :instance_stopped} when retry? -> start_or_await(opts, false)
          {:error, _reason} = error -> error
        end

      result ->
        result
    end
  end

  defp await_existing_instance(name, pid) do
    with {:supervisor, __MODULE__, _arity} <- :proc_lib.translate_initial_call(pid),
         %{workers: _} <- Supervisor.count_children(pid),
         ^pid <- Process.whereis(name),
         :ok <- await_existing_wake(name, pid),
         ^pid <- Process.whereis(name) do
      :ok
    else
      {:error, _reason} = error ->
        error

      _other ->
        if Process.whereis(name) == pid,
          do: {:error, {:already_started, pid}},
          else: {:error, :instance_stopped}
    end
  catch
    :exit, _reason -> {:error, :instance_stopped}
  end

  defp await_existing_wake(name, pid) do
    case RuntimeStore.instance_cluster(name) do
      {^pid, cluster} ->
        if Cluster.ingress?(cluster), do: :ok, else: Jido.Instance.Wake.await_ready(name)

      false ->
        Jido.Instance.Wake.await_ready(name)

      _unavailable ->
        {:error, :instance_stopped}
    end
  end

  @doc """
  Stop a Jido instance.

  Defaults to stopping the default instance (`Jido.Default`).

  ## Examples

      Jido.stop()
      Jido.stop(MyApp.Jido)

  """
  @spec stop(atom()) :: :ok
  def stop(name \\ @default_instance) do
    case Process.whereis(name) do
      nil -> :ok
      pid -> Supervisor.stop(pid)
    end
  end

  # ---------------------------------------------------------------------------
  # Instance supervisor
  # ---------------------------------------------------------------------------

  @doc """
  Starts a Jido instance supervisor.

  ## Options
    - `:name` - Required. The name of this Jido instance (e.g., `MyApp.Jido`)
    - `:namespace` - Nonempty stable namespace for Address-first functions.
      Required for persistent Agents.
    - `:max_tasks` - Task Supervisor child limit; defaults to `1_000`
    - `:persistence` - Optional instance persistence profile. All Agents in the
      instance use this one Store and codec. Persistent instances require a
      stable namespace.
    - `:agent_server` - Optional AgentServer runtime defaults
    - `:cluster` - Opt in to fixed-home routing with `[home: node_name]`.
      A durable namespace also requires a provisioned `:generation`.
      Set a finite `:rpc_timeout` in milliseconds to override the 5,000 ms default.

  ## Example

      {:ok, pid} = Jido.start_link(name: MyApp.Jido)
  """
  @spec start_link(term()) :: Supervisor.on_start()
  def start_link(opts) do
    with {:ok, opts, cluster} <- Options.validate(opts, :start),
         name = Keyword.fetch!(opts, :name),
         :ok <- await_previous_children(name) do
      result = Supervisor.start_link(__MODULE__, {opts, cluster}, name: name)
      if Cluster.ingress?(cluster), do: result, else: await_wake_readiness(result, name)
    end
  end

  defp await_wake_readiness({:ok, pid} = started, name) do
    case Jido.Instance.Wake.await_ready(name) do
      :ok ->
        started

      {:error, _reason} = error ->
        Supervisor.stop(pid)
        error
    end
  end

  defp await_wake_readiness(result, _name), do: result

  defp await_previous_children(name) do
    if Process.whereis(name) do
      :ok
    else
      names = [
        Names.exec_runner(name),
        Names.task_supervisor(name),
        Names.registration_guard(name),
        Names.registry(name),
        Names.runtime_store(name),
        Names.wake(name),
        Names.agent_supervisor(name)
      ]

      await_named_children(names, :previous_instance_still_stopping)
    end
  end

  defp await_named_children(names, timeout_reason) do
    monitors =
      for name <- names,
          pid = Process.whereis(name),
          is_pid(pid),
          do: {pid, Process.monitor(pid)}

    deadline = System.monotonic_time(:millisecond) + @shutdown_timeout_ms

    result =
      Enum.reduce_while(monitors, :ok, fn {pid, monitor_ref}, :ok ->
        remaining = max(deadline - System.monotonic_time(:millisecond), 0)

        receive do
          {:DOWN, ^monitor_ref, :process, ^pid, _reason} -> {:cont, :ok}
        after
          remaining -> {:halt, {:error, {timeout_reason, pid}}}
        end
      end)

    for {_pid, monitor_ref} <- monitors, do: Process.demonitor(monitor_ref, [:flush])
    result
  end

  @doc false
  @spec start_exec_runner(keyword()) :: Supervisor.on_start()
  def start_exec_runner(opts) do
    children = opts |> Keyword.fetch!(:name) |> Names.exec_runner_children()

    # A killed runner's children can hold their names until they process its exit.
    with :ok <- await_named_children(children, :previous_runner_still_stopping) do
      Runic.Runner.start_link(opts)
    end
  end

  @doc false
  @spec child_spec(term()) :: Supervisor.child_spec()
  def child_spec(opts) do
    opts = Options.validate!(opts)
    name = Keyword.fetch!(opts, :name)

    %{
      id: name,
      start: {__MODULE__, :start_link, [opts]},
      type: :supervisor,
      restart: :permanent,
      shutdown: @shutdown_timeout_ms
    }
  end

  @impl true
  def init({opts, cluster}) do
    name = Keyword.fetch!(opts, :name)
    namespace = opts[:namespace]
    store = Names.runtime_store(name)

    with :ok <- RuntimeStore.claim_namespace(namespace),
         :ok <- RuntimeStore.ensure_table(store),
         {:ok, children} <- instance_children(opts, cluster, store),
         :ok <- RuntimeStore.put_instance_namespace(store, namespace) do
      Jido.Telemetry.configure_debug(name, opts[:debug])
      Supervisor.init(children, strategy: :one_for_one)
    else
      {:error, _reason} = error -> :proc_lib.init_fail(error, {:exit, :normal})
    end
  end

  defp instance_children(opts, cluster, store) do
    if Cluster.ingress?(cluster) do
      :ok = RuntimeStore.put_instance_config(store, nil, [], cluster)
      {:ok, [{RuntimeStore, name: store}]}
    else
      home_children(opts, cluster, store)
    end
  end

  defp home_children(opts, cluster, store) do
    name = opts[:name]
    persistence = opts[:persistence]

    with :ok <- Cluster.require_instance(cluster, name),
         :ok <- Cluster.require_record(cluster, persistence, opts[:namespace]),
         :ok <- Jido.Persistence.NamespaceManifest.open(persistence, opts[:namespace]) do
      defaults =
        opts
        |> Keyword.get(:agent_server, [])
        |> Keyword.put(:idle_timeout, opts[:activation][:idle_residency_timeout])
        |> Keyword.put(:idle_policy, if(persistence, do: :hibernate, else: :stop))

      :ok = RuntimeStore.put_instance_config(store, persistence, defaults, cluster)

      {:ok,
       [
         exec_runner_child_spec(name),
         {Task.Supervisor, name: Names.task_supervisor(name), max_children: opts[:max_tasks]},
         {Jido.AgentServer.RegistrationGuard, jido: name},
         Jido.AgentServer.RegistrationGuard.registry_child_spec(keys: :unique, name: Names.registry(name)),
         {RuntimeStore, name: store},
         {DynamicSupervisor,
          name: Names.agent_supervisor(name), strategy: :one_for_one, max_restarts: 1000, max_seconds: 5},
         {Jido.Instance.Wake, instance: name, name: Names.wake(name)}
       ]}
    end
  end

  defp exec_runner_child_spec(name) do
    opts = [name: Names.exec_runner(name), store: Jido.Persistence.ContinuationStore, store_opts: [jido: name]]
    Supervisor.child_spec({Runic.Runner, opts}, start: {__MODULE__, :start_exec_runner, [opts]})
  end

  @doc """
  Sets the fixed home of a durable namespace in its canonical Store.

  Use this offline with all old home processes stopped and their restarts
  blocked. Pass `:not_found` only to provision a new namespace. For a move,
  pass the exact prior `{node, generation}` and a fresh generation string.
  A generation retired by this namespace returns `{:error, :invalid_cluster_home}`.
  Keep retirement markers with the home record when restoring a store.
  This compare-and-swap controls startup. It does not stop a running home.
  """
  @spec change_cluster_home(term(), String.t(), :not_found | {node(), String.t()}, {node(), String.t()}) ::
          :ok | {:error, term()}
  def change_cluster_home(profile, namespace, expected, next),
    do: Cluster.change_home(profile, namespace, expected, next)

  @doc """
  Checks the exact configured home and generation in the canonical Store.

  Use this check to confirm the offline decision after an uncertain
  `change_cluster_home/4` response.
  """
  @spec check_cluster_home(term(), String.t(), {node(), String.t()}) :: :ok | {:error, term()}
  def check_cluster_home(profile, namespace, expected),
    do: Cluster.check_home(profile, namespace, expected)

  # ---------------------------------------------------------------------------
  # Stable Agent Address API
  # ---------------------------------------------------------------------------

  @doc "Builds one stable Agent Address in the selected instance namespace."
  @spec agent_address(atom(), String.t(), keyword()) ::
          {:ok, Address.t()} | {:error, Jido.Error.ValidationError.t()}
  def agent_address(instance, id, opts \\ []) do
    with {:ok, namespace} <- require_instance_namespace(instance) do
      Address.new_scoped(namespace, id, opts)
    end
  end

  @doc """
  Resolves the current local worker for one stable Agent Address. Each operation
  resolves the Address again; it does not retry or replay an accepted turn.

  The instance must have a stable `:namespace` that matches the Address,
  including when the Address comes from `Jido.AgentServer.snapshot/2`.
  An instance without a stable namespace returns a validation error with code
  `:jido_namespace_required`.

  Returns `{:error, :not_found}` when there is no live registration,
  `{:error, :recovering}` while AgentServer is registered but not ready, or
  `{:error, :unavailable}` when the Registry cannot be read. A worker can still
  stop after resolution. Caller timeout does not cancel an accepted turn.
  """
  @spec resolve_agent(atom(), Address.t()) :: {:ok, pid()} | {:error, term()}
  def resolve_agent(instance, %Address{} = address) do
    with {:ok, address} <- validate_instance_address(instance, address) do
      if Cluster.ingress?(RuntimeStore.instance_cluster(instance)) do
        {:error, :not_found}
      else
        with :ok <- ensure_reconciled(instance, address), do: resolve_address_target(instance, address)
      end
    end
  end

  @doc """
  Returns the local runtime ownership of one resident Agent.

  The result is `{:ok, nil}` when the activation has no dynamic owner. This
  read does not activate a passivated Agent. Static topology ownership is not
  transferable through this API.
  """
  @spec agent_ownership(atom(), Address.t()) ::
          {:ok, AgentOwnership.t() | nil} | {:error, term()}
  def agent_ownership(instance, %Address{} = address) do
    with {:ok, target} <- ownership_target(instance, address),
         do: Ownership.get(target.server)
  end

  @doc """
  Adopts or transfers one resident Agent to another resident Agent.

  Both Addresses must select different activations in the same Jido instance
  and partition. Pass `expected: nil` to adopt an unowned Agent. Pass the exact
  `Jido.AgentOwnership` value returned by the prior operation or by
  `agent_ownership/2` to transfer an owned Agent. `request_id:` is a required
  nonempty string. Retrying the last accepted request with the same arguments
  returns the same ownership value without advancing its fence.

  The operation does not stop, restart, cancel, or replay an accepted Turn.
  Work that already captured runtime context keeps that context. A later Turn
  captures the current owner. The operation releases the old owner link before
  it returns success. The child activation stops when the current owner
  activation stops. Ownership survives worker replacement inside those
  activation roots, but it is not durable and does not survive child activation
  loss, passivation, or instance shutdown.

  A returned fence identifies one exact child activation and ownership
  generation. A stale ownership value returns `{:error, :stale_ownership}`.
  """
  @spec transfer_agent_ownership(atom(), Address.t(), Address.t(), keyword()) ::
          {:ok, AgentOwnership.t()} | {:error, term()}
  def transfer_agent_ownership(instance, %Address{} = child, %Address{} = owner, opts) do
    with :ok <- Cluster.require_ready_home(instance),
         {:ok, child} <- validate_instance_address(instance, child),
         {:ok, owner} <- validate_instance_address(instance, owner),
         :ok <- validate_ownership_addresses(child, owner),
         {:ok, expected, request_id} <- validate_ownership_options(child, opts),
         {:ok, child_target} <- ownership_target(instance, child),
         {:ok, owner_target} <- ownership_target(instance, owner) do
      Ownership.transfer(instance, child_target, owner_target, expected, request_id)
    end
  end

  def transfer_agent_ownership(_instance, child, owner, opts),
    do:
      invalid_runtime_input(:transfer_agent_ownership, %{
        child_address: child,
        owner_address: owner,
        opts: opts
      })

  @doc "Creates one durable Agent with an explicit stable Agent Address."
  @spec create_agent(atom(), Address.t(), module() | Jido.Agent.t(), keyword()) ::
          {:ok, Address.t()} | {:error, term()}
  def create_agent(instance, %Address{} = address, agent, opts \\ []) do
    with :ok <- Cluster.require_ready_home(instance),
         {:ok, address} <- validate_instance_address(instance, address),
         {:ok, opts} <- Address.operation_options(address, opts, "Agent Address create options"),
         :ok <- validate_create_agent_options(opts),
         {instance_opts, _runtime_opts} = Keyword.split(opts, [:id, :state]),
         {:ok, agent} <- startup_agent(agent, instance_opts, []),
         {:ok, _agent, 0, 0, nil, _handoffs, []} <-
           Jido.Persistence.open_agent(instance, agent, :create,
             instance: instance,
             namespace: address.namespace,
             partition: address.partition,
             reason: :create
           ) do
      {:ok, address}
    end
  end

  @doc "Activates one existing durable Agent from its stable Agent Address."
  @spec activate_agent(atom(), Address.t(), keyword()) ::
          DynamicSupervisor.on_start_child()
  def activate_agent(instance, %Address{} = address, opts \\ []) do
    with :ok <- Cluster.require_ready_home(instance),
         {:ok, address} <- validate_instance_address(instance, address),
         {:ok, opts} <- Address.operation_options(address, opts, "Agent Address activation options"),
         :ok <- validate_activate_agent_options(opts),
         :ok <- Cluster.require_local_address(instance, address),
         :ok <- ensure_reconciled(instance, address) do
      case resolve_address_target(instance, address) do
        {:ok, pid} ->
          {:ok, pid}

        {:error, :not_found} ->
          restore_activation(instance, address, opts)

        {:error, :recovering} ->
          await_address_activation(instance, address)

        {:error, :passivating} ->
          await_address_passivation(instance, address)

        {:error, _reason} = error ->
          error
      end
    end
  end

  @doc "Replaces one faulted activation from its authoritative durable record."
  @spec reconcile_agent(atom(), Address.t(), keyword()) ::
          DynamicSupervisor.on_start_child() | {:error, term()}
  def reconcile_agent(instance, %Address{} = address, opts \\ []) do
    with :ok <- Cluster.require_ready_home(instance),
         {:ok, address} <- validate_instance_address(instance, address),
         :ok <- validate_reconcile_options(opts),
         {:ok, reason} <- reconciliation_reason(instance, address),
         :ok <- terminate_registered_activation(instance, address),
         {:ok, _agent, _persistence_revision, _agent_revision, _turn} <-
           Jido.Persistence.load_agent_address(instance, address, instance: instance),
         :ok <- RuntimeStore.delete(instance, :agent_reconciliation, address) do
      case restore_activation(instance, address, []) do
        {:ok, _pid} = ok ->
          ok

        {:error, activation_reason} = error ->
          _ = RuntimeStore.put(instance, :agent_reconciliation, address, {reason, activation_reason})
          error
      end
    else
      :error -> {:error, :reconciliation_not_required}
      {:error, _reason} = error -> error
    end
  end

  @doc "Upgrades one inactive durable Agent and replaces its active activation."
  @spec upgrade_agent(atom(), Address.t(), term(), keyword()) :: {:ok, Address.t()} | {:error, term()}
  def upgrade_agent(instance, %Address{} = address, action, opts \\ []) do
    with :ok <- Cluster.require_ready_home(instance),
         {:ok, address} <- validate_instance_address(instance, address),
         :ok <- validate_upgrade_options(opts),
         :ok <- ensure_reconciled(instance, address),
         {:ok, agent, reactivate?} <- prepare_definition_upgrade(instance, address),
         {:ok, _upgraded, _persistence_revision} <-
           Jido.Persistence.upgrade_agent(instance, agent.module, address.id, action,
             instance: instance,
             partition: address.partition,
             context: Keyword.get(opts, :context, %{})
           ),
         :ok <- restore_after_upgrade(instance, address, reactivate?) do
      {:ok, address}
    end
  end

  @doc "Replaces one inactive durable Agent definition at its stable Agent Address."
  @spec replace_agent(atom(), Address.t(), module() | Jido.Agent.t(), keyword()) ::
          {:ok, Address.t()} | {:error, term()}
  def replace_agent(instance, %Address{} = address, agent, opts \\ []) do
    with :ok <- Cluster.require_ready_home(instance),
         {:ok, address} <- validate_instance_address(instance, address),
         {:ok, opts} <- Address.operation_options(address, opts, "Agent Address replace options"),
         {:ok, state_policy, expected} <- validate_replace_options(opts),
         :ok <- ensure_reconciled(instance, address),
         {:error, :not_found} <- resolve_address_target(instance, address),
         {:ok, saved, persistence_revision, agent_revision, turn} <-
           Jido.Persistence.load_agent_address(instance, address, instance: instance),
         :ok <- replaceable_turn(turn),
         {:ok, replacement} <- replacement_agent(agent, address.id, saved.state, state_policy),
         :ok <-
           replace_agent_record(
             instance,
             address,
             saved,
             replacement,
             expected,
             state_policy,
             persistence_revision,
             agent_revision,
             turn
           ) do
      {:ok, address}
    else
      {:ok, _pid} ->
        {:error, :agent_running}

      {:error, state} when state in [:recovering, :passivating] ->
        {:error, :agent_running}

      {:error, _reason} = error ->
        error
    end
  end

  defp restore_activation(instance, address, opts) do
    with {:ok, agent, _revision, _agent_revision, _turn} <-
           Jido.Persistence.load_agent_for_activation(instance, address, instance: instance) do
      opts =
        opts
        |> Keyword.put(:id, address.id)
        |> Keyword.put(:persistence, :inherit)
        |> Keyword.put(:persistence_mode, :restore)

      case start_agent(instance, agent, opts) do
        {:error, {:already_started, _root}} -> await_address_activation(instance, address)
        {:ok, pid} when is_pid(pid) -> await_activated(pid)
        result -> result
      end
    else
      {:error, {:topology_owned, owner}} ->
        {:error, AgentServer.Topology.inactive_member_reason(instance, address, owner)}

      error ->
        error
    end
  end

  defp prepare_result_acknowledgement(instance, address) do
    case resolve_address_target(instance, address) do
      {:ok, pid} ->
        case AgentServer.status(pid) do
          %{work_state: :idle, queue_depth: 0, effects: :none} ->
            with {:ok, _snapshot} <- AgentServer.stop(pid, :result_acknowledged, 5_000),
                 do: {:ok, true}

          %{} ->
            {:error, :agent_busy}

          {:error, _reason} = error ->
            error
        end

      {:error, :not_found} ->
        {:ok, false}

      {:error, state} when state in [:recovering, :passivating] ->
        {:error, :agent_busy}

      {:error, _reason} = error ->
        error
    end
  end

  defp acknowledge_saved_turn_result(instance, address, turn_id) do
    with {:ok, agent, persistence_revision, agent_revision, receipt} <-
           Jido.Persistence.load_agent_address(instance, address, instance: instance),
         {:ok, cleared, changed?} <- Continuation.acknowledge_result(receipt, turn_id) do
      if changed? do
        Jido.Persistence.save_agent(instance, agent,
          instance: instance,
          partition: address.partition,
          reason: :turn_result_acknowledgement,
          revision: persistence_revision + 1,
          expected_revision: persistence_revision,
          agent_revision: agent_revision,
          server_turn: cleared
        )
      else
        :ok
      end
    end
  end

  defp restore_after_result_acknowledgement(_instance, _address, false), do: :ok

  defp restore_after_result_acknowledgement(instance, address, true) do
    case restore_activation(instance, address, []) do
      {:ok, _pid} -> :ok
      {:error, _reason} = error -> error
    end
  end

  defp validate_turn_id(operation, turn_id) do
    if byte_size(turn_id) > 0,
      do: :ok,
      else: invalid_runtime_input(operation, %{turn_id: turn_id})
  end

  defp await_activated(pid) do
    case AgentServer.await_ready(pid, 5_000) do
      :ok -> {:ok, pid}
      {:error, _reason} = error -> error
    end
  end

  @doc """
  Sends one synchronous Signal through a stable Agent Address.

  For a durable Agent, pass a known `:turn_id` and `result_handoff: true`
  to retain its terminal result for `turn_result/3`. A repeated ID does not
  deduplicate submissions.

  A clustered instance sends at most one request to its configured home.
  `{:error, {:cluster_outcome_unknown, reason}}` means the work may have
  been accepted. Reconcile from a saved result before submitting again.
  """
  @spec call(atom(), Address.t(), Jido.Signal.t(), timeout() | keyword()) ::
          {:ok, Jido.AgentServer.TurnResult.t()} | {:error, term()}
  def call(instance, %Address{} = address, signal, timeout_or_opts \\ 5_000) do
    route_address(instance, address, :call, [signal, timeout_or_opts])
  end

  @doc false
  def __deliver_wake__(instance, address, signal) do
    with :ok <- Cluster.require_home(instance) do
      with_address_server(instance, address, &AgentServer.call(&1, signal))
    end
  end

  @doc "Sends one best-effort asynchronous Signal through a stable Agent Address."
  @spec cast(atom(), Address.t(), Jido.Signal.t()) :: :ok | {:error, term()}
  def cast(instance, %Address{} = address, signal) do
    route_address(instance, address, :cast, [signal])
  end

  @doc "Submits one AgentServer turn through a stable Agent Address."
  @spec submit(atom(), Address.t(), Jido.Signal.t(), keyword()) ::
          Jido.AgentServer.Pending.t() | {:error, term()}
  def submit(instance, %Address{} = address, signal, opts \\ []) do
    with :ok <- Cluster.require_ready_home(instance),
         do: with_address_server(instance, address, &AgentServer.submit(&1, signal, opts))
  end

  @doc """
  Returns the exact retained terminal result for one durable Agent Turn.

  The read does not activate a passivated Agent. A submission retains a result
  only when `result_handoff: true` is set. A binary ID matches only that
  exact Turn. A different or acknowledged ID returns `:not_found`.

  A Flow Handoff can finish in a successor Turn. Use `{:chain, initial_id}`
  to look up the retained result of that chain by the original submission
  ID. A direct Turn is its own chain. Always acknowledge the returned
  `result.turn_id`, which can differ from the initial ID.
  """
  @spec turn_result(atom(), Address.t(), String.t() | {:chain, String.t()}) ::
          {:ok, Jido.AgentServer.TurnResult.t()} | {:error, term()}
  def turn_result(instance, %Address{} = address, turn_id) when is_binary(turn_id) do
    route_address(instance, address, :turn_result, [turn_id])
  end

  def turn_result(instance, %Address{} = address, {:chain, id} = lookup) when is_binary(id) do
    route_address(instance, address, :turn_result, [lookup])
  end

  def turn_result(_instance, address, turn_id),
    do: invalid_runtime_input(:turn_result, %{agent_address: address, turn_id: turn_id})

  defp local_turn_result(instance, address, lookup) do
    turn_id =
      case lookup do
        {:chain, id} -> id
        id -> id
      end

    with {:ok, address} <- validate_instance_address(instance, address),
         :ok <- validate_turn_id(:turn_result, turn_id),
         {:ok, _agent, _persistence_revision, _agent_revision, receipt} <-
           Jido.Persistence.load_agent_address(instance, address, instance: instance),
         {:ok, result} <- Continuation.terminal_result(receipt) do
      chain = Map.get(receipt, :chain_id, result.turn_id)
      if lookup == result.turn_id or lookup == {:chain, chain}, do: {:ok, result}, else: {:error, :not_found}
    else
      :error -> {:error, :not_found}
      {:error, _reason} = error -> error
    end
  end

  @doc """
  Acknowledges and clears one exact retained terminal result.

  The Agent must have no active work or pending effects. A resident Agent is
  stopped before the compare-and-swap write and is restored after the write.
  Repeating an acknowledgement after it is cleared is safe.
  """
  @spec acknowledge_turn_result(atom(), Address.t(), String.t()) :: :ok | {:error, term()}
  def acknowledge_turn_result(instance, %Address{} = address, turn_id)
      when is_binary(turn_id) do
    with :ok <- Cluster.require_ready_home(instance),
         {:ok, address} <- validate_instance_address(instance, address),
         :ok <- validate_turn_id(:acknowledge_turn_result, turn_id),
         :ok <- ensure_reconciled(instance, address),
         {:ok, reactivate?} <- prepare_result_acknowledgement(instance, address) do
      result = acknowledge_saved_turn_result(instance, address, turn_id)
      restore = restore_after_result_acknowledgement(instance, address, reactivate?)

      case {result, restore} do
        {:ok, :ok} -> :ok
        {{:error, _reason} = error, :ok} -> error
        {_result, {:error, _reason} = error} -> error
      end
    end
  end

  def acknowledge_turn_result(_instance, address, turn_id),
    do:
      invalid_runtime_input(:acknowledge_turn_result, %{
        agent_address: address,
        turn_id: turn_id
      })

  @doc "Writes a durable tombstone for one inactive stable Agent Address."
  @spec delete_agent(atom(), Address.t(), keyword()) :: :ok | {:error, term()}
  def delete_agent(instance, %Address{} = address, opts \\ []) do
    with :ok <- Cluster.require_ready_home(instance),
         {:ok, address} <- validate_instance_address(instance, address),
         {:ok, _opts} <- validate_address_delete_options(opts),
         {:error, :not_found} <- resolve_address_target(instance, address) do
      Jido.Persistence.delete_agent_address(instance, address, instance: instance)
    else
      {:ok, _pid} -> {:error, :agent_running}
      {:error, state} when state in [:recovering, :passivating] -> {:error, :agent_running}
      {:error, _reason} = error -> error
    end
  end

  @doc "Cancels one matching Turn for a stable Agent Address."
  @spec cancel_turn(atom(), Address.t(), String.t(), timeout()) :: :ok | {:error, term()}
  def cancel_turn(instance, %Address{} = address, turn_id, timeout \\ 5_000) do
    with :ok <- Cluster.require_ready_home(instance),
         do: with_address_server(instance, address, &AgentServer.cancel_turn(&1, turn_id, timeout))
  end

  @doc "Returns Turn status through a stable Agent Address."
  @spec status(atom(), Address.t(), timeout()) :: Jido.AgentServer.Status.t() | {:error, term()}
  def status(instance, %Address{} = address, timeout \\ 5_000) do
    route_address(instance, address, :status, [timeout])
  end

  defp local_status(instance, address, timeout) do
    with {:ok, address} <- validate_instance_address(instance, address) do
      case resolve_address_target(instance, address) do
        {:ok, pid} ->
          AgentServer.status(pid, timeout)

        {:error, state} when state in [:recovering, :passivating] ->
          status_for_registered(instance, address, timeout)

        {:error, :reconciliation_required} ->
          status_for_registered(instance, address, timeout)

        {:error, :not_found} ->
          passivated_status(instance, address)

        {:error, _reason} = error ->
          error
      end
    end
  end

  defp status_for_registered(instance, address, timeout) do
    key = AgentServer.RegistrationGuard.registry_key(address.id, address.partition)

    case Registry.lookup(Names.registry(instance), key) do
      [{root, {:activation, _activation_id}}] ->
        case Jido.AgentServer.Supervisor.live_worker(root) do
          pid when is_pid(pid) ->
            AgentServer.status(pid, timeout)

          nil ->
            if Process.alive?(root),
              do: {:error, :recovering},
              else: passivated_status(instance, address)
        end

      _ ->
        passivated_status(instance, address)
    end
  end

  defp passivated_status(instance, address) do
    case Jido.Persistence.load_agent_address(instance, address, instance: instance) do
      {:ok, _agent, persistence_revision, agent_revision, turn} ->
        Jido.AgentServer.Status.passivated(
          address,
          agent_revision,
          persistence_revision,
          turn
        )

      {:error, _reason} = error ->
        error
    end
  end

  defp route_address(instance, address, operation, args) when is_atom(instance) do
    case RuntimeStore.instance_cluster(instance) do
      false ->
        local_address_operation(operation, instance, address, args)

      :unavailable ->
        {:error, :cluster_unavailable}

      {owner, cluster} ->
        with {:ok, address} <- Address.validate_namespace(address, cluster.namespace),
             {:ok, args, timeout} <- cluster_request(operation, args, cluster.rpc_timeout),
             :ok <- Cluster.portable({address, args}, :cluster_nonportable_request) do
          route_cluster(cluster, owner, instance, address, operation, args, timeout)
        end
    end
  end

  defp route_address(instance, address, operation, args),
    do: local_address_operation(operation, instance, address, args)

  defp route_cluster(%{mesh: _}, _, _, _, :cast, _, _), do: {:error, :unsupported_mesh_operation}

  defp route_cluster(%{mesh: mesh}, _owner, instance, address, operation, args, timeout) do
    with {:ok, home, epoch} <- Mesh.owner(mesh, address) do
      request = [:jido_mesh_v1, instance, home, {mesh, epoch}, address, operation, args]
      Cluster.remote(home, __MODULE__, request, operation, timeout)
    end
  end

  defp route_cluster(cluster, owner, instance, address, operation, args, timeout) do
    if Cluster.ingress?(cluster) do
      request = [:jido_cluster_v1, instance, cluster.home, cluster.generation, address, operation, args]
      Cluster.remote(cluster.home, __MODULE__, request, operation, timeout)
    else
      serve_cluster_address(instance, address, operation, args, timeout, owner)
    end
  end

  @doc false
  def __cluster_dispatch__(:jido_mesh_v1, instance, home, {mesh, epoch}, %Address{} = address, operation, args)
      when is_atom(instance) and home == node() and operation in [:call, :status, :turn_result] do
    result =
      with {owner, %{mesh: ^mesh} = cluster} <- RuntimeStore.instance_cluster(instance),
           {:ok, address} <- Address.validate_namespace(address, cluster.namespace),
           {:ok, args, timeout} <- cluster_request(operation, args, cluster.rpc_timeout),
           :ok <- Cluster.portable({address, args}, :cluster_nonportable_request) do
        Mesh.admitted(mesh, address, epoch, fn ->
          serve_cluster_address(instance, address, operation, args, timeout, owner)
        end)
      else
        {:error, _} = error -> error
        _ -> {:error, :cluster_unavailable}
      end

    {:jido_cluster_v1, result}
  end

  def __cluster_dispatch__(:jido_cluster_v1, instance, home, generation, %Address{} = address, operation, args)
      when is_atom(instance) and not is_pid(generation) and operation in [:call, :cast, :status, :turn_result] do
    result =
      with {owner, %{home: ^home, generation: ^generation} = cluster} when home == node() <-
             RuntimeStore.instance_cluster(instance),
           {:ok, address} <- Address.validate_namespace(address, cluster.namespace),
           {:ok, args, timeout} <- cluster_request(operation, args, cluster.rpc_timeout),
           :ok <- Cluster.portable({address, args}, :cluster_nonportable_request) do
        serve_cluster_address(instance, address, operation, args, timeout, owner)
      else
        {:error, _reason} = error -> error
        _ -> {:error, :cluster_unavailable}
      end

    {:jido_cluster_v1, result}
  end

  def __cluster_dispatch__(_protocol, _instance, _home, _generation, _address, _operation, _args),
    do: {:jido_cluster_v1, {:error, :cluster_unavailable}}

  defp cluster_request(:call, [signal, opts], limit) do
    with {:ok, signal} <- Jido.Agent.Validation.normalize_signal(signal),
         {:ok, opts, _context} <- AgentServer.Worker.call_options(opts) do
      timeout = min(Keyword.get(opts, :timeout, 5_000), limit)
      {:ok, [signal, Keyword.put(opts, :timeout, timeout)], timeout}
    end
  end

  defp cluster_request(:status, [timeout], limit) do
    with :ok <- Jido.AgentServer.Lifecycle.validate_wait(timeout) do
      timeout = min(timeout, limit)
      {:ok, [timeout], timeout}
    end
  end

  defp cluster_request(:cast, [signal], limit) do
    with {:ok, signal} <- Jido.Agent.Validation.normalize_signal(signal),
         do: {:ok, [signal], limit}
  end

  defp cluster_request(:turn_result, [id], limit) when is_binary(id) and byte_size(id) > 0,
    do: {:ok, [id], limit}

  defp cluster_request(:turn_result, [{:chain, id} = lookup], limit) when is_binary(id) and byte_size(id) > 0,
    do: {:ok, [lookup], limit}

  defp cluster_request(_operation, _args, _limit), do: {:error, :invalid_cluster_request}

  defp serve_cluster_address(instance, address, operation, args, timeout, owner) do
    if Cluster.ready?(instance, owner) do
      result = cluster_address_operation(operation, instance, address, args, timeout, owner)

      case Cluster.portable(result, :cluster_nonportable_reply) do
        :ok -> result
        {:error, reason} -> Cluster.transport_failure(operation, reason)
      end
    else
      {:error, :cluster_unavailable}
    end
  catch
    :exit, _reason -> {:error, :cluster_unavailable}
  end

  defp cluster_address_operation(operation, instance, address, args, timeout, owner)
       when operation in [:call, :cast] do
    started_at = System.monotonic_time(:millisecond)
    {budget, expired} = cluster_resolution_budget(operation, args, timeout)

    with true <- budget > 0,
         {:ok, pid} <- Cluster.before_dispatch(budget, fn -> resolve_or_activate(instance, address) end, expired),
         true <- Cluster.ready?(instance, owner) do
      dispatch_cluster_signal(operation, pid, args, timeout, started_at)
    else
      false when budget == 0 ->
        {:error, expired}

      {:error, reason}
      when reason in [:timeout, :not_running, :unavailable, :activation_timeout, :instance_unavailable] ->
        {:error, :cluster_unavailable}

      {:error, _reason} = error ->
        error

      false ->
        {:error, :cluster_unavailable}
    end
  end

  defp cluster_address_operation(operation, instance, address, args, timeout, _owner) do
    Cluster.before_dispatch(timeout, fn -> local_address_operation(operation, instance, address, args) end)
  end

  defp cluster_resolution_budget(:call, [_signal, opts], timeout) do
    admission = Keyword.get(opts, :admission_timeout, 5_000)
    if admission <= timeout, do: {admission, :admission_timeout}, else: {timeout, :cluster_unavailable}
  end

  defp cluster_resolution_budget(:cast, _args, timeout), do: {timeout, :cluster_unavailable}

  defp dispatch_cluster_signal(operation, pid, args, timeout, started_at) do
    elapsed = System.monotonic_time(:millisecond) - started_at
    send_cluster_operation(operation, pid, args, timeout - elapsed, elapsed)
  catch
    :exit, {:timeout, _} -> Cluster.transport_failure(operation, :timeout)
    :exit, _reason -> Cluster.transport_failure(operation, :worker_unavailable)
  end

  defp send_cluster_operation(:call, pid, [signal, opts], remaining, elapsed) do
    admission_timeout = Keyword.get(opts, :admission_timeout, 5_000)

    cond do
      elapsed >= admission_timeout ->
        {:error, :admission_timeout}

      remaining <= 0 ->
        {:error, :cluster_unavailable}

      true ->
        opts = Keyword.put(opts, :timeout, remaining)

        opts =
          if admission_timeout == :infinity,
            do: opts,
            else: Keyword.put(opts, :admission_timeout, admission_timeout - elapsed)

        AgentServer.call(pid, signal, opts)
    end
  end

  defp send_cluster_operation(:cast, pid, [signal], remaining, _elapsed) when remaining > 0,
    do: AgentServer.cast(pid, signal)

  defp send_cluster_operation(:cast, _pid, _args, _remaining, _elapsed), do: {:error, :cluster_unavailable}

  defp local_address_operation(:call, instance, address, [signal, opts]),
    do: with_address_server(instance, address, &AgentServer.call(&1, signal, opts))

  defp local_address_operation(:cast, instance, address, [signal]),
    do: with_address_server(instance, address, &AgentServer.cast(&1, signal))

  defp local_address_operation(:status, instance, address, [timeout]),
    do: local_status(instance, address, timeout)

  defp local_address_operation(:turn_result, instance, address, [turn_id]),
    do: local_turn_result(instance, address, turn_id)

  defp with_address_server(instance, address, operation) do
    with {:ok, pid} <- resolve_or_activate(instance, address) do
      try do
        operation.(pid)
      catch
        :exit, reason ->
          if not match?({:timeout, _}, reason),
            do: {:error, :unavailable},
            else: exit(reason)
      end
    end
  end

  defp resolve_or_activate(instance, address) do
    with :ok <- ensure_reconciled(instance, address) do
      case resolve_address_target(instance, address) do
        {:ok, pid} -> {:ok, pid}
        {:error, :not_found} -> activate_agent(instance, address)
        {:error, :recovering} -> await_address_activation(instance, address)
        {:error, :passivating} -> await_address_passivation(instance, address)
        {:error, _reason} = error -> error
      end
    end
  end

  defp await_address_activation(instance, address),
    do: await_address_activation(instance, address, System.monotonic_time(:millisecond) + 5_000)

  defp await_address_activation(instance, address, deadline) do
    key = AgentServer.RegistrationGuard.registry_key(address.id, address.partition)

    case Registry.lookup(Names.registry(instance), key) do
      [{root, {:activation, _activation_id}}] ->
        case Jido.AgentServer.Supervisor.live_worker(root) do
          pid when is_pid(pid) ->
            case AgentServer.await_ready(pid, 5_000) do
              :ok -> {:ok, pid}
              {:error, _reason} = error -> error
            end

          nil ->
            if System.monotonic_time(:millisecond) < deadline do
              Process.sleep(5)
              await_address_activation(instance, address, deadline)
            else
              {:error, :activation_timeout}
            end
        end

      _ ->
        if System.monotonic_time(:millisecond) < deadline do
          resolve_or_activate(instance, address)
        else
          {:error, :activation_timeout}
        end
    end
  end

  defp await_address_passivation(instance, address) do
    key = AgentServer.RegistrationGuard.registry_key(address.id, address.partition)

    case Registry.lookup(Names.registry(instance), key) do
      [{root, {:activation, _activation_id}}] ->
        monitor = Process.monitor(root)

        receive do
          {:DOWN, ^monitor, :process, ^root, _reason} -> activate_agent(instance, address)
        after
          5_000 ->
            Process.demonitor(monitor, [:flush])
            {:error, :activation_timeout}
        end

      _ ->
        resolve_or_activate(instance, address)
    end
  end

  defp resolve_address_target(instance, address) do
    with {:ok, _address} <- validate_instance_address(instance, address) do
      key = AgentServer.RegistrationGuard.registry_key(address.id, address.partition)

      case Registry.lookup(Names.registry(instance), key) do
        [{root, {:activation, _activation_id}}] -> resolve_registered_agent(root)
        _other -> {:error, :not_found}
      end
    end
  rescue
    ArgumentError -> {:error, :unavailable}
  end

  defp resolve_registered_agent(root) do
    case Jido.AgentServer.Supervisor.live_worker(root) do
      pid when is_pid(pid) ->
        case AgentServer.status(pid, 100) do
          %{work_state: :faulted} -> {:error, :reconciliation_required}
          %{residency: :passivating} -> {:error, :passivating}
          %{ready?: true} -> {:ok, pid}
          %{} -> unresolved_activation(root)
          {:error, _reason} -> unresolved_activation(root)
        end

      nil ->
        unresolved_activation(root)
    end
  catch
    :exit, _reason -> unresolved_activation(root)
  end

  defp unresolved_activation(root) do
    # Registry cleanup can follow the activation's DOWN notification.
    if Process.alive?(root), do: {:error, :recovering}, else: {:error, :not_found}
  end

  defp validate_instance_address(instance, address) do
    with {:ok, namespace} <- require_instance_namespace(instance) do
      Address.validate_namespace(address, namespace)
    end
  end

  defp ownership_target(instance, address) do
    with {:ok, address} <- validate_instance_address(instance, address),
         :ok <- ensure_reconciled(instance, address) do
      key = AgentServer.RegistrationGuard.registry_key(address.id, address.partition)

      case Registry.lookup(Names.registry(instance), key) do
        [{activation, {:activation, activation_id}}] ->
          with {:ok, server} <- resolve_registered_agent(activation) do
            {:ok,
             %{
               address: address,
               activation: activation,
               activation_id: activation_id,
               server: server,
               jido: instance,
               partition: address.partition
             }}
          end

        _other ->
          {:error, :not_found}
      end
    end
  rescue
    ArgumentError -> {:error, :unavailable}
  end

  defp validate_ownership_addresses(child, owner) do
    cond do
      child == owner -> {:error, :self_ownership}
      child.partition != owner.partition -> {:error, :different_partition}
      true -> :ok
    end
  end

  defp validate_ownership_options(child, opts) do
    keys = if Keyword.keyword?(opts), do: Keyword.keys(opts), else: []

    cond do
      not Keyword.keyword?(opts) ->
        invalid_runtime_input(:transfer_agent_ownership, %{opts: opts})

      keys != Enum.uniq(keys) or Enum.sort(keys) != [:expected, :request_id] ->
        invalid_runtime_input(:transfer_agent_ownership, %{opts: opts})

      not (is_binary(opts[:request_id]) and byte_size(opts[:request_id]) > 0) ->
        invalid_runtime_input(:transfer_agent_ownership, %{request_id: opts[:request_id]})

      is_nil(opts[:expected]) ->
        {:ok, nil, opts[:request_id]}

      match?(%AgentOwnership{}, opts[:expected]) ->
        validate_expected_ownership(child, opts[:expected], opts[:request_id])

      true ->
        invalid_runtime_input(:transfer_agent_ownership, %{expected: opts[:expected]})
    end
  end

  defp validate_expected_ownership(child, expected, request_id) do
    with {:ok, expected_child} <- Address.validate(expected.agent_address),
         {:ok, _expected_owner} <- Address.validate(expected.owner_address),
         true <- expected_child == child,
         true <- is_binary(expected.fence) and byte_size(expected.fence) > 0,
         true <- is_binary(expected.request_id) and byte_size(expected.request_id) > 0 do
      {:ok, expected, request_id}
    else
      _ -> invalid_runtime_input(:transfer_agent_ownership, %{expected: expected})
    end
  end

  defp require_instance_namespace(instance) do
    case RuntimeStore.instance_namespace(instance) do
      namespace when is_binary(namespace) ->
        {:ok, namespace}

      nil ->
        {:error,
         Jido.Error.validation_error("Jido instance does not have a stable namespace",
           kind: :input,
           subject: Jido.Agent.Address,
           details: %{
             code: :jido_namespace_required,
             instance: instance
           }
         )}
    end
  end

  defp validate_address_delete_options(opts) do
    if Keyword.keyword?(opts) and length(Keyword.keys(opts)) == length(Enum.uniq(Keyword.keys(opts))) do
      {:ok, opts}
    else
      {:error,
       Jido.Error.validation_error("Agent Address delete options must be a unique keyword list",
         kind: :input,
         subject: Jido.Agent.Address,
         details: %{code: :jido_instance_invalid_config, value: opts}
       )}
    end
  end

  defp validate_create_agent_options(opts),
    do: validate_address_operation_options(:create_agent, opts, [:id, :partition, :state])

  defp validate_activate_agent_options(opts),
    do: validate_address_operation_options(:activate_agent, opts, [:id, :partition])

  defp validate_reconcile_options(opts),
    do: validate_address_operation_options(:reconcile_agent, opts, [])

  defp validate_upgrade_options(opts),
    do: validate_address_operation_options(:upgrade_agent, opts, [:context])

  defp validate_replace_options(opts) do
    with :ok <-
           validate_address_operation_options(:replace_agent, opts, [
             :expected,
             :id,
             :partition,
             :state_policy
           ]),
         {:ok, policy} <- replace_state_policy(opts),
         {:ok, expected} <- replace_expected_definition(opts) do
      {:ok, policy, expected}
    end
  end

  defp replace_state_policy(opts) do
    case Keyword.get(opts, :state_policy, :preserve) do
      policy when policy in [:preserve, :reset] -> {:ok, policy}
      policy -> invalid_runtime_input(:replace_agent, %{state_policy: policy})
    end
  end

  defp replace_expected_definition(opts) do
    case Keyword.fetch(opts, :expected) do
      {:ok, %Jido.Agent{id: nil, state: nil} = expected} -> {:ok, expected}
      {:ok, expected} -> invalid_runtime_input(:replace_agent, %{expected: expected})
      :error -> invalid_runtime_input(:replace_agent, %{expected: :required})
    end
  end

  defp replacement_agent(source, id, saved_state, state_policy) do
    opts =
      case state_policy do
        :preserve -> [id: id, state: saved_state]
        :reset -> [id: id]
      end

    Jido.Agent.instantiate(source, opts)
  end

  defp replaceable_turn(nil), do: :ok

  defp replaceable_turn(%{terminal_result: %Jido.AgentServer.TurnResult{}}),
    do: {:error, :result_acknowledgement_required}

  defp replaceable_turn(%{status: status}) when status in [:completed, :failed, :cancelled],
    do: :ok

  defp replaceable_turn(_turn), do: {:error, :turn_in_flight}

  defp replace_agent_record(
         instance,
         address,
         saved,
         replacement,
         expected,
         state_policy,
         persistence_revision,
         agent_revision,
         turn
       ) do
    saved_definition = Jido.Agent.definition(saved)
    replacement_definition = Jido.Agent.definition(replacement)

    cond do
      saved_definition == replacement_definition and
          replacement_state_applied?(saved, replacement, state_policy) ->
        :ok

      saved_definition == expected ->
        Jido.Persistence.replace_agent(instance, replacement, saved.module,
          instance: instance,
          partition: address.partition,
          reason: :definition_update,
          revision: persistence_revision + 1,
          expected_revision: persistence_revision,
          agent_revision: agent_revision + 1,
          server_turn: turn
        )

      true ->
        {:error, {:agent_definition_conflict, address.id}}
    end
  end

  defp replacement_state_applied?(_saved, _replacement, :preserve), do: true

  defp replacement_state_applied?(saved, replacement, :reset),
    do: saved.state == replacement.state

  defp prepare_definition_upgrade(instance, address) do
    case resolve_address_target(instance, address) do
      {:ok, pid} ->
        case AgentServer.status(pid) do
          %{work_state: :idle, queue_depth: 0, effects: :none} ->
            with {:ok, snapshot} <- AgentServer.stop(pid, :definition_upgrade, 5_000),
                 do: {:ok, snapshot.agent, true}

          %{} ->
            {:error, :agent_busy}

          {:error, _reason} = error ->
            error
        end

      {:error, :not_found} ->
        with {:ok, agent, _persistence_revision, _agent_revision, _turn} <-
               Jido.Persistence.load_agent_address(instance, address, instance: instance),
             do: {:ok, agent, false}

      {:error, state} when state in [:recovering, :passivating] ->
        {:error, :agent_busy}

      {:error, _reason} = error ->
        error
    end
  end

  defp restore_after_upgrade(_instance, _address, false), do: :ok

  defp restore_after_upgrade(instance, address, true) do
    case activate_agent(instance, address) do
      {:ok, _pid} -> :ok
      {:error, _reason} = error -> error
    end
  end

  defp ensure_reconciled(instance, address) do
    case reconciliation_reason(instance, address) do
      {:ok, _reason} -> {:error, :reconciliation_required}
      :error -> :ok
      {:error, _reason} = error -> error
    end
  end

  defp reconciliation_reason(instance, address),
    do: RuntimeStore.fetch(instance, :agent_reconciliation, address)

  @doc false
  def __drain_mesh_worker__(instance, address, mesh, ref) do
    with {_, %{mesh: ^mesh}} <- RuntimeStore.instance_cluster(instance),
         :ok <- Mesh.request(mesh, {:draining, ref, address}) do
      case resolve_agent(instance, address) do
        {:error, :not_found} -> :ok
        {:ok, pid} -> drain_mesh_activation(instance, address, pid)
        error -> error
      end
    else
      _ -> {:error, :cluster_unavailable}
    end
  end

  defp drain_mesh_activation(instance, address, pid) do
    # stop/3 normally finishes a Turn. A durable wait has no running work to
    # finish. Verify the matching checkpoint before withdrawing its activation.
    case AgentServer.status(pid) do
      %{work_state: :idle, queue_depth: 0, effects: :none, durability: :durable} ->
        stop_agent(instance, pid, partition: address.partition)

      %{
        work_state: :waiting,
        queue_depth: 0,
        effects: :none,
        durability: :durable,
        active_turn_id: id,
        persistence_revision: rev
      }
      when is_binary(id) ->
        case passivated_status(instance, address) do
          %{work_state: :waiting, active_turn_id: ^id, persistence_revision: ^rev} ->
            terminate_registered_activation(instance, address)

          _ ->
            {:error, :cluster_busy}
        end

      _ ->
        {:error, :cluster_busy}
    end
  end

  defp terminate_registered_activation(instance, address) do
    key = AgentServer.RegistrationGuard.registry_key(address.id, address.partition)

    case Registry.lookup(Names.registry(instance), key) do
      [{root, {:activation, _activation_id}}] ->
        case DynamicSupervisor.terminate_child(Names.agent_supervisor(instance), root) do
          :ok -> :ok
          {:error, :not_found} -> :ok
        end

      _other ->
        :ok
    end
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  defp validate_address_operation_options(operation, opts, allowed) do
    case Keyword.keys(opts) -- allowed do
      [] ->
        :ok

      keys ->
        {:error,
         Jido.Error.validation_error("Agent Address operation options contain unknown keys",
           kind: :input,
           subject: Jido.Agent.Address,
           details: %{
             code: :jido_instance_invalid_config,
             operation: operation,
             keys: Enum.uniq(keys)
           }
         )}
    end
  end

  # ---------------------------------------------------------------------------
  # Agent Lifecycle
  # ---------------------------------------------------------------------------

  @doc """
  Starts one Agent under the selected Jido instance supervisor.

  Pass `Jido.Default` after `Jido.start/1` in a script or Livebook:

      {:ok, _jido} = Jido.start()
      agent = MyAgent.instantiate!(id: "agent-1")
      {:ok, server} = Jido.start_agent(Jido.Default, agent)

  Pass an application instance module in a supervised application:

      {:ok, server} = Jido.start_agent(MyApp.Jido, agent)

  The Agent Server links to its supervisor, not to the calling process. Caller
  exit does not stop the Agent.

  Options must be a keyword list. An omitted `:id` generates a new identity;
  an explicit ID must be a nonempty string. `:state` replaces matching
  declared initial-state fields before the Agent module's optional
  `initialize/2` callback runs. An existing Agent instance keeps its ID and
  state and rejects instance overrides. A live ID is unique within its instance
  and partition. Starting a duplicate returns an error and leaves the existing
  Agent unchanged.

  Agents inherit the instance's persistence profile by default. Pass
  `persistence: false` to start an Agent without checkpoints. An Agent without
  checkpoints stops when its idle budget expires. Persisted Agents use the
  instance's one configured Store and codec.

  This is the standard example startup API. Domain command functions can stay
  in the Agent module; they do not need a matching startup wrapper.
  """
  @spec start_agent(atom(), module() | Jido.Agent.t(), keyword()) ::
          DynamicSupervisor.on_start_child()
  def start_agent(instance, agent, opts \\ []) when is_atom(instance) do
    if is_list(opts) and Keyword.keyword?(opts) do
      {instance_opts, runtime_opts} = Keyword.split(opts, [:id, :state])

      with :ok <- Cluster.require_ready_home(instance),
           :ok <- validate_agent_persistence_override(runtime_opts),
           {:ok, agent} <- startup_agent(agent, instance_opts, runtime_opts),
           :ok <- Cluster.require_start(instance, agent.id, runtime_opts[:partition]) do
        runtime_opts
        |> select_agent_persistence(instance)
        |> Keyword.merge(agent: agent, jido: instance)
        |> Jido.AgentServer.Worker.start()
      end
    else
      {:error, Jido.Error.validation_error("Agent startup options must be a keyword list", kind: :config)}
    end
  end

  defp validate_agent_persistence_override(opts) do
    case Keyword.fetch(opts, :persistence) do
      :error ->
        :ok

      {:ok, value} when value in [:inherit, nil, false] ->
        :ok

      {:ok, value} ->
        {:error,
         Jido.Error.validation_error("Per-Agent persistence is not supported",
           kind: :config,
           details: %{persistence: value}
         )}
    end
  end

  defp select_agent_persistence(opts, instance) do
    case {opts[:persistence], RuntimeStore.instance_persistence(instance)} do
      {source, %Jido.Persistence.Config{}} when source != false ->
        Keyword.put(opts, :persistence, :inherit)

      _other ->
        Keyword.put(opts, :persistence, false)
    end
  end

  @doc "Stops an Agent with options in the selected Jido instance."
  @spec stop_agent(atom(), Jido.AgentServer.server() | String.t(), keyword()) ::
          :ok | {:error, :not_found | Jido.Error.ValidationError.t()}
  def stop_agent(instance, pid_or_id, opts \\ [])

  def stop_agent(instance, id, opts)
      when is_atom(instance) and is_binary(id) and is_list(opts) do
    if Keyword.keyword?(opts) do
      with :ok <- Cluster.require_ready_home(instance) do
        case whereis_agent(instance, id, opts) do
          nil -> {:error, :not_found}
          pid -> stop_agent(instance, pid, opts)
        end
      end
    else
      invalid_runtime_input(:stop_agent, %{id: id, opts: opts})
    end
  end

  def stop_agent(instance, server, opts)
      when is_atom(instance) and is_list(opts) do
    with :ok <- Cluster.require_ready_home(instance),
         :ok <- validate_server(server),
         :ok <- validate_runtime_options(:stop_agent, opts),
         {:ok, pid} <- owned_agent_server(instance, server, opts) do
      case Jido.AgentServer.stop(pid) do
        {:ok, _snapshot} -> :ok
        {:error, _reason} = error -> error
      end
    end
  catch
    :exit, :noproc -> {:error, :not_found}
    :exit, {:noproc, _details} -> {:error, :not_found}
    :exit, {:normal, _details} -> :ok
  end

  def stop_agent(_instance, id, opts),
    do: invalid_runtime_input(:stop_agent, %{id: id, opts: opts})

  @doc "Looks up an Agent with options in the selected Jido instance."
  @spec whereis_agent(atom(), String.t(), keyword()) ::
          pid() | nil | {:error, Jido.Error.ValidationError.t()}
  def whereis_agent(instance, id, opts \\ [])

  def whereis_agent(instance, id, opts)
      when is_atom(instance) and is_binary(id) and is_list(opts) do
    if Keyword.keyword?(opts) do
      Jido.AgentServer.Worker.whereis(
        instance,
        id,
        partition: Keyword.get(opts, :partition)
      )
    else
      invalid_runtime_input(:whereis_agent, %{id: id, opts: opts})
    end
  end

  def whereis_agent(_instance, id, opts),
    do: invalid_runtime_input(:whereis_agent, %{id: id, opts: opts})

  @doc "Lists Agents with options in the selected Jido instance."
  @spec list_agents(atom(), keyword()) ::
          [{String.t(), pid()}] | {:error, Jido.Error.ValidationError.t()}
  def list_agents(instance, opts \\ [])

  def list_agents(instance, opts)
      when is_atom(instance) and is_list(opts) do
    cond do
      not Keyword.keyword?(opts) ->
        invalid_runtime_input(:list_agents, %{opts: opts})

      Cluster.ingress?(RuntimeStore.instance_cluster(instance)) ->
        []

      true ->
        list_local_agents(instance, opts)
    end
  end

  def list_agents(_instance, opts), do: invalid_runtime_input(:list_agents, %{opts: opts})

  defp list_local_agents(instance, opts) do
    partition = Keyword.get(opts, :partition)

    instance
    |> Names.registry()
    |> Registry.select([{{:"$1", :"$2", :"$3"}, [], [{{:"$1", :"$2", :"$3"}}]}])
    |> Enum.flat_map(fn
      {{:agent, key}, root, {:activation, _activation_id}} ->
        case Names.unwrap_partition_key(key) do
          {^partition, id} when is_binary(id) ->
            case Jido.AgentServer.Supervisor.live_worker(root) do
              pid when is_pid(pid) -> [{id, pid}]
              nil -> []
            end

          _other ->
            []
        end

      _entry ->
        []
    end)
    |> Enum.filter(fn {_id, pid} -> Process.alive?(pid) end)
  rescue
    # Registry.select/2 raises when the instance is not running.
    ArgumentError -> invalid_runtime_input(:list_agents, %{instance: instance})
  end

  @doc """
  Counts resident Agent activations in the selected Jido instance.

  This uses the same partition filter as `list_agents/2`. The count covers
  live processes on this instance. An Agent with only a stored record does
  not increase the count.
  """
  @spec resident_agent_count(atom(), keyword()) ::
          non_neg_integer() | {:error, Jido.Error.ValidationError.t()}
  def resident_agent_count(instance, opts \\ []) do
    case list_agents(instance, opts) do
      agents when is_list(agents) -> length(agents)
      {:error, _reason} = error -> error
    end
  end

  defp validate_runtime_options(operation, opts) do
    if Keyword.keyword?(opts),
      do: :ok,
      else: invalid_runtime_input(operation, %{opts: opts})
  end

  defp validate_server(server)
       when is_pid(server) or is_atom(server) or is_tuple(server),
       do: :ok

  defp validate_server(server),
    do: invalid_runtime_input(:stop_agent, %{server: server})

  defp invalid_runtime_input(operation, details) do
    {:error,
     Jido.Error.validation_error("Jido runtime input is invalid",
       kind: :input,
       subject: __MODULE__,
       details: Map.put(details, :operation, operation)
     )}
  end

  @doc "Thaws an Agent with options in the selected Jido instance."
  @spec thaw(atom(), module(), String.t(), keyword()) ::
          DynamicSupervisor.on_start_child()
  def thaw(instance, agent_module, agent_id, opts \\ [])
      when is_atom(instance) and is_atom(agent_module) and is_binary(agent_id) and
             is_list(opts) do
    opts =
      opts
      |> Keyword.put(:id, agent_id)
      |> Keyword.put_new(:persistence, :inherit)
      |> Keyword.put(:persistence_mode, :restore)

    start_agent(instance, agent_module, opts)
  end

  defp startup_agent(%Jido.Agent{id: id} = agent, opts, _runtime_opts) when is_binary(id) do
    if Keyword.delete(opts, :id) == [] and Keyword.get(opts, :id, id) == id,
      do: {:ok, agent},
      else: invalid_runtime_input(:start_agent, %{opts: opts})
  end

  defp startup_agent(source, opts, runtime_opts) do
    if runtime_opts[:persistence_mode] == :restore do
      with {:ok, definition} <- Jido.Agent.Validation.resolve(source),
           {:ok, opts} <- Jido.Agent.Schema.options(opts, [:id]),
           :ok <- Jido.Agent.Schema.nonempty(opts[:id]),
           do: {:ok, %{definition | id: opts.id}}
    else
      Jido.Agent.instantiate(source, opts)
    end
  end

  defp owned_agent_server(instance, server, opts) do
    with true <- not is_nil(instance),
         true <- Keyword.keyword?(opts),
         pid when is_pid(pid) <- safe_whereis(server),
         %{agent_address: %{id: agent_id, partition: partition}} <-
           Jido.AgentServer.status(pid),
         true <- partition_matches?(opts, partition),
         ^pid <- owned_registry_pid(instance, agent_id, partition, pid) do
      {:ok, pid}
    else
      _reason -> {:error, :not_found}
    end
  end

  defp safe_whereis(server) do
    GenServer.whereis(server)
  rescue
    _error -> nil
  catch
    _kind, _reason -> nil
  end

  defp partition_matches?(opts, partition) do
    not Keyword.has_key?(opts, :partition) or Keyword.get(opts, :partition) === partition
  end

  defp owned_registry_pid(instance, agent_id, partition, pid)
       when node(pid) == node() do
    whereis_agent(instance, agent_id, partition: partition)
  end

  defp owned_registry_pid(instance, agent_id, partition, pid) do
    :erpc.call(
      node(pid),
      __MODULE__,
      :whereis_agent,
      [instance, agent_id, [partition: partition]],
      1_000
    )
  catch
    _kind, _reason -> nil
  end
end
