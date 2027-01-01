defmodule Jido.Examples.CodingAgent.Script do
  @moduledoc "Three offline model responses. The test owns the registered mailbox."
  @behaviour Jido.AI.InferenceClient

  @impl true
  def generate_text(model, context, _options) do
    send(__MODULE__, {:model, context.messages})
    results = for %{role: :tool} = msg <- context.messages, into: %{}, do: {msg.tool_call_id, msg.metadata.tool_output}

    {id, message, finish} =
      case results do
        %{"check" => _} ->
          {"finish", ReqLLM.Context.assistant("Review complete."), :stop}

        %{"source" => source} ->
          change = %{
            path: source["path"],
            revision: source["revision"],
            content: String.replace(source["content"], "do: 41", "do: 42")
          }

          batch("propose", [
            ReqLLM.ToolCall.new("change", "edit_file", JSON.encode!(change)),
            read("check", "README.md")
          ])

        _ ->
          batch("inspect", [read("source", "lib/answer.ex"), read("instructions", "README.md")])
      end

    {:ok,
     %ReqLLM.Response{
       id: id,
       model: model,
       context: context,
       message: message,
       finish_reason: finish,
       usage: %{input_tokens: 10, output_tokens: 5, total_tokens: 15, total_cost: 0.0}
     }}
  end

  defp read(id, path), do: ReqLLM.ToolCall.new(id, "read_file", JSON.encode!(%{path: path}))
  defp batch(id, calls), do: {id, ReqLLM.Context.assistant("", tool_calls: calls), :tool_calls}

  @impl true
  def evaluation_models, do: []

  for {name, arity} <- Jido.AI.InferenceClient.behaviour_info(:callbacks),
      {name, arity} not in [generate_text: 3, evaluation_models: 0] do
    @impl true
    def unquote(name)(unquote_splicing(Macro.generate_arguments(arity, __MODULE__))),
      do: {:error, :not_supported}
  end
end
