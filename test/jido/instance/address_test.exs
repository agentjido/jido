defmodule Jido.Instance.AddressTest do
  use ExUnit.Case, async: false
  use Covenant.Case, component: "jido.instance", async: false

  import Jido.Test.Eventually

  alias Jido.Agent.Address
  alias Jido.Error
  alias Jido.Signal

  defmodule Add do
    use Jido.Action,
      name: "instance_ref_add",
      schema: Jido.Joi.object(%{by: Jido.Joi.integer()})

    @impl true
    def run(%{by: by}, context) do
      if observer = context[:observer], do: send(observer, {:add_started, self(), context})

      if context[:gate] do
        receive do
          :release -> :ok
        end
      end

      {:ok, %{context.agent_state | count: context.agent_state.count + by}}
    end
  end

  defmodule StatePlugin do
    use Jido.Plugin
    def state_spec(_opts), do: {:owned, Jido.Joi.integer() |> Jido.Joi.default(9)}
  end

  defmodule ReadyPlugin do
    use Jido.Plugin
    def child_spec(init), do: %{start: {Jido.Test.AgentServer.Resource, :start_link, [init]}}

    def await_ready(root, opts) do
      send(opts[:observer], {:ready_gate, self(), root})
      receive do: (:release -> :ok)
    end
  end

  defmodule Counter do
    use Jido.Agent, name: "instance_ref_counter"

    state do
      schema Jido.Joi.object(%{count: Jido.Joi.integer() |> Jido.Joi.default(0)})
    end

    routes do
      route "counter.add", Add
    end
  end

  defmodule ReadyAgent do
    use Jido.Agent,
      name: "instance_ref_ready",
      plugins: [{ReadyPlugin, %{observer: Jido.Instance.AddressTest.Observer}}]
  end

  defmodule StateAgent do
    use Jido.Agent, name: "instance_ref_state", plugins: [StatePlugin]
  end

  defmodule RenamedCounter do
    use Jido.Agent, name: "instance_ref_renamed_counter"

    state do
      schema Jido.Joi.object(%{count: Jido.Joi.integer() |> Jido.Joi.default(0)})
    end

    routes do
      route "counter.add", Add
    end
  end

  defmodule BadConfigInstance do
    use Jido, otp_app: :jido

    def config(_opts), do: :invalid
  end

  defmodule NamespacedInstance do
    use Jido, otp_app: :jido, namespace: "jido/test/generated-instance"
  end

  @removed_instance_facade [
    start_agent: [1, 2],
    stop_agent: [1, 2],
    whereis_agent: [1, 2],
    list_agents: [0, 1],
    agent_count: [0, 1],
    agent_address: [1, 2],
    resolve_agent: [1],
    create_agent: [2, 3],
    activate_agent: [2, 3],
    call: [2, 3],
    cast: [2],
    submit: [2, 3],
    await: [1, 2],
    abandon: [1],
    stop_agent_ref: [1, 2, 3],
    hibernate_ref: [1, 2],
    delete_agent: [2, 3],
    cancel: [1, 2],
    cancel_turn: [2, 3],
    attach_ref: [1, 2, 3],
    detach_ref: [1, 2, 3],
    touch_ref: [1],
    agent: [1, 2],
    plugin_state: [2, 3],
    status: [1, 2],
    children: [1, 2],
    await_ready: [1, 2],
    hibernate: [1, 2],
    thaw: [2, 3],
    debug: [0, 1],
    debug_status: [0]
  ]

  @tag obligation: "jido.instance.I1"
  test "a generated instance does not expose forwarding APIs" do
    Enum.each(@removed_instance_facade, fn {name, arities} ->
      Enum.each(arities, fn arity ->
        refute function_exported?(NamespacedInstance, name, arity)
      end)
    end)
  end

  @tag obligation: "jido.instance.I3"
  test "a namespace is exact, local, and unique while its instance is live" do
    namespace = unique_namespace("binding")
    first = unique_instance("first")
    second = unique_instance("second")

    first_pid = start_supervised!({Jido, name: first, namespace: namespace}, id: first)
    assert Jido.Instance.RuntimeStore.instance_namespace(first) == namespace
    assert Process.whereis(first) == first_pid

    assert {:error, %Error.ValidationError{} = error} =
             Jido.start_link(name: second, namespace: namespace)

    assert Error.code(error) == :jido_namespace_already_bound
    assert Process.whereis(second) == nil
  end

  @tag obligation: ["jido.instance.I2", "jido.instance.I3"]
  test "idempotent convenience startup keeps an existing namespace binding" do
    namespace = unique_namespace("idempotent")
    instance = unique_instance("idempotent")

    assert {:ok, pid} = Jido.start(name: instance, namespace: namespace)
    assert {:ok, ^pid} = Jido.start(name: instance, namespace: namespace)
    assert Jido.Instance.RuntimeStore.instance_namespace(instance) == namespace
    assert :ok = Jido.stop(instance)
  end

  @tag obligation: "jido.instance.I6"
  test "a process label identifies each live server for one Agent Address" do
    namespace = unique_namespace("process-label")
    instance = unique_instance("process-label")
    start_durable_instance!(instance, namespace)

    address = Address.new!(namespace: namespace, partition: "west", id: "labelled-agent")
    first = create_and_activate(instance, address, Counter)
    label = {Jido.AgentServer, address.id}
    assert :proc_lib.get_label(first) == label

    monitor = Process.monitor(first)
    assert {:ok, %Jido.AgentServer.Snapshot{}} = Jido.AgentServer.stop(first)
    assert_receive {:DOWN, ^monitor, :process, ^first, _reason}

    assert {:ok, second} = Jido.activate_agent(instance, address)
    assert second != first
    assert :proc_lib.get_label(second) == label
  end

  @tag obligation: "jido.instance.I3"
  test "a failed instance start releases its namespace claim" do
    namespace = unique_namespace("released-claim")
    occupied = unique_instance("occupied")
    replacement = unique_instance("replacement")

    occupied_pid = start_supervised!({Jido, name: occupied}, id: occupied)

    assert {:error, {:already_started, ^occupied_pid}} =
             Jido.start_link(name: occupied, namespace: namespace)

    assert {:ok, replacement_pid} =
             start_supervised({Jido, name: replacement, namespace: namespace}, id: replacement)

    assert Process.whereis(replacement) == replacement_pid
    assert Jido.Instance.RuntimeStore.instance_namespace(replacement) == namespace
  end

  @tag obligation: "jido.instance.I1"
  test "instance options fail before a child starts" do
    name = unique_instance("invalid")

    assert {:error, %Error.ValidationError{} = start_error} = Jido.start(:invalid)
    assert Error.code(start_error) == :jido_instance_invalid_config

    for opts <- [
          [],
          [name: name, unknown: true],
          [name: name, namespace: ""],
          [name: name, max_tasks: -1],
          [name: name, debug: :invalid],
          [name: name, persistence: :not_an_adapter]
        ] do
      assert {:error, %Error.ValidationError{} = error} = Jido.start_link(opts)
      assert Error.code(error) == :jido_instance_invalid_config
      assert Process.whereis(name) == nil
    end

    for {opts, message} <- [
          {[activation: [idle_residency_timeout: -1]],
           "activation idle_residency_timeout must be a nonnegative integer"},
          {[activation: :forever], "activation must be a unique keyword list"},
          {[agent_server: [bogus: 1]], "invalid instance AgentServer defaults"},
          {[agent_server: [idle_timeout: 1, idle_timeout: 2]], "invalid instance AgentServer defaults"},
          {[persistence: {Jido.Persistence.ETS, table: :instance_options_without_namespace}],
           "Persistent Jido instances require a stable namespace"},
          {[agent_server: [persistence: :inherit]], "AgentServer cannot inherit missing Jido instance persistence"}
        ] do
      assert {:error, %Error.ValidationError{message: ^message}} = Jido.start_link([name: name] ++ opts)
      assert Process.whereis(name) == nil
    end

    assert {:error, %Error.ValidationError{}} = Jido.start_link(name: name, activation: [linger: 1])
    assert Process.whereis(name) == nil

    assert {:error, %Error.ValidationError{}} = BadConfigInstance.start_link()
    assert {:error, %Error.ValidationError{}} = NamespacedInstance.start_link(:invalid)

    assert_raise Error.ValidationError, fn ->
      BadConfigInstance.child_spec()
    end

    assert_raise Error.ValidationError, fn ->
      NamespacedInstance.child_spec(:invalid)
    end
  end

  @tag obligation: ["jido.instance.I6", "jido.instance.I7"]
  test "an Address-first operation requires a stable instance namespace" do
    instance = unique_instance("namespace-required")
    start_supervised!({Jido, name: instance}, id: instance)

    assert {:error, %Error.ValidationError{} = error} = Jido.agent_address(instance, "counter")
    assert Error.code(error) == :jido_namespace_required
    assert error.details.instance == instance

    assert {:ok, server} = Jido.start_agent(instance, Counter, id: "counter")
    snapshot = Jido.AgentServer.snapshot(server)
    assert %Address{namespace: "jido.local", id: "counter"} = snapshot.agent_address

    assert {:error, %Error.ValidationError{} = error} = Jido.resolve_agent(instance, snapshot.agent_address)
    assert Error.code(error) == :jido_namespace_required
    assert Jido.whereis_agent(instance, snapshot.agent.id) == server
  end

  @tag obligation: "jido.instance.I7"
  test "a memory-only Agent snapshot address resolves with a stable instance namespace" do
    instance = unique_instance("snapshot-address")
    namespace = unique_namespace("snapshot-address")
    start_supervised!({Jido, name: instance, namespace: namespace})

    assert {:ok, server} = Jido.start_agent(instance, Counter, id: "counter")
    snapshot = Jido.AgentServer.snapshot(server)
    assert snapshot.durability == :memory
    assert %Address{namespace: ^namespace, id: "counter"} = snapshot.agent_address
    assert Jido.resolve_agent(instance, snapshot.agent_address) == {:ok, server}
  end

  @tag obligation: "jido.instance.I6"
  test "Address construction rejects invalid IDs and unknown options" do
    instance = unique_instance("address-validation")
    start_supervised!({Jido, name: instance, namespace: unique_namespace("address-validation")})

    assert {:error, id_error} = Jido.agent_address(instance, 12)
    assert Jido.Error.code(id_error) == :jido_instance_invalid_config
    assert id_error.details.id == 12

    assert {:error, option_error} = Jido.agent_address(instance, "counter", unknown: true)
    assert Jido.Error.code(option_error) == :jido_instance_invalid_config
    assert option_error.details.keys == [:unknown]

    assert {:error, value_error} = Jido.agent_address(instance, "counter", :invalid)
    assert value_error.details.value == :invalid
  end

  @tag obligation: "jido.instance.I1"
  test "instance options reject removed observation groups" do
    name = unique_instance("observation-config")

    for option <- [telemetry: [], observability: []] do
      assert {:error, %Error.ValidationError{} = error} =
               Jido.Instance.Options.validate([name: name] ++ option)

      assert Error.code(error) == :jido_instance_invalid_config
    end
  end

  @tag obligation: "jido.instance.I8"
  test "the Address API accepts a generated instance identity" do
    start_supervised!({NamespacedInstance, persistence: persistence("generated")})

    assert Jido.Instance.RuntimeStore.instance_namespace(NamespacedInstance) ==
             "jido/test/generated-instance"

    assert {:ok, address} = Jido.agent_address(NamespacedInstance, "counter")
    server = create_and_activate(NamespacedInstance, address, Counter)
    assert Jido.resolve_agent(NamespacedInstance, address) == {:ok, server}

    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} =
             Jido.call(NamespacedInstance, address, signal(2))

    assert Jido.AgentServer.snapshot(server).agent.state.count == 2
  end

  @tag obligation: ["jido.instance.I6", "jido.instance.I7", "jido.instance.I8"]
  test "the Address API resolves each operation and preserves direct Server results" do
    namespace = unique_namespace("routing")
    instance = unique_instance("routing")
    start_durable_instance!(instance, namespace)

    assert {:ok, %Address{} = address} = Jido.agent_address(instance, "counter", partition: "west")
    assert address == Address.new!(namespace: namespace, partition: "west", id: "counter")
    server = create_and_activate(instance, address, Counter)
    assert Jido.resolve_agent(instance, address) == {:ok, server}
    assert Jido.AgentServer.await_ready(server) == :ok

    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} =
             Jido.call(instance, address, signal(2))

    assert Jido.AgentServer.snapshot(server).agent.state.count == 2
    assert %{work_state: :idle, residency: :active} = Jido.status(instance, address)

    assert :ok = Jido.cast(instance, address, signal(3))
    eventually(fn -> Jido.AgentServer.snapshot(server).agent.state.count == 5 end)

    pending = Jido.submit(instance, address, signal(4))

    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} =
             Jido.AgentServer.await(pending)

    assert Jido.AgentServer.snapshot(server).agent.state.count == 9

    missing = %{address | id: "missing"}
    assert {:error, :not_found} = Jido.resolve_agent(instance, missing)
    assert {:error, :not_found} = Jido.call(instance, missing, signal(1))

    wrong = %{address | namespace: namespace <> "/other"}
    assert {:error, %Error.ValidationError{} = error} = Jido.call(instance, wrong, signal(1))
    assert Error.code(error) == :jido_namespace_mismatch
    assert error.details.expected == namespace
    assert error.details.actual == wrong.namespace

    foreign = %{address | id: "foreign"}
    key = Jido.AgentServer.RegistrationGuard.registry_key(foreign.id, foreign.partition)
    assert {:ok, _} = Registry.register(Jido.Instance.Names.registry(instance), key, :ready)
    assert {:error, :not_found} = Jido.resolve_agent(instance, foreign)

    assert {:ok, %Jido.AgentServer.Snapshot{}} = Jido.AgentServer.stop(server)
    eventually(fn -> Jido.resolve_agent(instance, address) == {:error, :not_found} end)
  end

  @tag obligation: "jido.instance.I7"
  test "Address resolution distinguishes recovery and Registry loss" do
    namespace = unique_namespace("resolution")
    instance = unique_instance("resolution")
    instance_pid = start_durable_instance!(instance, namespace)
    address = Address.new!(namespace: namespace, id: "recovering")
    Process.register(self(), Jido.Instance.AddressTest.Observer)

    assert {:ok, ^address} = Jido.create_agent(instance, address, ReadyAgent)
    task = Task.async(fn -> Jido.activate_agent(instance, address) end)
    assert_receive {:ready_gate, gate, _root}, 1_000
    assert Jido.resolve_agent(instance, address) == {:error, :recovering}
    send(gate, :release)
    assert {:ok, server} = Task.await(task)
    assert Jido.AgentServer.await_ready(server) == :ok
    assert Jido.resolve_agent(instance, address) == {:ok, server}

    :sys.suspend(instance_pid)
    registry = Process.whereis(Jido.Instance.Names.registry(instance))
    monitor = Process.monitor(registry)

    try do
      Process.exit(registry, :kill)
      assert_receive {:DOWN, ^monitor, :process, ^registry, _reason}, 1_000
      assert Jido.resolve_agent(instance, address) == {:error, :unavailable}
    after
      :sys.resume(instance_pid)
    end
  end

  @tag obligation: "jido.instance.I8"
  test "Address routing forwards context and explicit caller waits" do
    namespace = unique_namespace("routing")
    instance = unique_instance("routing")
    start_durable_instance!(instance, namespace)
    {:ok, address} = Jido.agent_address(instance, "counter")
    server = create_and_activate(instance, address, Counter)
    observer = unique_instance("routing-observer")
    Process.register(self(), observer)

    assert {:error, %Error.ValidationError{}} =
             Jido.call(instance, address, signal(1), timeout: -1)

    assert {:error, %Error.ValidationError{}} =
             Jido.submit(instance, address, signal(1), unknown: true)

    pending =
      Jido.submit(instance, address, signal(1), context: %{observer: observer, gate: true})

    assert_receive {:add_started, action, context}, 1_000
    assert context.observer == observer
    on_exit(fn -> if Process.alive?(action), do: send(action, :release) end)

    assert catch_exit(Jido.call(instance, address, signal(1), timeout: 0))

    assert {:error, %Error.ValidationError{}} = Jido.status(instance, address, -1)

    send(action, :release)

    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} =
             Jido.AgentServer.await(pending)

    assert Jido.AgentServer.snapshot(server).agent.state.count == 1
  end

  @tag obligation: "jido.instance.I8"
  test "Address Plugin reads keep the selected Plugin" do
    namespace = unique_namespace("plugin-state")
    instance = unique_instance("plugin-state")
    start_durable_instance!(instance, namespace)
    address = Address.new!(namespace: namespace, id: "plugin-agent")

    server = create_and_activate(instance, address, StateAgent)
    assert Jido.AgentServer.snapshot(server).agent.state.owned == 9
  end

  @tag obligation: ["jido.instance.I3", "jido.instance.I6", "jido.instance.I8"]
  test "a durable Address survives rebinding its namespace to another local instance" do
    namespace = unique_namespace("durable")
    first = unique_instance("durable_first")
    second = unique_instance("durable_second")
    store = persistence("durable_address")
    address = Address.new!(namespace: namespace, partition: "team-a", id: "counter")

    start_supervised!(
      {Jido, name: first, namespace: namespace, persistence: store},
      id: first
    )

    assert {:ok, ^address} = Jido.create_agent(first, address, Counter)
    assert {:ok, server} = Jido.activate_agent(first, address)

    assert :ok = Jido.AgentServer.await_ready(server)

    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} =
             Jido.call(first, address, signal(7))

    assert Jido.AgentServer.snapshot(server).agent.state.count == 7
    assert {:ok, %Jido.AgentServer.Snapshot{}} = Jido.AgentServer.stop(server)
    assert :ok = stop_supervised(first)

    start_supervised!(
      {Jido, name: second, namespace: namespace, persistence: store},
      id: second
    )

    assert {:ok, server} = Jido.activate_agent(second, address)
    assert :ok = Jido.AgentServer.await_ready(server)
    assert Jido.AgentServer.snapshot(server).agent.state.count == 7

    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} =
             Jido.call(second, address, signal(1))

    assert Jido.AgentServer.snapshot(server).agent.state.count == 8
    assert {:ok, %Jido.AgentServer.Snapshot{}} = Jido.AgentServer.stop(server)
    eventually(fn -> Jido.resolve_agent(second, address) == {:error, :not_found} end)
    assert :ok = Jido.delete_agent(second, address)

    assert {:error, :deleted} =
             Jido.Persistence.load_agent(store, Counter, address.id,
               namespace: namespace,
               partition: address.partition
             )

    case Jido.activate_agent(second, address) do
      {:ok, deleted} ->
        assert Jido.AgentServer.await_ready(deleted) == {:error, :deleted}

      {:error, :deleted} ->
        assert Jido.whereis_agent(second, address.id, partition: address.partition) == nil
    end
  end

  @tag obligation: ["jido.instance.I6", "jido.instance.I9"]
  test "durable Address creation is synchronous and activation is strict and single-flight" do
    namespace = unique_namespace("activation")
    instance = unique_instance("activation")
    store = persistence("activation")
    address = Address.new!(namespace: namespace, partition: "team-a", id: "counter")

    start_supervised!(
      {Jido, name: instance, namespace: namespace, persistence: store},
      id: instance
    )

    assert {:ok, ^address} = Jido.create_agent(instance, address, Counter)
    assert {:error, :not_found} = Jido.resolve_agent(instance, address)
    assert {:error, :conflict} = Jido.create_agent(instance, address, Counter)

    results =
      1..4
      |> Task.async_stream(
        fn _index -> Jido.activate_agent(instance, address) end,
        ordered: false,
        timeout: 5_000
      )
      |> Enum.map(fn {:ok, result} -> result end)

    servers = Enum.map(results, fn {:ok, server} -> server end)
    assert [_] = Enum.uniq(servers)
    server = hd(servers)
    assert :ok = Jido.AgentServer.await_ready(server)
    assert Jido.AgentServer.snapshot(server).agent.state.count == 0

    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} =
             Jido.call(instance, address, signal(7))

    assert Jido.AgentServer.snapshot(server).agent.state.count == 7
    assert {:ok, %Jido.AgentServer.Snapshot{}} = Jido.AgentServer.stop(server)

    assert {:ok, restored} = Jido.activate_agent(instance, address)
    assert :ok = Jido.AgentServer.await_ready(restored)
    assert Jido.AgentServer.snapshot(restored).agent.state.count == 7
  end

  @tag obligation: "jido.instance.I9"
  test "durable creation requires Instance persistence" do
    namespace = unique_namespace("create-persistence")
    instance = unique_instance("create-persistence")
    start_supervised!({Jido, name: instance, namespace: namespace}, id: instance)
    address = Address.new!(namespace: namespace, id: "counter")

    assert {:error, :persistence_not_configured} =
             Jido.create_agent(instance, address, Counter)

    assert {:error, :not_found} = Jido.resolve_agent(instance, address)
  end

  @tag obligation: "jido.instance.I5"
  test "an Agent can opt out of checkpoints in a persistent instance" do
    instance = unique_instance("persistence-opt-out")
    start_durable_instance!(instance, unique_namespace("persistence-opt-out"))

    assert {:ok, durable} = Jido.start_agent(instance, Counter, id: "durable")
    assert :ok = Jido.AgentServer.await_ready(durable)
    assert %{persistence_revision: 0} = Jido.AgentServer.snapshot(durable)

    assert {:ok, transient} =
             Jido.start_agent(instance, Counter, id: "transient", persistence: false)

    assert :ok = Jido.AgentServer.await_ready(transient)
    assert {:ok, address} = Jido.agent_address(instance, "transient")
    assert {:ok, ^transient} = Jido.resolve_agent(instance, address)

    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed, durability: :memory}} =
             Jido.call(instance, address, signal(3))

    assert %{persistence_revision: nil, agent: %{state: %{count: 3}}} =
             Jido.AgentServer.snapshot(transient)

    assert :ok = Jido.stop_agent(instance, transient)
    assert {:error, :not_found} = Jido.Persistence.load_agent(instance, Counter, "transient")

    assert {:ok, restarted} =
             Jido.start_agent(instance, Counter, id: "transient", persistence: false)

    assert :ok = Jido.AgentServer.await_ready(restarted)

    assert %{persistence_revision: nil, agent: %{state: %{count: 0}}} =
             Jido.AgentServer.snapshot(restarted)
  end

  @tag obligation: "jido.instance.I5"
  test "an externally supervised Agent can opt out of checkpoints" do
    instance = unique_instance("supervised-persistence-opt-out")
    start_durable_instance!(instance, unique_namespace("supervised-persistence-opt-out"))
    agent = Counter.instantiate!(id: "transient")

    start_supervised!({Jido.AgentServer, agent: agent, jido: instance, persistence: false})

    assert {:ok, address} = Jido.agent_address(instance, agent.id)
    assert server = Jido.whereis_agent(instance, agent.id)
    assert :ok = Jido.AgentServer.await_ready(server)
    assert {:ok, ^server} = Jido.resolve_agent(instance, address)
    assert %{persistence_revision: nil} = Jido.AgentServer.snapshot(server)
  end

  @tag obligation: "jido.instance.I5"
  test "checkpoint opt-out rejects restore mode" do
    instance = unique_instance("restore-persistence-opt-out")
    start_durable_instance!(instance, unique_namespace("restore-persistence-opt-out"))

    assert {:error, %Error.ValidationError{message: "invalid persistence_mode"}} =
             Jido.start_agent(instance, Counter,
               id: "transient",
               persistence: false,
               persistence_mode: :restore
             )

    assert {:ok, address} = Jido.agent_address(instance, "transient")
    assert {:error, :not_found} = Jido.resolve_agent(instance, address)
  end

  @tag obligation: "jido.instance.I9"
  test "strict activation does not create a missing durable Agent" do
    namespace = unique_namespace("strict-activation")
    instance = unique_instance("strict-activation")
    store = persistence("strict_activation")
    start_durable_instance!(instance, namespace, persistence: store)
    address = Address.new!(namespace: namespace, id: "missing")

    outcome =
      case Jido.activate_agent(instance, address) do
        {:ok, server} -> Jido.AgentServer.await_ready(server)
        {:error, reason} -> {:error, reason}
      end

    assert outcome == {:error, :not_found}

    assert {:error, :not_found} =
             Jido.Persistence.load_agent(store, Counter, address.id, namespace: namespace)
  end

  @tag obligation: "jido.instance.I6"
  test "Address creation rejects conflicting identity options before writing an Agent" do
    instance = unique_instance("address-options")
    start_durable_instance!(instance, unique_namespace("address-options"))
    {:ok, address} = Jido.agent_address(instance, "counter", partition: "west")

    for {key, value} <- [id: "other", partition: "east"] do
      assert {:error, %{details: %{key: ^key, value: ^value}}} =
               Jido.create_agent(instance, address, Counter, [{key, value}])
    end

    for {operation, opts, duplicate} <- [
          {:build, [partition: "west", partition: "east"], :partition},
          {:start, [id: address.id, id: "other"], :id}
        ] do
      result =
        case operation do
          :build -> Jido.agent_address(instance, "counter", opts)
          :start -> Jido.create_agent(instance, address, Counter, opts)
        end

      assert {:error, %Error.ValidationError{} = error} = result
      assert Error.code(error) == :jido_instance_invalid_config
      assert error.details.keys == [duplicate]
    end

    for opts <- [:invalid, [:invalid], %{id: "counter"}] do
      assert {:error, %{message: "Agent Address options must be a keyword list"}} =
               Jido.agent_address(instance, "counter", opts)

      assert {:error, %{message: "Agent Address create options must be a keyword list"}} =
               Jido.create_agent(instance, address, Counter, opts)

      assert {:error, %{message: "Agent Address delete options must be a unique keyword list"}} =
               Jido.delete_agent(instance, address, opts)
    end

    assert Jido.resident_agent_count(instance) == 0

    assert {:ok, ^address} =
             Jido.create_agent(instance, address, Counter, id: address.id, partition: address.partition)

    assert {:ok, server} = Jido.activate_agent(instance, address)
    assert :ok = Jido.AgentServer.await_ready(server)

    assert Jido.resolve_agent(instance, address) == {:ok, server}
    assert {:error, :agent_running} = Jido.delete_agent(instance, address)
    assert Jido.AgentServer.snapshot(server).agent.state == %{count: 0}
  end

  @tag obligation: ["jido.instance.I7", "jido.instance.I11"]
  test "a stopped activation does not block immediate Address replacement before Registry cleanup" do
    namespace = unique_namespace("address-stop-replace")
    instance = unique_instance("address-stop-replace")
    start_durable_instance!(instance, namespace)
    {:ok, address} = Jido.agent_address(instance, "counter")

    original = Counter.definition()
    replacement = %{original | description: "Updated after stop"}
    server = create_and_activate(instance, address, original)
    assert {:ok, _result} = Jido.call(instance, address, signal(3))

    registry = Jido.Instance.Names.registry(instance)
    key = Jido.AgentServer.RegistrationGuard.registry_key(address.id, address.partition)
    [{root, {:activation, _activation_id}}] = registration = Registry.lookup(registry, key)
    [{_id, partition, :worker, _modules}] = Supervisor.which_children(registry)

    # Delay delivery of the Registry's cleanup without delaying activation shutdown.
    assert :ok = :sys.suspend(partition)

    try do
      assert :ok = Jido.stop_agent(instance, server)
      refute Process.alive?(root)
      assert Registry.lookup(registry, key) == registration

      assert {:ok, ^address} =
               Jido.replace_agent(instance, address, replacement,
                 expected: original,
                 state_policy: :preserve
               )

      assert Jido.resolve_agent(instance, address) == {:error, :not_found}
    after
      :sys.resume(partition)
    end

    assert {:ok, restored} = Jido.activate_agent(instance, address)

    assert %Jido.AgentServer.Snapshot{agent: %{description: "Updated after stop", state: %{count: 3}}} =
             Jido.AgentServer.snapshot(restored)
  end

  @tag obligation: "jido.instance.I11"
  test "inactive Address replacement preserves or resets state without creating identity" do
    namespace = unique_namespace("address-replace")
    instance = unique_instance("address-replace")
    start_durable_instance!(instance, namespace)
    {:ok, address} = Jido.agent_address(instance, "counter")

    original = %{Counter.definition() | initial_state: %{count: 2}}
    preserved = %{original | description: "Preserved definition", initial_state: %{count: 10}}
    reset = %{preserved | description: "Reset definition", initial_state: %{count: 20}}

    server = create_and_activate(instance, address, original)
    assert {:ok, _result} = Jido.call(instance, address, signal(3))
    assert :ok = Jido.stop_agent(instance, server)

    assert {:ok, ^address} =
             Jido.replace_agent(instance, address, preserved,
               expected: original,
               state_policy: :preserve
             )

    assert {:ok, server} = Jido.activate_agent(instance, address)

    assert %Jido.AgentServer.Snapshot{
             agent: %{description: "Preserved definition", state: %{count: 5}},
             agent_revision: 2,
             persistence_revision: 3
           } = Jido.AgentServer.snapshot(server)

    assert {:error, :agent_running} =
             Jido.replace_agent(instance, address, reset,
               expected: preserved,
               state_policy: :reset
             )

    assert :ok = Jido.stop_agent(instance, server)

    assert {:error, {:agent_definition_conflict, "counter"}} =
             Jido.replace_agent(instance, address, reset,
               expected: original,
               state_policy: :reset
             )

    assert {:ok, ^address} =
             Jido.replace_agent(instance, address, reset,
               expected: preserved,
               state_policy: :reset
             )

    assert {:ok, ^address} =
             Jido.replace_agent(instance, address, reset,
               expected: preserved,
               state_policy: :reset
             )

    assert {:ok, reset_server} = Jido.activate_agent(instance, address)

    assert %Jido.AgentServer.Snapshot{
             agent: %{description: "Reset definition", state: %{count: 20}},
             agent_revision: 3,
             persistence_revision: 4
           } = Jido.AgentServer.snapshot(reset_server)

    {:ok, missing} = Jido.agent_address(instance, "missing")
    assert {:error, :not_found} = Jido.replace_agent(instance, missing, reset, expected: preserved)

    assert :ok = Jido.stop_agent(instance, reset_server)
    instantiated = Counter.instantiate!(id: "counter")

    for {opts, detail} <- [
          {[state_policy: :reset], %{expected: :required}},
          {[expected: instantiated], %{expected: instantiated}},
          {[expected: reset, state_policy: :merge], %{state_policy: :merge}},
          {[expected: reset, retries: 3], %{code: :jido_instance_invalid_config, keys: [:retries]}}
        ] do
      assert {:error, %Error.ValidationError{details: details}} = Jido.replace_agent(instance, address, reset, opts)
      assert Map.delete(details, :operation) == detail
      assert details.operation == :replace_agent
    end

    assert {:ok, unchanged} = Jido.activate_agent(instance, address)
    assert %{agent: %{description: "Reset definition"}, agent_revision: 3} = Jido.AgentServer.snapshot(unchanged)
  end

  @tag obligation: "jido.instance.I8"
  test "Address controls preserve AgentServer results across passivation" do
    instance = unique_instance("address-controls")
    start_durable_instance!(instance, unique_namespace("address-controls"))
    {:ok, address} = Jido.agent_address(instance, "counter")
    server = create_and_activate(instance, address, Counter)

    assert Jido.cancel_turn(instance, address, "absent") ==
             Jido.AgentServer.cancel_turn(server, "absent")

    assert Jido.status(instance, address) == Jido.AgentServer.status(server)
    assert {:error, %Error.ValidationError{}} = Jido.cancel_turn(instance, address, "absent", -1)

    assert {:ok, %Jido.AgentServer.Snapshot{}} = Jido.AgentServer.stop(server)
    eventually(fn -> Jido.status(instance, address).residency == :passivated end)
    assert Jido.cancel_turn(instance, address, "absent") == {:error, :not_running}
  end

  @tag obligation: "jido.instance.I8"
  test "activation stop forwards the reason" do
    instance = unique_instance("address-stop")
    start_durable_instance!(instance, unique_namespace("address-stop"))

    {:ok, reason_address} = Jido.agent_address(instance, "reason")
    reason_server = create_and_activate(instance, reason_address, Counter)
    reason_monitor = Process.monitor(reason_server)

    assert {:ok, %Jido.AgentServer.Snapshot{}} =
             Jido.AgentServer.stop(reason_server, :contract_stop)

    assert_receive {:DOWN, ^reason_monitor, :process, ^reason_server, {:shutdown, :contract_stop}}
  end

  defp signal(by) do
    Signal.new!("counter.add", %{by: by}, source: "/instance-address-test")
  end

  defp start_durable_instance!(instance, namespace, opts \\ []) do
    config =
      Keyword.merge(
        [name: instance, namespace: namespace, persistence: persistence("instance")],
        opts
      )

    start_supervised!({Jido, config}, id: instance)
  end

  defp create_and_activate(instance, address, agent, opts \\ []) do
    assert {:ok, ^address} = Jido.create_agent(instance, address, agent, opts)
    assert {:ok, server} = Jido.activate_agent(instance, address)
    assert :ok = Jido.AgentServer.await_ready(server)
    server
  end

  defp persistence(label) do
    table = String.to_atom("instance_ref_#{label}_#{System.unique_integer([:positive])}")
    {Jido.Persistence.ETS, table: table}
  end

  defp unique_instance(label) do
    String.to_atom("jido_instance_ref_#{label}_#{System.unique_integer([:positive])}")
  end

  defp unique_namespace(label) do
    "jido/test/#{label}/#{System.unique_integer([:positive])}"
  end
