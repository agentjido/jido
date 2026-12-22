defmodule Jido.AgentServer.StartupOptionsTest do
  use Jido.Test.Case, async: true

  alias Jido.AgentServer
  alias Jido.Error.ValidationError

  defmodule Counter do
    use Jido.Agent, name: "startup_options_counter"

    routes do
      route "counter.ping" do
        action _input, context: context do
          {:ok, context.agent_state}
        end
      end
    end
  end

  test "an activation child spec names each invalid startup option", c do
    agent = Counter.instantiate!(id: unique_id("startup"))
    runner = Jido.Instance.Names.exec_runner(c.jido)

    for {opts, message} <- [
          {[agent: agent, agent: agent], "startup option keys must be unique"},
          {[agent: agent, partition: "orders"], "partition requires a Jido instance"},
          {[agent: agent, jido: "jido"], "jido must name a running instance"},
          {[agent: agent, jido: __MODULE__.Missing], "invalid Jido instance, partition, or Runner ownership"},
          {[agent: agent, jido: c.jido, partition: ""], "invalid Jido instance, partition, or Runner ownership"},
          {[agent: agent, jido: c.jido, runner: :other_runner],
           "invalid Jido instance, partition, or Runner ownership"},
          {[agent: agent, runner: runner, retries: 3], "unknown startup options"},
          {[agent: agent, runner: runner, name: {:via, __MODULE__.Missing, :name}], "invalid OTP name"},
          {[agent: agent], "expected a named Runic Runner in :runner"},
          {[agent: agent, runner: __MODULE__.StoppedRunner], "Runner is not running"},
          {[agent: agent, runner: :kernel_sup], "Runner must use Jido.Persistence.ContinuationStore"},
          {[agent: agent, runner: runner, persistence: true],
           "persistence requires a Jido instance with a stable namespace"}
        ] do
      %{start: {module, function, args}} = AgentServer.child_spec(opts)

      assert {:error, %ValidationError{kind: :config, message: ^message}} = apply(module, function, args),
             "expected #{inspect(message)} for #{inspect(Keyword.keys(opts))}"
    end
  end

  test "Jido.start_agent rejects unknown options and invalid names before starting", c do
    assert {:error, %ValidationError{message: "unknown startup options"}} =
             Jido.start_agent(c.jido, Counter, id: unique_id("bogus"), retries: 3)

    assert {:error, %ValidationError{message: "invalid OTP name"}} =
             Jido.start_agent(c.jido, Counter, id: unique_id("named"), name: {:bad, :name})

    assert Jido.list_agents(c.jido) == []
  end

  test "call rejects an empty turn_id and a non-boolean result_handoff", c do
    assert {:ok, server} = Jido.start_agent(c.jido, Counter, id: unique_id("call"))
    signal = Jido.Signal.new!("counter.ping", %{}, source: "/test/startup-options")

    assert {:error, %ValidationError{message: "turn_id must be a nonempty string"}} =
             AgentServer.call(server, signal, turn_id: "")

    assert {:error, %ValidationError{message: "result_handoff must be a boolean"}} =
             AgentServer.call(server, signal, result_handoff: :yes)

    assert {:ok, %AgentServer.TurnResult{status: :committed}} = AgentServer.call(server, signal)
  end
end
