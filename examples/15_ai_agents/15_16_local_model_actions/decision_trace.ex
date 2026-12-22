defmodule Jido.Examples.ReleaseReview.DecisionTrace do
  @moduledoc "Follow one reviewer Signal to a private candidate ballot."
  alias Jido.Plugin.InferenceBudget, as: Budget
  alias Jido.Examples.ReleaseReview.LocalVote
  alias Jido.Joi

  defmodule Reviewer do
    use Jido.Agent, name: "traced_release_reviewer"

    state do
      schema Joi.object(%{
               vote: Joi.string() |> Joi.default("pending"),
               usage: Joi.map() |> Joi.default(%{})
             })
    end

    routes do
      signal_source "/examples/release/decision"
      route "release.decide", LocalVote, as: :decide
    end
  end

  @events for phase <- [:start, :stop, :exception], do: [:jido, :action, phase]

  @composed [:release_review, :context, :composed]

  def budget(task, generate) do
    {reviews, report} =
      Budget.with_run([model_calls: 2], fn budget ->
        config = Map.merge(LocalVote.offline(generate), budget)
        for _ <- 1..3, do: review(task, config)
      end)

    events = Enum.flat_map(reviews, & &1.attempts)
    measured = for %{decision: {:ok, result}} <- reviews, is_number(token_count(result.usage)), do: result

    %{
      preparations: Enum.count(events, &(&1.event == :composed)),
      provider_attempts: report.model_calls,
      outcomes: Enum.map(reviews, &outcome(&1.decision)),
      stop_reason: report.stop_reason,
      total_tokens:
        if(length(measured) == report.model_calls and report.unmetered_calls == 0,
          do: report.usage.total_tokens,
          else: :unknown
        ),
      total_cost: if(report.unpriced_calls == 0, do: report.usage.total_cost, else: :unknown)
    }
  end

  # Normalization can fill a missing input or output count with zero.
  def token_count(%{usage_reported: %{input: true, output: true}, total_tokens: n}) when is_number(n), do: n
  def token_count(_), do: :unknown

  defp outcome({:ok, _}), do: :voted
  defp outcome({:error, reason}), do: reason

  def review(task, config) do
    agent = Reviewer.instantiate!(id: Jido.Id.uuid7())
    signal = Reviewer.decide_signal!(%{task: task})
    table = :ets.new(:attempts, [:public, :ordered_set])
    handler = {__MODULE__, agent.id}
    :ok = :telemetry.attach_many(handler, [@composed | @events], &__MODULE__.observe/4, {agent.id, table})

    try do
      result = Jido.Agent.cmd(agent, signal, context: config, max_concurrency: 1, deadline_ms: 95_000)
      attempts = for {_, event} <- :ets.tab2list(table), do: event
      %{signal: signal.type, attempts: attempts, decision: decision(result)}
    after
      :telemetry.detach(handler)
      :ets.delete(table)
    end
  end

  def observe(@composed, _, %{agent_id: id}, {id, table}) do
    :ets.insert(table, {System.unique_integer([:monotonic]), %{event: :composed}})
  end

  def observe([:jido, :action, event], _, %{agent_id: id, action: LocalVote.Vote} = meta, {id, table}) do
    summary = Map.take(meta, [:attempt_id, :node_path, :outcome, :error_type])
    :ets.insert(table, {System.unique_integer([:monotonic]), Map.put(summary, :event, event)})
  end

  def observe(_, _, _, _), do: :ok

  defp decision({:ok, candidate, []}), do: {:ok, Map.take(candidate.state, [:vote, :usage])}

  defp decision({:error, %{details: %{reason: reason}}})
       when reason in [:timeout, :budget, :invalid_answer, :provider_error], do: {:error, reason}

  defp decision({:error, _}), do: {:error, :request_failed}
end
