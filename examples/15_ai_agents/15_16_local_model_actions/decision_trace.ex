defmodule Jido.Examples.ReleaseReview.DecisionTrace do
  @moduledoc "Follow one reviewer Signal to a private candidate ballot."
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

  def review(task, config) do
    agent = Reviewer.instantiate!(id: Jido.Id.uuid7())
    signal = Reviewer.decide_signal!(%{task: task})
    table = :ets.new(:attempts, [:public, :ordered_set])
    handler = {__MODULE__, agent.id}
    :ok = :telemetry.attach_many(handler, @events, &__MODULE__.observe/4, {agent.id, table})

    try do
      result = Jido.Agent.cmd(agent, signal, context: config, max_concurrency: 1, deadline_ms: 95_000)
      attempts = for {_, event} <- :ets.tab2list(table), do: event
      %{signal: signal.type, attempts: attempts, decision: decision(result)}
    after
      :telemetry.detach(handler)
      :ets.delete(table)
    end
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
