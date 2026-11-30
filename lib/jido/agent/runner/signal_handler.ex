defmodule Jido.Agent.Runner.SignalHandler do
  @moduledoc false
  use Jido.Action,
    name: "agent_signal_handler",
    schema: Zoi.object(%{handler: Zoi.any()}, unrecognized_keys: :preserve)

  @impl Jido.Action
  def run(%{handler: %{kind: :forward, target: target}}, context) do
    with {:ok, directive} <- forward(target, context.signal) do
      {:ok, context.agent_state, [directive]}
    end
  end

  def run(%{handler: handler}, context) do
    with {:ok, signal} <- output(handler, context.signal) do
      {:ok, context.agent_state, [Jido.Agent.Directive.emit(signal)]}
    end
  end

  defp output(%{kind: :transform, target: {module, fun, 1}}, signal) do
    case apply(module, fun, [signal]) do
      {:ok, %Jido.Signal{} = output} ->
        {:ok, output}

      {:error, _} = error ->
        error

      _ ->
        Jido.Error.validation_result(
          :invalid_result,
          [],
          "Transform must return {:ok, Signal} or {:error, reason}"
        )
    end
  end

  defp forward(%{kind: :agent, name: name}, signal),
    do: {:ok, Jido.Agent.Directive.emit(signal, {:agent, name})}

  defp forward(%{kind: :parent}, signal),
    do: {:ok, Jido.Agent.Directive.emit(signal, :parent)}
end
