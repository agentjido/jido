defmodule Jido.Exec.Runner.ImmediateTaskTest do
  use Covenant.Case, component: "jido.execution", async: true
  @moduletag obligation: "jido.execution.I20"

  alias Jido.Exec
  alias Jido.Flow
  alias Jido.Flow.Ref

  defmodule BlockingAction do
    use Jido.Action, name: "exec_immediate_blocking"

    def run(%{trap_exits: true}, context) do
      Process.flag(:trap_exit, true)
      run(%{}, context)
    end

    @impl true
    def run(_params, %{observer: observer}) do
      send(observer, {:action_started, self(), Process.group_leader()})

      receive do
        :release -> {:ok, %{released: true}}
      end
    end
  end

  defmodule NormalExitAction do
    use Jido.Action, name: "exec_immediate_normal_exit"

    @impl true
    def run(_params, %{observer: observer}) do
      send(observer, {:action_started, self(), Process.group_leader()})
      send(observer, {:action_scope, Runic.TaskScope.current()})

      receive do
        :release -> Process.exit(self(), :normal)
      end
    end
  end

  defmodule KillingAction do
    use Jido.Action, name: "exec_immediate_killing"

    @impl true
    def run(_params, _context), do: Process.exit(self(), :kill)
  end

  defmodule NestedAction do
    use Jido.Action, name: "exec_immediate_nested"

    @impl true
    def run(%{supervisor: supervisor}, context),
      do: Exec.run(BlockingAction, %{}, context, task_supervisor: supervisor)

    def run(_params, context), do: Exec.run(BlockingAction, %{}, context)
  end

  defmodule ClassificationCrashAction do
    @behaviour Jido.Action

    def __jido_codec_kind__, do: raise("classification failed")
    def on_before_validate_params(params), do: {:ok, params}
    def validate_params(params), do: {:ok, params}
    def validate_output(output), do: {:ok, output}
    def run(params, _context), do: {:ok, params}
  end

  test "run/4 executes under the application Task Supervisor by default" do
    expected_group_leader = Process.group_leader()
    caller = run_blocking(BlockingAction, [])

    assert_receive {:action_started, action_pid, ^expected_group_leader}, 1_000
    refute action_pid == elem(caller, 0)
    refute action_pid in elem(Process.info(elem(caller, 0), :links), 1)
    assert action_pid in Task.Supervisor.children(Jido.Exec.TaskSupervisor)

    send(action_pid, :release)
    assert_caller_result(caller, {:ok, %{released: true}})
  end

  test "a serial Flow uses one admission slot while its Actions run" do
    flow =
      Flow.new!(%{
        name: "exec_immediate_serial",
        components: [%{kind: :step, name: "only", action: BlockingAction, params: %{}}],
        output: Ref.result("only")
      })

    supervisor = start_supervised!(Task.Supervisor)
    caller = run_blocking(flow, task_supervisor: supervisor)

    assert_receive {:action_started, action_pid, _group_leader}, 1_000
    assert [_root] = Task.Supervisor.children(supervisor)

    send(action_pid, :release)
    assert_caller_result(caller, {:ok, %{released: true}})
  end

  test "run/4 preserves the caller group leader" do
    group_leader = spawn(fn -> receive do: (:stop -> :ok) end)
    on_exit(fn -> if Process.alive?(group_leader), do: Process.exit(group_leader, :kill) end)
    caller = run_blocking(BlockingAction, [], group_leader)

    assert_receive {:action_started, action_pid, ^group_leader}, 1_000
    send(action_pid, :release)
    assert_caller_result(caller, {:ok, %{released: true}})

    send(group_leader, :stop)
  end

  test "an untrappable Action exit does not exit the caller" do
    assert {:error, %Jido.Error.ExecutionError{phase: :execution_task, details: details}} =
             Exec.run(KillingAction)

    assert details.reason == :killed
    assert Process.alive?(self())
  end

  test "target resolution cannot exit the caller" do
    assert {:error, %Jido.Error.ExecutionError{phase: :execution_task, details: details}} =
             Exec.run(ClassificationCrashAction)

    assert match?({{%RuntimeError{message: "classification failed"}, _stacktrace}, _call}, details.reason) or
             match?({%RuntimeError{message: "classification failed"}, _stacktrace}, details.reason)

    assert Process.alive?(self())
  end

  defmodule MapBlockingAction do
    use Jido.Action, name: "exec_immediate_map_blocking"

    @impl true
    def run(%{item: item}, %{observer: observer}) do
      send(observer, {:map_action_started, item, self()})

      receive do
        :release -> {:ok, %{item: item}}
      end
    end
  end

  test "max_concurrency is one limit across independent Maps" do
    flow =
      Flow.new!(%{
        name: "exec_immediate_global_map_limit",
        components: [
          %{
            kind: :map,
            name: "left",
            collection: [1, 2],
            action: MapBlockingAction,
            params: %{item: Ref.item()}
          },
          %{
            kind: :map,
            name: "right",
            collection: [3, 4],
            action: MapBlockingAction,
            params: %{item: Ref.item()}
          }
        ],
        output: %{left: Ref.result("left"), right: Ref.result("right")}
      })

    caller = run_blocking(flow, max_concurrency: 2)

    assert_receive {:map_action_started, _item, first}, 1_000
    assert_receive {:map_action_started, _item, second}, 1_000
    refute_received {:map_action_started, _item, _pid}

    send(first, :release)
    assert_receive {:map_action_started, _item, third}, 1_000
    send(second, :release)
    assert_receive {:map_action_started, _item, fourth}, 1_000
    send(third, :release)
    send(fourth, :release)

    assert_caller_result(caller, fn
      {:ok, %{left: left, right: right}} -> match?([_, _], left) and match?([_, _], right)
      _result -> false
    end)
  end

  describe "caller exit" do
    test "stops an Action that runs in the execution task" do
      assert_caller_exit_stops_actions(BlockingAction, [], 1)
    end

    test "stops an Action that runs under a Runic timeout" do
      assert_caller_exit_stops_actions(BlockingAction, [timeout: 60_000], 1)
    end

    test "stops concurrent Flow Actions" do
      assert_caller_exit_stops_actions(parallel_flow(), [max_concurrency: 2], 2)
    end

    test "stops concurrent items owned by a Parallel component" do
      assert_caller_exit_stops_actions(parallel_collection(%{trap_exits: true}), [max_concurrency: 2], 2)
      refute_received {:action_started, _pid, _group_leader}
    end
  end

  @tag obligation: "jido.execution.I18"
  test "a Parallel component timeout stops its active items" do
    caller = run_blocking(parallel_collection(%{trap_exits: true}), max_concurrency: 2, timeout: 400)

    monitors =
      for _index <- 1..2 do
        assert_receive {:action_started, pid, _group_leader}, 1_000
        Process.monitor(pid)
      end

    assert_caller_result(caller, &match?({:error, %Jido.Error.TimeoutError{timeout: 400}}, &1))

    for monitor <- monitors do
      assert_receive {:DOWN, ^monitor, :process, _pid, _reason}, 1_000
    end

    refute_received {:action_started, _pid, _group_leader}
  end

  @tag obligation: "jido.execution.I18"
  test "a whole-call deadline stops nested work despite a longer component timeout" do
    caller = run_blocking(NestedAction, deadline_ms: 450, timeout: 60_000)
    assert_receive {:action_started, pid, _group_leader}, 1_000
    ref = Process.monitor(pid)

    assert_caller_result(caller, fn result ->
      match?({:error, %Jido.Error.TimeoutError{timeout: 450, details: %{phase: :exec_deadline}}}, result)
    end)

    refute Process.alive?(pid)
    assert_receive {:DOWN, ^ref, :process, ^pid, _reason}, 1_000
  end

  @tag obligation: "jido.execution.I20"
  test "a full supervisor refuses a new run and admits nested work in the active run" do
    supervisor = start_supervised!({Task.Supervisor, max_children: 1})
    owner = self()

    task =
      Task.async(fn ->
        Exec.run(NestedAction, %{supervisor: supervisor}, %{observer: owner}, task_supervisor: supervisor)
      end)

    assert_receive {:action_started, pid, _group_leader}, 1_000

    assert {:error, %{details: %{reason: :exec_overloaded}}} =
             Exec.run(BlockingAction, %{}, %{observer: owner}, task_supervisor: supervisor)

    assert {:error, %{details: %{reason: :exec_overloaded}}} =
             Exec.run(BlockingAction, %{}, %{observer: owner}, task_supervisor: supervisor, deadline_ms: 1_000)

    refute_received {:action_started, _pid, _group_leader}
    send(pid, :release)
    assert Task.await(task) == {:ok, %{released: true}}
  end

  test "a task supervisor that is not running returns one error with and without a deadline" do
    stopped = start_supervised!(Task.Supervisor)
    :ok = stop_supervised(Task.Supervisor)

    for supervisor <- [:exec_immediate_missing_supervisor, stopped], opts <- [[], [deadline_ms: 1_000]] do
      assert {:error,
              %Jido.Error.ExecutionError{
                details: %{reason: :task_supervisor_unavailable, task_supervisor: ^supervisor, retry: false}
              }} =
               Exec.run(BlockingAction, %{}, %{observer: self()}, [task_supervisor: supervisor] ++ opts)
    end

    refute_received {:action_started, _pid, _group_leader}
  end

  test "run/4 rejects a boolean task supervisor" do
    for value <- [true, false] do
      assert {:error, %Jido.Error.ValidationError{}} =
               Exec.run(BlockingAction, %{}, %{observer: self()}, task_supervisor: value)
    end

    refute_received {:action_started, _pid, _group_leader}
  end

  @tag obligation: "jido.execution.I18"
  test "an expired call starts no work" do
    assert {:error, %Jido.Error.TimeoutError{timeout: 0, details: %{phase: :exec_deadline}}} =
             Exec.run(BlockingAction, %{}, %{observer: self()}, deadline_ms: 0)

    refute_received {:action_started, _pid, _group_leader}
  end

  @tag obligation: "jido.execution.I18"
  test "the whole-call deadline applies while the admission supervisor is suspended" do
    supervisor = start_supervised!(Task.Supervisor)
    :ok = :sys.suspend(supervisor)

    try do
      caller = run_blocking(BlockingAction, task_supervisor: supervisor, deadline_ms: 150)

      assert_caller_result(caller, fn result ->
        match?({:error, %Jido.Error.TimeoutError{timeout: 150, details: %{phase: :exec_deadline}}}, result)
      end)
    after
      :ok = :sys.resume(supervisor)
    end

    refute_receive {:action_started, _pid, _group_leader}, 50
  end

  test "run/4 leaves no linked helper process after completion" do
    caller = run_blocking(BlockingAction, [])

    assert_receive {:action_started, task_pid, _group_leader}, 1_000
    supervisor = GenServer.whereis(Jido.Exec.TaskSupervisor)
    {:links, links} = Process.info(task_pid, :links)
    monitors = for pid <- [task_pid | links], pid != supervisor, do: Process.monitor(pid)

    send(task_pid, :release)
    assert_caller_result(caller, {:ok, %{released: true}})

    for monitor <- monitors do
      assert_receive {:DOWN, ^monitor, :process, _pid, _reason}, 1_000
    end
  end

  test "run/4 closes its ownership scope when the execution task exits normally" do
    owner = self()

    # The caller stays alive after Exec returns.
    caller =
      spawn_link(fn ->
        result = Exec.run(NormalExitAction, %{}, %{observer: owner})
        send(owner, {:caller_result, self(), result})

        receive do
          :stop -> :ok
        end
      end)

    on_exit(fn -> send(caller, :stop) end)

    assert_receive {:action_started, task_pid, _group_leader}, 1_000
    assert_receive {:action_scope, scope}, 1_000
    monitor = Process.monitor(scope)

    send(task_pid, :release)

    assert_receive {:caller_result, ^caller, {:error, %Jido.Error.ExecutionError{message: "Exec task exited"}}},
                   1_000

    assert_receive {:DOWN, ^monitor, :process, ^scope, :normal}, 1_000
  end

  test "a normal Action exit fails once under concurrent and timed execution" do
    for opts <- [[max_concurrency: 2], [timeout: 1_000]] do
      {caller, monitor} = run_blocking(parallel_normal_exit_flow(), opts)
      error = release_until_result(caller)

      assert %Jido.Error.ExecutionError{details: %{reason: :normal}} = error
      assert_receive {:DOWN, ^monitor, :process, ^caller, :normal}, 1_000
      refute_received {:action_started, _pid, _group_leader}
    end
  end

  # Releases each started Action until the caller returns its error.
  defp release_until_result(caller) do
    receive do
      {:action_started, task_pid, _group_leader} ->
        send(task_pid, :release)
        release_until_result(caller)

      {:caller_result, ^caller, {:error, error}} ->
        error
    after
      2_000 -> flunk("run/4 did not return after a normal Action exit")
    end
  end

  defp parallel_normal_exit_flow do
    Flow.new!(%{
      name: "exec_immediate_normal_exit",
      components: [
        %{kind: :step, name: "left", action: NormalExitAction, params: %{}},
        %{kind: :step, name: "right", action: NormalExitAction, params: %{}}
      ],
      output: %{left: Ref.result("left"), right: Ref.result("right")}
    })
  end

  defp assert_caller_exit_stops_actions(target, opts, count) do
    {caller, caller_monitor} = run_blocking(target, opts)

    action_monitors =
      for _index <- 1..count do
        assert_receive {:action_started, action_pid, _group_leader}, 1_000
        Process.monitor(action_pid)
      end

    Process.exit(caller, :kill)
    assert_receive {:DOWN, ^caller_monitor, :process, ^caller, :killed}, 1_000

    for monitor <- action_monitors do
      assert_receive {:DOWN, ^monitor, :process, _pid, _reason}, 1_000
    end
  end

  defp parallel_flow do
    Flow.new!(%{
      name: "exec_immediate_parallel",
      components: [
        %{kind: :step, name: "left", action: BlockingAction, params: %{}},
        %{kind: :step, name: "right", action: BlockingAction, params: %{}}
      ],
      output: %{left: Ref.result("left"), right: Ref.result("right")}
    })
  end

  defp parallel_collection(params) do
    Flow.new!(%{
      name: "exec_immediate_parallel_collection",
      components: [
        %{
          kind: :parallel,
          name: "work",
          actions: Enum.map(~w(left right queued), &%{name: &1, action: BlockingAction, params: params})
        }
      ],
      output: %{work: Ref.result("work")}
    })
  end

  defp run_blocking(target, opts, group_leader \\ nil) do
    owner = self()

    spawn_monitor(fn ->
      if group_leader, do: Process.group_leader(self(), group_leader)
      result = Exec.run(target, %{}, %{observer: owner}, opts)
      send(owner, {:caller_result, self(), result})
    end)
  end

  defp assert_caller_result({caller, monitor}, expected) when is_function(expected, 1) do
    assert_receive {:caller_result, ^caller, result}, 1_000
    assert expected.(result)
    assert_receive {:DOWN, ^monitor, :process, ^caller, :normal}, 1_000
  end

  defp assert_caller_result({caller, monitor}, expected) do
    assert_receive {:caller_result, ^caller, ^expected}, 1_000
    assert_receive {:DOWN, ^monitor, :process, ^caller, :normal}, 1_000
  end
end
