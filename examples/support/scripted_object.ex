defmodule Jido.Examples.Support.ScriptedObject do
  @moduledoc "Supply synthetic object replies and count the requests at the inference boundary."

  def run(replies, fun) do
    {:ok, script} = Agent.start_link(fn -> {replies, []} end)

    try do
      generate = fn model, context, schema, options ->
        call = %{model: model, messages: context.messages, schema: schema, options: options}

        Agent.get_and_update(script, fn
          {[reply | rest], calls} -> {reply, {rest, [call | calls]}}
          {[], calls} -> {{:error, :unexpected_call}, {[], [call | calls]}}
        end)
      end

      result = fun.(generate)
      {_, calls} = Agent.get(script, & &1)

      if length(calls) != length(replies) do
        raise "expected #{length(replies)} object calls, got #{length(calls)}"
      end

      {result, Enum.reverse(calls)}
    after
      Agent.stop(script)
    end
  end
end
