defmodule Jido.AI.Context.Composition do
  @moduledoc false

  alias Jido.AI.Context
  alias ReqLLM.Context, as: Messages
  alias ReqLLM.Message
  alias ReqLLM.Message.ContentPart

  @task_operation "public-history-and-task"

  @spec compose(term(), term()) :: {:ok, Context.t()} | {:error, term()}
  def compose(task, options) when is_list(options) do
    with :ok <- validate_task(task),
         {:ok, opts} <- options(options),
         {:ok, profile} <- profile(opts[:profile], opts[:character]),
         {:ok, history} <- history(opts[:history], opts[:history_limit]),
         {:ok, context} <- Context.new(Messages.new(profile)),
         {:ok, enriched, evidence} <- recall(context, opts[:recall]) do
      Context.transform(enriched, @task_operation, fn _ ->
        Messages.new(profile ++ evidence ++ history ++ [Messages.user(task)])
      end)
    end
  end

  def compose(_, _), do: {:error, :invalid_task}

  defp validate_task(task) when is_binary(task) and task != "", do: :ok

  defp validate_task([_ | _] = parts) do
    if not List.improper?(parts) and Enum.all?(parts, &valid_task_part?/1),
      do: :ok,
      else: {:error, :invalid_task}
  end

  defp validate_task(_), do: {:error, :invalid_task}

  # Check the task before the recall callback can read private records.
  # Reasoning and provider replay blocks belong to model responses.
  defp valid_task_part?(%ContentPart{} = part) do
    match?({:ok, ^part}, Jido.Joi.parse(ContentPart.schema(), part)) and user_content?(part)
  end

  defp valid_task_part?(_), do: false

  defp user_content?(%{type: :text, text: text}), do: is_binary(text) and text != ""
  defp user_content?(%{type: type, url: url}) when type in [:image_url, :video_url], do: is_binary(url) and url != ""
  defp user_content?(%{type: :file, file_id: id}) when is_binary(id) and id != "", do: true
  defp user_content?(%{type: type, data: data}) when type in [:image, :file], do: is_binary(data) and data != ""
  defp user_content?(_), do: false

  defp options(opts) do
    with true <- Keyword.keyword?(opts),
         {:ok, valid} <- Keyword.validate(opts, [:profile, :character, :recall, :history_limit, history: []]) do
      {:ok, valid}
    else
      _ -> {:error, :invalid_context_options}
    end
  end

  defp profile(profile, nil), do: profile(profile)

  defp profile(nil, text) when is_binary(text) and text != "", do: {:ok, [Messages.system(text)]}
  defp profile(nil, _), do: {:error, :invalid_profile}
  defp profile(_, _), do: {:error, :conflicting_profiles}

  defp profile(nil), do: {:ok, []}

  defp profile(%Messages{messages: messages}), do: project(messages, [:system], :invalid_profile)

  defp profile(_), do: {:error, :invalid_profile}

  defp history(messages, nil), do: project(messages, [:user, :assistant], :invalid_history)

  defp history(messages, limit) when is_list(messages) do
    cond do
      List.improper?(messages) -> {:error, :invalid_history}
      is_integer(limit) and limit >= 0 -> project(Enum.take(messages, -limit), [:user, :assistant], :invalid_history)
      true -> {:error, :invalid_history_limit}
    end
  end

  defp history(_, _), do: {:error, :invalid_history}

  # A grant adds evidence to the existing profile. Only the selected text
  # belongs in the next request, even when the callback adds metadata.
  defp evidence([same | messages], [same | profile]), do: evidence(messages, profile)
  defp evidence(messages, []), do: project(messages, [:user, :assistant], :invalid_recall)
  defp evidence(_, _), do: {:error, :invalid_recall}

  # Rebuild the message so tool calls, private metadata and reasoning never ride along.
  defp project(messages, roles, reason, acc \\ [])
  defp project([], _roles, _reason, acc), do: {:ok, Enum.reverse(acc)}

  defp project(
         [%Message{role: role, content: [%ContentPart{type: :text, text: text}], tool_calls: calls} | rest],
         roles,
         reason,
         acc
       )
       when is_binary(text) and calls in [nil, []] do
    if role in roles do
      project(rest, roles, reason, [Messages.text(role, text) | acc])
    else
      {:error, reason}
    end
  end

  defp project(_, _, reason, _), do: {:error, reason}

  defp recall(context, nil), do: {:ok, context, []}

  defp recall(%Context{id: id} = context, fun) when is_function(fun, 1) do
    case fun.(context) do
      {:ok, %{context: %Context{id: ^id, stage: :open, request: request} = updated, recall: %{decision: :allowed}}}
      when not is_map_key(updated.operations, @task_operation) ->
        with %{context: %Messages{messages: messages, tools: []}} <- request,
             {:ok, added} <- evidence(messages, context.request.context.messages),
             {:ok, valid} <- Context.validate(updated) do
          {:ok, valid, added}
        else
          _ -> {:error, :invalid_recall}
        end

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
