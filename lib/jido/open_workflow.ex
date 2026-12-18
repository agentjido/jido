defmodule Jido.OpenWorkflow do
  @moduledoc """
  Compiles the supported profile of Open Workflow Specification 1.1.0 to a Jido Flow.

  Use `compile/2` with a decoded string-keyed document or `from_yaml/2` with
  YAML or JSON source. The `:calls` option maps function names to trusted Jido
  Action modules. A document cannot name Elixir modules directly.

  Use trusted workflow sources. Runtime expressions use the host's jq binary.
  The host must supply jq when an expression runs. See the Open Workflow guide
  for the supported profile.
  """

  alias Jido.{Error, Flow}
  alias Jido.OpenWorkflow.Compiler

  @type option :: {:calls, %{optional(String.t()) => module()}}

  @doc "Compiles a decoded workflow without running its tasks."
  @spec compile(map(), [option()]) :: {:ok, Flow.t()} | {:error, Exception.t()}
  def compile(document, opts \\ []) do
    with {:ok, definition} <- Compiler.lower(document, opts), do: Flow.new(definition)
  end

  @doc "Decodes one YAML or JSON document and compiles it."
  @spec from_yaml(String.t(), [option()]) :: {:ok, Flow.t()} | {:error, Exception.t()}
  def from_yaml(source, opts \\ []) do
    with {:ok, document} <- decode(source), do: compile(document, opts)
  end

  @doc false
  @spec decode(term()) :: {:ok, map()} | {:error, Exception.t()}
  def decode(source) when is_binary(source) and byte_size(source) <= 256_000 do
    options = [max_nodes: 16_000]

    # The regular decoder collapses duplicate mapping keys. Inspect the
    # key pairs before accepting the plain map for compilation.
    with {:ok, [pairs]} <- YamlElixir.read_all_from_string(source, [maps_as_keywords: true] ++ options),
         :ok <- unique_keys(pairs, []),
         {:ok, [document]} when is_map(document) <- YamlElixir.read_all_from_string(source, options) do
      {:ok, document}
    else
      {:error, %Error.ValidationError{} = error} -> {:error, error}
      _ -> invalid_source("expected one Open Workflow YAML or JSON object")
    end
  end

  def decode(_source), do: invalid_source("expected workflow source of at most 256,000 bytes")

  defp unique_keys([{_, _} | _] = pairs, path) do
    pairs
    |> Enum.reverse()
    |> Enum.reduce_while(MapSet.new(), fn {key, value}, seen ->
      path = path ++ [key]

      cond do
        not is_binary(key) ->
          error = Error.validation_error("expected a string key", %{path: path, ows_reason: :invalid_document})
          {:halt, {:error, error}}

        MapSet.member?(seen, key) ->
          error = Error.validation_error("duplicate mapping key", %{path: path, ows_reason: :invalid_document})
          {:halt, {:error, error}}

        true ->
          check_nested_keys(value, path, seen, key)
      end
    end)
    |> case do
      %MapSet{} -> :ok
      error -> error
    end
  end

  defp unique_keys(items, path) when is_list(items) do
    items
    |> Enum.with_index()
    |> Enum.reduce_while(:ok, fn {value, index}, :ok ->
      case unique_keys(value, path ++ [index]) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp unique_keys(_value, _path), do: :ok

  defp check_nested_keys(value, path, seen, key) do
    case unique_keys(value, path) do
      :ok -> {:cont, MapSet.put(seen, key)}
      error -> {:halt, error}
    end
  end

  defp invalid_source(message) do
    {:error, Error.validation_error(message, %{path: [], ows_reason: :invalid_document})}
  end
end
