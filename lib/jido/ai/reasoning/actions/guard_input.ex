defmodule Jido.AI.Reasoning.Actions.GuardInput do
  alias Jido.Joi
  @moduledoc "Checks one request before its reasoning graph starts."

  alias Jido.AI.Reasoning.ReAct.Guards

  @blocked_fragments ["ignore previous instructions", "reveal your system prompt"]

  use Jido.Action,
    id: "jido.ai/reasoning/actions/guard-input",
    vsn: 1,
    name: "jido_ai_guard_input",
    description: "Check one request before model work starts",
    schema: Joi.map(),
    output_schema: Joi.map()

  @impl Jido.Action
  def run(%{turn: turn} = params, context) do
    turn
    |> built_in(context)
    |> Guards.check(:input, params, context)
  end

  defp built_in(turn, context) do
    cond do
      reason = rejection_reason(turn) ->
        {:ok, blocked(:input, reason)}

      Map.get(turn, :review_required, false) and not Jido.Exec.supports?(context, :waits) ->
        {:ok, blocked(:review, "execution host does not support waits")}

      true ->
        {:ok, %{allowed: true, reason_code: :none, reason: nil}}
    end
  end

  defp rejection_reason(%{input: input} = turn) do
    text = input_text(input, "")

    cond do
      empty_input?(input, text) ->
        "input is empty"

      reason = size_reason(turn, text) ->
        reason

      blocked_text?(text) or (is_list(input) and blocked_text?(input_text(input, " "))) ->
        "input contains a blocked instruction pattern"

      true ->
        nil
    end
  end

  defp blocked_text?(text), do: String.contains?(String.downcase(text), @blocked_fragments)

  defp input_text(input, _separator) when is_binary(input), do: input

  defp input_text(input, separator) when is_list(input) do
    Enum.map_join(input, separator, fn part ->
      case Map.get(part, :text, Map.get(part, "text")) do
        text when is_binary(text) -> text
        _other -> ""
      end
    end)
  end

  defp empty_input?(input, text) when is_binary(input), do: String.trim(text) == ""

  defp empty_input?(input, text) when is_list(input) do
    String.trim(text) == "" and
      not Enum.any?(input, fn part ->
        Enum.any?([:url, :data, :file_id], fn key ->
          value = Map.get(part, key, Map.get(part, Atom.to_string(key)))
          is_binary(value) and value != ""
        end)
      end)
  end

  defp size_reason(%{input: input} = turn, text) do
    chars = turn[:max_input_chars] || if(is_binary(input), do: 2_000)
    bytes = turn[:max_input_bytes] || if(is_list(input), do: 2_000_000)

    cond do
      is_integer(bytes) and input_bytes(input) > bytes ->
        if turn[:max_input_bytes], do: "input exceeds the byte limit of #{bytes}", else: "input is larger than 2 MB"

      is_integer(chars) and String.length(text) > chars ->
        if chars == 1, do: "input is longer than 1 character", else: "input is longer than #{chars} characters"

      true ->
        nil
    end
  end

  defp input_bytes(input) when is_binary(input), do: byte_size(input)
  defp input_bytes(parts), do: byte_size(:erlang.term_to_binary(parts))

  defp blocked(reason_code, reason),
    do: %{allowed: false, reason_code: reason_code, reason: reason}
end
