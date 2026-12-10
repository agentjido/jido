defmodule Jido.Exec.WaitExtensionsTest do
  use ExUnit.Case, async: true

  alias Jido.Exec.{Runtime, Wait}
  alias Jido.Flow.Ref
  alias Runic.Workflow

  defmodule Approval do
    use Jido.Flow, name: "wait_extension_approval"

    flow do
      selection "decision" do
        await "approved", event: "approved", match: %{id: input(:id)}
        await "also_approved", event: "approved", match: %{id: input(:id)}
        timer "expired", after_ms: 1_000
      end

      output result("decision")
    end
  end

  defp waiting(target \\ Approval, execution_id \\ "execution", clock \\ 100) do
    {:ok, workflow} = Jido.Exec.compile(target, [])

    workflow
    |> Workflow.put_run_context(%{_global: Runtime.wait_context(%{}, execution_id, clock)})
    |> Workflow.react_until_satisfied(%{id: 7})
  end

  defp candidate(id, at, order \\ 0) do
    %{
      input: %{id: id, event: "approved", payload: %{id: 7}},
      accepted_at: at,
      order: order
    }
  end

  test "host candidates resolve a wait through native replay without running successors" do
    workflow = waiting()
    [request] = Runtime.pending_waits(workflow)
    assert %Wait{} = request
    assert :ok = Jido.Codec.Term.validate(request, :wait)
    refute Map.has_key?(request, :node_hash)
    refute Map.has_key?(request, :input_id)
    assert Runtime.next_wait_deadline(workflow) == 1_100
    assert Wait.matches?(request, "approved", %{id: 7})
    refute Wait.matches?(request, "approved", %{id: 8})
    assert {:ok, resolved} = Runtime.resolve_wait(workflow, request.id, [candidate("one", 101)], 102)
    assert Runtime.pending_waits(resolved) == []
    assert Workflow.is_runnable?(resolved)
    restored = resolved |> Workflow.event_log() |> Workflow.from_events()
    assert {:ok, ^restored} = Runtime.resolve_wait(restored, request.id, [candidate("one", 101)], 103)

    assert {:ok, %{selected: "approved", value: %{id: 7}, input_id: "one"}} =
             restored |> Workflow.react_until_satisfied() |> Jido.Exec.Result.project()
  end

  test "selection uses time, timer priority, receipt order, and option order" do
    workflow = waiting()
    [request] = Runtime.pending_waits(workflow)

    candidates = [
      candidate("later", 102, 0),
      candidate("second", 101, 2),
      candidate("first", 101, 1)
    ]

    assert {:ok, resolved} = Runtime.resolve_wait(workflow, request.id, candidates, 103)

    assert {:ok, %{input_id: "first"}} =
             resolved |> Workflow.react_until_satisfied() |> Jido.Exec.Result.project()

    assert {:ok, resolved} =
             Runtime.resolve_wait(workflow, request.id, [candidate("tie", 1_100)], 1_100)

    assert {:ok, %{selected: "expired", value: %{fired_at: 1_100}, input_id: nil}} =
             resolved |> Workflow.react_until_satisfied() |> Jido.Exec.Result.project()
  end

  test "future or unmatched candidates leave the wait open and malformed candidates fail" do
    workflow = waiting()
    [request] = Runtime.pending_waits(workflow)

    assert {:ok, ^workflow} =
             Runtime.resolve_wait(workflow, request.id, [candidate("future", 103)], 102)

    wrong = put_in(candidate("wrong", 101), [:input, :payload], %{id: 8})
    assert {:ok, ^workflow} = Runtime.resolve_wait(workflow, request.id, [wrong], 102)

    assert {:error, %{details: %{reason: :invalid_candidate}}} =
             Runtime.resolve_wait(workflow, request.id, [%{}], 102)

    assert {:error, %{details: %{reason: :stale_target}}} =
             Runtime.resolve_wait(workflow, "unknown", [], 102)

    assert {:error, %{details: %{reason: :invalid_clock}}} =
             Runtime.resolve_wait(workflow, request.id, [], -1)
  end

  test "wait IDs include execution scope even with equal direct inputs" do
    [first] = Approval |> waiting("first") |> Runtime.pending_waits()
    workflow = waiting(Approval, "second")
    [second] = Runtime.pending_waits(workflow)
    assert first.id != second.id
    assert first.execution_id == "first"
    assert second.execution_id == "second"

    assert {:error, %{details: %{reason: :stale_target}}} =
             Runtime.resolve_wait(workflow, first.id, [candidate("old", 101)], 102)
  end

  test "the host clock is read at opening and wait support does not force durable validation" do
    key = make_ref()
    Process.put(key, 123)
    clock = fn -> Process.get(key) end
    context = Runtime.wait_context(%{custom: true}, "clock", clock)
    assert context.custom
    Process.put(key, 321)
    {:ok, workflow} = Jido.Exec.compile(Approval, [])

    workflow =
      workflow
      |> Workflow.put_run_context(%{_global: context})
      |> Workflow.react_until_satisfied(%{id: 7})

    [request] = Runtime.pending_waits(workflow)
    assert request.opened_at == 321
    assert Runtime.next_wait_deadline(workflow) == 1_321
    assert Workflow.from_events(Workflow.event_log(workflow)).run_context == %{}
    Process.delete(key)
  end

  test "resolution invokes neither before nor after hooks" do
    workflow = waiting()
    owner = self()

    hook = fn _, workflow, _ ->
      send(owner, :unexpected_hook)
      workflow
    end

    workflow =
      workflow
      |> Workflow.attach_before_hook("decision", hook)
      |> Workflow.attach_after_hook("decision", fn _, _, _ -> raise "must not run" end)

    [request] = Runtime.pending_waits(workflow)

    assert {:ok, resolved} =
             Runtime.resolve_wait(workflow, request.id, [candidate("one", 101)], 102)

    refute_received :unexpected_hook
    assert Runtime.pending_waits(resolved) == []

    assert {:ok, %{selected: "approved"}} =
             resolved |> Workflow.react_until_satisfied() |> Jido.Exec.Result.project()
  end

  test "an in-memory host can resolve local values without durable portability checks" do
    flow =
      Jido.Flow.new!(%{
        name: "local_wait",
        components: [%{kind: :await, name: "message", event: "message"}],
        output: Ref.result("message")
      })

    {:ok, workflow} = Jido.Exec.compile(flow, [])

    workflow =
      workflow
      |> Workflow.put_run_context(%{_global: Runtime.wait_context(%{}, "local", 100)})
      |> Workflow.react_until_satisfied(Jido.Exec.Fact.local_value(%{}))

    [request] = Runtime.pending_waits(workflow)
    pid = self()

    candidate = %{
      input: %{id: "local", event: "message", payload: %{pid: pid}},
      accepted_at: 101,
      order: 0
    }

    assert {:ok, workflow} = Runtime.resolve_wait(workflow, request.id, [candidate], 101)

    assert {:ok, %{pid: ^pid}} =
             workflow |> Workflow.react_until_satisfied() |> Jido.Exec.Result.project()
  end

  @tag obligation: "jido.execution.I22"
  test "independent waits retain partial joins through replay" do
    flow =
      Jido.Flow.new!(%{
        name: "parallel_wait_extensions",
        components: [
          %{kind: :await, name: "left", event: "left"},
          %{kind: :await, name: "right", event: "right"}
        ],
        output: %{left: Ref.result("left"), right: Ref.result("right")}
      })

    workflow = waiting(flow)
    [left, right] = Runtime.pending_waits(workflow)

    event = fn name, value ->
      %{input: %{id: name, event: name, payload: %{value: value}}, accepted_at: 101, order: 0}
    end

    assert {:ok, workflow} = Runtime.resolve_wait(workflow, left.id, [event.("left", 1)], 101)

    workflow =
      workflow
      |> Workflow.react_until_satisfied()
      |> Workflow.event_log()
      |> Workflow.from_events()

    assert Runtime.pending_waits(workflow) == [right]

    assert {:ok, workflow} =
             Runtime.resolve_wait(workflow, right.id, [event.("right", 2)], 102)

    assert {:ok, %{left: %{value: 1}, right: %{value: 2}}} =
             workflow |> Workflow.react_until_satisfied() |> Jido.Exec.Result.project()
  end

  test "Wait.open/2 fails cleanly on non-portable match values or bad execution_id" do
    for bad_match <- [self(), make_ref(), fn -> :ok end, [1 | :tail]] do
      {:ok, workflow} = Jido.Exec.compile(Approval, [])

      {workflow, observation} =
        workflow
        |> Workflow.put_run_context(%{_global: Runtime.wait_context(%{}, "exec-match", 100)})
        |> Workflow.execute(Jido.Exec.Fact.local_value(%{id: bad_match}))

      assert {:error,
              %Jido.Error.ValidationError{
                details: %{reason: :non_portable_wait_match, path: [0, :match, :id | _]}
              }} =
               Jido.Exec.result(workflow, observation)
    end

    for bad_exec_id <- [self(), make_ref(), [1 | :tail], %URI{path: "/bad"}] do
      {:ok, workflow} = Jido.Exec.compile(Approval, [])

      {workflow, observation} =
        workflow
        |> Workflow.put_run_context(%{_global: Runtime.wait_context(%{}, bad_exec_id, 100)})
        |> Workflow.execute(%{id: 7})

      assert {:error, %Jido.Error.ValidationError{details: %{reason: :invalid_wait}}} =
               Jido.Exec.result(workflow, observation)
    end
  end

  test "Wait.open/2 fails cleanly when WaitValue.record/1 rejects invalid wait fields" do
    bad_utf8 = <<0xFF, 0xFE>>

    node =
      Jido.Exec.Node.Wait.new(
        id: :bad_wait,
        name: "wait",
        options: [%{name: "go", event: "go", match: %{}, after_ms: nil}],
        node_path: [bad_utf8]
      )

    input_fact = Workflow.Fact.new(value: %{input: %{}, results: %{}})

    runnable =
      Runic.Workflow.Runnable.new(
        node,
        input_fact,
        %Runic.Workflow.CausalContext{
          run_context: Runtime.wait_context(%{}, "exec-bad-path", 100),
          ancestry_depth: 1
        }
      )

    failed = Jido.Exec.Node.Wait.open(node, runnable)
    assert failed.status == :failed
    assert %Jido.Error.ValidationError{details: %{reason: :invalid_wait}} = failed.error
  end

  test "Wait.new/1 rejects invalid UTF-8 in id, path, option name, and option event" do
    bad_utf8 = <<0xFF, 0xFE>>

    base = %{
      id: "wait-1",
      execution_id: "exec-1",
      path: ["approval"],
      options: [%{name: "approved", event: "approved", match: %{}, deadline: nil}],
      opened_at: 100
    }

    assert {:ok, %Wait{}} = Wait.new(base)

    invalid_attrs = [
      %{base | id: bad_utf8},
      %{base | path: [bad_utf8]},
      %{base | options: [%{name: bad_utf8, event: "approved", match: %{}, deadline: nil}]},
      %{base | options: [%{name: "approved", event: bad_utf8, match: %{}, deadline: nil}]}
    ]

    for attrs <- invalid_attrs do
      assert {:error, %Jido.Error.ValidationError{details: %{reason: :invalid_wait}}} = Wait.new(attrs)
    end
  end
end
