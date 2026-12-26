defmodule Jido do
  use Supervisor

  alias Jido.Agent.Address
  alias Jido.AgentOwnership
  alias Jido.Instance.{AddressRuntime, Cluster, Names, Options, RuntimeStore}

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

  Start and manage Agents. `MyAgent` is a module that uses `Jido.Agent`; see
  [Build Your First Agent](first-agent.html):

      {:ok, pid} = Jido.start_agent(MyApp.Jido, MyAgent, id: "agent-1")
      pid = Jido.whereis_agent(MyApp.Jido, "agent-1")
      agents = Jido.list_agents(MyApp.Jido)
      :ok = Jido.stop_agent(MyApp.Jido, "agent-1")

  ### Choose how to start an Agent

  | Need | Operation |
  | --- | --- |
  | Start a new Agent now | Use `start_agent/3`. It inherits the instance Store. Without a Store, or with `persistence: false`, the Agent runs without checkpoints. |
  | Restore a saved Agent by module and ID | Use `thaw/4` with the original partition. |
  | Create a durable Agent before it runs | Use `create_agent/4` to save revision zero at a stable Address. Use `activate_agent/3` to get a worker for that Address. |

  A durable Agent needs an instance with a namespace and a Store. After
  startup, use `Jido.AgentServer.await_ready/2` before you read its state.
  See [Durable Agent Activation](durable-agent-activation.html).

  ### Match lookup and operation results

  Use `whereis_agent/3` for a local PID or `nil`. Use `resolve_agent/2`
  for a ready worker by Address and a reason if resolution fails.
  It returns `{:ok, pid}` or `{:error, reason}`.

  Address operations preserve the corresponding AgentServer result.
  On success, `call/4` returns `{:ok, result}`, `status/3` returns a
  `Jido.AgentServer.Status` struct and `submit/4` returns a
  `Jido.AgentServer.Pending` struct. Each can return `{:error, reason}`.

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
          {:ok, pid} = Jido.start_agent(jido, MyAgent, id: "test-agent")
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
      {:ok, pid} = Jido.start_agent(Jido.Default, MyAgent, id: "agent-1")

      # With custom options, in a VM where the default instance is not running
      :ok = Jido.stop()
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
  catch
    # The instance stopped between the lookup and the stop request.
    :exit, :noproc -> :ok
    :exit, {:noproc, _details} -> :ok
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
    - `:activation` - Set `:idle_residency_timeout` for the instance and
      `:turn_timeouts` for individual Agents. Use a map from each
      `Jido.Agent.Address` in this namespace to a non-negative number of
      milliseconds or `:infinity`. Jido applies the map on each activation.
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
         :ok <- await_previous_children(opts) do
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

  defp await_previous_children(opts) do
    if Process.whereis(opts[:name]) do
      :ok
    else
      # A new ingress can replace a home, so wait for all former home names.
      names = Keyword.keys(named_home_children(opts))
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

      limits = Keyword.get(opts[:activation], :turn_timeouts, %{})
      :ok = RuntimeStore.put_instance_config(store, persistence, defaults, cluster, limits)

      children = Keyword.values(named_home_children(opts))
      {:ok, children ++ authority_watch(name, cluster)}
    end
  end

  defp named_home_children(opts) do
    name = opts[:name]
    registry = Names.registry(name)
    runner = Names.exec_runner(name)

    [
      {runner, exec_runner_child_spec(name, runner)},
      named_child(Names.task_supervisor(name), Task.Supervisor, max_children: opts[:max_tasks]),
      {Names.registration_guard(name), {Jido.AgentServer.RegistrationGuard, jido: name}},
      {registry, Jido.AgentServer.RegistrationGuard.registry_child_spec(keys: :unique, name: registry)},
      named_child(Names.runtime_store(name), RuntimeStore, []),
      named_child(Names.agent_supervisor(name), DynamicSupervisor,
        strategy: :one_for_one,
        max_restarts: 1000,
        max_seconds: 5
      ),
      named_child(Names.wake(name), Jido.Instance.Wake, instance: name)
    ]
  end

  defp named_child(name, module, opts), do: {name, {module, [name: name] ++ opts}}

  defp authority_watch(name, %{mesh: mesh, on_authority_loss: :stop}),
    do: [{Jido.Instance.Mesh.Watch, instance: name, mesh: mesh}]

  defp authority_watch(_name, _cluster), do: []

  defp exec_runner_child_spec(name, runner) do
    opts = [name: runner, store: Jido.Persistence.ContinuationStore, store_opts: [jido: name]]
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
  defdelegate agent_address(instance, id, opts \\ []), to: AddressRuntime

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
  def resolve_agent(instance, %Address{} = address), do: AddressRuntime.resolve_agent(instance, address)

  @doc """
  Returns the local runtime ownership of one resident Agent.

  The result is `{:ok, nil}` when the activation has no dynamic owner. This
  read does not activate a passivated Agent. Static topology ownership is not
  transferable through this API.
  """
  @spec agent_ownership(atom(), Address.t()) ::
          {:ok, AgentOwnership.t() | nil} | {:error, term()}
  def agent_ownership(instance, %Address{} = address), do: AddressRuntime.agent_ownership(instance, address)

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
  defdelegate transfer_agent_ownership(instance, child, owner, opts), to: AddressRuntime

  @doc """
  Saves revision zero at a new stable Address without starting a worker.

  Use this when the durable identity must exist before the first activation.
  Call `activate_agent/3` when the Agent needs a worker.
  """
  @spec create_agent(atom(), Address.t(), module() | Jido.Agent.t(), keyword()) ::
          {:ok, Address.t()} | {:error, term()}
  def create_agent(instance, %Address{} = address, agent, opts \\ []),
    do: AddressRuntime.create_agent(instance, address, agent, opts)

  @doc """
  Reuses a resident worker or restores a saved Agent by stable Address.

  Use `create_agent/4` first for a new Address. Activation requires an
  existing record when no worker is resident.
  """
  @spec activate_agent(atom(), Address.t(), keyword()) ::
          DynamicSupervisor.on_start_child()
  def activate_agent(instance, %Address{} = address, opts \\ []),
    do: AddressRuntime.activate_agent(instance, address, opts)

  @doc "Replaces one faulted activation from its authoritative durable record."
  @spec reconcile_agent(atom(), Address.t(), keyword()) ::
          DynamicSupervisor.on_start_child() | {:error, term()}
  def reconcile_agent(instance, %Address{} = address, opts \\ []),
    do: AddressRuntime.reconcile_agent(instance, address, opts)

  @doc """
  Upgrades the saved record of one durable Agent with an upgrade Action.

  An idle running Agent is stopped first and activated again after the upgrade.
  A recovering or passivating Agent returns `{:error, :agent_busy}`.
  """
  @spec upgrade_agent(atom(), Address.t(), term(), keyword()) :: {:ok, Address.t()} | {:error, term()}
  def upgrade_agent(instance, %Address{} = address, action, opts \\ []),
    do: AddressRuntime.upgrade_agent(instance, address, action, opts)

  @doc "Replaces one inactive durable Agent definition at its stable Agent Address."
  @spec replace_agent(atom(), Address.t(), module() | Jido.Agent.t(), keyword()) ::
          {:ok, Address.t()} | {:error, term()}
  def replace_agent(instance, %Address{} = address, agent, opts \\ []),
    do: AddressRuntime.replace_agent(instance, address, agent, opts)

  @doc """
  Sends one synchronous Signal through a stable Agent Address.

  For a durable Agent, pass a known `:turn_id` and `result_handoff: true`
  to retain its terminal result for `turn_result/3`. A repeated ID does not
  deduplicate submissions.

  To answer a saved Flow wait, pass `resume_wait: {turn_id, wait_id}`.
  The worker checks both IDs and the Signal when it can accept the input.
  You can call immediately after activation. A stale answer cannot start
  a new Turn. See `Jido.AgentServer.call/3` for the timeout rules.

  A clustered instance sends at most one request to its configured home.
  `{:error, {:cluster_outcome_unknown, reason}}` means the work may have
  been accepted. Reconcile from a saved result before submitting again.
  """
  @spec call(atom(), Address.t(), Jido.Signal.t(), timeout() | keyword()) ::
          {:ok, Jido.AgentServer.TurnResult.t()} | {:error, term()}
  def call(instance, %Address{} = address, signal, timeout_or_opts \\ 5_000),
    do: AddressRuntime.call(instance, address, signal, timeout_or_opts)

  @doc false
  defdelegate __deliver_wake__(instance, address, signal), to: AddressRuntime

  @doc "Sends one best-effort asynchronous Signal through a stable Agent Address."
  @spec cast(atom(), Address.t(), Jido.Signal.t()) :: :ok | {:error, term()}
  def cast(instance, %Address{} = address, signal), do: AddressRuntime.cast(instance, address, signal)

  @doc """
  Submits one Turn by Address and returns a `Jido.AgentServer.Pending`
  handle directly on success. Pass it to `Jido.AgentServer.await/2`
  or `Jido.AgentServer.abandon/1` from the submitting process.
  """
  @spec submit(atom(), Address.t(), Jido.Signal.t(), keyword()) ::
          Jido.AgentServer.Pending.t() | {:error, term()}
  def submit(instance, %Address{} = address, signal, opts \\ []),
    do: AddressRuntime.submit(instance, address, signal, opts)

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
  defdelegate turn_result(instance, address, lookup), to: AddressRuntime

  @doc """
  Acknowledges and clears one exact retained terminal result.

  Call this function on any cluster participant. The current owner checks
  its grant before it changes the result. A stale Mesh grant returns
  `{:error, :cluster_not_home}`. After an uncertain reply, check
  `turn_result/3` before you retry.

  The Agent must have no active work or pending effects. A resident Agent is
  stopped before the compare-and-swap write and is restored after the write.
  Repeating an acknowledgement after it is cleared is safe.
  """
  @spec acknowledge_turn_result(atom(), Address.t(), String.t()) :: :ok | {:error, term()}
  defdelegate acknowledge_turn_result(instance, address, turn_id), to: AddressRuntime

  @doc "Writes a durable tombstone for one inactive stable Agent Address."
  @spec delete_agent(atom(), Address.t(), keyword()) :: :ok | {:error, term()}
  def delete_agent(instance, %Address{} = address, opts \\ []), do: AddressRuntime.delete_agent(instance, address, opts)

  @doc "Cancels one matching Turn for a stable Agent Address."
  @spec cancel_turn(atom(), Address.t(), String.t(), timeout()) :: :ok | {:error, term()}
  def cancel_turn(instance, %Address{} = address, turn_id, timeout \\ 5_000),
    do: AddressRuntime.cancel_turn(instance, address, turn_id, timeout)

  @doc """
  Reads Turn status by Address. Returns a `Jido.AgentServer.Status` struct
  directly on success, including for a passivated durable Agent.
  """
  @spec status(atom(), Address.t(), timeout()) :: Jido.AgentServer.Status.t() | {:error, term()}
  def status(instance, %Address{} = address, timeout \\ 5_000), do: AddressRuntime.status(instance, address, timeout)

  @doc false
  defdelegate __cluster_dispatch__(protocol, instance, home, generation, address, operation, args), to: AddressRuntime

  @doc false
  defdelegate __drain_mesh_worker__(instance, address, mesh, ref), to: AddressRuntime

  # ---------------------------------------------------------------------------
  # Agent Lifecycle
  # ---------------------------------------------------------------------------

  @doc """
  Starts a new Agent immediately under the selected instance supervisor.

  Use `thaw/4` for a saved Agent identified by module and ID. To save the
  initial record and activate it later, use `create_agent/4` and `activate_agent/3`.

  Pass `Jido.Default` after `Jido.start/1` in a script or Livebook:

      {:ok, _jido} = Jido.start()
      agent = MyAgent.instantiate!(id: "agent-1")
      {:ok, server} = Jido.start_agent(Jido.Default, agent)

  Pass an application instance module in a supervised application:

      {:ok, server} = Jido.start_agent(MyApp.Jido, agent)

  The Agent Server links to its supervisor, not to the calling process. Caller
  exit does not stop the Agent.

  Options must be a keyword list. For an Agent module or definition, pass
  a nonempty string as `:id`. `:state` replaces matching
  declared initial-state fields before the Agent module's optional
  `initialize/2` callback runs. An existing Agent instance keeps its ID and
  state and rejects instance overrides. A live ID is unique within its instance
  and partition. Starting a duplicate returns an error and leaves the existing
  Agent unchanged.

  Agents inherit the instance's persistence profile by default. Pass
  `persistence: false` to start an Agent without checkpoints. An Agent without
  checkpoints stops when its idle budget expires. Persisted Agents use the
  instance's one configured Store and codec.

  An explicit `:turn_timeout` applies to this activation. It overrides the
  Address limit in `activation: [turn_timeouts: limits]`, then the instance
  default in `:agent_server`. A new activation uses the Address limit again.
  A restored Turn keeps its saved deadline until it ends.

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
           {:ok, agent} <- Options.startup_agent(agent, instance_opts, runtime_opts),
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

  @doc """
  Stops the Agent that owns the ID or server in the selected instance.

  Returns `{:error, :not_found}` for a missing Agent or a partition or PID
  mismatch. A remote ownership check uses the instance's `:rpc_timeout`.
  A timeout returns `{:error, :timeout}`. A failed connection or remote lookup
  returns `{:error, :unavailable}`. Neither error confirms that the Agent stopped.

  A clustered instance that is not ready or is not the home returns
  `{:error, :cluster_unavailable}` or `{:error, :cluster_not_home}`. Errors
  from `Jido.AgentServer.stop/3` pass through unchanged.
  """
  @spec stop_agent(atom(), Jido.AgentServer.server() | String.t(), keyword()) ::
          :ok | {:error, term()}
  def stop_agent(instance, pid_or_id, opts \\ [])

  def stop_agent(instance, target, opts) when is_atom(instance) and is_list(opts) do
    with :ok <- validate_runtime_options(:stop_agent, opts),
         :ok <- Cluster.require_ready_home(instance),
         {:ok, pid} <- owned_agent_server(instance, target, opts),
         {:ok, _snapshot} <- Jido.AgentServer.stop(pid) do
      :ok
    end
  catch
    :exit, :noproc -> {:error, :not_found}
    :exit, {:noproc, _details} -> {:error, :not_found}
    :exit, {:normal, _details} -> :ok
    :exit, {:timeout, _details} -> {:error, :timeout}
    :exit, {{:nodedown, _node}, _details} -> {:error, :unavailable}
  end

  def stop_agent(_instance, id, opts),
    do: Options.invalid_runtime_input(:stop_agent, %{id: id, opts: opts})

  @doc """
  Looks up a local Agent by ID and optional partition. A valid lookup returns
  the worker PID or `nil`. Use `resolve_agent/2` with an Address when you
  need to distinguish absence, recovery and an unavailable Registry.
  """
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
      Options.invalid_runtime_input(:whereis_agent, %{id: id, opts: opts})
    end
  end

  def whereis_agent(_instance, id, opts),
    do: Options.invalid_runtime_input(:whereis_agent, %{id: id, opts: opts})

  @doc """
  Lists live Agent IDs and PIDs in the selected local partition.

  An ingress instance has no local Agents and returns `[]`. A stopped instance
  or an unavailable Registry returns `{:error, :unavailable}`. Malformed
  options return a `Jido.Error.ValidationError` in an error tuple.
  """
  @spec list_agents(atom(), keyword()) ::
          [{String.t(), pid()}] | {:error, :unavailable | Jido.Error.ValidationError.t()}
  def list_agents(instance, opts \\ [])

  def list_agents(instance, opts) when is_atom(instance) and is_list(opts) do
    cond do
      not Keyword.keyword?(opts) ->
        Options.invalid_runtime_input(:list_agents, %{opts: opts})

      is_nil(Process.whereis(instance)) ->
        {:error, :unavailable}

      Cluster.ingress?(RuntimeStore.instance_cluster(instance)) ->
        []

      true ->
        list_local_agents(instance, opts[:partition])
    end
  end

  def list_agents(_instance, opts), do: Options.invalid_runtime_input(:list_agents, %{opts: opts})

  defp list_local_agents(instance, partition) do
    with {:ok, entries} <- registry_entries(Names.registry(instance)) do
      for {{:agent, key}, root, {:activation, _activation_id}} <- entries,
          {^partition, id} when is_binary(id) <- [Names.unwrap_partition_key(key)],
          pid when is_pid(pid) <- [Jido.AgentServer.Supervisor.live_worker(root)],
          Process.alive?(pid),
          do: {id, pid}
    end
  end

  defp registry_entries(registry) do
    {:ok, Registry.select(registry, [{{:"$1", :"$2", :"$3"}, [], [{{:"$1", :"$2", :"$3"}}]}])}
  rescue
    # The Registry can stop after the instance check.
    ArgumentError -> {:error, :unavailable}
  end

  @doc """
  Counts resident Agent activations in the selected Jido instance.

  This uses the same partition filter and errors as `list_agents/2`. The count covers
  live processes on this instance. An Agent with only a stored record does
  not increase the count.
  """
  @spec resident_agent_count(atom(), keyword()) ::
          non_neg_integer() | {:error, :unavailable | Jido.Error.ValidationError.t()}
  def resident_agent_count(instance, opts \\ []) do
    case list_agents(instance, opts) do
      agents when is_list(agents) -> length(agents)
      {:error, _reason} = error -> error
    end
  end

  defp validate_runtime_options(operation, opts) do
    if Keyword.keyword?(opts),
      do: :ok,
      else: Options.invalid_runtime_input(operation, %{opts: opts})
  end

  defp validate_server(server)
       when is_pid(server) or is_atom(server) or is_tuple(server),
       do: :ok

  defp validate_server(server),
    do: Options.invalid_runtime_input(:stop_agent, %{server: server})

  @doc """
  Starts a worker from a saved checkpoint by Agent module and ID.

  Use the original instance Store and partition. Use `start_agent/3` for a
  new Agent or `activate_agent/3` when you have a stable Address.
  """
  @spec thaw(atom(), module(), String.t(), keyword()) ::
          DynamicSupervisor.on_start_child()
  def thaw(instance, agent_module, agent_id, opts \\ [])

  def thaw(instance, agent_module, agent_id, opts)
      when is_atom(instance) and is_atom(agent_module) and is_binary(agent_id) and
             is_list(opts) do
    opts =
      opts
      |> Keyword.put(:id, agent_id)
      |> Keyword.put(:persistence_mode, :restore)

    start_agent(instance, agent_module, opts)
  end

  def thaw(_instance, agent_module, agent_id, opts),
    do: Options.invalid_runtime_input(:thaw, %{agent_module: agent_module, id: agent_id, opts: opts})

  defp owned_agent_server(instance, id, opts) when is_binary(id) do
    case Jido.AgentServer.Worker.whereis(instance, id, partition: opts[:partition]) do
      nil -> {:error, :not_found}
      pid -> {:ok, pid}
    end
  end

  defp owned_agent_server(instance, server, opts) do
    with :ok <- validate_server(server),
         true <- not is_nil(instance),
         pid when is_pid(pid) <- safe_whereis(server),
         %{agent_address: %{id: agent_id, partition: partition}} <- worker_status(instance, pid),
         true <- partition_matches?(opts, partition),
         ^pid <- owned_registry_pid(instance, agent_id, partition, pid) do
      {:ok, pid}
    else
      {:error, _reason} = error -> error
      _reason -> {:error, :not_found}
    end
  end

  defp worker_status(instance, pid) do
    if node(pid) == node(),
      do: Jido.AgentServer.status(pid),
      else: Jido.AgentServer.status(pid, Cluster.rpc_timeout(instance))
  catch
    :exit, {:noproc, _details} -> {:error, :not_found}
    :exit, {:timeout, _details} -> {:error, :timeout}
    # A worker can lose its Registry while the ownership check is in flight.
    :exit, _reason -> {:error, :unavailable}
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

  defp owned_registry_pid(instance, agent_id, partition, pid),
    do: Cluster.remote_whereis(instance, node(pid), agent_id, partition)
end
