defmodule Jido.Signal.Router.Route do
  alias Jido.Joi

  @moduledoc """
  A validated Signal routing rule.

  `path` selects Signal types. `target` is any term returned by the Router,
  except that a proper list target expands one level as a target collection
  during lookup (`[]` contributes no targets). Wrap a list in a tuple or struct
  when it should remain a single opaque target. `priority` orders routes with
  equal path specificity. An optional `match` predicate can inspect the full
  Signal after the path matches. Runtime routers accept a unary function.
  Compiled routers accept only a `{module, function, args}` MFA.
  """

  alias Jido.Signal

  @schema Joi.struct(
            __MODULE__,
            %{
              path:
                Joi.any()
                |> Joi.refine({__MODULE__, :validate_path, []}),
              target: Joi.any(),
              priority:
                Joi.any()
                |> Joi.refine({__MODULE__, :validate_priority, []})
                |> Joi.default(0)
                |> Joi.optional(),
              match:
                Joi.any()
                |> Joi.refine({__MODULE__, :validate_match, []})
                |> Joi.nullable()
                |> Joi.optional()
            }
          )

  @type match :: (Signal.t() -> boolean()) | {module(), atom(), list()}

  @type t :: %__MODULE__{
          path: String.t(),
          target: term(),
          priority: -100..100,
          match: nil | match()
        }

  @enforce_keys Joi.enforce_keys(@schema)
  defstruct Joi.struct_fields(@schema)

  @doc "Returns the Joi schema for a Route."
  @spec schema() :: Joi.schema()
  def schema, do: @schema

  @doc false
  @spec validate_path(term(), term()) :: :ok | {:error, String.t()}
  def validate_path(path, _opts) when not is_binary(path),
    do: {:error, "Path must be a string"}

  def validate_path(path, _opts) do
    segments = String.split(path, ".")

    cond do
      String.contains?(path, "..") ->
        {:error, "Path cannot contain consecutive dots"}

      consecutive_multi_wildcards?(segments) ->
        {:error, "Path cannot contain multiple wildcards"}

      invalid = Enum.find(segments, &(not valid_segment?(&1))) ->
        invalid_segment_error(invalid)

      true ->
        :ok
    end
  end

  @doc false
  @spec validate_priority(term(), term()) :: :ok | {:error, String.t()}
  def validate_priority(nil, _opts), do: :ok

  def validate_priority(priority, _opts) when is_integer(priority) and priority > 100,
    do: {:error, "Priority value exceeds maximum allowed"}

  def validate_priority(priority, _opts) when is_integer(priority) and priority < -100,
    do: {:error, "Priority value below minimum allowed"}

  def validate_priority(priority, _opts) when is_integer(priority), do: :ok
  def validate_priority(_priority, _opts), do: {:error, "Priority must be an integer"}

  @doc false
  @spec validate_match(term(), term()) :: :ok | {:error, String.t()}
  def validate_match(nil, _opts), do: :ok
  def validate_match(match, _opts) when is_function(match, 1), do: :ok

  def validate_match({module, function, args}, _opts) when is_atom(module) and is_atom(function) and is_list(args) do
    if List.improper?(args), do: invalid_match(), else: :ok
  end

  def validate_match(_match, _opts), do: invalid_match()

  defp invalid_match, do: {:error, "Match must be a unary function or a {module, function, args} MFA"}

  @doc false
  @spec matched?(nil | match(), Signal.t()) :: boolean()
  def matched?(nil, _signal), do: true

  def matched?(match, signal) when is_function(match, 1), do: match.(signal) == true

  def matched?({module, function, args}, signal)
      when is_atom(module) and is_atom(function) and is_list(args) do
    apply(module, function, [signal | args]) == true
  end

  defp consecutive_multi_wildcards?(["**", "**" | _rest]), do: true
  defp consecutive_multi_wildcards?([_segment | rest]), do: consecutive_multi_wildcards?(rest)
  defp consecutive_multi_wildcards?([]), do: false

  defp valid_segment?("*"), do: true
  defp valid_segment?("**"), do: true
  defp valid_segment?(segment), do: String.match?(segment, ~r/\A[a-zA-Z0-9_-]+\z/)

  defp invalid_segment_error(segment) do
    cond do
      String.contains?(segment, "**") ->
        {:error, "Path cannot contain '**' sequence"}

      String.contains?(segment, "*") ->
        {:error, "Path cannot contain '*' within a segment"}

      true ->
        {:error, "Path contains invalid characters"}
    end
  end
end
