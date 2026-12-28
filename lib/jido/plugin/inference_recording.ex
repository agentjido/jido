defmodule Jido.Plugin.InferenceRecording do
  @moduledoc """
  Capture and replay structured calls and simple Agent text replies in one local callback.

  Use `bind/3` to pass the session and a stable ID in execution context.
  Agents that declare this Plugin require a binding. A ReAct request adds
  the attempt number to the ID. Text replay checks the saved inference
  binding, including the version. Record old text fixtures again if they
  predate this check. Streams and tool calls are unsupported.
  Use a stable, unique string for each attempt. Join concurrent tasks
  before the callback returns. Calls can finish in any order.

  A recording contains digests of the request and IDs, response objects
  and selected usage counters, tool names, units and flags. Direct tool
  usage entries use JSON string keys and units during recording and replay.
  Recordings can contain private data. Use synthetic inputs and
  answers for shared fixtures. The caller controls storage. Nothing is
  written automatically.

  Replay validates every request, never falls back to a live call and
  reports only the names of mismatched fields. An unknown provider error
  replays as `:provider_error`. Errors from the recorded operation remain
  part of the callback result. Errors matching the fixture fail the session.
  """

  use Jido.Plugin, id: "jido.plugin/inference-recording"
  @behaviour Jido.AI.InferenceAttempt
  alias Jido.AI.Context.Identity
  alias Jido.AI.{InferenceAttempt, StructuredOutput, Usage}

  @impl Jido.Plugin
  def prepare(_turn, _options), do: {:ok, :required}

  @impl Jido.Plugin
  def state_spec([]), do: :none
  def state_spec(_), do: {:error, "bind a recording session in the execution context"}

  @fields [:model, :messages, :schema, :options]
  @errors ~w(timeout rate_limit rate_limited overload overloaded unavailable closed provider_error invalid_object_response)a
  @error_codes Map.new(@errors, &{Atom.to_string(&1), &1})
  @token_counts ~w(input output input_tokens output_tokens prompt_tokens completion_tokens total_tokens
                   totalTokenCount promptTokenCount candidatesTokenCount tool_use_input_tokens toolUsePromptTokenCount)
  @usage @token_counts ++ ~w(
            cache_read_tokens cache_write_tokens cached_tokens cache_creation_tokens
            cache_read_input_tokens cache_creation_input_tokens cached_input cache_creation
            cacheReadInputTokens cacheWriteInputTokens cacheReadInputTokenCount cacheWriteInputTokenCount
            cache_write_input_tokens reasoning reasoning_output_tokens num_sources_used
            reasoning_tokens compute_units input_cost output_cost reasoning_cost total_cost)
  @details %{
    "cache_write_tokens_by_ttl" => :all,
    "cache_creation" => :all,
    "prompt_tokens_details" => ~w(cached_tokens cache_write_tokens),
    "input_tokens_details" => ~w(cached_tokens cache_write_tokens),
    "output_tokens_details" => ~w(reasoning_tokens thinking_tokens),
    "completion_tokens_details" => ~w(reasoning_tokens),
    "server_tool_use" => ~w(web_search_requests)
  }
  @flags ~w(input_includes_cached billing_usage_complete add_reasoning_to_cost)
  @reported ~w(input output cache_read cache_write)
  @opaque session :: pid()
  @type fixture :: map()

  @doc "Record selected calls. Returns the callback result and a JSON-compatible fixture."
  @spec record((session() -> result)) :: {:ok, result, fixture()} | {:error, term()} when result: term()
  def record(fun), do: with_session(:record, %{}, fun)

  @doc "Replay selected calls. Require each recorded ID exactly once."
  @spec replay(fixture(), (session() -> result)) :: {:ok, result} | {:error, term()} when result: term()
  def replay(%{"version" => 1, "entries" => entries}, fun) do
    with {:ok, indexed} <- index(entries, %{}) do
      with_session(:replay, indexed, fun)
    end
  end

  def replay(_, _), do: {:error, :invalid_recording}

  @doc "Attach one logical request to a local recording or replay session."
  @spec bind(map(), session(), String.t()) :: map()
  def bind(context, session, id) when is_map(context) and is_pid(session) and is_binary(id) and id != "" do
    Map.put(context, :jido_ai_recording, {session, id})
  end

  @impl Jido.AI.InferenceAttempt
  def around({owner, id}, operation, request, options, next)
      when is_pid(owner) and node(owner) == node() and is_binary(id) and id != "" do
    case operation do
      {:object, schema} ->
        call(owner, Identity.term_digest(id), fingerprint(request, schema), :object, fn -> next.(options) end)

      {:text, number} ->
        # Runtime correlation and remaining deadlines differ on replay.
        stable = %{request | options: Keyword.drop(request.options, [:telemetry, :total_timeout])}
        fields = fingerprint(stable, :text)
        call(owner, Identity.term_digest({id, number}), fields, request, fn -> next.(options) end)

      {:stream, _} ->
        reject(owner, :unsupported_recording)
    end
  end

  def around(_, _, _, _, _), do: {:error, :invalid_recording}

  defp reject(owner, reason) do
    Agent.update(owner, &%{&1 | error: reason})
    {:error, reason}
  catch
    :exit, _ -> {:error, :recording_closed}
  end

  defp with_session(mode, entries, fun) do
    state = %{mode: mode, entries: entries, error: nil}

    InferenceAttempt.with_owner(fn -> state end, fn owner ->
      result = fun.(owner)
      finish(Agent.get(owner, & &1), result)
    end)
  end

  defp finish(%{error: error}, _) when not is_nil(error), do: {:error, error}

  defp finish(%{mode: :record, entries: entries}, result) do
    recorded = Map.values(entries)

    if :claimed in recorded do
      {:error, :unfinished_recording}
    else
      {:ok, result, %{"version" => 1, "entries" => Enum.sort_by(recorded, & &1["id"])}}
    end
  end

  defp finish(%{mode: :replay, entries: entries}, result) do
    case Enum.count(entries, fn {_id, entry} -> entry != :claimed end) do
      0 -> {:ok, result}
      count -> {:error, {:unused_entries, count}}
    end
  end

  defp fingerprint(request, :text) do
    normalized = Identity.request(request)
    normalized = update_in(normalized.context.messages, fn messages -> Enum.map(messages, &stable_message/1) end)

    # Old text fixtures did not identify the account. Include the unbound
    # case explicitly so it cannot select a legacy bound reply.
    binding = Map.get(request, :inference_binding, :unbound)
    digests(%{normalized | options: {normalized.options, binding}}, :text)
  end

  defp fingerprint(request, schema), do: digests(Identity.request(request), schema)

  defp stable_message(%{metadata: %{jido: %{source: %{type: :thread_entry}}}} = message) do
    update_in(message.metadata.jido.source, &Map.drop(&1, [:at, :entry_id, :refs]))
  end

  defp stable_message(message), do: message

  defp digests(normalized, schema) do
    %{
      "model" => Identity.term_digest(normalized.model),
      "messages" => Identity.term_digest(normalized.context),
      "options" => Identity.term_digest(normalized.options),
      "schema" => Identity.term_digest(schema)
    }
  end

  defp call(owner, id, fields, target, generate) do
    case reserve(owner, id, fields) do
      :record ->
        response = generate.()
        save(owner, id, fields, response, capture(target, response))

      {:replay, response} ->
        case restore(response, target) do
          :invalid -> reject(owner, :invalid_recording)
          result -> result
        end

      {:error, _} = error ->
        error
    end
  end

  defp save(owner, _, _, _, :unsupported), do: reject(owner, :unsupported_recording)
  defp save(owner, _, _, _, %{"usage" => :unsupported}), do: reject(owner, :unsupported_recording)

  defp save(owner, id, fields, response, captured) do
    entry = %{"id" => id, "request" => fields, "response" => captured}
    Agent.update(owner, &put_in(&1, [:entries, id], entry))
    canonical_tools(response, captured)
  end

  # Claim the ID before the provider runs. Recording replaces the marker
  # with the reply. Replay can release the consumed reply immediately.
  defp reserve(owner, id, fields) do
    Agent.get_and_update(owner, fn state ->
      case select(state, id, fields) do
        {:error, reason} = error -> {error, %{state | error: reason}}
        selected -> {selected, put_in(state.entries[id], :claimed)}
      end
    end)
  catch
    :exit, _ -> {:error, :recording_closed}
  end

  defp select(%{error: reason}, _, _) when not is_nil(reason), do: {:error, reason}

  defp select(state, id, fields) do
    case {state.mode, Map.get(state.entries, id)} do
      {:record, nil} -> :record
      {:replay, nil} -> {:error, :missing_entry}
      {:replay, %{} = entry} -> compare(entry, fields)
      _ -> {:error, :duplicate_entry}
    end
  end

  defp compare(%{"request" => expected, "response" => response}, fields) do
    mismatches = for key <- @fields, name = Atom.to_string(key), expected[name] != fields[name], do: key

    case mismatches do
      [] -> {:replay, response}
      mismatches -> {:error, {:request_mismatch, mismatches}}
    end
  end

  # Use the same JSON representation on both paths without interning provider keys.
  defp canonical_tools({:ok, response}, %{"usage" => %{"tool_usage" => tools}}) do
    usage = response.usage |> Map.drop(["tool_usage", :tool_usage]) |> Map.put(:tool_usage, tools)
    {:ok, %{response | usage: usage}}
  end

  defp canonical_tools(response, _), do: response

  defp capture(%{}, {:ok, %ReqLLM.Response{finish_reason: finish} = response}) when finish in [:stop, :length] do
    with [] <- ReqLLM.Response.tool_calls(response),
         text when is_binary(text) <- ReqLLM.Response.text(response),
         {:ok, object} <- StructuredOutput.json_value(response.object) do
      %{
        "text" => text,
        "finish" => Atom.to_string(finish),
        "object" => object,
        "usage" => usage(response.usage)
      }
    else
      _ -> :unsupported
    end
  end

  defp capture(%{}, {:ok, %ReqLLM.Response{}}), do: :unsupported

  defp capture(:object, {:ok, %{} = response}) do
    usage = usage(Map.get(response, :usage))

    with %{object: object} when is_map(object) and not is_struct(object) <- response,
         {:ok, data} <- StructuredOutput.json_value(object) do
      %{"object" => data, "usage" => usage}
    else
      _ when is_nil(usage) -> %{"error" => "invalid_object_response"}
      _ -> %{"error" => "invalid_object_response", "usage" => usage}
    end
  end

  defp capture(_, {:error, reason}) when reason in @errors, do: %{"error" => Atom.to_string(reason)}
  defp capture(_, {:error, %ReqLLM.Error.API.Timeout{}}), do: %{"error" => "timeout"}

  defp capture(%{}, {:error, reason}) do
    {category, retryable} = InferenceAttempt.failure(reason)
    %{"error" => Atom.to_string(category), "retryable" => retryable}
  end

  defp capture(_, {:error, _}), do: %{"error" => "provider_error"}
  defp capture(_, _), do: %{"error" => "invalid_object_response"}

  defp usage(value) when is_struct(value), do: :unsupported

  defp usage(value) when is_map(value) do
    # Preserve nested keys until the strict encoder can detect JSON name collisions.
    with fields when is_map(fields) <- Enum.reduce(value, %{}, &keep_usage/2),
         {:ok, portable} <- StructuredOutput.json_value(fields) do
      portable
    else
      _ -> :unsupported
    end
  end

  defp usage(_), do: nil

  defp keep_usage(_, :unsupported), do: :unsupported
  defp keep_usage({key, value}, acc) when is_atom(key), do: keep_usage({Atom.to_string(key), value}, acc)

  # An atom and a string with the same name become one JSON key.
  defp keep_usage({key, _}, acc) when is_map_key(acc, key), do: :unsupported
  defp keep_usage({key, value}, acc) when key in @usage and is_number(value), do: Map.put(acc, key, value)

  # Dropping a malformed counter could make a partial report look complete.
  defp keep_usage({key, value}, acc) when key in @token_counts and not is_nil(value) do
    case Usage.token_count(value) do
      {:ok, count} -> Map.put(acc, key, count)
      :error -> :unsupported
    end
  end

  defp keep_usage({key, value}, acc) when key in @flags and is_boolean(value), do: Map.put(acc, key, value)

  defp keep_usage({key, value}, _)
       when is_struct(value) and (is_map_key(@details, key) or key in ["tool_usage", "usage_reported"]),
       do: :unsupported

  defp keep_usage({key, details}, acc) when is_map_key(@details, key) and is_map(details) do
    Map.put(acc, key, select_fields(details, @details[key], &(is_integer(&1) and &1 >= 0)))
  end

  defp keep_usage({"tool_usage", tools}, acc) when is_map(tools) do
    counts =
      for {tool, entry} <- tools,
          is_map(entry) and not is_struct(entry),
          is_atom(tool) or is_binary(tool),
          count = Map.get(entry, :count, entry["count"]),
          is_number(count) and count >= 0,
          into: %{} do
        unit = Map.get(entry, :unit, entry["unit"])
        fields = %{"count" => count}

        if is_binary(unit) or (is_atom(unit) and not is_nil(unit)) do
          {tool, Map.put(fields, "unit", to_string(unit))}
        else
          {tool, fields}
        end
      end

    Map.put(acc, "tool_usage", counts)
  end

  # A normalized zero can mean that the provider never reported the counter.
  defp keep_usage({"usage_reported", flags}, acc) when is_map(flags) do
    Map.put(acc, "usage_reported", select_fields(flags, @reported, &is_boolean/1))
  end

  defp keep_usage(_field, acc), do: acc

  defp select_fields(fields, allowed, valid?) do
    for {key, value} <- fields,
        is_atom(key) or is_binary(key),
        allowed == :all or to_string(key) in allowed,
        valid?.(value),
        into: %{},
        do: {key, value}
  end

  defp restore(%{"text" => text, "finish" => finish, "usage" => usage, "object" => object}, %{} = request) do
    message = ReqLLM.Context.assistant(text)

    {:ok,
     %ReqLLM.Response{
       id: "offline-replay",
       model: request.model,
       message: message,
       context: ReqLLM.Context.append(request.context, message),
       finish_reason: if(finish == "stop", do: :stop, else: :length),
       usage: usage,
       object: object
     }}
  end

  defp restore(%{"error" => error, "retryable" => retryable}, %{}),
    do: {:error, {:recorded_failure, Map.fetch!(@error_codes, error), retryable}}

  defp restore(%{"error" => error} = data, _) when map_size(data) == 1, do: {:error, Map.fetch!(@error_codes, error)}

  # Admission accounts for the response before structured validation rejects the missing object.
  defp restore(%{"error" => "invalid_object_response", "usage" => usage}, :object),
    do: {:ok, %{object: nil, usage: usage}}

  defp restore(%{"object" => object, "usage" => usage} = data, :object) when map_size(data) == 2,
    do: {:ok, %{object: object, usage: usage}}

  defp restore(_, _), do: :invalid

  defp index([], acc), do: {:ok, acc}

  defp index([entry | rest], acc) do
    cond do
      not valid?(entry) -> {:error, :invalid_recording}
      Map.has_key?(acc, entry["id"]) -> {:error, :duplicate_entry}
      true -> index(rest, Map.put(acc, entry["id"], entry))
    end
  end

  defp index(_, _), do: {:error, :invalid_recording}

  defp valid?(%{"id" => id, "request" => fields, "response" => response})
       when is_binary(id) and is_map(fields) do
    Enum.all?(@fields, &is_binary(Map.get(fields, Atom.to_string(&1)))) and valid_response?(response)
  end

  defp valid?(_), do: false

  defp valid_response?(%{"error" => code} = response) when map_size(response) == 1, do: is_map_key(@error_codes, code)

  defp valid_response?(%{"error" => code, "retryable" => retryable} = response) when map_size(response) == 2,
    do: is_map_key(@error_codes, code) and is_boolean(retryable)

  defp valid_response?(%{"error" => "invalid_object_response", "usage" => usage} = response)
       when map_size(response) == 2,
       do: is_map(usage) and valid_usage?(usage)

  defp valid_response?(%{"object" => object, "usage" => usage} = response) when map_size(response) == 2,
    do: is_map(object) and valid_usage?(usage)

  defp valid_response?(%{"text" => text, "finish" => finish, "object" => object, "usage" => usage} = response)
       when map_size(response) == 4 and is_binary(text) and finish in ["stop", "length"],
       do: (is_nil(object) or is_map(object)) and valid_usage?(usage)

  defp valid_response?(_), do: false

  defp valid_usage?(value), do: is_nil(value) or (is_map(value) and usage(value) == value)
end
