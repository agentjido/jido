defmodule Jido.Examples.ReleaseReview.LocalVote do
  @moduledoc "One typed release decision with an explicit offline or local client."
  alias Jido.{AI, Joi}

  use Jido.Flow, name: "review_local_vote", schema: Joi.object(%{task: Joi.string() |> Joi.min(1)})

  defmodule Vote do
    use Jido.Action,
      name: "review_typed_vote",
      schema: Joi.object(%{task: Joi.string()}),
      output_schema: Joi.object(%{vote: Joi.string(), usage: Joi.map()})

    @decision Joi.object(%{vote: Joi.enum(["approve", "defer", "undecided"])})

    @impl true
    def run(%{task: task}, %{model: model, options: options} = context) do
      with {:ok, prompt} <- AI.Context.compose(task),
           :ok <-
             :telemetry.execute([:release_review, :context, :composed], %{count: 1}, %{agent_id: context[:agent_id]}),
           {:ok, answer} <- AI.generate_object(model, prompt, @decision, Keyword.put(options, :context, context)) do
        {:ok, %{vote: answer.object.vote, usage: answer.usage}}
      else
        {:error, reason} -> {:error, Jido.Error.execution_error("No vote", %{reason: category(reason), retry: false})}
      end
    end

    defp category(:timeout), do: :timeout
    defp category(%ReqLLM.Error.API.Timeout{}), do: :timeout
    defp category({:invalid_object, _}), do: :invalid_answer
    defp category(:invalid_object_response), do: :invalid_answer
    defp category({:budget, _}), do: :budget
    defp category(_), do: :provider_error
  end

  flow do
    step "vote", action: Vote, params: input()
    output result("vote")
  end

  def review(task, config) do
    Jido.Exec.run(__MODULE__, %{task: task}, config, deadline_ms: 95_000, max_concurrency: 1)
  end

  def offline(generate) when is_function(generate, 4),
    do: %{model: "offline:review", options: [generate_object: generate, max_retries: 0]}

  def ollama(id) when is_binary(id) and id != "" do
    %{
      model: %{provider: :ollama, id: id},
      options: [
        base_url: "http://127.0.0.1:11434/v1",
        max_tokens: 128,
        reasoning_effort: :none,
        max_retries: 0,
        receive_timeout: 90_000
      ]
    }
  end
end
