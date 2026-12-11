defmodule Jido.Durable.ApiTest do
  use Jido.Test.Case, async: false

  alias Jido.Durable
  alias Jido.Durable.Status

  defmodule ReadSignal do
    use Jido.Action, name: "durable_read_signal"

    @impl true
    def run(%{value: value}, %{signal: signal}) do
      {:ok, %{value: value + 1, signal_id: signal.id, signal_type: signal.type}}
    end
  end

  defmodule DirectFlow do
    use Jido.Flow, name: "durable_direct_flow"

    flow do
      step "read", action: ReadSignal, params: %{value: input(:value)}
      output result("read")
    end
  end

  defmodule OtherFlow do
    use Jido.Flow, name: "durable_other_flow"

    flow do
      step "other", action: ReadSignal, params: %{value: input(:value)}
      output %{other: result("other")}
    end
  end

  defmodule WaitFlow do
    use Jido.Flow, name: "durable_wait_flow"

    flow do
      selection "decision" do
        await "approved",
          event: "durable.approved",
          match: %{request_id: input(:request_id)}

        timer "expired", after_ms: 1_000
      end

      output result("decision")
    end
  end

  defmodule Note do
    use Jido.Action, name: "durable_note"

    @impl true
    def run(%{label: label}, _context), do: {:ok, %{label: label}, [%{noted: label}]}
  end

  defmodule NoteWaitFlow do
    use Jido.Flow, name: "durable_note_wait_flow"

    flow do
      step "before", action: Note, params: %{label: "before"}

      selection "decision" do
        await "approved",
          event: "durable.approved",
          match: %{request_id: input(:request_id)}
      end

      step "later", action: Note, params: %{label: "later"}, needs: "decision"
      output result("later")
    end
  end

  defmodule LocalOutput do
    use Jido.Action, name: "durable_local_output"

    @impl true
    def run(_params, _context), do: {:ok, %{owner: self()}}
  end

  defmodule CountRun do
    use Jido.Action, name: "durable_count_run"

    @impl true
    def run(_params, _context) do
      Agent.update(Jido.Durable.ApiTest.Runs, &(&1 + 1))
      {:ok, %{counted: true}}
    end
  end

  defmodule CountThenFail do
    use Jido.Action, name: "durable_count_then_fail"

    @impl true
    def run(_params, _context) do
      Agent.update(Jido.Durable.ApiTest.Runs, &(&1 + 1))
      {:error, :expected_failure}
    end
  end

  defmodule TwoFailuresFlow do
    use Jido.Flow, name: "durable_two_failures_flow"

    flow do
      step "left", action: CountThenFail, params: %{}
      step "right", action: CountThenFail, params: %{}
      output %{left: result("left"), right: result("right")}
    end
  end

  defmodule LocalOutputFlow do
    use Jido.Flow, name: "durable_local_output_flow"

    flow do
      step "local", action: LocalOutput, params: %{}
      step "later", action: CountRun, params: %{}, needs: "local"
      output result("later")
    end
  end

  setup c do
    table = Module.concat(__MODULE__, Store)
    persistence = {Jido.Persistence.ETS, table: table}
    jido = :"jido_durable_test_#{System.unique_integer([:positive])}"

    start_supervised!(
      {Jido, name: jido, namespace: "jido/durable/#{System.unique_integer([:positive])}", persistence: persistence},
      id: jido
    )

    %{bare_jido: c.jido, jido: jido}
  end

  test "runs a Flow from a Signal and stores its result", c do
    input = signal("durable.start", %{value: 4})

    assert {:ok, %Status{state: :completed, waits: [], ref: ref}} =
             Durable.start(c.jido, DirectFlow, input)

    assert Durable.result(c.jido, ref) ==
             {:ok, %{value: 5, signal_id: input.id, signal_type: "durable.start"}}

    assert {:ok, %Status{state: :completed}} = Durable.status(c.jido, ref)

    refute Runic.Runner.lookup(Jido.Instance.Names.exec_runner(c.jido), Durable.Ref.execution_id(ref))
  end

  test "accepts Flow targets and rejects Action targets", c do
    input = signal("durable.action", %{value: 8})

    assert {:error, %Jido.Error.ValidationError{message: "durable execution requires a Flow"}} =
             Durable.start(c.jido, ReadSignal, input)
  end

  @tag obligation: "jido.execution.I22"
  test "a checkpointed halt closes pending waits and keeps the original failure after resume", c do
    assert {:ok, %Status{waits: [%{id: wait_id}], ref: ref}} =
             Durable.start(c.jido, WaitFlow, signal("durable.request", %{request_id: "r1"}), now: 100)

    id = Durable.Ref.execution_id(ref)
    error = %Runic.Identity.CanonicalError{reason: {:limit, :byte_size, 17_000_000}, path: []}
    failure = %Runic.Workflow.RunnableFailed{failure_action: :halt, error: error}
    store = Jido.Persistence.ContinuationStore
    assert {:ok, profile} = Jido.Persistence.resolve_config(:inherit, c.jido)

    # A halt can reach storage while an independent branch still has a wait.
    assert :ok = store.register(c.jido, id, profile)
    assert {:ok, _batch_count} = store.append(id, [failure], c.jido)
    assert {:ok, events} = store.stream(id, c.jido)
    assert :ok = store.release_registration(c.jido, id)

    assert {:ok, %Status{state: :failed, waits: [], next_wake_at: nil}} = Durable.status(c.jido, ref)
    assert {:ok, %Status{state: :failed, waits: []}} = Durable.resume(c.jido, ref, now: 1_100)
    assert Durable.result(c.jido, ref) == {:error, error}

    approval = signal("durable.approved", %{request_id: "r1"})

    assert {:error, %{details: %{reason: :not_waiting}}} =
             Durable.signal(c.jido, ref, wait_id, approval, now: 1_200)

    assert :error = Jido.Instance.RuntimeStore.fetch(c.jido, store, id)
    assert :ok = store.register(c.jido, id, profile)
    assert store.stream(id, c.jido) == {:ok, events}
    assert :ok = store.release_registration(c.jido, id)
  end

  test "a wait Signal resumes the Flow and equal retries are inert", c do
    input = signal("durable.request", %{request_id: "r1"})

    assert {:ok,
            %Status{
              state: :waiting,
              waits: [%{id: wait_id}],
              next_wake_at: 1_100,
              ref: ref
            }} =
             Durable.start(c.jido, WaitFlow, input, now: 100)

    approval = signal("durable.approved", %{request_id: "r1", actor: "operator"})

    assert {:ok, %Status{state: :completed}} =
             Durable.signal(c.jido, ref, wait_id, approval, now: 200)

    assert {:ok, %Status{state: :completed}} =
             Durable.signal(c.jido, ref, wait_id, approval, now: 200)

    assert {:ok, %Status{state: :completed}} = Durable.status(c.jido, ref)

    assert {:ok, %{selected: "approved", value: %{request_id: "r1", actor: "operator"}}} =
             Durable.result(c.jido, ref)
  end

  test "effects from before a wait are returned after the Flow resumes", c do
    input = signal("durable.request", %{request_id: "r1"})

    assert {:ok, %Status{state: :waiting, waits: [%{id: wait_id}], ref: ref}} =
             Durable.start(c.jido, NoteWaitFlow, input, now: 100)

    approval = signal("durable.approved", %{request_id: "r1"})

    assert {:ok, %Status{state: :completed}} =
             Durable.signal(c.jido, ref, wait_id, approval, now: 200)

    assert {:ok, %{label: "later"}, [%{noted: "before"}, %{noted: "later"}]} =
             Durable.result(c.jido, ref)
  end

  test "rejects a conflicting retry with the same Signal ID", c do
    input = signal("durable.request", %{request_id: "r1"})

    assert {:ok, %Status{waits: [%{id: wait_id}], ref: ref}} =
             Durable.start(c.jido, WaitFlow, input, now: 100)

    approval = signal("durable.approved", %{request_id: "r1"})

    assert {:ok, %Status{state: :completed}} =
             Durable.signal(c.jido, ref, wait_id, approval, now: 200)

    conflicting = %{approval | data: %{request_id: "r1", changed: true}}

    assert {:error, %{details: %{reason: :conflicting_input_id}}} =
             Durable.signal(c.jido, ref, wait_id, conflicting, now: 200)
  end

  test "lets a host resume a saved timer at its wake time", c do
    input = signal("durable.request", %{request_id: "r2"})

    assert {:ok, %Status{state: :waiting, next_wake_at: 1_100, ref: ref}} =
             Durable.start(c.jido, WaitFlow, input, now: 100)

    assert {:ok, %Status{state: :completed}} =
             Durable.resume(c.jido, ref, now: 1_100)

    assert {:ok, %{selected: "expired", value: %{fired_at: 1_100}}} =
             Durable.result(c.jido, ref)
  end

  @tag obligation: "jido.execution.I22"
  test "resuming a halted Flow does not run the step that was still ready", c do
    start_supervised!(%{id: Runs, start: {Agent, :start_link, [fn -> 0 end, [name: __MODULE__.Runs]]}})
    input = signal("durable.start", %{value: 1})

    # The first failure halts the Flow while the other step is still ready.
    assert {:ok, %Status{state: :failed, ref: ref}} = Durable.start(c.jido, TwoFailuresFlow, input)
    assert Agent.get(__MODULE__.Runs, & &1) == 1
    failure = Durable.result(c.jido, ref)

    assert {:ok, %Status{state: :failed}} = Durable.resume(c.jido, ref)
    assert {:ok, %Status{state: :failed}} = Durable.start(c.jido, TwoFailuresFlow, input)
    assert Agent.get(__MODULE__.Runs, & &1) == 1
    assert Durable.result(c.jido, ref) == failure
  end

  test "a step output that storage cannot hold stops the Flow before the next step", c do
    start_supervised!(%{id: Runs, start: {Agent, :start_link, [fn -> 0 end, [name: __MODULE__.Runs]]}})
    input = signal("durable.start", %{value: 1})

    assert {:error, :non_portable_flow_output} = Durable.start(c.jido, LocalOutputFlow, input)
    assert Agent.get(__MODULE__.Runs, & &1) == 0

    # The rejected value was not saved, so a retry runs the same step again.
    assert {:error, :non_portable_flow_output} = Durable.start(c.jido, LocalOutputFlow, input)
    assert Agent.get(__MODULE__.Runs, & &1) == 0
  end

  test "uses only instance persistence and requires portable context", c do
    input = signal("durable.start", %{value: 1})

    assert {:error, %Jido.Error.ValidationError{}} =
             Durable.start(c.bare_jido, DirectFlow, input)

    assert {:error, %Jido.Error.ValidationError{details: %{unsupported: [:persistence]}}} =
             Durable.start(c.jido, DirectFlow, input, persistence: Jido.Persistence.ETS)

    assert {:error, %Jido.Error.ExecutionError{details: %{reason: :non_portable_durable_value}}} =
             Durable.start(c.jido, DirectFlow, input, context: %{caller: self()})
  end

  test "rejects execution ID reuse with changed input or definition", c do
    input = signal("durable.start", %{value: 1})

    assert {:ok, %Status{ref: ref}} =
             Durable.start(c.jido, DirectFlow, input)

    assert {:ok, %Status{state: :completed, ref: ^ref}} =
             Durable.start(c.jido, DirectFlow, input)

    changed = %{input | data: %{value: 2}}

    assert {:error, :execution_input_changed} =
             Durable.start(c.jido, DirectFlow, changed, id: ref.id)

    assert {:error, :execution_definition_changed} =
             Durable.start(c.jido, OtherFlow, input, id: ref.id)
  end

  test "rejects invalid execution options without raising", c do
    input = signal("durable.start", %{value: 1})

    invalid_options = [
      [timeout: "1"],
      [max_attempts: "1"],
      [backoff: :unknown],
      [base_delay_ms: -1],
      [max_delay_ms: :infinity],
      [max_concurrency: 0],
      [max_attempts: 1, max_attempts: 2]
    ]

    for exec_opts <- invalid_options do
      assert {:error, %Jido.Error.ValidationError{}} =
               Durable.start(c.jido, DirectFlow, input, exec_opts: exec_opts)
    end
  end

  test "public read and resume operations reject an invalid reference", c do
    assert {:error, %Jido.Error.ValidationError{}} = Durable.resume(c.jido, :invalid)
    assert {:error, %Jido.Error.ValidationError{}} = Durable.status(c.jido, :invalid)
    assert {:error, %Jido.Error.ValidationError{}} = Durable.result(c.jido, :invalid)
  end
end
