defmodule Jido.AI.InferenceAttempt do
  @moduledoc false

  # The prepared request stays stable. Only the options passed to the
  # client change as each Plugin wraps the next operation.
  @callback around(term(), term(), map(), keyword(), (keyword() -> term())) :: term()

  # Admission wraps replay so each replayed attempt also uses a permit.
  @plugins [{Jido.Plugin.InferenceBudget, :jido_ai_budget}, {Jido.Plugin.InferenceRecording, :jido_ai_recording}]

  def call(context, operation, request, invoke) do
    context = context || %{}
    inputs = Map.get(context, :plugin_inputs, %{})

    chain =
      Enum.reduce(Enum.reverse(@plugins), invoke, fn {plugin, key}, next ->
        wrap(plugin, Map.fetch(context, key), inputs[plugin], operation, request, next)
      end)

    chain.(request.options)
  end

  defp wrap(plugin, :error, %Jido.Plugin.Input{prepared: :required}, operation, request, next),
    do: wrap(plugin, {:ok, nil}, nil, operation, request, next)

  defp wrap(_, :error, _, _, _, next), do: next

  defp wrap(plugin, {:ok, handle}, _, operation, request, next),
    do: fn options -> plugin.around(handle, operation, request, options, next) end
end