end

defmodule Jido.Agent.AddressContractTest do
  use Covenant.Case, component: "jido.agent_reference", async: true

  alias Jido.Agent.Address
  alias Jido.Error
  alias Jido.Error.ValidationError

  @tag obligation: "jido.agent_reference.I1"
  test "schema, constructors, and validation preserve exact identity without runtime fields" do
    assert {:ok, Address} = Jido.Joi.Schema.struct_module(Address.schema())

    attrs = %{namespace: " Shop/Primary ", partition: "West/01", id: "Order-A"}
    assert {:ok, %Address{} = address} = Address.new(attrs)
    assert {:ok, ^address} = Address.new(Map.to_list(attrs))
    assert {:ok, ^address} = Address.new(address)
    assert {:ok, ^address} = Address.validate(address)
    assert Address.new!(attrs) == address

    assert Map.from_struct(address) == %{
             namespace: " Shop/Primary ",
             partition: "West/01",
             id: "Order-A"
           }

    assert address |> Map.from_struct() |> Map.keys() |> Enum.sort() == [:id, :namespace, :partition]

    assert {:ok, %Address{namespace: "shop", partition: nil, id: "order-123"}} =
             Address.new(namespace: "shop", id: "order-123")

    refute address == Address.new!(namespace: "shop/primary", partition: "West/01", id: "Order-A")
    refute address == Address.new!(namespace: " Shop/Primary ", partition: "west/01", id: "Order-A")
    refute address == Address.new!(namespace: " Shop/Primary ", partition: "West/01", id: "order-a")
  end

  @tag obligation: "jido.agent_reference.I1"
  test "construction, scoped options, namespace checks, and operation options reject invalid inputs" do
    for invalid <- [
          %{},
          %{namespace: "", id: "order-123"},
          %{namespace: "shop", id: ""},
          %{namespace: "shop", partition: "", id: "order-123"},
          %{namespace: "shop", id: "order-123", extra: true},
          %{"namespace" => "shop", "id" => "order-123"},
          [{"namespace", "shop"}],
          :invalid
        ] do
      assert {:error, %ValidationError{kind: :input, subject: Address}} = Address.new(invalid)
    end

    assert {:error, %ValidationError{} = new_error} = Address.new(namespace: "", id: "order-123")
    raised_new = assert_raise ValidationError, fn -> Address.new!(namespace: "", id: "order-123") end

    assert Map.take(raised_new, [:message, :kind, :subject, :details, :class]) ==
             Map.take(new_error, [:message, :kind, :subject, :details, :class])

    address = Address.new!(namespace: "shop", partition: "west", id: "order-123")
    assert {:error, %ValidationError{}} = Address.validate(%{address | namespace: ""})
    assert {:error, %ValidationError{}} = Address.validate(%{address | partition: ""})
    assert {:error, %ValidationError{}} = Address.validate(%{address | id: ""})
    assert {:error, %ValidationError{}} = Address.validate(:invalid)

    assert {:ok, ^address} = Address.new_scoped("shop", "order-123", partition: "west")
    assert {:error, %ValidationError{} = id_err} = Address.new_scoped("shop", 123, [])
    assert Error.code(id_err) == :jido_instance_invalid_config
    assert {:error, %ValidationError{} = key_err} = Address.new_scoped("shop", "order-123", unknown: true)
    assert Error.code(key_err) == :jido_instance_invalid_config

    assert {:error, %ValidationError{} = dup_err} =
             Address.new_scoped("shop", "order-123", partition: "west", partition: "east")

    assert Error.code(dup_err) == :jido_instance_invalid_config

    assert {:ok, ^address} = Address.validate_namespace(address, "shop")
    assert {:error, %ValidationError{} = ns_err} = Address.validate_namespace(address, "other")
    assert Error.code(ns_err) == :jido_namespace_mismatch

    assert {:ok, opts} = Address.operation_options(address, [timeout: 5_000], "Agent Address options")
    assert Keyword.get(opts, :id) == "order-123"
    assert Keyword.get(opts, :partition) == "west"

    assert {:error, %ValidationError{details: %{key: :id, value: "other"}}} =
             Address.operation_options(address, [id: "other"], "Agent Address options")

    assert {:error, %ValidationError{details: %{key: :partition, value: "east"}}} =
             Address.operation_options(address, [partition: "east"], "Agent Address options")
  end

  @tag obligation: "jido.agent_reference.I2"
  test "version-1 map encoding and decoding round-trip losslessly and reject malformed maps" do
    for partition <- [nil, "west"] do
      address = Address.new!(namespace: "shop/primary", partition: partition, id: "order-123")

      encoded = %{
        "version" => 1,
        "namespace" => "shop/primary",
        "partition" => partition,
        "id" => "order-123"
      }

      assert {:ok, ^encoded} = Address.to_map(address)
      assert Address.to_map!(address) == encoded
      assert {:ok, ^address} = Address.from_map(encoded)
      assert Address.from_map!(encoded) == address
    end

    address = Address.new!(namespace: "shop", id: "order-123")
    assert {:error, %ValidationError{}} = Address.to_map(%{address | id: ""})
    assert {:error, %ValidationError{}} = Address.to_map(:invalid)
    assert_raise ValidationError, fn -> Address.to_map!(%{address | id: ""}) end

    valid = %{"version" => 1, "namespace" => "shop", "partition" => nil, "id" => "order-123"}

    for invalid <- [
          Map.delete(valid, "version"),
          Map.delete(valid, "namespace"),
          Map.delete(valid, "partition"),
          Map.delete(valid, "id"),
          Map.put(valid, "version", 2),
          Map.put(valid, "extra", true),
          Map.put(valid, "partition", ""),
          %{version: 1, namespace: "shop", partition: nil, id: "order-123"},
          :invalid
        ] do
      assert {:error, %ValidationError{kind: :input, subject: Address}} = Address.from_map(invalid)
    end

    invalid_map = Map.put(valid, "version", 2)
    assert {:error, %ValidationError{} = map_error} = Address.from_map(invalid_map)
    raised_map = assert_raise ValidationError, fn -> Address.from_map!(invalid_map) end

    assert Map.take(raised_map, [:message, :kind, :subject, :details, :class]) ==
             Map.take(map_error, [:message, :kind, :subject, :details, :class])
  end
end
