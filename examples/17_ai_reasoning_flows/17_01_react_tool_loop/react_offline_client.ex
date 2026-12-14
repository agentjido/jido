defmodule Jido.Examples.AI.ReActOfflineClient do
  @moduledoc "Requests two local tools, then returns one deterministic answer."

  @behaviour Jido.AI.InferenceClient

  alias Jido.Examples.Support.OfflineInferenceClient, as: Offline

  @impl true
  def generate_text(model, context, _options) do
    results =
      for %{role: :tool} = message <- ReqLLM.Context.to_list(context), into: %{} do
        {message.tool_call_id, message.metadata[:tool_output]}
      end

    case results do
      %{"add-1" => %{"value" => sum}, "multiply-1" => %{"value" => product}}
      when is_number(sum) and is_number(product) ->
        answer = ReqLLM.Context.assistant("Results: #{sum} and #{product}.")
        response(model, context, answer, :stop)

      empty when map_size(empty) == 0 ->
        # The names select the Actions in ../../support/arithmetic_tools.ex.
        calls = [
          ReqLLM.ToolCall.new("add-1", "add", ~s({"left":2,"right":3})),
          ReqLLM.ToolCall.new("multiply-1", "multiply", ~s({"left":4,"right":5}))
        ]

        response(model, context, ReqLLM.Context.assistant("", tool_calls: calls), :tool_calls)

      _ ->
        {:error, :invalid_tool_results}
    end
  end

  for {name, arity} <- Jido.AI.InferenceClient.behaviour_info(:callbacks), {name, arity} != {:generate_text, 3} do
    args = Macro.generate_arguments(arity, __MODULE__)
    @impl true
    defdelegate unquote(name)(unquote_splicing(args)), to: Offline
  end

  defp response(model, context, message, finish_reason) do
    {:ok,
     %ReqLLM.Response{
       id: "offline-react",
       model: model,
       context: ReqLLM.Context.append(context, message),
       finish_reason: finish_reason,
       message: message,
       usage: %{input_tokens: 8, output_tokens: 4}
     }}
  end
end
