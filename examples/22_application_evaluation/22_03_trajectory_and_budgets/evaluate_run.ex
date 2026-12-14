defmodule Jido.Examples.Evaluation.RunChecks.Check do
  use Jido.Action, name: "example_evaluation_check_run"

  @impl true
  def run(%{run: run, expected: expected}, _context) do
    checks = %{
      tool_trajectory: run["tool_trajectory"] == expected["tool_trajectory"],
      total_tokens: run["usage"]["total_tokens"] <= expected["budgets"]["total_tokens"],
      total_cost: run["usage"]["total_cost"] <= expected["budgets"]["total_cost"],
      latency_ms: run["latency_ms"] <= expected["budgets"]["latency_ms"],
      guardrail: run["guardrail"] == expected["guardrail"]
    }

    {:ok,
     %{
       run_id: run["id"],
       checks: checks,
       passed: Enum.all?(checks, fn {_name, passed?} -> passed? end),
       observed: %{
         total_tokens: run["usage"]["total_tokens"],
         total_cost: run["usage"]["total_cost"],
         latency_ms: run["latency_ms"]
       }
     }}
  end
end

defmodule Jido.Examples.Evaluation.RunChecks do
  alias Jido.Joi

  # A missing limit is a malformed fixture. Reject it before any comparison.
  @usage %{
    "total_tokens" => Joi.integer() |> Joi.min(0),
    "total_cost" => Joi.number() |> Joi.min(0)
  }
  @latency Joi.integer() |> Joi.min(0)
  @tool Joi.object(%{
          "tool" => Joi.string() |> Joi.min(1),
          "arguments" => Joi.map(),
          "status" => Joi.string() |> Joi.min(1)
        })
  @checks %{
    "tool_trajectory" => Joi.list(@tool),
    "guardrail" => Joi.object(%{"decision" => Joi.string() |> Joi.min(1), "findings" => Joi.list()})
  }
  @run Map.merge(@checks, %{
         "id" => Joi.string() |> Joi.min(1),
         "usage" => Joi.object(@usage),
         "latency_ms" => @latency
       })
  @budgets Joi.object(Map.put(@usage, "latency_ms", @latency))

  use Jido.Flow,
    name: "example_evaluation_run_checks",
    schema:
      Joi.object(%{
        run: Joi.object(@run),
        expected: Joi.object(Map.put(@checks, "budgets", @budgets))
      })

  flow do
    step "check",
      action: Jido.Examples.Evaluation.RunChecks.Check,
      params: %{run: input(:run), expected: input(:expected)}

    output result("check")
  end
end
