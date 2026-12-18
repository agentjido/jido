defmodule Jido.Exec.Runner.PolicyTest do
  use Covenant.Case, component: "jido.execution", async: false
  @moduletag obligation: "jido.execution.I18"

  alias Jido.Error
  alias Jido.Exec

  defmodule TimeoutAction do
    use Jido.Action, name: "exec_v2_timeout"

    @impl true
    def run(_params, _context) do
      receive do
        :release -> {:ok, %{released: true}}
      end
    end
  end

  defmodule RetryAction do
    use Jido.Action, name: "exec_v2_retry"

    @impl true
    def run(params, %{counter: counter}) do
      attempt = Agent.get_and_update(counter, fn count -> {count + 1, count + 1} end)

      if attempt < params.succeed_on do
        {:error, Error.execution_error("retry", %{retry: true, attempt: attempt})}
      else
        {:ok, %{attempt: attempt}}
      end
    end
  end

  defmodule UnsafeAction do
    use Jido.Action, name: "exec_v2_unsafe"

    @impl true
    def run(_params, %{counter: counter}) do
      Agent.update(counter, &(&1 + 1))
      {:error, Error.execution_error("unsafe", %{retry: false})}
    end
  end

  defmodule RetryEffectAction do
    use Jido.Action, name: "exec_v2_retry_effect"

    @impl true
    def run(%{succeed_on: succeed_on}, %{counter: counter}) do
      attempt = Agent.get_and_update(counter, fn count -> {count + 1, count + 1} end)

      if attempt < succeed_on do
        {:error, Error.execution_error("retry", %{retry: true, attempt: attempt})}
      else
        {:ok, %{attempt: attempt}, [:notify]}
      end
    end
  end

  defmodule FailFastMapAction do
    use Jido.Action, name: "exec_fail_fast_map"

    @impl true
    def run(%{item: item, owner: owner}, _context) do
      send(owner, {:map_item_started, item})

      if item == 0,
        do: {:error, Error.execution_error("stop", %{retry: false})},
        else: {:ok, %{item: item}}
    end
  end

  test "Runic PolicyDriver owns timeouts" do
    assert {:error, %Error.TimeoutError{timeout: 10}} =
             Exec.run(TimeoutAction, %{}, %{}, timeout: 10)
  end

  test "the immediate attempt policy covers Jido nodes and leaves Runic plumbing inline" do
    {:ok, policy, _limit} = Jido.Exec.Runtime.execution_options(timeout: 1_000, max_attempts: 3)
    policies = Jido.Exec.Runtime.immediate_policies(policy)

    resolve = fn node ->
      Runic.Workflow.SchedulerPolicy.resolve(struct(Runic.Workflow.Runnable, node: node), policies)
    end

    {:ok, modules} = :application.get_key(:jido, :modules)

    nodes =
      for module <- modules,
          String.starts_with?(Atom.to_string(module), "Elixir.Jido.Exec.Node."),
          Code.ensure_loaded?(module),
          function_exported?(module, :__struct__, 0),
          do: module

    assert Enum.count(nodes) >= 13

    for module <- nodes do
      assert %{timeout_ms: 1_000, max_retries: 2} = resolve.(struct(module)), "#{inspect(module)} has no attempt policy"
    end

    for module <- [Runic.Workflow.Join, Runic.Workflow.InputBinding] do
      assert %{timeout_ms: :infinity, max_retries: 0} = resolve.(struct(module))
    end
  end

  defmodule ProcessAction do
    use Jido.Action, name: "exec_v2_process"

    @impl true
    def run(_params, _context), do: {:ok, %{pid: self()}}
  end

  test "a timeout runs each Action attempt in its own task" do
    flow =
      Jido.Flow.new!(%{
        name: "exec_v2_timeout_tasks",
        components: [
          %{kind: :step, name: "first", action: ProcessAction, params: %{}},
          %{kind: :step, name: "second", action: ProcessAction, params: %{}, needs: ["first"]}
        ],
        output: %{
          first: Jido.Flow.Ref.result("first", :pid),
          second: Jido.Flow.Ref.result("second", :pid)
        }
      })

    assert {:ok, %{first: inline, second: inline}} = Exec.run(flow)
    assert {:ok, %{first: first, second: second}} = Exec.run(flow, %{}, %{}, timeout: 1_000)
    refute first == second
  end

  test "Runic PolicyDriver owns retry and backoff policy" do
    {:ok, counter} = Agent.start_link(fn -> 0 end)

    assert Exec.run(RetryAction, %{succeed_on: 3}, %{counter: counter},
             max_attempts: 3,
             backoff: :linear,
             base_delay_ms: 0,
             max_delay_ms: 0
           ) == {:ok, %{attempt: 3}}

    assert Agent.get(counter, & &1) == 3
  end

  test "max_attempts retries only errors marked retryable" do
    {:ok, counter} = Agent.start_link(fn -> 0 end)

    assert {:error, %Error.ExecutionError{message: "unsafe"}} =
             Exec.run(UnsafeAction, %{}, %{counter: counter}, max_attempts: 3)

    assert Agent.get(counter, & &1) == 1

    assert {:error, %Error.TimeoutError{}} =
             Exec.run(TimeoutAction, %{}, %{}, timeout: 5, max_attempts: 3)
  end

  test "a serial fail-fast Map does not start later items" do
    flow =
      Jido.Flow.new!(%{
        name: "exec_serial_fail_fast_map",
        components: [
          %{
            kind: :map,
            name: "items",
            collection: [0, 1],
            action: FailFastMapAction,
            params: %{item: Jido.Flow.Ref.item(), owner: Jido.Flow.Ref.context(:owner)},
            on_error: :fail_fast
          }
        ],
        output: Jido.Flow.Ref.result("items")
      })

    assert {:error, %Error.ExecutionError{message: "stop"}} =
             Exec.run(flow, %{}, %{owner: self()}, max_concurrency: 1)

    assert_received {:map_item_started, 0}
    refute_received {:map_item_started, 1}
  end

  @tag obligation: "jido.execution.I18"
  test "retry attempts keep one activation and one logical effect identity" do
    {:ok, counter} = Agent.start_link(fn -> 0 end)

    instruction =
      Jido.Instruction.new!(
        target: RetryEffectAction,
        params: %{succeed_on: 3},
        context: %{counter: counter}
      )

    workflow =
      instruction
      |> Jido.Exec.Compiler.compile!()
      |> Runic.Workflow.enable_event_emission()
      |> Runic.Workflow.put_run_context(%{_global: instruction.context})
      |> Runic.Workflow.react_until_satisfied(instruction.params,
        scheduler_policies: [
          {:default,
           %{
             max_retries: 2,
             backoff: :none,
             base_delay_ms: 0,
             max_delay_ms: 0,
             on_failure: :halt
           }}
        ]
      )

    dispatched =
      Enum.filter(workflow.runnable_events, fn
        %Runic.Workflow.RunnableDispatched{node_name: "action"} -> true
        _event -> false
      end)

    assert [first, second, third] = dispatched
    assert first.activation_id == second.activation_id
    assert second.activation_id == third.activation_id
    assert Enum.uniq(Enum.map(dispatched, & &1.attempt_id)) |> length() == 3

    action = Runic.Workflow.get_component!(workflow, "action")

    assert [%Runic.Workflow.RunnableCompleted{} = completed] =
             Enum.filter(
               workflow.runnable_events,
               &match?(%Runic.Workflow.RunnableCompleted{node_hash: hash} when hash == action.hash, &1)
             )

    assert completed.result_fact.meta.jido.effects == [:notify]

    assert %{meta: %{jido: %{effects: [:notify]}}} =
             Runic.Workflow.results(workflow, nil, facts: true)[:result]
  end

  defmodule ChildCountStep do
    use Jido.Action, name: "policy_child_count_step"

    @impl true
    def run(_params, %{step_counter: counter}) do
      Agent.update(counter, &(&1 + 1))
      {:ok, %{counted: true}}
    end
  end

  defmodule NestedRetryFlow do
    use Jido.Flow, name: "policy_nested_retry_flow"

    flow do
      step "once", action: ChildCountStep, params: %{}

      step "flaky",
        action: RetryAction,
        params: %{succeed_on: input(:succeed_on)},
        needs: ["once"]

      output result("flaky")
    end
  end

  defmodule NestedTimeoutFlow do
    use Jido.Flow, name: "policy_nested_timeout_flow"

    flow do
      step "hang", action: TimeoutAction, params: %{}
      output result("hang")
    end
  end

  defmodule ContinueNestedFlow do
    use Jido.Action, name: "policy_continue_nested_flow"

    @impl true
    def run(%{target: target} = params, _context) do
      {:continue, Map.delete(params, :target), target}
    end
  end

  defmodule PassDecision do
    use Jido.Action, name: "policy_pass_decision"
    @impl true
    def run(params, _context), do: {:ok, params}
  end

  describe "nested Flow policy and deadline" do
    test "Subflow, Iterate(flow:), and Invoke(continue flow) enforce child retries without repeating prior child steps" do
      for {label, flow, params} <- [
            {"subflow", subflow_wrapper(NestedRetryFlow, %{succeed_on: Jido.Flow.Ref.input(:succeed_on)}),
             %{succeed_on: 3}},
            {"iterate", iterate_flow_wrapper(NestedRetryFlow, %{succeed_on: Jido.Flow.Ref.input(:succeed_on)}),
             %{succeed_on: 3}},
            {"invoke", invoke_flow_wrapper(%{target: NestedRetryFlow, succeed_on: Jido.Flow.Ref.input(:succeed_on)}),
             %{succeed_on: 3}}
          ] do
        {:ok, counter} = Agent.start_link(fn -> 0 end)
        {:ok, step_counter} = Agent.start_link(fn -> 0 end)

        result =
          Exec.run(flow, params, %{counter: counter, step_counter: step_counter},
            max_attempts: 3,
            backoff: :none
          )

        assert match?({:ok, _}, result), "expected #{label} to succeed, got: #{inspect(result)}"
        assert Agent.get(counter, & &1) == 3
        assert Agent.get(step_counter, & &1) == 1
      end
    end

    test "the parent does not retry the child after the child exhausts its attempts" do
      flow = subflow_wrapper(NestedRetryFlow, %{succeed_on: 4})
      {:ok, counter} = Agent.start_link(fn -> 0 end)
      {:ok, step_counter} = Agent.start_link(fn -> 0 end)

      assert {:error, %Error.ExecutionError{details: %{attempt: 3, retry: false}}} =
               Exec.run(flow, %{}, %{counter: counter, step_counter: step_counter}, max_attempts: 3)

      assert Agent.get(counter, & &1) == 3
      assert Agent.get(step_counter, & &1) == 1
    end

    test "Subflow, Iterate(flow:), and Invoke(continue flow) enforce timeouts and deadlines" do
      for flow <- [
            subflow_wrapper(NestedTimeoutFlow, %{}),
            iterate_flow_wrapper(NestedTimeoutFlow, %{}),
            invoke_flow_wrapper(%{target: NestedTimeoutFlow})
          ] do
        assert {:error, %Error.TimeoutError{timeout: 15}} =
                 Exec.run(flow, %{}, %{}, timeout: 15)

        assert {:error, %Error.TimeoutError{timeout: 25, details: %{phase: :exec_deadline}}} =
                 Exec.run(flow, %{}, %{}, deadline_ms: 25, timeout: 60_000)
      end
    end
  end

  defp subflow_wrapper(target, params) do
    Jido.Flow.new!(%{
      name: "policy_subflow_wrapper",
      components: [%{kind: :subflow, name: "child", flow: target, params: params}],
      output: Jido.Flow.Ref.result("child")
    })
  end

  defp iterate_flow_wrapper(target, params) do
    Jido.Flow.new!(%{
      name: "policy_iterate_flow_wrapper",
      components: [
        %{
          kind: :iterate,
          name: "loop",
          flow: target,
          params: params,
          state: %{initial: %{done: false}, update: %{done: true}},
          completion: Jido.Flow.Ref.state(:done),
          max_iterations: 1
        }
      ],
      output: Jido.Flow.Ref.result("loop")
    })
  end

  defp invoke_flow_wrapper(params) do
    Jido.Flow.new!(%{
      name: "policy_invoke_flow_wrapper",
      components: [
        %{
          kind: :invoke,
          name: "next",
          decision: PassDecision,
          expander: ContinueNestedFlow,
          params: params
        }
      ],
      output: Jido.Flow.Ref.result("next")
    })
  end
end
