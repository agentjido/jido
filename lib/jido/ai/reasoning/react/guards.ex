defmodule Jido.AI.Reasoning.ReAct.Guards do
  @moduledoc """
  Adds Agent-owned guard Actions to stock ReAct.

  On your Agent module, define `jido_react_guards/0` to return a map with
  optional `:input` and `:output` Action modules. Each Action returns
  `{:ok, %{allowed: boolean, reason: string}}`. The input Action receives
  `%{turn: turn}`. The output Action receives `%{turn: turn, outcome: outcome}`
  for a final answer. Both run after the built-in guard and have the usual
  Action context, including the committed Agent state. Guard Actions must be
  free of effects. Jido saves their targets with the Turn across tool review.

  Stock ReAct also accepts two optional, effect-free tool guards. After
  validation and any required approval, `:tool_call` receives
  `%{call: %{id: id, name: name, arguments: arguments, params: params}, tool: identity}`.
  The `:tool_result` guard also receives `:outcome`, with `:status` and
  either `:value` or `:error`. It runs only if the tool ran.

  Return `{:ok, %{allowed: true}}` to continue. Return
  `{:ok, %{allowed: false, reason: "Copy the exact reference.", retryable?: true}}`
  to skip a call or withhold its result. The reason is public. The optional
  retry hint defaults to false and never replays work. A withheld result
  keeps the tool's effects. An invalid decision or guard failure stops the Turn.

  An output guard withholds provider chunks from `:jido_ai_dispatch`.
  The transport receives progress Signals and a
  `jido.ai.model.stream.approved` Signal after the AgentServer commits an
  approved reply. In a pure Agent command, the approved Signal is an emit
  Directive for the caller to run after it accepts the candidate state.
  To send tool call details to a reviewer, use `:jido_ai_review_dispatch`.
  """

  alias Jido.Agent.Directive
  alias Jido.Exec.Validation

  @doc false
  @spec capture(term(), term()) :: {:ok, %{optional(atom()) => module()}} | {:error, :invalid_react_guards}
  def capture(%{id: "jido.ai/reasoning/react"}, %{agent_module: module}) when is_atom(module) do
    if function_exported?(module, :jido_react_guards, 0),
      do: validate(module.jido_react_guards()),
      else: {:ok, %{}}
  end

  def capture(_flow, _context), do: {:ok, %{}}

  @doc false
  @spec output?(map()) :: boolean()
  def output?(turn), do: not is_nil(get_in(turn, [:react_guards, :output]))

  @doc false
  @spec check(term(), atom(), map(), map()) :: term()
  def check({:ok, %{allowed: true} = default}, kind, %{turn: turn} = params, context) do
    case get_in(turn, [:react_guards, kind]) do
      nil ->
        {:ok, default}

      action ->
        case Jido.Exec.run(action, params, context) do
          {:ok, %{allowed: true}} ->
            {:ok, default}

          {:ok, %{allowed: false, reason: reason}} when is_binary(reason) ->
            {:ok, %{default | allowed: false, reason: reason} |> reject(kind)}

          {:error, _reason} = error ->
            error

          _other ->
            {:error, :invalid_react_guard_result}
        end
    end
  end

  def check(default, _kind, _params, _context), do: default

  @doc false
  @spec check_tool(module() | nil, map(), map()) :: :ok | {:reject, String.t(), boolean()} | :error
  def check_tool(nil, _params, _context), do: :ok

  def check_tool(action, params, context) do
    # ExecuteTool already owns the task, deadline and receipt. Use the
    # Action validators here without compiling a nested workflow per guard.
    with {:ok, input} <- Validation.input(action, params),
         {:ok, result} <- Validation.apply(action, :run, [input, context], :run),
         {:ok, output} <- guard_output(result),
         {:ok, decision} <- Validation.output(action, output) do
      tool_decision(decision)
    else
      _ -> :error
    end
  end

  defp guard_output({:ok, output}), do: {:ok, output}
  defp guard_output({:ok, output, []}), do: {:ok, output}
  defp guard_output(_), do: :error

  defp tool_decision(%{allowed: true}), do: :ok

  defp tool_decision(%{allowed: false, reason: reason} = decision) when is_binary(reason) and reason != "" do
    retryable? = Map.get(decision, :retryable?, false)

    if is_boolean(retryable?) and String.valid?(reason),
      do: {:reject, reason, retryable?},
      else: :error
  end

  defp tool_decision(_), do: :error

  @doc false
  @spec release(map(), map(), map(), map()) ::
          {:ok, map()} | {:ok, map(), [Directive.t() | map() | {:error, term()}]} | {:error, term()}
  def release(envelope, %{stream: true} = turn, %{status: :completed} = result, %{jido_ai_dispatch: dispatch} = context)
      when not is_nil(dispatch) do
    if output?(turn) do
      data = Map.take(envelope.response, [:request_id, :run_id, :session_id, :thread_id, :thread_rev])
      data = Map.put(data, :output, result.output)

      with {:ok, signal} <- Jido.Agent.build_signal(context, "jido.ai.model.stream.approved", data) do
        {:ok, envelope, [Directive.emit(signal, dispatch)]}
      end
    else
      {:ok, envelope}
    end
  end

  def release(envelope, _turn, _result, _context), do: {:ok, envelope}

  defp reject(decision, :input), do: %{decision | reason_code: :input}
  defp reject(decision, :output), do: decision

  defp validate(guards) when is_map(guards) and not is_struct(guards) do
    if Enum.all?(guards, fn {kind, target} ->
         kind in [:input, :output, :tool_call, :tool_result] and is_atom(target) and
           match?({:ok, %{kind: :action}}, Jido.Instruction.resolve(target))
       end),
       do: {:ok, guards},
       else: {:error, :invalid_react_guards}
  end

  defp validate(_guards), do: {:error, :invalid_react_guards}
end
