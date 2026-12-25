defmodule Jido.Plugin.BlackboardTest do
  use Jido.Test.Case, async: true
  use Covenant.Case, component: "jido.plugin.blackboard", async: true

  alias Jido.{Agent, AgentServer, Blackboard}
  alias Jido.Persistence.ETS
  alias Jido.Plugin.Blackboard.{Client, Server}
  alias Jido.Test.AgentServer.Assertions

  defmodule Owner do
    use Jido.Agent,
      name: "blackboard_owner",
      plugins: [{Server, %{name: "inventory", initial: %{"old" => 1}}}]
  end

  defmodule DurableOwner do
    use Jido.Agent,
      name: "durable_blackboard_owner",
      plugins: [{Server, %{name: "inventory", initial: %{"old" => 1}, persistence: :inherit}}]
  end

  defmodule IndeterminateStore do
    @behaviour Jido.Persistence.Store

    @impl true
    defdelegate validate_options(opts), to: ETS
    @impl true
    defdelegate get(key, opts), to: ETS
    @impl true
    defdelegate delete(key, opts), to: ETS

    @impl true
    def compare_and_swap("jido:blackboard:v1:" <> _suffix = key, expected, value, opts) do
      case Jido.Persistence.Codec.Term.decode(value, []) do
        {:ok, {1, _generation, version, _values}} when version > 0 ->
          with :ok <- ETS.compare_and_swap(key, expected, value, opts), do: {:error, :indeterminate}

        _other ->
          ETS.compare_and_swap(key, expected, value, opts)
      end
    end

    def compare_and_swap(key, expected, value, opts), do: ETS.compare_and_swap(key, expected, value, opts)
  end

  defmodule Probe do
    alias Jido.Joi
    alias Jido.Plugin.Blackboard.Client.Patch

    use Jido.Agent,
      name: "blackboard_client_probe",
      plugins: [{Client, %{name: "inventory", read_on: ["probe.read"], timeout: 200}}]

    state do
      schema Joi.object(%{
               snapshot: Joi.map() |> Joi.default(%{}),
               result: Joi.map() |> Joi.default(%{}),
               request_id: Joi.string() |> Joi.nullable() |> Joi.default(nil)
             })
    end

    routes do
      signal_source "/blackboard/probe"

      route "probe.read", as: :read do
        action params, schema: Joi.object(%{snapshot: Joi.map() |> Joi.default(%{})}), context: context do
          snapshot =
            case context.plugin_inputs[Client] do
              %{runtime: snapshot} when not is_nil(snapshot) -> snapshot
              _no_live_input -> params.snapshot
            end

          {:ok, %{context.agent_state | snapshot: snapshot}}
        end
      end

      route "probe.patch", as: :patch do
        action %{revision: revision, request_id: request_id, put: put, delete: delete},
          schema:
            Joi.object(%{
              revision: Joi.string(),
              request_id: Joi.string(),
              put: Joi.map(),
              delete: Joi.list(Joi.string())
            }),
          context: context do
          {:ok, %{context.agent_state | request_id: request_id},
           [%Patch{request_id: request_id, revision: revision, put: put, delete: delete}]}
        end
      end

      route "jido.blackboard.patch.result" do
        action _params, schema: Joi.map(), context: context do
          {:ok, %{context.agent_state | result: context.signal.data}}
        end
      end
    end
  end

  @tag obligation: "jido.plugin.blackboard.I1"
  test "the name is unique within an instance and released when the owner stops", %{jido: jido} do
    other = :"blackboard_test_#{System.unique_integer([:positive])}"
    start_supervised!({Jido, name: other, namespace: unique_id("blackboard-ns")})
    assert {:ok, owner} = Assertions.start_agent(jido, Owner)
    assert {:ok, _other_owner} = Assertions.start_agent(other, Owner)
    assert {:error, _reason} = Assertions.start_agent(jido, Owner)

    assert {:ok, %{revision: revision}} = Blackboard.read(jido, "inventory")
    assert {:ok, %{values: %{"old" => 1}}} = Blackboard.read(other, "inventory")

    assert :ok = Jido.stop_agent(jido, owner)
    assert {:error, :unavailable} = Blackboard.read(jido, "inventory")

    assert {:ok, _replacement} = Assertions.start_agent(jido, Owner)
    assert {:error, :conflict} = Blackboard.patch(jido, "inventory", revision, %{"old" => 2})
    assert {:ok, %{values: %{"old" => 1}}} = Blackboard.read(jido, "inventory")
  end

  @tag obligation: "jido.plugin.blackboard.I2"
  test "changes and removals apply together, with portable values and a fresh revision", %{jido: jido} do
    assert {:ok, _owner} = Assertions.start_agent(jido, Owner)
    assert {:ok, %{revision: revision, values: %{"old" => 1}} = original} = Blackboard.read(jido, "inventory")

    assert {:error, :invalid_request} =
             Blackboard.patch(jido, "inventory", revision, %{"new" => [%{"pid" => self()}]})

    assert {:error, :invalid_request} = Blackboard.patch(jido, "inventory", revision, %{new: 2})
    assert {:error, :invalid_request} = Blackboard.patch(jido, "inventory", revision, %{"old" => 2}, ["old"])
    assert {:error, :invalid_request} = Blackboard.patch(jido, "inventory", revision, %{}, ["old" | :invalid])
    assert {:error, :invalid_request} = Blackboard.patch(jido, "inventory", revision, %{"old" => 2}, [], 4_294_967_296)
    assert {:ok, ^original} = Blackboard.read(jido, "inventory")

    assert {:ok, %{values: %{"new" => 2}, revision: next} = changed} =
             Blackboard.patch(jido, "inventory", revision, %{"new" => 2}, ["old"])

    refute next == revision
    assert {:error, :conflict} = Blackboard.patch(jido, "inventory", revision, %{"old" => 3}, ["new"])
    assert {:ok, ^changed} = Blackboard.read(jido, "inventory")
  end

  @tag obligation: "jido.plugin.blackboard.I3"
  test "selected live reads fail when the board is absent and pure turns use explicit data", %{jido: jido} do
    assert {:ok, probe} = Assertions.start_agent(jido, Probe)
    assert {:ok, %{status: :failed}} = AgentServer.call(probe, Probe.read_signal!(%{}))
    assert AgentServer.snapshot(probe).agent.state.snapshot == %{}

    read = Probe.read_signal!(%{snapshot: %{values: %{"old" => 7}, revision: "explicit"}})
    agent = Agent.instantiate!(Probe.definition(), id: unique_id("pure"))
    assert {:ok, pure, []} = Agent.cmd(agent, read)
    assert pure.state.snapshot == %{values: %{"old" => 7}, revision: "explicit"}

    assert {:ok, %{status: :committed}} = AgentServer.call(probe, patch_signal("absent", "missing"))

    assert_eventually(
      AgentServer.snapshot(probe).agent.state.result == %{
        "board" => "inventory",
        "request_id" => "missing",
        "status" => "unavailable"
      }
    )

    assert {:ok, _owner} = Assertions.start_agent(jido, Owner)
    assert {:ok, %{status: :committed}} = AgentServer.call(probe, Probe.read_signal!(%{}))
    assert %{values: %{"old" => 1}} = AgentServer.snapshot(probe).agent.state.snapshot
  end

  @tag obligation: "jido.plugin.blackboard.I4"
  test "invalid Directives cannot patch and a committed timeout can have applied a write", %{jido: jido} do
    assert {:ok, owner} = Assertions.start_agent(jido, Owner)
    assert {:ok, probe} = Assertions.start_agent(jido, Probe)
    assert {:ok, %{revision: revision} = original} = Blackboard.read(jido, "inventory")

    invalid = Probe.patch_signal!(%{revision: revision, request_id: "invalid", put: %{"old" => 2}, delete: ["old"]})
    assert {:ok, %{status: :failed}} = AgentServer.call(probe, invalid)
    assert AgentServer.snapshot(probe).agent.state.request_id == nil
    assert {:ok, ^original} = Blackboard.read(jido, "inventory")

    %{pid: board} = Assertions.plugin(owner, Server)
    :ok = :sys.suspend(board)

    try do
      assert {:ok, %{status: :committed}} = AgentServer.call(probe, patch_signal(revision, "timeout"))
      assert AgentServer.snapshot(probe).agent.state.request_id == "timeout"

      assert_eventually(
        AgentServer.snapshot(probe).agent.state.result == %{
          "board" => "inventory",
          "request_id" => "timeout",
          "status" => "timeout"
        }
      )
    after
      :ok = :sys.resume(board)
    end

    assert {:ok, %{status: :committed}} = AgentServer.call(probe, Probe.read_signal!(%{}))
    assert %{values: %{"old" => 2}} = AgentServer.snapshot(probe).agent.state.snapshot

    assert {:ok, %{status: :committed}} = AgentServer.call(probe, patch_signal(revision, "stale"))
    assert_eventually(AgentServer.snapshot(probe).agent.state.result["status"] == "conflict")
    assert AgentServer.snapshot(probe).agent.state.result["request_id"] == "stale"
  end

  @tag obligation: "jido.plugin.blackboard.I5"
  test "a saved board keeps its identity on reopen and explicit deletion retires it" do
    instance = start_persistent_instance(__MODULE__.Durable, ETS)

    assert {:ok, address} = Jido.agent_address(instance, "board")
    assert {:ok, address} = Jido.create_agent(instance, address, DurableOwner)
    assert {:ok, owner} = Jido.activate_agent(instance, address)
    assert {:error, :running} = Blackboard.delete(instance, address, "inventory")
    assert {:ok, %{revision: initial}} = Blackboard.read(instance, "inventory")
    assert {:ok, %{revision: written}} = Blackboard.patch(instance, "inventory", initial, %{"old" => 12})
    assert :ok = Jido.stop_agent(instance, owner)
    assert {:error, :unavailable} = Blackboard.read(instance, "inventory")

    assert {:ok, reopened} = Jido.activate_agent(instance, address)
    assert {:ok, %{values: %{"old" => 12}}} = Blackboard.read(instance, "inventory")
    assert {:error, :conflict} = Blackboard.patch(instance, "inventory", written, %{"old" => 13})
    assert :ok = Jido.stop_agent(instance, reopened)

    assert :ok = Blackboard.delete(instance, address, "inventory")
    assert :ok = Blackboard.delete(instance, address, "inventory")
    assert {:error, _reason} = Jido.activate_agent(instance, address)
    assert {:error, :unavailable} = Blackboard.read(instance, "inventory")

    assert {:ok, _replacement} = Assertions.start_agent(instance, DurableOwner)
    assert {:ok, %{values: %{"old" => 1}}} = Blackboard.read(instance, "inventory")
  end

  @tag obligation: ["jido.plugin.blackboard.I1", "jido.plugin.blackboard.I5"]
  test "Registry replacement cannot retire a live board or disrupt another Instance", c do
    instance = start_persistent_instance(__MODULE__.Recovering, ETS)
    assert {:ok, address} = Jido.agent_address(instance, "board")
    assert {:ok, _other_owner} = Assertions.start_agent(c.jido, Owner)
    assert {:ok, other_snapshot} = Blackboard.read(c.jido, "inventory")

    # Keep this test board independent of the Agent activation's Registry recovery.
    init = %Jido.Plugin.Init{
      agent_server: self(),
      agent_id: "board",
      module: Server,
      jido: instance,
      options: [name: "inventory", persistence: :inherit]
    }

    board = start_supervised!({Blackboard.Server, init})

    # Model a board that is still alive after losing its Registry entry.
    :sys.replace_state(board, fn state ->
      Process.flag(:trap_exit, true)
      state
    end)

    registry = Jido.Instance.Names.registry(instance)
    store = Jido.Instance.Names.runtime_store(instance)
    assert :ok = Supervisor.terminate_child(instance, store)
    assert {:ok, _pid} = Supervisor.restart_child(instance, store)

    bus = Jido.Signal.Bus
    bus_opts = [name: "inventory", jido: :blackboard, registry: registry]
    assert {:error, :not_found} = bus.whereis("inventory", bus_opts)
    bus_pid = start_supervised!({bus, bus_opts})
    assert {:ok, ^bus_pid} = bus.whereis("inventory", bus_opts)
    assert :ok = stop_supervised(bus.child_spec(bus_opts).id)

    assert :ok = Supervisor.terminate_child(instance, registry)
    assert {:error, :unavailable} = Blackboard.delete(instance, address, "inventory")
    assert {:ok, _pid} = Supervisor.restart_child(instance, registry)
    assert Process.alive?(board)
    assert {:error, :running} = Blackboard.delete(instance, address, "inventory")
    assert {:ok, ^other_snapshot} = Blackboard.read(c.jido, "inventory")

    :ok = stop_supervised(Blackboard.Server)
    assert :ok = Blackboard.claim(instance, "inventory", :retiring)

    try do
      assert {:error, :unavailable} =
               Task.await(Task.async(fn -> Blackboard.delete(instance, address, "inventory") end))
    after
      Jido.Instance.RuntimeStore.release(instance, {:blackboard, "inventory"})
    end

    assert :ok = Blackboard.delete(instance, address, "inventory")
  end

  @tag obligation: "jido.plugin.blackboard.I6"
  test "a client sees an indeterminate write and the next read loads the committed snapshot" do
    instance = start_persistent_instance(__MODULE__.FaultStore, IndeterminateStore)
    assert {:ok, _owner} = Assertions.start_agent(instance, DurableOwner)
    assert {:ok, probe} = Assertions.start_agent(instance, Probe)
    assert {:ok, %{revision: revision}} = Blackboard.read(instance, "inventory")

    assert {:ok, %{status: :committed}} = AgentServer.call(probe, patch_signal(revision, "indeterminate"))

    assert_eventually(
      AgentServer.snapshot(probe).agent.state.result == %{
        "board" => "inventory",
        "request_id" => "indeterminate",
        "status" => "indeterminate"
      }
    )

    assert {:ok, %{values: %{"old" => 2}} = committed} = Blackboard.read(instance, "inventory")
    assert {:error, :conflict} = Blackboard.patch(instance, "inventory", revision, %{"old" => 3})
    assert {:ok, ^committed} = Blackboard.read(instance, "inventory")
  end

  @tag obligation: "jido.plugin.blackboard.I2"
  test "a local node target reaches the board and malformed requests are rejected", %{jido: jido} do
    assert {:ok, _owner} = Assertions.start_agent(jido, Owner)
    assert {:ok, %{revision: revision} = original} = Blackboard.read({node(), jido}, "inventory")

    assert {:ok, %{values: %{"old" => 1, "new" => 2}} = changed} =
             Blackboard.patch({node(), jido}, "inventory", revision, %{"new" => 2})

    for {revision, put, delete} <- [
          {"", %{"new" => 3}, []},
          {:revision, %{"new" => 3}, []},
          {changed.revision, [{"new", 3}], []},
          {changed.revision, %{"new" => 3}, :old}
        ] do
      assert {:error, :invalid_request} = Blackboard.patch(jido, "inventory", revision, put, delete)
    end

    assert {:error, :invalid_request} = Blackboard.validate_changes(%{"a" => 1}, %{"b" => true})
    assert :ok = Blackboard.validate_changes(%{"a" => 1}, ["b"])

    for target <- [nil, "instance", {nil, jido}, {node(), nil}, {node(), jido, :extra}] do
      assert {:error, :invalid_request} = Blackboard.read(target, "inventory")
    end

    assert {:error, :invalid_request} = Blackboard.read(jido, "")
    assert {:error, :invalid_request} = Blackboard.read(jido, "inventory", 0)
    refute original == changed
    assert {:ok, ^changed} = Blackboard.read(jido, "inventory")
  end

  @tag obligation: "jido.plugin.blackboard.I1"
  test "an instance without a Registry is unavailable" do
    assert {:error, :unavailable} =
             Blackboard.read(:"jido_missing_instance_#{System.unique_integer([:positive])}", "inventory")
  end

  @tag obligation: "jido.plugin.blackboard.I2"
  test "an unreachable owner node is unavailable for reads and indeterminate for patches", %{jido: jido} do
    target = {:"blackboard-missing@127.0.0.1", jido}

    assert {:error, :unavailable} = Blackboard.read(target, "inventory", 100)
    assert {:error, :indeterminate} = Blackboard.patch(target, "inventory", "revision", %{"new" => 1}, [], 100)
    assert {:error, :invalid_request} = Blackboard.patch(target, "inventory", "revision", %{new: 1}, [], 100)
  end

  @tag obligation: "jido.plugin.blackboard.I5"
  test "deletion rejects invalid arguments, stopped instances, and foreign addresses", %{jido: jido} do
    assert {:ok, address} = Jido.agent_address(jido, "board")

    assert {:error, :invalid_request} = Blackboard.delete(nil, address, "inventory")
    assert {:error, :invalid_request} = Blackboard.delete(jido, %{id: "board"}, "inventory")
    assert {:error, :invalid_request} = Blackboard.delete(jido, address, "")

    assert {:error, :invalid_request} =
             Blackboard.delete(:"jido_stopped_#{System.unique_integer([:positive])}", address, "inventory")

    other = :"blackboard_delete_#{System.unique_integer([:positive])}"
    start_supervised!({Jido, name: other, namespace: unique_id("blackboard-other")})
    assert {:ok, foreign} = Jido.agent_address(other, "board")
    assert {:error, :invalid_request} = Blackboard.delete(jido, foreign, "inventory")

    assert {:error, :unavailable} = Blackboard.delete(jido, address, "inventory")
  end

  defp start_persistent_instance(name, adapter) do
    start_supervised!({Jido, name: name, namespace: unique_id("board"), persistence: adapter})
    name
  end

  defp patch_signal(revision, request_id) do
    Probe.patch_signal!(%{revision: revision, request_id: request_id, put: %{"old" => 2}, delete: []})
  end
end
