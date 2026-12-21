defmodule Jido.AI.Recording do
  @moduledoc """
  Capture and replay structured inference calls in one local callback.

  Pass `recording: {session, id}` to each `Jido.AI.generate_object/4` call.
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

  alias Jido.AI.Context.Identity

  @fields [:model, :messages, :schema, :options]
  @errors ~w(timeout rate_limit rate_limited overload overloaded unavailable closed provider_error invalid_object_response)a
  @error_codes Map.new(@errors, &{Atom.to_string(&1), &1})
  @usage ~w(input output input_tokens output_tokens prompt_tokens completion_tokens total_tokens
            cache_read_tokens cache_write_tokens cached_tokens cache_creation_tokens
            cache_read_input_tokens cache_creation_input_tokens cached_input cache_creation
            cacheReadInputTokens cacheWriteInputTokens cacheReadInputTokenCount cacheWriteInputTokenCount
            cache_write_input_tokens reasoning reasoning_output_tokens num_sources_used
            reasoning_tokens tool_use_input_tokens compute_units input_cost output_cost reasoning_cost total_cost)
  @details %{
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
  def replay(%{"version" => 1, "entries" => entries}, fun) when is_list(entries) do
    with {:ok, indexed} <- index(entries) do
      with_session(:replay, indexed, fun)
    end
  end

  def replay(_, _), do: {:error, :invalid_recording}

  @doc false
  def invoke(options, request, schema, generate) do
    case Keyword.fetch(options, :recording) do
      :error ->
        generate.()

      {:ok, {owner, id}} when is_pid(owner) and is_binary(id) and id != "" ->
        call(owner, Identity.term_digest(id), fingerprint(request, schema), generate)

      _ ->
        {:error, :invalid_recording}
    end
  end

  defp with_session(mode, entries, fun) do
    state = %{mode: mode, entries: entries, seen: MapSet.new(), error: nil}
    {:ok, owner} = Agent.start_link(fn -> state end)

    try do
      result = fun.(owner)
      finish(Agent.get(owner, & &1), result)
    after
      Agent.stop(owner)
    end
  end

  defp finish(%{error: error}, _) when not is_nil(error), do: {:error, error}

  defp finish(%{mode: :record, entries: entries, seen: seen}, result) do
    if map_size(entries) == MapSet.size(seen) do
      ordered = entries |> Map.values() |> Enum.sort_by(& &1["id"])
      {:ok, result, %{"version" => 1, "entries" => ordered}}
    else
      {:error, :unfinished_recording}
    end
  end

  defp finish(%{mode: :replay, entries: entries, seen: seen}, result) do
    case map_size(entries) - MapSet.size(seen) do
      0 -> {:ok, result}
      count -> {:error, {:unused_entries, count}}
    end
  end

  defp fingerprint(request, schema) do
    normalized = Identity.request(request)

    %{
      "model" => Identity.term_digest(normalized.model),
      "messages" => Identity.term_digest(normalized.context),
      "options" => Identity.term_digest(normalized.options),
      "schema" => Identity.term_digest(schema)
    }
  end

  defp call(owner, id, fields, generate) do
    case reserve(owner, id, fields) do
      :record ->
        response = generate.()
        entry = %{"id" => id, "request" => fields, "response" => capture(response)}
        Agent.update(owner, &put_in(&1, [:entries, id], entry))
        canonical_tools(response, entry["response"])

      {:replay, response} ->
        restore(response)

      {:error, _} = error ->
        error
    end
  end

  defp reserve(owner, id, fields) do
    Agent.get_and_update(owner, fn state ->
      case select(state, id, fields) do
        {:error, reason} = error -> {error, %{state | error: reason}}
        selected -> {selected, %{state | seen: MapSet.put(state.seen, id)}}
      end
    end)
  catch
    :exit, _ -> {:error, :recording_closed}
  end

  defp select(%{error: reason}, _, _) when not is_nil(reason), do: {:error, reason}

  defp select(state, id, fields) do
    cond do
      MapSet.member?(state.seen, id) -> {:error, :duplicate_entry}
      state.mode == :record -> :record
      Map.has_key?(state.entries, id) -> compare(state.entries[id], fields)
      true -> {:error, :missing_entry}
    end
  end

  defp compare(%{"request" => expected, "response" => response}, fields) do
    case Enum.filter(@fields, fn key ->
           field = Atom.to_string(key)
           expected[field] != fields[field]
         end) do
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

  defp capture({:ok, %{object: object} = response}) when is_map(object) and not is_struct(object) do
    with {:ok, encoded} <- Jason.encode(object, maps: :strict),
         {:ok, data} <- Jason.decode(encoded) do
      %{"object" => data, "usage" => usage(Map.get(response, :usage))}
    else
      _ -> %{"error" => "invalid_object_response"}
    end
  end

  defp capture({:error, reason}) when reason in @errors, do: %{"error" => Atom.to_string(reason)}
  defp capture({:error, %ReqLLM.Error.API.Timeout{}}), do: %{"error" => "timeout"}
  defp capture({:error, _}), do: %{"error" => "provider_error"}
  defp capture(_), do: %{"error" => "invalid_object_response"}

  defp usage(value) when is_map(value), do: Enum.reduce(value, %{}, &keep_usage/2)
  defp usage(_), do: nil

  defp keep_usage({key, value}, acc) when is_atom(key), do: keep_usage({Atom.to_string(key), value}, acc)

  defp keep_usage({key, value}, acc) when key in @usage and is_number(value), do: Map.put(acc, key, value)
  defp keep_usage({key, value}, acc) when key in @flags and is_boolean(value), do: Map.put(acc, key, value)

  defp keep_usage({key, groups}, acc) when key in ["cache_write_tokens_by_ttl", "cache_creation"] and is_map(groups) do
    counts =
      for {ttl, count} <- groups,
          is_atom(ttl) or is_binary(ttl),
          is_integer(count) and count >= 0,
          into: %{},
          do: {to_string(ttl), count}

    Map.put(acc, key, counts)
  end

  defp keep_usage({key, details}, acc) when is_map_key(@details, key) and is_map(details) do
    counts =
      for {name, count} <- details,
          is_atom(name) or is_binary(name),
          to_string(name) in @details[key],
          is_integer(count) and count >= 0,
          into: %{},
          do: {to_string(name), count}

    Map.put(acc, key, counts)
  end

  defp keep_usage({"tool_usage", tools}, acc) when is_map(tools) do
    counts =
      for {tool, entry} <- tools,
          is_map(entry),
          is_atom(tool) or is_binary(tool),
          count = Map.get(entry, :count, entry["count"]),
          is_number(count) and count >= 0,
          into: %{} do
        unit = Map.get(entry, :unit, entry["unit"])
        fields = %{"count" => count}

        if is_binary(unit) or (is_atom(unit) and not is_nil(unit)) do
          {to_string(tool), Map.put(fields, "unit", to_string(unit))}
        else
          {to_string(tool), fields}
        end
      end

    Map.put(acc, "tool_usage", counts)
  end

  # A normalized zero can mean that the provider never reported the counter.
  defp keep_usage({"usage_reported", flags}, acc) when is_map(flags) do
    reported =
      for {key, flag} <- flags,
          is_boolean(flag),
          is_atom(key) or is_binary(key),
          to_string(key) in @reported,
          into: %{},
          do: {to_string(key), flag}

    Map.put(acc, "usage_reported", reported)
  end

  defp keep_usage(_field, acc), do: acc

  defp restore(%{"error" => error}), do: {:error, Map.fetch!(@error_codes, error)}
  defp restore(%{"object" => object, "usage" => usage}), do: {:ok, %{object: object, usage: usage}}

  defp index(entries) do
    Enum.reduce_while(entries, {:ok, %{}}, fn entry, {:ok, acc} ->
      cond do
        not valid?(entry) -> {:halt, {:error, :invalid_recording}}
        Map.has_key?(acc, entry["id"]) -> {:halt, {:error, :duplicate_entry}}
        true -> {:cont, {:ok, Map.put(acc, entry["id"], entry)}}
      end
    end)
  end

  defp valid?(%{"id" => id, "request" => fields, "response" => response})
       when is_binary(id) and is_map(fields) do
    Enum.all?(@fields, &is_binary(fields[Atom.to_string(&1)])) and valid_response?(response)
  end

  defp valid?(_), do: false

  defp valid_response?(%{"error" => code} = response) when map_size(response) == 1, do: is_map_key(@error_codes, code)

  defp valid_response?(%{"object" => object, "usage" => usage} = response) when map_size(response) == 2,
    do: is_map(object) and (is_nil(usage) or (is_map(usage) and usage(usage) == usage))

  defp valid_response?(_), do: false
end
