defmodule Jido.AI.Reasoning.ReAct.ToolReview do
  alias Jido.Joi
  @moduledoc "Waits for a durable tool approval, denial, or timeout."

  alias Jido.AI.Reasoning.ReAct.Actions.{
    ExpandNext,
    RequestToolReview,
    ResolveToolReview
  }

  alias Jido.Flow.{Builder, Ref}

  @review_window_ms RequestToolReview.window_ms()

  # Keep the group wait unchanged. A per-call wait also matches the exact
  # position and provider ID in this response.
  @doc false
  @spec for_call(map()) :: Jido.Flow.t()
  def for_call(turn) do
    match = RequestToolReview.identity(turn)

    Builder.new("jido_ai_react_call_review",
      schema: Joi.object(%{turn: Joi.any(), routes: Joi.map()}),
      output_schema: Joi.map()
    )
    |> Builder.step("request", RequestToolReview, params: %{turn: Ref.input(:turn)})
    |> Builder.selection("decision",
      needs: ["request"],
      options: [
        %{kind: :await, name: "approved", event: "jido.ai.review.approved", match: match},
        %{kind: :await, name: "denied", event: "jido.ai.review.denied", match: match},
        %{kind: :timer, name: "expired", after_ms: @review_window_ms}
      ]
    )
    |> Builder.invoke("next",
      decision: ResolveToolReview,
      expander: ExpandNext,
      params: %{turn: Ref.result("request", :turn), decision: Ref.result("decision"), routes: Ref.input(:routes)}
    )
    |> Builder.build!(output: Ref.result("next"))
  end

  use Jido.Flow,
    id: "jido.ai/reasoning/react/tool-review",
    vsn: 1,
    name: "jido_ai_react_tool_review",
    schema: Joi.object(%{turn: Joi.any(), routes: Joi.map()}),
    output_schema: Joi.map()

  flow do
    step "request",
      action: RequestToolReview,
      params: %{turn: input(:turn)}

    selection "decision" do
      needs ["request"]

      await "approved",
        event: "jido.ai.review.approved",
        match: %{
          review_id: result("request", [:turn, :review_id]),
          request_id: result("request", [:turn, :request_id]),
          run_id: result("request", [:turn, :run_id])
        }

      await "denied",
        event: "jido.ai.review.denied",
        match: %{
          review_id: result("request", [:turn, :review_id]),
          request_id: result("request", [:turn, :request_id]),
          run_id: result("request", [:turn, :run_id])
        }

      timer "expired", after_ms: @review_window_ms
    end

    invoke "next",
      decision: ResolveToolReview,
      expander: ExpandNext,
      params: %{
        turn: result("request", :turn),
        decision: result("decision"),
        routes: input(:routes)
      }

    output result("next")
  end
end
