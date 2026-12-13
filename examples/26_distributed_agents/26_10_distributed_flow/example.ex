defmodule Jido.Examples.DistributedAgents.DistributedFlow do
  @moduledoc "Run a fork and join on one coordinator and two remote workers."
  alias __MODULE__.RemoteExecutor
  alias Jido.Joi
  alias Runic.{Runner, Workflow}

  defmodule Add do
    @moduledoc "Add two integers and record which BEAM ran this Action."

    use Jido.Action,
      name: "distributed_flow_add",
      schema: Joi.object(%{value: Joi.integer(), amount: Joi.integer()}),
      output_schema: Joi.object(%{value: Joi.integer(), on: Joi.string()})

    @impl Jido.Action
    def run(%{value: value, amount: amount}, _context) do
      {:ok, %{value: value + amount, on: Atom.to_string(node())}}
    end
  end

  use Jido.Flow,
    name: "distributed_flow",
    schema: Joi.object(%{value: Joi.integer()}),
    output_schema: Joi.object(%{left: Joi.map(), right: Joi.map(), sum: Joi.integer(), on: Joi.string()})

  flow do
    step "first", action: Add, params: %{value: input(:value), amount: 1}
    step "left", action: Add, params: %{value: result("first", :value), amount: 10}
    step "right", action: Add, params: %{value: result("first", :value), amount: 20}

    step "join", [left <- result("left"), right <- result("right")] do
      {:ok, %{left: left, right: right, sum: left.value + right.value, on: Atom.to_string(node())}}
    end

    output result("join")
  end

  @doc "Run the Flow on an existing local Runic Runner with one host for each branch."
  def run(runner, input, left, right, opts \\ []) do
    id = "distributed-flow-#{System.unique_integer([:positive])}"
    # Only the two pure additions may repeat after worker loss.
    retry? = Keyword.get(opts, :retry_on_loss, true)

    policies = [
      {{:name, ~r/^left$/}, placement(left, if(retry?, do: right))},
      {{:name, ~r/^right$/}, placement(right, if(retry?, do: left))}
    ]

    with {:ok, workflow} <- Jido.Exec.compile(__MODULE__, []),
         placed = Workflow.set_scheduler_policies(workflow, policies),
         {:ok, _} <- Runner.start_workflow(runner, id, placed, max_concurrency: 2, owner: self()) do
      try do
        with {:ok, execution} <- Runner.start_execution(runner, id, input),
             {:ok, observed} <- Runner.await_execution(runner, id, execution, 15_000),
             {:ok, completed} <- Runner.get_workflow(runner, id) do
          Jido.Exec.result(completed, observed)
        end
      after
        Runner.stop(runner, id, persist: false)
      end
    end
  end

  defp placement(host, fallback) do
    %{executor: RemoteExecutor, executor_opts: [host: host, fallback: fallback]}
  end
end
