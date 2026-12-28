defmodule Jido.AI.InferenceAttempt do
  @moduledoc false

  # The prepared request stays stable. Only the options passed to the
  # client change as each Plugin wraps the next operation.
  @callback around(term(), term(), map(), keyword(), (keyword() -> term())) :: term()

  @doc false
  @spec with_owner((-> term()), (pid() -> result)) :: result when result: term()
  def with_owner(init, fun) do
    {:ok, owner} = Agent.start_link(init)

    try do
      fun.(owner)
    after
      Process.unlink(owner)
      Agent.stop(owner)
    end
  end

  # Build from the inside out so each replayed attempt also needs a permit.
  @plugins [{Jido.Plugin.InferenceRecording, :jido_ai_recording}, {Jido.Plugin.InferenceBudget, :jido_ai_budget}]

  @spec call(map() | nil, term(), map(), (keyword() -> term())) :: term()
  def call(context, operation, request, invoke) do
    context = context || %{}
    inputs = Map.get(context, :plugin_inputs, %{})

    chain =
      Enum.reduce(@plugins, invoke, fn {plugin, key}, next ->
        if Map.has_key?(context, key) or match?(%Jido.Plugin.Input{prepared: :required}, inputs[plugin]) do
          handle = Map.get(context, key)
          &plugin.around(handle, operation, request, &1, next)
        else
          next
        end
      end)

    chain.(request.options)
  end

  # Live and replayed attempts must make the same retry decision. Only the
  # classification belongs in a fixture, never the provider exception.
  @doc false
  @spec failure(term()) :: {atom(), boolean()}
  def failure({:recorded_failure, category, retryable}) when is_atom(category) and is_boolean(retryable),
    do: {category, retryable}

  def failure(reason), do: classify(reason)

  @retryable_statuses [408, 409, 425, 429, 500, 502, 503, 504]
  @retryable_transport ~w(closed connect_timeout econnrefused enetdown enetunreach ehostunreach nxdomain timeout)a
  @retryable_text ["timeout", "overload", "rate_limit", "rate limit", "unavailable", "closed"]

  defp classify(%ArgumentError{}), do: {:provider_error, false}
  defp classify(%ReqLLM.Error.API.Timeout{}), do: {:timeout, true}
  defp classify(%Req.TransportError{reason: reason}), do: classify(reason)

  defp classify(%ReqLLM.Error.API.Request{} = error) do
    retryable = error.retryable == true or error.status in @retryable_statuses or retry_cause?(error)
    {http_category(error.status), retryable}
  end

  defp classify(%ReqLLM.Error.API.Stream{cause: cause} = error) when not is_nil(cause),
    do: {category(describe(error)), retry_cause?(error)}

  defp classify(reason) do
    text = describe(reason)
    {category(text), reason in @retryable_transport or String.contains?(text, @retryable_text)}
  end

  defp retry_cause?(%{cause: nil} = error), do: String.contains?(describe(error), @retryable_text)
  defp retry_cause?(%{cause: cause}), do: elem(classify(cause), 1)

  defp http_category(429), do: :rate_limit
  defp http_category(status) when status in [500, 502, 503, 504], do: :unavailable
  defp http_category(_), do: :provider_error

  defp describe(reason), do: reason |> inspect() |> String.downcase()

  defp category(text) do
    cond do
      String.contains?(text, "timeout") -> :timeout
      String.contains?(text, "rate") -> :rate_limit
      String.contains?(text, "overload") -> :overloaded
      String.contains?(text, "unavailable") -> :unavailable
      true -> :provider_error
    end
  end
end
