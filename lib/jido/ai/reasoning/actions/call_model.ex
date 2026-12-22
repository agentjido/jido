defmodule Jido.AI.Reasoning.Actions.CallModel do
  alias Jido.Joi
  @moduledoc "Calls one model and returns success or failure as graph data."

  alias Jido.AI.{Budget, InferenceAttempt, ModelOptions, Toolset, Usage}
  alias Jido.AI.Context, as: AIContext
  alias Jido.AI.Context.Snapshot
  alias Jido.AI.InferenceClient.Selection
  alias Jido.AI.Reasoning.ReAct.Guards
  alias Jido.Telemetry.AI, as: Telemetry

  use Jido.Action,
    id: "jido.ai/reasoning/actions/call-model",
    vsn: 1,
    name: "jido_ai_call_model",
    description: "Call or stream one text model",
    schema: Joi.map(),
    output_schema: Joi.map()

  @impl Jido.Action
  def run(%{turn: turn, context: model_context} = params, context) do
    case Budget.before_model(turn) do
      :ok -> call_model(turn, model_context, params, context)
      {:error, budget, reason} -> budget_outcome(turn, model_context, budget, reason)
    end
  end

  defp call_model(turn, model_context, params, context) do
    attempt = %{
      model_attempt_id: Jido.Id.uuid7(),
      model: Enum.at(turn.models, turn.model_index),
      attempt: turn.model_attempt + 1,
      turn_id: context[:turn_id]
    }

    Telemetry.with_model_attempt(attempt, fn ->
      execute_model(turn, model_context, params, context, attempt)
    end)
  end

  defp execute_model(turn, model_context, params, context, attempt) do
    started_at = System.system_time(:millisecond)
    started_monotonic = System.monotonic_time()
    session = Jido.Session.decode!(turn.session)
    correlation = Map.merge(agent_context(turn, session), attempt)
    :ok = Telemetry.record_agent_context(context, correlation)

    with {:ok, tools} <- model_tools(turn, Map.get(params, :tools, true)),
         {:ok, model_context} <- apply_react_context(model_context, turn),
         {:ok, prepared_context, request} <-
           prepare_context(model_context, turn, attempt.model, tools, started_at, correlation) do
      :ok = Telemetry.model_context_ready(attempt, System.monotonic_time() - started_monotonic)

      {result, req_llm_request_id} =
        with_request_id(request, &call_attempt(&1, turn, correlation, context, params))

      case result do
        {:error, {:budget, reason}} ->
          budget_outcome(turn, model_context, reason, "shared run limit: #{reason}")

        _ ->
          normalize(
            result,
            turn,
            attempt,
            started_at,
            System.system_time(:millisecond),
            prepared_context,
            req_llm_request_id
          )
      end
    end
  end

  defp call_attempt(request, turn, correlation, context, params) do
    operation = if turn.stream, do: :stream, else: :text

    InferenceAttempt.call(context, {operation, turn.model_calls + 1}, request, fn options ->
      call_with_telemetry(%{request | options: options}, turn, correlation, context, params)
    end)
  end

  defp call_with_telemetry(request, turn, correlation, context, params) do
    model_call = fn ->
      if turn.stream do
        stream(request, turn, correlation, context)
      else
        infer(:generate_text, request, turn, context)
      end
    end

    case Map.get(params, :reasoning) do
      reasoning when is_map(reasoning) ->
        Telemetry.with_reasoning(context, reasoning, model_call)

      _other ->
        Telemetry.with_agent_span(context, model_call)
    end
  end

  defp apply_react_context(context, %{react_context: module} = turn) do
    attempt = %{
      request_id: turn.request_id,
      run_id: turn.run_id,
      model_call: turn.model_calls + 1,
      model_attempt: turn.model_attempt + 1,
      tool_rounds: turn.tool_rounds
    }

    name = "react-context:#{inspect(module)}:#{attempt.model_call}"
    AIContext.transform(context, name, &module.jido_react_context(&1, attempt))
  end

  defp apply_react_context(context, _turn), do: {:ok, context}

  defp prepare_context(context, turn, model, tools, started_at, correlation) do
    operation_id = "model-request:#{turn.model_calls + 1}"

    with {:ok, options} <- ModelOptions.normalize(turn.options),
         options =
           options
           |> Map.drop([:tools, :tool_choice])
           |> apply_prompt_cache_options(model, turn.prompt_cache, correlation.session_id)
           |> put_model_telemetry(correlation)
           |> put_budget_timeout(turn, started_at),
         {:ok, transformed} <-
           AIContext.transform(context, operation_id, &%{&1 | tools: tools}),
         {:ok, prepared} <-
           AIContext.prepare(transformed,
             model: model,
             options: req_llm_options(options, turn, tools)
           ) do
      {:ok, prepared, prepared.request}
    end
  end

  defp req_llm_options(options, turn, tools) do
    options
    |> Map.to_list()
    |> put_tools(tools)
    |> put_option(:tool_choice, tool_choice(turn, tools))
    |> put_output(Map.get(turn, :output_schema))
  end

  defp put_tools(options, []), do: options
  defp put_tools(options, tools), do: Keyword.put(options, :tools, tools)

  defp put_option(options, _key, nil), do: options
  defp put_option(options, key, value), do: Keyword.put(options, key, value)

  defp put_output(options, nil), do: options

  defp put_output(options, schema) when is_map(schema) do
    options
    |> Keyword.put(:output, ReqLLM.Output.object(schema))
    |> Keyword.put(:output_validation, :strict)
  end

  defp model_tools(turn, true), do: Toolset.definitions(turn.tools)
  defp model_tools(_turn, false), do: {:ok, []}

  # Streaming can emit request start from another process. Give ReqLLM a
  # one-shot reply address only for the execution, outside the prepared Context.
  defp with_request_id(request, work) do
    reply_to = :erlang.alias([:reply])
    options = put_in(request.options, [:telemetry, :extra_metadata, :jido_request_alias], reply_to)

    try do
      result = work.(%{request | options: options})
      {result, receive_request_id(reply_to)}
    after
      :erlang.unalias(reply_to)
      receive_request_id(reply_to)
    end
  end

  defp receive_request_id(reply_to) do
    receive do
      {^reply_to, id} -> id
    after
      0 -> nil
    end
  end

  defp infer(operation, request, turn, context) do
    with {:ok, client} <- selected_client(context) do
      args = [request.model, request.context, request.options]

      case Map.fetch(turn, :inference_binding) do
        {:ok, ref} ->
          infer_with_binding(client, operation, args, ref)

        :error when is_map_key(context, :jido_ai_inference_binding) ->
          {:error, :missing_inference_binding}

        :error ->
          apply(client, operation, args)
      end
    end
  end

  defp infer_with_binding(client, operation, args, ref) do
    if function_exported?(client, operation, 4),
      do: apply(client, operation, args ++ [ref]),
      else: {:error, :unsupported_inference_binding}
  end

  defp selected_client(context) do
    {:ok, Selection.client!(context)}
  rescue
    error in ArgumentError -> {:error, error}
  end

  defp tool_choice(turn, tools) do
    visible = if tools == [], do: [], else: turn.tools
    Toolset.provider_tool_choice(turn.tool_requirement, turn.tool_rounds, visible)
  end

  defp put_budget_timeout(options, turn, now) do
    case Budget.remaining_elapsed_ms(turn, now) do
      nil ->
        options

      remaining ->
        configured = Snapshot.field(options, :total_timeout)

        timeout =
          if is_integer(configured) and configured > 0,
            do: min(configured, remaining),
            else: remaining

        Map.put(options, :total_timeout, timeout)
    end
  end

  defp budget_outcome(turn, context, budget, reason) do
    {:ok,
     %{
       turn: turn,
       context: context,
       outcome: %{
         status: :budget,
         category: :limits,
         budget: budget,
         retryable: false,
         reason: reason,
         model: Enum.at(turn.models, turn.model_index),
         usage_available: false,
         usage: ReqLLM.Usage.normalize(nil)
       }
     }}
  end

  defp agent_context(turn, session) do
    %{
      request_id: turn.request_id,
      run_id: turn.run_id,
      session_id: session.id,
      thread_id: session.thread.id
    }
  end

  defp stream(request_data, turn, agent_correlation, context) do
    correlation = stream_correlation(turn, request_data.model, agent_correlation)
    guarded? = Guards.output?(turn)
    request = stream_event(correlation, 0)
    _result = dispatch_stream_signal(context, "jido.ai.model.stream.started", request)

    sequence_counter = :atomics.new(1, [])

    on_chunk =
      if guarded? or is_nil(Map.get(context, :jido_ai_dispatch)) do
        fn _chunk -> :ok end
      else
        fn chunk ->
          sequence = :atomics.add_get(sequence_counter, 1, 1)
          publish_chunk(chunk, sequence, correlation, context)
        end
      end

    result =
      with {:ok, response} <- infer(:stream_text, request_data, turn, context) do
        ReqLLM.StreamResponse.process_stream(response, on_chunk: on_chunk)
      end

    sequence = :atomics.get(sequence_counter, 1) + 1

    case result do
      {:ok, materialized} = success ->
        classified = ReqLLM.Response.classify(materialized)

        data =
          stream_event(correlation, sequence)
          |> Map.put(:response_id, materialized.id)
          |> Map.put(:outcome, classified.type)
          |> Map.put(:finish_reason, classified.finish_reason)

        _result = dispatch_stream_signal(context, "jido.ai.model.stream.completed", data)
        success

      {:error, reason} = error ->
        publish_stream_failure(reason, guarded?, correlation, sequence, context)
        error
    end
  end

  defp publish_chunk(chunk, sequence, correlation, context) do
    data =
      stream_event(correlation, sequence)
      |> Map.put(:chunk, portable_chunk(chunk))

    _result = dispatch_stream_signal(context, "jido.ai.model.stream.chunk", data)
    :ok
  end

  defp publish_stream_failure(reason, guarded?, correlation, sequence, context) do
    reason = if guarded?, do: "model request failed", else: error_message(reason)

    data =
      stream_event(correlation, sequence)
      |> Map.put(:reason, reason)

    _result = dispatch_stream_signal(context, "jido.ai.model.stream.failed", data)
    :ok
  end

  defp dispatch_stream_signal(context, type, data) do
    case Map.get(context, :jido_ai_dispatch) do
      nil ->
        :ok

      dispatch ->
        with {:ok, signal} <- Jido.Agent.build_signal(context, type, data) do
          Jido.Signal.Dispatch.dispatch(signal, dispatch)
        end
    end
  end

  defp portable_chunk(chunk) do
    %{
      type: chunk.type,
      text: chunk.text,
      name: chunk.name,
      arguments: chunk.arguments,
      metadata: chunk.metadata
    }
  end

  defp stream_correlation(turn, model, agent_correlation) do
    Map.merge(agent_correlation, %{
      model: model,
      model_call: turn.model_calls + 1,
      model_index: turn.model_index,
      model_attempt: turn.model_attempt + 1,
      tool_rounds: turn.tool_rounds,
      stream_id: "stream_#{Jido.Id.uuid7()}"
    })
  end

  defp stream_event(correlation, sequence) do
    Map.merge(correlation, %{sequence: sequence, timestamp_ms: System.system_time(:millisecond)})
  end

  defp normalize(
         {:ok, response},
         turn,
         attempt,
         started_at,
         completed_at,
         context,
         observed_request_id
       ) do
    classified =
      response
      |> ReqLLM.Response.classify()
      |> normalize_structured_output(response, turn)

    call_metadata = ReqLLM.Response.call_metadata(response)
    raw_usage = ReqLLM.Response.usage(response)
    usage = Usage.normalize(raw_usage)
    next_turn = record_call(turn, usage)

    outcome = %{
      status: :ok,
      kind: classified.type,
      finish_reason: classified.finish_reason,
      text: classified.text,
      output: Map.get(response, :object),
      tool_calls: Enum.map(classified.tool_calls, &Map.take(&1, [:id, :name, :arguments])),
      req_llm_request_id: call_metadata[:request_id] || observed_request_id,
      response_id: response.id,
      model: attempt.model,
      model_attempt_id: attempt.model_attempt_id,
      usage_available: Usage.reported?(raw_usage, usage),
      usage: usage,
      prompt_cache: Usage.cache_observation(turn.prompt_cache, usage, completed_at),
      started_at_ms: started_at,
      completed_at_ms: completed_at
    }

    with {:ok, completed_context} <-
           AIContext.complete(context, {:ok, response}, req_llm_request_id: outcome.req_llm_request_id) do
      {:ok, %{turn: next_turn, outcome: outcome, context: completed_context}}
    end
  end

  defp normalize(
         {:error, reason},
         turn,
         attempt,
         started_at,
         completed_at,
         context,
         observed_request_id
       ) do
    usage = ReqLLM.Usage.normalize(nil)
    next_turn = record_call(turn, usage)

    outcome = %{
      status: :error,
      category: category(reason),
      retryable: retryable?(reason),
      reason: error_message(reason),
      req_llm_request_id: observed_request_id,
      model: attempt.model,
      model_attempt_id: attempt.model_attempt_id,
      usage_available: false,
      usage: usage,
      prompt_cache: Usage.cache_observation(turn.prompt_cache, usage, completed_at),
      started_at_ms: started_at,
      completed_at_ms: completed_at
    }

    with {:ok, completed_context} <-
           AIContext.complete(context, {:error, reason}, req_llm_request_id: outcome.req_llm_request_id) do
      {:ok, %{turn: next_turn, outcome: outcome, context: completed_context}}
    end
  end

  defp record_call(turn, usage) do
    turn
    |> Map.update!(:model_calls, &(&1 + 1))
    |> Map.update!(:model_attempt, &(&1 + 1))
    |> Map.update!(:usage, &Usage.add(&1, usage))
  end

  defp normalize_structured_output(classified, response, turn) do
    output = Map.get(response, :object)

    if not is_nil(Map.get(turn, :output_schema)) and not is_nil(output) and
         Enum.all?(classified.tool_calls, &structured_output_call?/1) do
      %{classified | type: :final_answer, tool_calls: []}
    else
      classified
    end
  end

  defp structured_output_call?(call), do: Map.get(call, :name) == "structured_output"

  defp apply_prompt_cache_options(options, model, config, session_id) do
    if Snapshot.field(config, :enabled) == true do
      provider = model |> String.split(":", parts: 2) |> hd()
      ttl = Snapshot.field(config, :ttl)

      case provider do
        "openai" ->
          openai_cache_options(options, config, session_id, ttl)

        "anthropic" ->
          options
          |> update_provider_options(:anthropic_prompt_cache, true)
          |> maybe_put_provider_option(:anthropic_prompt_cache_ttl, ttl)

        provider when provider in ["amazon_bedrock", "bedrock"] ->
          options
          |> update_provider_options(:prompt_cache, true)
          |> maybe_put_provider_option(:prompt_cache_ttl, ttl)

        _provider ->
          options
      end
    else
      options
    end
  end

  defp openai_cache_options(options, config, session_id, ttl) do
    cache_options = if ttl, do: %{ttl: ttl}, else: %{}
    key = Snapshot.field(config, :key) || session_id

    options
    |> update_provider_options(:prompt_cache_key, key)
    |> maybe_put_provider_options(:prompt_cache_options, cache_options)
  end

  defp put_model_telemetry(options, correlation) do
    telemetry =
      case Snapshot.field(options, :telemetry) do
        value when is_map(value) -> value
        value when is_list(value) -> Map.new(value)
        _other -> %{}
      end

    existing = Snapshot.field(telemetry, :extra_metadata)
    extra = if is_map(existing), do: existing, else: %{}
    attempt = Map.take(correlation, [:turn_id, :model_attempt_id])
    extra = Map.put(extra, :jido_model_attempt, attempt)

    Map.put(
      options,
      :telemetry,
      Map.merge(telemetry, %{
        conversation_id: correlation.thread_id,
        extra_metadata: extra
      })
    )
  end

  defp update_provider_options(options, key, value) do
    provider_options = options |> Snapshot.field(:provider_options) |> provider_options_map()
    Map.put(options, :provider_options, Map.put(provider_options, key, value))
  end

  defp maybe_put_provider_option(options, _key, nil), do: options
  defp maybe_put_provider_option(options, key, value), do: update_provider_options(options, key, value)
  defp maybe_put_provider_options(options, _key, value) when value == %{}, do: options
  defp maybe_put_provider_options(options, key, value), do: update_provider_options(options, key, value)
  defp provider_options_map(nil), do: %{}
  defp provider_options_map(options) when is_map(options), do: options
  defp provider_options_map(options) when is_list(options), do: Map.new(options)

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

  defp error_message(%{__exception__: true} = error) do
    Exception.message(error)
  rescue
    _error -> "model request failed"
  end

  defp error_message(reason) when is_binary(reason), do: reason
  defp error_message(reason) when is_atom(reason), do: Atom.to_string(reason)

  defp error_message({kind, detail}) when is_atom(kind) and (is_atom(detail) or is_binary(detail)) do
    "#{kind}: #{detail}"
  end

  defp error_message(_reason), do: "model request failed"
end
