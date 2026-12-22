defmodule Jido.Examples.ReleaseReview.Moderator do
  @moduledoc "Bound a release discussion by attempts and accepted statements."
  alias Jido.Joi

  use Jido.Flow,
    name: "moderated_release_review",
    schema:
      Joi.object(%{
        requests: Joi.list(Joi.map()),
        per_speaker: Joi.integer() |> Joi.min(1),
        quorum: Joi.integer() |> Joi.min(1)
      })

  defmodule Admit do
    use Jido.Action,
      name: "moderator_admit",
      schema:
        Joi.object(%{
          request:
            Joi.object(%{
              id: Joi.string(),
              speaker: Joi.string(),
              text: Joi.string(),
              ask: Joi.string() |> Joi.optional(),
              reply_to: Joi.string() |> Joi.optional()
            }),
          board: Joi.map(),
          limit: Joi.integer()
        })

    @impl true
    def run(%{request: request, board: board, limit: limit}, _) do
      board = %{board | attempts: board.attempts + 1}
      count = Map.get(board.counts, request.speaker, 0)

      case reject(request, board, count, limit) do
        nil ->
          {:ok,
           %{
             board
             | statements: board.statements ++ [request],
               counts: Map.put(board.counts, request.speaker, count + 1)
           }}

        reason ->
          {:ok, %{board | rejected: board.rejected ++ [reason]}}
      end
    end

    defp reject(request, board, count, limit) do
      cond do
        String.trim(request.text) == "" -> :silent
        Enum.any?(board.statements, &(&1.id == request.id)) -> :duplicate
        count >= limit -> :speaker_limit
        not invited?(request, board.statements) -> :not_invited
        true -> nil
      end
    end

    defp invited?(%{reply_to: id, speaker: speaker}, statements),
      do: Enum.any?(statements, &(&1.id == id and &1[:ask] == speaker))

    defp invited?(_, _), do: true
  end

  flow do
    reduce "moderate",
      collection: input(:requests),
      initial: %{attempts: 0, counts: %{}, statements: [], rejected: []},
      action: Admit,
      params: %{request: item(), board: accumulator(), limit: input(:per_speaker)}

    step "quorum", [board <- result("moderate"), needed <- input(:quorum)] do
      outcome = if map_size(board.counts) >= needed, do: :quorum, else: :no_quorum
      {:ok, Map.put(board, :outcome, outcome)}
    end

    output result("quorum")
  end

  def moderate(requests, opts \\ []) do
    opts = Keyword.validate!(opts, attempts: 10, per_speaker: 2, quorum: 2)
    attempts = Keyword.fetch!(opts, :attempts)
    if not is_integer(attempts) or attempts < 0, do: raise(ArgumentError, "expected a non-negative attempt limit")
    input = %{requests: Enum.take(requests, attempts), per_speaker: opts[:per_speaker], quorum: opts[:quorum]}
    Jido.Exec.run(__MODULE__, input)
  end
end
