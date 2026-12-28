defmodule Jido.BehaviorTree.AgentTest do
  use ExUnit.Case, async: true

  alias Jido.BehaviorTree.{Agent, Blackboard, Tree}
  alias Jido.BehaviorTree.Nodes.{Action, SetBlackboard}
  alias Jido.BehaviorTree.Test.Nodes.{FailureNode, RunningNode, SimpleNode}
  alias Jido.Joi

  defmodule RuntimeStateAction do
    use Jido.Action,
      name: "runtime_state_action",
      description: "Mutates Jido agent state and emits a directive"

    @impl true
    def run(_params, _context) do
      signal = Jido.Signal.new!("jido.bt.test", %{ok: true}, source: "/bt/test")

      {:ok, %{status: :effect_applied}, [Jido.Agent.Directive.emit(signal)]}
    end
  end

  defmodule RuntimeContextAgent do
    use Jido.Agent, name: "bt_runtime_context_agent"

    state do
      schema Joi.object(%{status: Joi.atom() |> Joi.default(:idle)})
    end
  end

  describe "Agent.start_link/1" do
    test "starts idle in manual mode and ignores unsolicited ticks" do
      agent = start_supervised!({Agent, tree: Tree.new(SimpleNode.new("test"))})
      assert is_pid(agent)
      assert Process.alive?(agent)
      assert Agent.mode(agent) == :manual
      assert Agent.jido_agent(agent) == nil
      assert Agent.directives(agent) == []
      assert Agent.status(agent) == :idle

      send(agent, :tick)
      assert Agent.status(agent) == :idle
      assert Agent.tick(agent) == :success
      assert Agent.status(agent) == :success
    end

    test "auto mode ticks repeatedly without manual input" do
      tree = Tree.new(RunningNode.new(2))
      agent = start_supervised!({Agent, tree: tree, mode: :auto, interval: 5})
      assert Agent.mode(agent) == :auto
      Jido.Test.Eventually.eventually(fn -> Agent.status(agent) == :success end)
    end

    test "returns validation error when :tree is missing" do
      assert {:error, %Jido.BehaviorTree.Error.BehaviorTreeError{} = error} = Agent.start_link([])
      assert error.class == :invalid
      assert error.message =~ "Missing required :tree option"
    end

    test "returns validation error for invalid mode" do
      tree = Tree.new(SimpleNode.new("test"))

      assert {:error, %Jido.BehaviorTree.Error.BehaviorTreeError{} = error} =
               Agent.start_link(tree: tree, mode: :invalid)

      assert error.class == :invalid
      assert error.details.mode == :invalid
    end

    test "returns validation error for invalid interval" do
      tree = Tree.new(SimpleNode.new("test"))

      assert {:error, %Jido.BehaviorTree.Error.BehaviorTreeError{} = error} =
               Agent.start_link(tree: tree, interval: -1)

      assert error.class == :invalid
      assert error.details.interval == -1
    end

    test "returns validation error for non-map blackboard" do
      tree = Tree.new(SimpleNode.new("test"))

      assert {:error, %Jido.BehaviorTree.Error.BehaviorTreeError{} = error} =
               Agent.start_link(tree: tree, blackboard: :not_a_map)

      assert error.class == :invalid
      assert error.details.blackboard == :not_a_map
    end

    test "returns validation error for non-agent jido_agent option" do
      tree = Tree.new(SimpleNode.new("test"))

      assert {:error, %Jido.BehaviorTree.Error.BehaviorTreeError{} = error} =
               Agent.start_link(tree: tree, jido_agent: :invalid)

      assert error.class == :invalid
      assert error.details.jido_agent == :invalid
    end
  end

  describe "Agent.tick/1" do
    test "keeps progress across ticks and resets it on halt" do
      agent = start_supervised!({Agent, tree: Tree.new(RunningNode.new(2))})
      assert Agent.tick(agent) == :running
      assert :ok = Agent.halt(agent)
      assert Agent.tick(agent) == :running
      assert Agent.tick(agent) == :success
    end

    test "executes the replacement root on the next tick" do
      agent = start_supervised!({Agent, tree: Tree.new(SimpleNode.new("old"))})
      assert Agent.tick(agent) == :success
      assert :ok = Agent.replace_root(agent, FailureNode.new("test failure"))
      assert Agent.tick(agent) == :failure
    end

    test "persists blackboard writes from SetBlackboard node" do
      tree = Tree.new(SetBlackboard.new(:status, :ready))
      {:ok, agent} = Agent.start_link(tree: tree)

      assert :success = Agent.tick(agent)
      assert :ready == Agent.get(agent, :status)

      GenServer.stop(agent)
    end

    test "merges Action results and captures directives when jido_agent is configured" do
      jido_agent = RuntimeContextAgent.instantiate!(id: "bt-runtime-test")
      tree = Tree.new(Action.new(RuntimeStateAction))

      {:ok, agent} = Agent.start_link(tree: tree, jido_agent: jido_agent)

      assert :success = Agent.tick(agent)

      updated_jido_agent = Agent.jido_agent(agent)
      assert %Jido.Agent{} = updated_jido_agent
      assert updated_jido_agent.state.status == :effect_applied
      assert Agent.get(agent, :last_result) == %{status: :effect_applied}

      directives = Agent.directives(agent)
      assert [_] = directives
      assert match?([%Jido.Agent.Directive.Emit{}], directives)

      GenServer.stop(agent)
    end
  end

  test "blackboard reads include initial data, defaults and later writes" do
    tree = Tree.new(SimpleNode.new("test"))
    agent = start_supervised!({Agent, tree: tree, blackboard: %{user_id: 123, status: "active"}})
    assert Blackboard.get(Agent.blackboard(agent), :user_id) == 123
    assert Agent.get(agent, :status) == "active"
    assert Agent.get(agent, :key, "default") == "default"
    assert :ok = Agent.put(agent, :key, "value")
    assert Agent.get(agent, :key) == "value"
    assert Blackboard.get(Agent.blackboard(agent), :key) == "value"
  end

  describe "Agent.set_mode/2" do
    test "switches between manual and auto mode" do
      agent = start_supervised!({Agent, tree: Tree.new(SimpleNode.new("test")), mode: :manual})
      assert Agent.mode(agent) == :manual
      assert :ok = Agent.set_mode(agent, :auto)
      assert Agent.mode(agent) == :auto
      assert :ok = Agent.set_mode(agent, :manual)
      assert Agent.mode(agent) == :manual
    end

    test "returns validation error for invalid mode and keeps existing mode" do
      tree = Tree.new(SimpleNode.new("test"))
      {:ok, agent} = Agent.start_link(tree: tree, mode: :manual)

      assert {:error, %Jido.BehaviorTree.Error.BehaviorTreeError{} = error} =
               Agent.set_mode(agent, :invalid)

      assert error.class == :invalid
      assert Agent.mode(agent) == :manual

      GenServer.stop(agent)
    end
  end

  describe "Agent termination" do
    test "properly cleans up on termination" do
      node = SimpleNode.new("test")
      tree = Tree.new(node)

      {:ok, agent} = Agent.start_link(tree: tree)

      monitor_ref = Process.monitor(agent)
      GenServer.stop(agent)
      assert_received {:DOWN, ^monitor_ref, :process, ^agent, :normal}
    end
  end
end
