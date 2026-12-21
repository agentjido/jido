defmodule Jido.Examples.ReleaseReview.Panel do
  @moduledoc "An ordered release discussion followed by independent votes."
  alias Jido.Flow.Builder, as: Flow
  alias Jido.Flow.Ref
  alias Jido.Joi

  defmodule Reviewer do
    use Jido.Agent, name: "release_reviewer"

    state do
      schema Joi.object(%{
               approve_after: Joi.integer() |> Joi.min(1) |> Joi.default(1),
               pass: Joi.boolean() |> Joi.default(false),
               rollback: Joi.enum([:unknown, :requested, :confirmed]) |> Joi.default(:unknown),
               available: Joi.boolean() |> Joi.default(true),
               votes: Joi.list(Joi.enum([:approve, :defer])) |> Joi.default([]),
               heard: Joi.integer() |> Joi.default(0)
             })
    end

    routes do
      signal_source "/examples/release/panel"

      route "release.panel.hear", as: :hear do
        action %{rollback: status},
          schema: Joi.object(%{rollback: Joi.enum([:requested, :confirmed])}),
          context: context do
          {:ok, %{context.agent_state | rollback: status}}
        end
      end

      route "release.panel.vote", as: :vote do
        action %{statements: statements},
          schema: Joi.object(%{statements: Joi.list(Joi.map())}),
          context: context do
          state = context.agent_state

          if state.available do
            choice = if length(state.votes) + 1 >= state.approve_after, do: :approve, else: :defer
            {:ok, %{state | votes: state.votes ++ [choice], heard: length(statements)}}
          else
            {:error, Jido.Error.execution_error("reviewer unavailable")}
          end
        end
      end
    end
  end

  defmodule Speak do
    use Jido.Action, name: "release_statement", schema: Joi.object(%{id: Joi.string(), board: Joi.map()})

    @impl true
    def run(%{id: id, board: board}, _) do
      reviewer = Map.fetch!(board.roster, id)
      text = if reviewer.state.votes == [], do: "Check rollback.", else: "Review the rollback check."
      statement = %{speaker: id, round: board.round + 1, text: text}
      {:ok, %{board | statements: board.statements ++ [statement]}}
    end
  end

  defmodule Vote do
    use Jido.Action, name: "release_ballot", schema: Joi.object(%{id: Joi.string(), board: Joi.map()})

    @impl true
    def run(%{id: id, board: board}, _) do
      reviewer = Map.fetch!(board.roster, id)
      signal = Reviewer.vote_signal!(%{statements: board.statements})

      with {:ok, next, []} <- Jido.Agent.cmd(reviewer, signal, []) do
        {:ok, %{id: next.id, agent: next, choice: List.last(next.state.votes)}}
      end
    end
  end

  defmodule Round do
    use Jido.Flow, name: "release_round", schema: Joi.map()

    flow do
      reduce "discussion",
        collection: input(:order),
        initial: input(),
        action: Speak,
        params: %{id: item(), board: accumulator()}

      map "votes",
        collection: input(:order),
        action: Vote,
        params: %{id: item(), board: result("discussion")},
        on_error: :collect_errors

      step "tally", [board <- result("discussion"), results <- result("votes")] do
        Jido.Examples.ReleaseReview.Panel.tally(board, results)
      end

      output result("tally")
    end
  end

  def tally(board, results) do
    votes = for %{status: :ok, value: vote} <- results, do: vote
    ballots = Map.new(votes, &{&1.id, &1.choice})
    roster = Map.merge(board.roster, Map.new(votes, &{&1.id, &1.agent}))
    missing = board.order -- Map.keys(ballots)
    round = board.round + 1
    choices = ballots |> Map.values() |> Enum.uniq()

    outcome =
      cond do
        missing != [] -> :incomplete
        length(choices) == 1 -> {:agreed, hd(choices)}
        round == board.limit -> :no_consensus
        true -> :continue
      end

    {:ok,
     Map.merge(board, %{
       round: round,
       roster: roster,
       ballots: ballots,
       missing: missing,
       open: outcome == :continue,
       outcome: outcome
     })}
  end

  def seat(id, opts \\ []), do: Reviewer.instantiate!(id: id, state: Map.new(opts))

  def run(agents, limit \\ 3) do
    with {:ok, input} <- prepare(agents, limit) do
      Jido.Exec.run(deliberation(), input, %{}, deadline_ms: 10_000)
    end
  end

  def prepare(agents, limit) do
    order = Enum.map(agents, & &1.id)
    roster = Map.new(agents, &{&1.id, &1})

    if length(order) not in 1..12 or map_size(roster) != length(order) or limit not in 1..5 do
      {:error, :invalid_panel}
    else
      {:ok, %{round: 0, order: order, roster: roster, statements: [], open: true, limit: limit}}
    end
  end

  def deliberation do
    Flow.new("release_panel")
    |> Flow.iterate(:rounds, flow: Round, while: Ref.state(:open), max_iterations: 5)
    |> Flow.output(Ref.result(:rounds, :state))
    |> Flow.build!()
  end
end
