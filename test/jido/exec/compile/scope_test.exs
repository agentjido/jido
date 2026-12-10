defmodule Jido.Exec.ScopeTest do
  use Covenant.Case, component: "jido.execution", async: true

  alias Jido.{Error, Exec, Flow, Joi}
  alias Jido.Flow.Ref

  defmodule Probe do
    use Jido.Action, name: "scope_probe"

    @impl Jido.Action
    def run(%{"name" => name}, %{test_pid: test_pid}) do
      Process.flag(:trap_exit, true)
      send(test_pid, {:branch_started, name, self()})

      receive do
        :finish -> {:ok, %{"winner" => name}, [name]}
        :fail -> {:error, Error.execution_error("branch failed", %{name: name})}
      end
    end

    def run(params, _context), do: {:ok, params}
  end

  @tag obligation: "jido.execution.I26"
  test "returns only the first successful value and effects, then leaves no losing branch" do
    job = run(["slow", "fast"])
    assert_receive {:branch_started, "slow", slow}, 2_000
    assert_receive {:branch_started, "fast", fast}, 2_000
    monitor = Process.monitor(slow)
    send(fast, :finish)

    assert Task.await(job) == {:ok, %{"winner" => "fast"}, ["fast"]}
    assert_receive {:DOWN, ^monitor, :process, ^slow, :killed}, 500
    refute Process.alive?(slow)
  end

  @tag obligation: "jido.execution.I26"
  test "reports the first declared failure if every branch fails" do
    job = run(["first", "second"])
    assert_receive {:branch_started, "first", first}, 2_000
    assert_receive {:branch_started, "second", second}, 2_000
    second_ref = Process.monitor(second)
    send(second, :fail)
    assert_receive {:DOWN, ^second_ref, :process, ^second, :normal}, 2_000
    send(first, :fail)

    assert {:error, %{details: %{name: "first"}}} = Task.await(job)
  end

  @tag obligation: "jido.execution.I26"
  test "validates the input and output of nested Flow values" do
    schema = Joi.object(%{"count" => Joi.integer()})
    step = %{name: "probe", kind: :step, action: Probe, params: Ref.input([])}

    for field <- [:schema, :output_schema] do
      child = Flow.new!(%{field => schema, name: "child", components: [step], output: Ref.result("probe")})

      flow =
        Flow.new!(%{
          name: "parent",
          components: [%{kind: :scope, name: "scope", branches: [child], params: Ref.input([])}],
          output: Ref.result("scope")
        })

      assert {:ok, %{"count" => 1}} = Exec.run(flow, %{"count" => 1})
      assert {:error, %Error.ValidationError{details: %{flow: "child"}}} = Exec.run(flow, %{"count" => "invalid"})
    end
  end

  defp run(names) do
    branches = Enum.map(names, &branch/1)

    flow =
      Flow.new!(%{
        name: "race",
        components: [%{kind: :scope, name: "race", branches: branches}],
        output: Ref.result("race")
      })

    test_pid = self()
    Task.async(fn -> Exec.run(flow, %{}, %{test_pid: test_pid}, max_concurrency: 2, deadline_ms: 5_000) end)
  end

  defp branch(name) do
    Flow.new!(%{
      name: name,
      components: [%{kind: :step, name: "probe", action: Probe, params: %{"name" => name}}],
      output: Ref.result("probe")
    })
  end
end
