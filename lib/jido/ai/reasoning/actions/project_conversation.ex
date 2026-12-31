defmodule Jido.AI.Reasoning.Actions.ProjectConversation do
  alias Jido.Joi
  @moduledoc "Projects the canonical Thread into one model request."

  alias Jido.AI.{Context, Thread.Projection}

  use Jido.Action,
    id: "jido.ai/reasoning/actions/project-conversation",
    vsn: 1,
    name: "jido_ai_project_conversation",
    description: "Project Session history into model messages",
    schema: Joi.map(),
    output_schema: Joi.map()

  @impl Jido.Action
  def run(%{turn: turn}, _context) do
    with {:ok, session} <- Jido.Session.decode(turn.session),
         {:ok, projection} <- Projection.context(session, turn.context_window),
         {:ok, req_llm_context} <- compose(projection, turn),
         {:ok, context} <- Context.new(req_llm_context, metadata: metadata(session, projection, turn)) do
      {:ok, %{turn: turn, context: context}}
    end
  end

  # Rebuild the public prefix on every call. Keep the current tool exchange
  # intact and never append profile or evidence to the Session.
  defp compose(projection, %{character_profile: profile} = turn) do
    {prior, current} =
      projection.entries
      |> Enum.zip(projection.context.messages)
      |> Enum.split_while(fn {entry, _} -> entry.seq < turn.session_entry_count end)

    history = for {entry, message} <- prior, public?(entry, turn), text = history_text(message), do: text

    with [{%{seq: seq}, %{role: :user, content: task}} | exchange] when seq == turn.session_entry_count <- current,
         {:ok, composed} <- Context.compose(task, character: profile, history: history) do
      messages =
        instruction_messages(turn.instructions) ++
          composed.request.context.messages ++
          Enum.map(exchange, &elem(&1, 1)) ++ repair_messages(turn.repair_instruction)

      ReqLLM.Context.validate(%{projection.context | messages: messages})
    else
      {:error, _} = error -> error
      _ -> {:error, :missing_character_task}
    end
  end

  defp compose(%{context: context}, turn) do
    messages =
      instruction_messages(turn.instructions) ++
        context.messages ++ repair_messages(turn.repair_instruction)

    ReqLLM.Context.validate(%{context | messages: messages})
  end

  defp public?(%{refs: refs}, turn) do
    # Only an absent label can inherit the Agent's audience. Ambiguous
    # labels must never expose a private message.
    case {Map.fetch(refs, :audience), Map.fetch(refs, "audience")} do
      {:error, :error} -> turn.session_owner == :agent
      {{:ok, value}, :error} -> value in [:public, "public"]
      {:error, {:ok, value}} -> value in [:public, "public"]
      _ -> false
    end
  end

  # Preserve the question after a multimodal Turn without replaying
  # attachments, model reasoning, tool calls or private metadata.
  defp history_text(%{role: role, content: parts, tool_calls: calls})
       when role in [:user, :assistant] and calls in [nil, []] do
    texts = for %{type: :text, text: text} <- parts, is_binary(text) and text != "", do: text
    if texts != [], do: ReqLLM.Context.text(role, Enum.join(texts, "\n"))
  end

  defp history_text(_), do: nil

  defp instruction_messages(nil), do: []
  defp instruction_messages(""), do: []

  defp instruction_messages(instructions) do
    [
      ReqLLM.Context.system(instructions,
        metadata: %{jido: %{source: %{type: :agent_instructions}}}
      )
    ]
  end

  defp repair_messages(nil), do: []
  defp repair_messages(""), do: []

  defp repair_messages(instructions) do
    [
      ReqLLM.Context.system(instructions,
        metadata: %{jido: %{source: %{type: :output_repair}}}
      )
    ]
  end

  defp metadata(session, projection, turn) do
    %{
      source: %{
        session_id: session.id,
        session_rev: session.rev,
        thread_id: session.thread.id,
        thread_rev: session.thread.rev
      },
      call: %{
        request_id: turn.request_id,
        run_id: turn.run_id,
        model_call: turn.model_calls + 1
      },
      projection: %{
        limits: turn.context_window,
        decisions: projection.decisions,
        available_messages: projection.available_messages,
        included_messages: projection.included_messages,
        dropped_messages: projection.dropped_messages,
        first_seq: projection.first_seq,
        last_seq: projection.last_seq
      }
    }
  end
end
