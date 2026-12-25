defmodule Jido.AI.Context.Composition do
  @moduledoc false

  alias Jido.AI.Context
  alias ReqLLM.Context, as: Messages
  alias ReqLLM.Message
  alias ReqLLM.Message.ContentPart

  @task_operation "public-history-and-task"

  @spec compose(term(), term()) :: {:ok, Context.t()} | {:error, term()}
  def compose(task, options) when is_binary(task) and task != "" and is_list(options) do
    with {:ok, opts} <- options(options),
         {:ok, profile} <- profile(opts[:profile]),
         {:ok, history} <- history(opts[:history], opts[:history_limit]),
         {:ok, context} <- Context.new(Messages.new(profile)),
         {:ok, enriched} <- recall(context, opts[:recall]),
         {:ok, evidence} <- evidence(enriched.request.context, profile) do
      Context.transform(enriched, @task_operation, fn _ ->
        Messages.new(profile ++ evidence ++ history ++ [Messages.user(task)])
      end)
    end
  end

  def compose(_, _), do: {:error, :invalid_task}

  defp options(opts) do
    with true <- Keyword.keyword?(opts) and length(opts) == map_size(Map.new(opts)),
         {:ok, valid} <- Keyword.validate(opts, [:profile, :recall, :history_limit, history: []]) do
      {:ok, valid}
    else
      _ -> {:error, :invalid_context_options}
    end
  end

  defp profile(nil), do: {:ok, []}

  defp profile(%Messages{messages: messages}) when is_list(messages) do
    if List.improper?(messages), do: {:error, :invalid_profile}, else: project(messages, [:system], :invalid_profile)
  end

  defp profile(_), do: {:error, :invalid_profile}

  defp history(messages, limit) when is_list(messages) do
    cond do
      List.improper?(messages) -> {:error, :invalid_history}
      is_nil(limit) -> project(messages, [:user, :assistant], :invalid_history)
      is_integer(limit) and limit >= 0 -> project(Enum.take(messages, -limit), [:user, :assistant], :invalid_history)
      true -> {:error, :invalid_history_limit}
    end
  end

  defp history(_, _), do: {:error, :invalid_history}

  # A grant adds evidence to the existing profile. Only the selected text
  # belongs in the next request, even when the callback adds metadata.
  defp evidence(%Messages{messages: messages, tools: []}, profile) do
    case Enum.split(messages, length(profile)) do
      {^profile, added} -> project(added, [:user, :assistant], :invalid_recall)
      _ -> {:error, :invalid_recall}
    end
  end

  defp evidence(_, _), do: {:error, :invalid_recall}

  # Rebuild the message so tool calls, private metadata and reasoning never ride along.
  defp project(messages, roles, reason) do
    Enum.reduce_while(messages, {:ok, []}, fn message, {:ok, acc} ->
      case project_text(message, roles) do
        {:ok, public} -> {:cont, {:ok, [public | acc]}}
        :error -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, reversed} -> {:ok, Enum.reverse(reversed)}
      error -> error
    end
  end

  defp project_text(%Message{role: role, content: [%ContentPart{type: :text, text: text}], tool_calls: calls}, roles)
       when is_binary(text) and calls in [nil, []] do
    if role in roles, do: {:ok, plain_text(role, text)}, else: :error
  end

  defp project_text(_, _), do: :error

  defp plain_text(:user, text), do: Messages.user(text)
  defp plain_text(:assistant, text), do: Messages.assistant(text)
  defp plain_text(:system, text), do: Messages.system(text)

  defp recall(context, nil), do: {:ok, context}

  defp recall(%Context{id: id} = context, fun) when is_function(fun, 1) do
    case fun.(context) do
      {:ok, %{context: %Context{id: ^id, stage: :open} = updated, recall: %{decision: :allowed}}}
      when not is_map_key(updated.operations, @task_operation) ->
        Context.validate(updated)

      {:ok, %{recall: %{decision: reason}}} when is_atom(reason) and reason != :allowed ->
        {:error, {:recall, reason}}

      {:error, _} = error ->
        error

      _ ->
        {:error, :invalid_recall}
    end
  end

  defp recall(_, _), do: {:error, :invalid_recall}
end
