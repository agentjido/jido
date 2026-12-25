defmodule Jido.AI.StructuredOutput do
  @moduledoc false
  alias Jido.AI.{Context, InferenceAttempt, Usage}
  alias Jido.AI.InferenceClient.Selection
  alias Jido.Joi
  alias Jido.Joi.Schema

  @spec generate_object(term(), term(), Joi.schema(), keyword()) ::
          {:ok, %{object: term(), usage: map()}} | {:error, term()}
  def generate_object(model, messages, schema, opts) do
    # Keyword lookups take the first value, but request identity takes the
    # last one. Do not dispatch a request with two different meanings.
    if Keyword.keyword?(opts) and length(opts) == map_size(Map.new(opts)) do
      generate(model, messages, schema, opts)
    else
      {:error, :invalid_req_llm_options}
    end
  end

  defp generate(model, messages, schema, opts) do
    {local, options} = Keyword.split(opts, [:context, :generate_object, :recording])
    options = Keyword.put(options, :output_validation, :strict)

    with {:ok, wire} <- json_schema(schema),
         {:ok, context} <- normalize(messages),
         {:ok, prepared} <- Context.prepare(context, model: model, options: options),
         {:ok, generate} <- operation(local),
         {:ok, services} <- services(local),
         {:ok, response} <- invoke(generate, prepared.request, wire, services),
         {:ok, object} <- parse(schema, wire, response.object) do
      {:ok, %{object: object, usage: Usage.normalize(Map.get(response, :usage))}}
    end
  end

  @spec json_schema(term()) :: {:ok, map()} | {:error, :invalid_object_schema}
  def json_schema(schema) do
    with :map <- Schema.kind(schema),
         {:ok, [_ | _]} <- Schema.fields(schema) do
      schema |> Schema.close() |> Joi.to_json_schema() |> Map.delete(:"$schema") |> normalize_schema()
    else
      _ -> {:error, :invalid_object_schema}
    end
  rescue
    _error in [ArgumentError, Protocol.UndefinedError, FunctionClauseError] -> {:error, :invalid_object_schema}
  end

  @spec normalize_schema(term()) :: {:ok, map()} | {:error, :invalid_object_schema}
  def normalize_schema(value) when is_map(value) and not is_struct(value) do
    with {:ok, encoded} <- Jason.encode(value, maps: :strict),
         {:ok, %{"type" => "object"} = wire} <- Jason.decode(encoded),
         true <- is_map(Map.get(wire, "properties", %{})),
         {:ok, _} <- check_schema(wire) do
      {:ok, wire}
    else
      _ -> {:error, :invalid_object_schema}
    end
  rescue
    _error in [ArgumentError, Protocol.UndefinedError, FunctionClauseError] -> {:error, :invalid_object_schema}
  end

  def normalize_schema(_), do: {:error, :invalid_object_schema}

  # A required property can invalidate the empty sample even for a valid schema.
  defp check_schema(schema) do
    case ReqLLM.Schema.validate(%{}, schema) do
      {:error, %{tag: :json_schema_validation_failed}} -> {:ok, schema}
      result -> result
    end
  end

  defp normalize(%Context{} = context), do: Context.validate(context)

  defp normalize(messages) do
    with {:ok, normalized} <- ReqLLM.Context.normalize(messages), do: Context.new(normalized)
  end

  defp operation(opts) do
    context = Keyword.get(opts, :context, %{})

    cond do
      not is_map(context) ->
        {:error, :invalid_action_context}

      Map.has_key?(context, :jido_ai_inference_binding) ->
        {:error, :bound_object_call_unsupported}

      is_function(opts[:generate_object], 4) ->
        {:ok, opts[:generate_object]}

      Keyword.has_key?(opts, :generate_object) ->
        {:error, :invalid_object_operation}

      true ->
        # A replay or a refused permit never needs a live client.
        {:ok,
         fn model, messages, schema, options ->
           client = Selection.client!(context)
           client.generate_object(model, messages, schema, options)
         end}
    end
  end

  defp services(local) do
    context = Keyword.get(local, :context, %{})

    case Keyword.fetch(local, :recording) do
      :error -> {:ok, context}
      {:ok, _} when is_map_key(context, :jido_ai_recording) -> {:error, :duplicate_recording}
      {:ok, binding} -> {:ok, Map.put(context, :jido_ai_recording, binding)}
    end
  end

  defp invoke(generate, request, wire, context) do
    result =
      InferenceAttempt.call(context, {:object, wire}, request, fn options ->
        generate.(request.model, request.context, wire, options)
      end)

    case result do
      {:ok, %{object: object} = response} when is_map(object) and not is_struct(object) -> {:ok, response}
      {:error, _} = error -> error
      _ -> {:error, :invalid_object_response}
    end
  end

  # A custom client can return improper lists or other invalid JSON terms.
  # Keep encoder failures and their input out of the public error.
  @doc false
  @spec encode_object(term()) :: {:ok, String.t()} | {:error, term()}
  def encode_object(object) do
    Jason.encode(object, maps: :strict)
  rescue
    _ in [ArgumentError, FunctionClauseError, Protocol.UndefinedError] -> {:error, :invalid_object_response}
  end

  defp parse(schema, wire, object) do
    # Check the original wire value independently of the parsed Joi result.
    with {:ok, encoded} <- encode_object(object),
         {:ok, data} <- Jason.decode(encoded),
         {:ok, value} <- Joi.parse(Schema.close_json(schema), data),
         {:ok, _} <- ReqLLM.Schema.validate(data, wire) do
      {:ok, value}
    else
      {:error, [issue | _]} -> {:error, {:invalid_object, Joi.error_code(issue)}}
      {:error, _} -> {:error, :invalid_object_response}
    end
  end
end
