defmodule Jido.Exec.ScopeTest do
  use Covenant.Case, component: "jido.execution", async: true

  alias Jido.{Error, Exec, Flow}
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
