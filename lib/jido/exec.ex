defmodule Jido.Exec do
  @moduledoc """
  Compiles and runs Jido Actions and Flows with Runic.

  One Action is lowered to its canonical one-step Flow. Actions and authored
  Flows then use the same Runic compilation and execution path. Runic owns
  runnable preparation, execution policy, graph updates, and checkpoints.

  Use `run/4` for immediate execution. It returns `{:ok, output}`,
  `{:ok, output, effects}`, or `{:error, error}`. A terminal Handoff can return
  `{:handoff, successor_instruction, effects}`. Effects are returned to the
  caller without dispatch. See [Execution](execution.md).

  Use `compile/2` when you need direct Runic execution. The compiled
  `Runic.Workflow` can run through `Runic.Runner` for stepwise execution,
  inspection, or custom recovery policy. Use `result/2` to project one Runic
  execution observation to the Jido result contract. Direct Runic use is an
  advanced escape hatch, not a second Jido execution API.
  """

  alias Jido.Exec.{Compiler, Result, Runtime}
  alias Jido.Instruction
  alias Jido.Telemetry.Exec, as: Telemetry
  alias Runic.Workflow
  alias Runic.Workflow.Execution

  @default_max_concurrency_ceiling 10

  @type exec_result ::
          {:ok, term()}
          | {:ok, term(), [term()]}
          | {:handoff, Instruction.t(), [term()]}
          | {:error, Exception.t() | term()}

  @typedoc "A capability supplied by the current execution host."
  @type capability :: :waits

  @doc "Returns true when an Action context supports the specified host capability."
  @spec supports?(map(), capability()) :: boolean()
  def supports?(%{jido_exec_capabilities: capabilities}, :waits)
      when is_list(capabilities),
      do: not List.improper?(capabilities) and :waits in capabilities

  def supports?(context, _capability) when is_map(context), do: false

  @doc "Compiles an Action, Instruction, Flow module, or Flow value to Runic."
  @spec compile(term(), keyword()) :: {:ok, Workflow.t()} | {:error, Exception.t()}
  def compile(target, opts), do: Compiler.compile(target, opts)

  @doc """
  Runs an Action or Flow to completion with the in-memory Runic runtime.

  The run uses supervised tasks that keep the caller's group leader.
  Set `:deadline_ms` to bound the call, including target callbacks and
  telemetry handlers. Set `:task_supervisor` to use a local host's admission limit.
  The default is `Jido.Exec.TaskSupervisor`.
  """
  @spec run(term(), map() | keyword() | nil, map() | keyword() | nil, keyword()) :: exec_result()
  def run(target, params \\ %{}, context \\ %{}, opts \\ []) do
    with {:ok, policy, limit, deadline, supervisor} <-
           Runtime.immediate_options(opts, default_max_concurrency()) do
      Runtime.run(supervisor, deadline, fn ->
        resolve_and_run(target, params, context, supervisor, deadline, policy, limit)
      end)
    end
  end

  defp resolve_and_run(target, params, context, supervisor, deadline, policy, limit) do
    case Instruction.resolve(target, params, context) do
      {:ok, instruction} ->
        span(instruction, supervisor, deadline, fn ->
          run_instruction(instruction, policy, limit, deadline)
        end)

      {:error, error} ->
        {:error, Result.normalize(error)}
    end
  end

  @doc """
  Projects a Runic execution observation.

  With a workflow and observation from `Runic.Workflow.execute/3` or
  `Runic.Runner.execution/3`, selects that input occurrence. Active work,
  stopped admission, foreign observations, failures, and uncertain work return
  errors. Store acknowledgement remains a separate Runic persistence status.
  """
  @spec result(Workflow.t(), Execution.t()) :: exec_result()
  def result(%Workflow{} = workflow, %Execution{} = observation),
    do: Result.project(workflow, observation)

  # Keep telemetry inside the deadline. The Flow body shares the admission
  # slot but uses a separate task so the span can report an execution task exit.
  defp span(%Instruction{kind: :flow} = instruction, supervisor, deadline, work) do
    Telemetry.span(:flow, Telemetry.flow_metadata(instruction), fn ->
      Runtime.run(supervisor, deadline, work)
    end)
  end

  defp span(%Instruction{}, _supervisor, _deadline, work), do: work.()

  defp run_instruction(instruction, policy, limit, deadline) do
    with {:ok, workflow, parallel?} <- Compiler.compile_for_run(instruction, []),
         :ok <- Jido.Exec.Node.Wait.validate_host(workflow) do
      Runtime.quiet_failure_log()
      Runtime.execute(workflow, instruction.params, runtime(instruction, policy, limit, deadline), parallel?)
    else
      {:error, error} -> {:error, Result.normalize(error)}
    end
  end

  defp runtime(instruction, policy, limit, deadline) do
    instruction.context
    |> Runtime.caller_context()
    |> Runtime.inherit_tool_recorder()
    |> Map.put(:__jido_exec_max_concurrency__, limit)
    |> Map.put(:__jido_exec_policy__, Runtime.immediate_policies(policy))
    |> put_deadline(deadline)
  end

  defp put_deadline(context, :infinity), do: context
  defp put_deadline(context, {at, _ms}), do: Map.put(context, :__jido_exec_deadline_at__, at)

  defp default_max_concurrency do
    Application.get_env(
      :jido,
      :max_concurrency,
      min(System.schedulers_online(), @default_max_concurrency_ceiling)
    )
  end
end
