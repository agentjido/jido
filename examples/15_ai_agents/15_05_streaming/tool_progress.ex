defmodule Jido.Examples.AI.Streaming.Progress do
  @moduledoc "Project one in-memory request to a local UI without forwarding model or tool content."

  alias Jido.Signal
  @result [:jido, :ai, :tool, :result]

  def run(server, request, receiver) do
    handler = {__MODULE__, request.id}

    context = %{
      progress: {request.id, receiver},
      jido_ai_dispatch: {:pid, target: receiver, message_format: &stream/1}
    }

    with :ok <- :telemetry.attach(handler, @result, &__MODULE__.result/4, context.progress) do
      try do
        Jido.AgentServer.call(server, request, turn_id: request.id, context: context, timeout: 10_000)
      after
        :telemetry.detach(handler)
      end
    end
  end

  def result(@result, _measurements, %{request_id: id, turn_id: id} = meta, {id, _} = progress) do
    event =
      case meta do
        %{rejection_stage: :tool_call} -> :refused
        %{status: :error} -> :failed
        %{status: :ok} -> :finished
      end

    publish(progress, meta.tool_call_id, event)
  end

  def result(_, _, _, _), do: :ok

  def publish({request_id, receiver}, call_id, event) do
    data = %{request_id: request_id, call_id: call_id, event: event}
    signal = Signal.new!("example.streaming.tool", data, source: "/examples/15/05")
    Signal.Dispatch.dispatch(signal, {:pid, target: receiver, message_format: &{:progress, &1.data}})
  end

  defp stream(%{data: data}) do
    info = Map.take(data, [:request_id, :stream_id, :sequence])

    case data do
      %{chunk: %{type: :tool_call, metadata: %{id: id}}} when is_binary(id) ->
        {:progress, Map.merge(info, %{call_id: id, event: :proposed})}

      _ ->
        {:progress, Map.put(info, :event, :stream)}
    end
  end
end

defmodule Jido.Examples.AI.Streaming.Read do
  @moduledoc "Report entry to a read tool before looking up the selected item."
  alias Jido.Joi
  alias Jido.Examples.AI.Streaming.Progress

  use Jido.Action,
    name: "read_item",
    description: "Read one item by key",
    schema: Joi.object(%{key: Joi.string()}),
    output_schema: Joi.object(%{value: Joi.string()})

  @impl Jido.Action
  def run(%{key: key}, context) do
    _ = Progress.publish(context.progress, context.jido_tool_call_id, :started)
    if key == "public", do: {:ok, %{value: "item text"}}, else: {:error, :missing_item}
  end
end

defmodule Jido.Examples.AI.Streaming.Authorize do
  @moduledoc "Refuse access to a private item before the tool starts."
  alias Jido.Joi

  use Jido.Action,
    name: "allow_read",
    description: "Check the requested item",
    schema: Joi.object(%{call: Joi.map(), tool: Joi.map()})

  @impl Jido.Action
  def run(%{call: %{params: %{key: "private"}}}, _context), do: {:ok, %{allowed: false, reason: "Access denied"}}
  def run(_params, _context), do: {:ok, %{allowed: true}}
end

defmodule Jido.Examples.AI.Streaming.Reader do
  @moduledoc "A streaming Agent with one round of up to three reads."

  use Jido.AI.Agent, name: "streaming_reader"

  ai do
    reasoning Jido.AI.Reasoning.ReAct do
      model "openai:gpt-4o-mini"
      instructions "Read the selected items and summarize the results."

      limits do
        elapsed_ms(5_000)
        model_calls 2
        tool_rounds 1
        tool_calls 3
      end
    end

    tools do
      action Jido.Examples.AI.Streaming.Read
    end
  end

  def jido_react_guards, do: %{tool_call: Jido.Examples.AI.Streaming.Authorize}
end
