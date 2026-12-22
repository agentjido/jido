defmodule Jido.Examples.GeneratedApproval.Approval do
  @moduledoc "A small workflow DSL. Only the generated Agent depends on Signal routing."

  defmacro __using__(opts) do
    name = Keyword.fetch!(opts, :name)

    quote do
      use Jido.Agent, name: unquote(name), plugins: [Jido.Examples.GeneratedApproval.Notify]

      state do
        schema Jido.Joi.object(%{
                 pending: Jido.Joi.string() |> Jido.Joi.nullable() |> Jido.Joi.default(nil),
                 outcome:
                   Jido.Joi.enum(["approved", "rejected", "expired"]) |> Jido.Joi.nullable() |> Jido.Joi.default(nil)
               })
      end

      routes do
        signal_source "/examples/generated-approval"

        route "review.start", as: :start do
          action %{id: id}, schema: Jido.Joi.object(%{id: Jido.Joi.string() |> Jido.Joi.min(1)}), context: ctx do
            with {:ok, state} <- Jido.Examples.GeneratedApproval.Machine.start(ctx.agent_state, id) do
              {:ok, state, [%Jido.Examples.GeneratedApproval.Review{id: id}]}
            end
          end
        end

        route "review.resume", as: :resume do
          action %{id: id, decision: decision},
            schema: Jido.Joi.object(%{id: Jido.Joi.string(), decision: Jido.Joi.enum(["approved", "rejected"])}),
            context: ctx do
            Jido.Examples.GeneratedApproval.Machine.finish(ctx.agent_state, id, decision)
          end
        end

        route "review.timeout", as: :timeout do
          action %{id: id}, schema: Jido.Joi.object(%{id: Jido.Joi.string()}), context: ctx do
            Jido.Examples.GeneratedApproval.Machine.finish(ctx.agent_state, id, "expired")
          end
        end
      end
    end
  end
end

defmodule Jido.Examples.GeneratedApproval.Machine do
  @moduledoc "Pure transitions for one immutable request revision."

  def start(%{pending: nil, outcome: nil} = state, id), do: {:ok, %{state | pending: id}}
  def start(_state, _id), do: {:error, "Review already started"}

  def finish(%{pending: id} = state, id, outcome)
      when is_binary(id) and outcome in ["approved", "rejected", "expired"],
      do: {:ok, %{state | pending: nil, outcome: outcome}}

  def finish(_state, _id, _outcome), do: {:error, "No matching review"}
end

defmodule Jido.Examples.GeneratedApproval.Review do
  @moduledoc "A portable Directive. The reviewer address stays in the Turn context."
  alias Jido.Joi

  @schema Joi.struct(__MODULE__, %{id: Joi.string() |> Joi.min(1)})
  @enforce_keys [:id]
  defstruct [:id]

  def validate(%__MODULE__{} = request), do: Joi.parse(@schema, request)
end

defmodule Jido.Examples.GeneratedApproval.Notify do
  @moduledoc "Send the validated request after the pending ID commits."
  use Jido.Plugin
  alias Jido.Examples.GeneratedApproval.Review

  @impl true
  def directives(_opts), do: [Review]

  @impl true
  def dispatch(nil, %Review{id: id}, %{turn_context: %{reviewer: reviewer}}, _opts) do
    signal = Jido.Signal.new!("review.pending", %{id: id}, source: "/examples/generated-approval")
    Jido.Signal.Dispatch.dispatch(signal, reviewer)
  end

  def dispatch(nil, %Review{}, _context, _opts), do: {:error, :missing_reviewer}
end

defmodule Jido.Examples.GeneratedApproval.Release do
  use Jido.Examples.GeneratedApproval.Approval, name: "release_review"
end
