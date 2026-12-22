defmodule Jido.Examples.Deliberation do
  @moduledoc "Build one round of review for a design jury."
  alias Jido.Flow.Builder, as: Flow
  alias Jido.Flow.Ref
  alias Jido.Joi
  alias __MODULE__.{CastVerdict, Converse, EvaluateConsensus, UpdateBeliefs}

  def build do
    Flow.new("deliberation",
      schema: Joi.object(%{jurors: Joi.list(juror()) |> Joi.min(1) |> Joi.max(12)}),
      output_schema: Joi.object(%{decision: Joi.enum([:approved, :no_consensus]), votes: Joi.list(vote())})
    )
    |> Flow.reduce(:discussion, Converse, over: :jurors)
    |> Flow.map(:beliefs, UpdateBeliefs, over: :jurors)
    |> Flow.map(:votes, CastVerdict, shared: Ref.result(:discussion))
    |> Flow.step(:consensus, EvaluateConsensus)
    |> Flow.output(Ref.result(:consensus))
    |> Flow.build()
  end

  def juror, do: Joi.object(%{id: Joi.string(), finding: Joi.string(), requires: Joi.string()})
  def belief, do: Joi.object(%{id: Joi.string(), satisfied: Joi.boolean()})
  def vote, do: Joi.object(%{id: Joi.string(), vote: Joi.enum([:approve, :undecided])})
end

defmodule Jido.Examples.Deliberation.Converse do
  alias Jido.Examples.Deliberation
  alias Jido.Joi

  use Jido.Action,
    name: "jury_converse",
    schema: Joi.object(%{item: Deliberation.juror(), acc: Joi.map()})

  @impl true
  def run(%{item: juror, acc: acc}, _context) do
    findings = Map.get(acc, :findings, [])
    {:ok, %{findings: [juror.finding | findings]}}
  end
end

defmodule Jido.Examples.Deliberation.UpdateBeliefs do
  alias Jido.Examples.Deliberation
  alias Jido.Joi

  use Jido.Action,
    name: "jury_update_beliefs",
    schema: Joi.object(%{item: Deliberation.juror(), shared: Joi.object(%{findings: Joi.list(Joi.string())})}),
    output_schema: Deliberation.belief()

  @impl true
  def run(%{item: juror, shared: discussion}, _context) do
    {:ok, %{id: juror.id, satisfied: juror.requires in discussion.findings}}
  end
end

defmodule Jido.Examples.Deliberation.CastVerdict do
  alias Jido.Examples.Deliberation
  alias Jido.Joi

  use Jido.Action,
    name: "jury_cast_verdict",
    schema: Joi.object(%{item: Deliberation.belief(), shared: Joi.object(%{findings: Joi.list(Joi.string())})}),
    output_schema: Deliberation.vote()

  @impl true
  def run(%{item: belief, shared: discussion}, _context) do
    approved = belief.satisfied and "blocked" not in discussion.findings
    {:ok, %{id: belief.id, vote: if(approved, do: :approve, else: :undecided)}}
  end
end

defmodule Jido.Examples.Deliberation.EvaluateConsensus do
  alias Jido.Examples.Deliberation
  alias Jido.Joi

  use Jido.Action,
    name: "jury_evaluate_consensus",
    schema: Joi.object(%{votes: Joi.list(Deliberation.vote()) |> Joi.min(1) |> Joi.max(12)})

  @impl true
  def run(%{votes: votes}, _context) do
    unanimous = Enum.all?(votes, &(&1.vote == :approve))
    {:ok, %{decision: if(unanimous, do: :approved, else: :no_consensus), votes: votes}}
  end
end
