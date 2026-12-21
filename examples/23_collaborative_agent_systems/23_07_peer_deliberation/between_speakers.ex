defmodule Jido.Examples.ReleaseReview.BetweenSpeakers do
  @moduledoc "One round in which every accepted statement changes the next turn."
  alias Jido.Examples.ReleaseReview.Panel
  alias Jido.Flow.Builder, as: Flow
  alias Jido.Flow.Ref
  alias Jido.Joi

  defmodule Speak do
    use Jido.Action, name: "request_or_confirm", schema: Joi.object(%{item: Joi.string(), acc: Joi.map()})

    @impl true
    def run(%{item: id, acc: board}, _) do
      reviewer = Map.fetch!(board.roster, id)

      if reviewer.state.pass do
        {:ok, %{board: board, targets: [], statement: %{}}}
      else
        status = if reviewer.state.rollback == :unknown, do: :requested, else: :confirmed
        statement = %{speaker: id, rollback: status}
        board = %{board | statements: board.statements ++ [statement]}
        {:ok, %{board: board, targets: Map.values(board.roster), statement: statement}}
      end
    end
  end

  defmodule Hear do
    use Jido.Action,
      name: "receive_rollback_status",
      schema: Joi.object(%{item: Joi.struct(Jido.Agent), shared: Joi.map()})

    @impl true
    def run(%{item: reviewer, shared: statement}, _) do
      signal = Panel.Reviewer.hear_signal!(%{rollback: statement.rollback})

      with {:ok, next, []} <- Jido.Agent.cmd(reviewer, signal, []) do
        {:ok, %{id: next.id, agent: next}}
      end
    end
  end

  defmodule UpdateRoster do
    use Jido.Action,
      name: "update_release_roster",
      schema: Joi.object(%{board: Joi.map(), updates: Joi.list(Joi.map())})

    @impl true
    def run(%{board: board, updates: updates}, _) do
      updated = Map.new(updates, &{&1.id, &1.agent})
      {:ok, %{board | roster: Map.merge(board.roster, updated)}}
    end
  end

  def run(agents, vote_action \\ Panel.Vote, context \\ %{}) do
    with {:ok, input} <- Panel.prepare(agents, 1),
         {:ok, result} <-
           Jido.Exec.run(discussion(vote_action), input, context, max_concurrency: 2, deadline_ms: 10_000) do
      Panel.tally(result.board, result.results)
    end
  end

  defp discussion(vote_action) do
    Flow.new("review_with_updates")
    |> Flow.reduce(:discussion, turn(), over: :order, initial: Ref.input([]))
    |> Flow.map(:votes, vote_action,
      over: :order,
      params: %{id: Ref.item(), board: Ref.result(:discussion)},
      on_error: :collect_errors
    )
    |> Flow.output(%{board: Ref.result(:discussion), results: Ref.result(:votes)})
    |> Flow.build!()
  end

  defp turn do
    Flow.new("ordered_release_turn")
    |> Flow.step(:speak, Speak)
    |> Flow.map(:updates, Hear, over: Ref.result(:speak, :targets), shared: Ref.result(:speak, :statement))
    |> Flow.step(:roster, UpdateRoster, params: %{board: Ref.result(:speak, :board), updates: Ref.result(:updates)})
    |> Flow.output(Ref.result(:roster))
    |> Flow.build!()
  end
end
