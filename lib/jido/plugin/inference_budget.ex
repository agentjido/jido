defmodule Jido.Plugin.InferenceBudget do
  @moduledoc """
  Share one local allowance across Agent and Flow inference attempts.
  Declare this Plugin on an Agent to require a run context for every call.
  A standalone Flow opts in when the host passes the same context.
  """
  use Jido.Plugin, id: "jido.plugin/inference-budget"
  @behaviour Jido.AI.InferenceAttempt

  alias Jido.AI.{Budget, InferenceAttempt, Usage}

  @impl Jido.Plugin
  def prepare(_turn, _options), do: {:ok, :required}

  @impl Jido.Plugin
  def state_spec([]), do: :none
  def state_spec(_), do: {:error, "pass limits to with_run/2"}

  @limits %{
    model_calls: :max_model_calls,
    elapsed_ms: :max_elapsed_ms,
    input_tokens: :max_input_tokens,
    output_tokens: :max_output_tokens,
    total_tokens: :max_total_tokens,
    total_cost: :max_total_cost
  }

  @doc """
  Share limits across model calls in one local run.

  Pass the context to each Agent or Action that participates in the run.
  The function returns the callback result and a report. Join all tasks
  before the callback returns. The context is valid only for this run.

      {result, report} =
        Jido.Plugin.InferenceBudget.with_run([model_calls: 8, total_tokens: 2000], fn context ->
          Jido.Exec.run(panel, input, context)
        end)

  Supported keys are `:model_calls`, `:elapsed_ms`, `:input_tokens`,
  `:output_tokens`, `:total_tokens` and `:total_cost`. Each attempt reserves
  a call before it starts. Usage arrives on completion, so concurrent calls
  can exceed a token or cost limit. Missing data stops later attempts when
  the corresponding limit is configured. Request limits still apply.
  """
  @spec with_run(keyword(), (map() -> result)) :: {result, map()} when result: term()
  def with_run(limits, fun) when is_function(fun, 1) do
    limits = validate!(limits)

    InferenceAttempt.with_owner(fn -> initial(limits) end, fn owner ->
      result = fun.(%{jido_ai_budget: owner})
      {result, Agent.get(owner, &report/1)}
    end)
  end

  @impl Jido.AI.InferenceAttempt
  def around(owner, _operation, _request, options, fun) do
    with {:ok, remaining} <- reserve(owner) do
      # A provider can block. Only admission and accounting run in the owner.
      try do
        result = fun.(bound(options, remaining))
        complete(owner, usage(result))
        result
      catch
        kind, error ->
          complete(owner, nil)
          :erlang.raise(kind, error, __STACKTRACE__)
      end
    end
  end

  defp validate!(limits) do
    unless Keyword.keyword?(limits) and length(limits) == map_size(Map.new(limits)) and
             Enum.all?(limits, &limit?/1) do
      raise ArgumentError, "expected unique non-negative run limits"
    end

    Map.new(limits, fn {key, value} -> {Map.fetch!(@limits, key), value} end)
  end

  defp limit?({:total_cost, value}), do: is_number(value) and value >= 0
  defp limit?({:elapsed_ms, value}), do: is_integer(value) and value > 0
  defp limit?({key, value}), do: is_map_key(@limits, key) and is_integer(value) and value >= 0

  defp initial(limits) do
    Map.merge(limits, %{
      model_calls: 0,
      started_at_ms: now(),
      callers: [],
      usage: Usage.zero(),
      stop_reason: nil,
      unpriced_calls: 0,
      unmetered_calls: 0
    })
  end

  defp reserve(owner) when is_pid(owner) and node(owner) == node() do
    caller = self()
    Agent.get_and_update(owner, &admit(settle_exits(&1), caller))
  catch
    :exit, _ -> {:error, {:budget, :closed}}
  end

  defp reserve(_), do: {:error, {:budget, :closed}}

  defp admit(%{stop_reason: reason} = state, _caller) when not is_nil(reason),
    do: {{:error, {:budget, reason}}, state}

  defp admit(state, caller) do
    time = now()

    case Budget.before_model(state, time) do
      :ok ->
        next = %{state | model_calls: state.model_calls + 1, callers: [caller | state.callers]}
        {{:ok, Budget.remaining_elapsed_ms(state, time)}, next}

      {:error, reason, _message} ->
        {{:error, {:budget, reason}}, %{state | stop_reason: reason}}
    end
  end

  defp bound(options, remaining) do
    options = Keyword.put(options, :max_retries, 0)

    if remaining do
      Keyword.update(options, :total_timeout, remaining, &min(&1, remaining))
    else
      options
    end
  end

  defp usage({:ok, %{usage: usage}}), do: usage
  defp usage(_result), do: nil

  defp complete(owner, raw) do
    normalized = Usage.normalize(raw)
    charged = nonnegative(normalized)
    caller = self()

    Agent.update(owner, fn state ->
      callers = List.delete(state.callers, caller)
      next = %{state | callers: callers, usage: Usage.add_normalized(state.usage, charged)}
      account_missing(next, counter?(normalized[:total_cost]), metered?(state, raw, normalized), 1)
    end)
  catch
    :exit, _ -> :ok
  end

  # Malformed counters must never reduce the amount already spent.
  defp nonnegative(usage) do
    Map.new(usage, fn
      {:cache_write_tokens_by_ttl, groups} when is_map(groups) -> {:cache_write_tokens_by_ttl, nonnegative(groups)}
      {key, value} when is_number(value) and value < 0 -> {key, 0}
      field -> field
    end)
  end

  defp metered?(state, raw, usage) do
    flags = Usage.measurements(raw, usage)
    input = flags.input and tokens?(usage.input_tokens)
    output = flags.output and tokens?(usage.output_tokens)
    total = ((input and output) or flags.total) and consistent_total?(usage)

    Enum.any?([flags.input, flags.output, flags.total]) and
      measured?(state, :max_input_tokens, input) and
      measured?(state, :max_output_tokens, output) and
      measured?(state, :max_total_tokens, total)
  end

  defp measured?(state, limit, available?), do: available? or not Map.has_key?(state, limit)

  defp consistent_total?(usage) do
    tokens?(usage.total_tokens) and tokens?(usage.input_tokens) and tokens?(usage.output_tokens) and
      tokens?(usage.tool_use_input_tokens) and
      usage.total_tokens >= usage.input_tokens + usage.output_tokens + usage.tool_use_input_tokens
  end

  defp tokens?(value), do: is_integer(value) and value >= 0
  defp counter?(value), do: is_number(value) and value >= 0

  defp account_missing(state, true, true, _count), do: state

  defp account_missing(state, priced?, metered?, count) do
    %{
      state
      | unpriced_calls: state.unpriced_calls + if(priced?, do: 0, else: count),
        unmetered_calls: state.unmetered_calls + if(metered?, do: 0, else: count),
        stop_reason: state.stop_reason || missing(state, priced?, metered?)
    }
  end

  defp missing(%{max_total_cost: _}, false, _), do: :cost_unavailable

  defp missing(state, _, false) do
    if Enum.any?([:max_input_tokens, :max_output_tokens, :max_total_tokens], &Map.has_key?(state, &1)),
      do: :usage_unavailable
  end

  defp missing(_state, _, _), do: nil

  # A killed local task cannot run the completion handler. Count each
  # abandoned attempt before granting more work or returning the totals.
  defp settle_exits(%{callers: []} = state), do: state

  defp settle_exits(state) do
    case Enum.split_with(state.callers, &Process.alive?/1) do
      {_, []} -> state
      {live, lost} -> account_missing(%{state | callers: live}, false, false, length(lost))
    end
  end

  defp report(state) do
    state = settle_exits(state)

    state
    |> Map.put(:in_flight, length(state.callers))
    |> Map.take([:model_calls, :usage, :in_flight, :stop_reason, :unpriced_calls, :unmetered_calls])
    |> Map.merge(Budget.summary(state, now()))
  end

  defp now, do: System.monotonic_time(:millisecond)
end
