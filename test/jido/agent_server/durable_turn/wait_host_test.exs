defmodule Jido.AgentServer.DurableTurn.WaitHostTest do
  use ExUnit.Case, async: true
  use Covenant.Case, component: "jido.agent_server.durable_turn", async: true

  alias Jido.Durable.Runtime, as: WaitHost
  alias Jido.Exec.Runtime
  alias Runic.Workflow
  alias Runic.Workflow.{CausalContext, Fact, Runnable}
  alias Runic.Workflow.Events.FactProduced

  defmodule Approval do
    use Jido.Flow,
      name: "host_policy_approval"

    flow do
      selection "decision" do
        await "approved", event: "approved", match: %{id: input(:id)}
        timer "expired", after_ms: 1_000
      end

      output result("decision")
    end
  end

  defmodule ParallelWaits do
    use Jido.Flow,
      name: "host_policy_parallel_waits"

    flow do
      await "first", event: "first"
      await "second", event: "second"
      output %{first: result("first"), second: result("second")}
    end
  end

  defp waiting(flow \\ Approval) do
    {:ok, workflow} = Jido.Exec.compile(flow, [])

    workflow
    |> Workflow.put_run_context(%{_global: Runtime.wait_context(%{}, "execution", 100)})
    |> Workflow.react_until_satisfied(Jido.Exec.Fact.local_value(%{id: 7}))
  end

  defp input(workflow, id \\ "one") do
    [request] = Runtime.pending_waits(workflow)
    %{id: id, event: "approved", payload: %{id: 7}, wait_id: request.id}
  end

  defp put_fact(workflow, value, meta) do
    root =
      Enum.find_value(workflow.graph.vertices, fn
        {id, %Workflow.Root{}} -> id
        _ -> nil
      end)

    fact = Fact.new(value: value, meta: meta, ancestry: {root, nil})

    runnable =
      root
      |> Runnable.new(Workflow.root(), fact, %CausalContext{})
      |> Runnable.complete(nil, [FactProduced.new(fact, producer_label: :state_produced)])

    Workflow.apply_runnable(workflow, runnable)
  end

  @tag obligation: ["jido.agent_server.durable_turn.I7", "jido.agent_server.durable_turn.I8"]
  test "accepted input survives replay, with equal retries inert and conflicting IDs rejected" do
    workflow = waiting()
    event = input(workflow)
    assert {:ok, accepted} = WaitHost.accept_wait_input(workflow, event, 101)
    assert Runtime.pending_waits(accepted) == Runtime.pending_waits(workflow)

    assert [
             %{
               type: :jido_wait_input,
               version: 1,
               input: ^event,
               accepted_at: 101,
               order: 0
             }
           ] =
             for(
               %Fact{meta: %{jido_wait_record: true}, value: value} <-
                 Workflow.facts(accepted),
               value.type == :jido_wait_input,
               do: value
             )

    accepted = accepted |> Workflow.event_log() |> Workflow.from_events()
    assert {:ok, ^accepted} = WaitHost.accept_wait_input(accepted, event, 102)

    assert {:error, %{details: %{reason: :conflicting_input_id}}} =
             WaitHost.accept_wait_input(accepted, %{event | payload: %{id: 8}}, 102)

    assert {:ok, resolved} = WaitHost.resolve_wait_inputs(accepted, 102)
    assert Runtime.pending_waits(resolved) == []
    assert Workflow.is_runnable?(resolved)
    assert {:ok, ^resolved} = WaitHost.resolve_wait_inputs(resolved, 103)

    assert {:ok, %{input_id: "one"}} =
             resolved |> Workflow.react_until_satisfied() |> Jido.Exec.Result.project()
  end

  @tag obligation: "jido.agent_server.durable_turn.I7"
  test "unmarked input-shaped facts are not wait receipts" do
    workflow = waiting()
    event = input(workflow)

    decoy = %{
      type: :jido_wait_input,
      version: 1,
      input: %{event | payload: %{id: 8}},
      accepted_at: 100,
      order: 0
    }

    workflow = put_fact(workflow, decoy, %{})
    assert {:ok, _accepted} = WaitHost.accept_wait_input(workflow, event, 101)
  end

  @tag obligation: "jido.agent_server.durable_turn.I8"
  test "clock rollback cannot put a later accepted event before an earlier event" do
    workflow = waiting()
    assert {:ok, workflow} = WaitHost.accept_wait_input(workflow, input(workflow, "first"), 200)
    assert {:ok, workflow} = WaitHost.accept_wait_input(workflow, input(workflow, "second"), 150)
    assert {:ok, workflow} = WaitHost.resolve_wait_inputs(workflow, 151)

    assert {:ok, %{input_id: "first", accepted_at: 200}} =
             workflow |> Workflow.react_until_satisfied() |> Jido.Exec.Result.project()
  end

  @tag obligation: "jido.agent_server.durable_turn.I7"
  test "the host rejects stale, unmatched, malformed, and non-portable input" do
    workflow = waiting()
    event = input(workflow)

    assert {:error, %{details: %{reason: :stale_target}}} =
             WaitHost.accept_wait_input(workflow, %{event | wait_id: "old"}, 101)

    assert {:error, %{details: %{reason: :unmatched_input}}} =
             WaitHost.accept_wait_input(workflow, %{event | payload: %{id: 8}}, 101)

    assert {:error, %{details: %{reason: :invalid_input}}} =
             WaitHost.accept_wait_input(workflow, Map.put(event, :extra, true), 101)

    assert {:error, _} = WaitHost.accept_wait_input(workflow, %{event | payload: %{id: 7, pid: self()}}, 101)
    assert {:error, _} = WaitHost.accept_wait_input(workflow, event, -1)
    assert {:error, %{details: %{reason: :invalid_clock}}} = WaitHost.resolve_wait_inputs(workflow, -1)
  end

  @tag obligation: "jido.agent_server.durable_turn.I7"
  test "every wait input field has an exact boundary" do
    workflow = waiting()
    event = input(workflow)

    invalid = [
      %{event | id: ""},
      %{event | id: :id},
      %{event | event: ""},
      %{event | event: :approved},
      %{event | wait_id: ""},
      %{event | wait_id: :wait},
      %{event | payload: []},
      %{event | payload: MapSet.new()}
    ]

    for input <- invalid do
      assert {:error, %{details: %{reason: :invalid_input}}} =
               WaitHost.accept_wait_input(workflow, input, 0)
    end

    assert {:error, %{details: %{reason: :unmatched_input}}} =
             WaitHost.accept_wait_input(workflow, %{event | event: "a"}, 0)

    assert {:error, %{details: %{reason: :stale_target}}} =
             WaitHost.accept_wait_input(workflow, %{event | wait_id: "w"}, 0)

    assert {:ok, _accepted} = WaitHost.accept_wait_input(workflow, event, 0)
    assert {:ok, ^workflow} = WaitHost.resolve_wait_inputs(workflow, 0)
  end

  @tag obligation: "jido.agent_server.durable_turn.I8"
  test "invalid saved candidates stop wait resolution" do
    workflow = waiting()
    event = input(workflow)

    invalid = %{
      type: :jido_wait_input,
      version: 1,
      input: event,
      accepted_at: -1,
      order: 0
    }

    workflow = put_fact(workflow, invalid, %{jido_wait_record: true})
    assert {:error, _error} = WaitHost.resolve_wait_inputs(workflow, 101)
  end

  @tag obligation: "jido.agent_server.durable_turn.I8"
  test "an invalid receipt stops resolution before a later wait" do
    workflow = waiting(ParallelWaits)
    [first, _second] = Runtime.pending_waits(workflow)

    invalid = %{
      type: :jido_wait_input,
      version: 1,
      input: %{
        id: "invalid",
        event: hd(first.options).event,
        payload: %{},
        wait_id: first.id
      },
      accepted_at: -1,
      order: 0
    }

    workflow = put_fact(workflow, invalid, %{jido_wait_record: true})
    assert {:error, _error} = WaitHost.resolve_wait_inputs(workflow, 101)
  end

  @tag obligation: "jido.agent_server.durable_turn.I11"
  test "the production host supplies a current clock and durable validation" do
    before = System.system_time(:millisecond)
    context = WaitHost.wait_context(%{custom: true}, "host", nil)
    created = System.system_time(:millisecond)

    assert context.custom
    clock = context.__jido_wait_host__.clock
    assert is_function(clock, 0)
    now = clock.()
    assert now >= min(before, created)
    assert now <= max(before, created)
    assert clock.() == now
  end

  @tag obligation: "jido.agent_server.durable_turn.I7"
  test "the input limit rejects new receipts but permits equal retries" do
    workflow = waiting()
    event = input(workflow)

    full =
      Enum.reduce(1..1_024, workflow, fn index, current ->
        {:ok, next} = WaitHost.accept_wait_input(current, %{event | id: Integer.to_string(index)}, 101)
        next
      end)

    assert {:ok, ^full} = WaitHost.accept_wait_input(full, %{event | id: "1"}, 102)

    assert {:error, %{details: %{reason: :input_limit}}} =
             WaitHost.accept_wait_input(full, %{event | id: "overflow"}, 102)
  end
end
