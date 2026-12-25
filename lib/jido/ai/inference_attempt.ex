defmodule Jido.AI.InferenceAttempt do
  @moduledoc false

  # The prepared request stays stable. Only the options passed to the
  # client change as each Plugin wraps the next operation.
  @callback around(term(), term(), map(), keyword(), (keyword() -> term())) :: term()

  # Admission wraps replay so each replayed attempt also uses a permit.
  @plugins [{Jido.Plugin.InferenceBudget, :jido_ai_budget}, {Jido.Plugin.InferenceRecording, :jido_ai_recording}]

  @spec call(map() | nil, term(), map(), (keyword() -> term())) :: term()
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

  # Live and replayed attempts must make the same retry decision. Only the
  # classification belongs in a fixture, never the provider exception.
  @doc false
  @spec failure(term()) :: {atom(), boolean()}
  def failure({:recorded_failure, category, retryable}) when is_atom(category) and is_boolean(retryable),
    do: {category, retryable}

  def failure(reason), do: {category(reason), retryable?(reason)}

  @retryable_statuses [408, 409, 425, 429, 500, 502, 503, 504]
  @retryable_transport_reasons [
    :closed,
    :connect_timeout,
    :econnrefused,
    :enetdown,
    :enetunreach,
    :ehostunreach,
    :nxdomain,
    :timeout
  ]

  defp retryable?(%ArgumentError{}), do: false
  defp retryable?(%ReqLLM.Error.API.Timeout{}), do: true
  defp retryable?(%ReqLLM.Error.API.Request{retryable: true}), do: true

  defp retryable?(%ReqLLM.Error.API.Request{status: status})
       when status in @retryable_statuses,
       do: true

  defp retryable?(%ReqLLM.Error.API.Request{cause: cause}) when not is_nil(cause),
    do: retryable?(cause)

  defp retryable?(%ReqLLM.Error.API.Stream{cause: cause}) when not is_nil(cause),
    do: retryable?(cause)

  defp retryable?(%Req.TransportError{reason: reason}), do: retryable?(reason)
  defp retryable?(reason) when reason in @retryable_transport_reasons, do: true

  defp retryable?(reason) do
    text = reason |> inspect() |> String.downcase()

    Enum.any?(
      ["timeout", "overload", "rate_limit", "rate limit", "unavailable", "closed"],
      &String.contains?(text, &1)
    )
  end

  defp category(%ArgumentError{}), do: :provider_error
  defp category(%ReqLLM.Error.API.Timeout{}), do: :timeout
  defp category(%ReqLLM.Error.API.Request{status: 429}), do: :rate_limit

  defp category(%ReqLLM.Error.API.Request{status: status})
       when status in [500, 502, 503, 504],
       do: :unavailable

  defp category(%ReqLLM.Error.API.Request{}), do: :provider_error
  defp category(%Req.TransportError{reason: reason}), do: category(reason)
  defp category(:timeout), do: :timeout

  defp category(reason) do
    text = reason |> inspect() |> String.downcase()

    cond do
      String.contains?(text, "timeout") -> :timeout
      String.contains?(text, "rate") -> :rate_limit
      String.contains?(text, "overload") -> :overloaded
      String.contains?(text, "unavailable") -> :unavailable
      true -> :provider_error
    end
  end
end
