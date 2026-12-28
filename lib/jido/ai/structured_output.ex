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
    action_context = Keyword.get(local, :context, %{})
    options = Keyword.put(options, :output_validation, :strict)

    with {:ok, closed, wire} <- prepare_schema(schema),
         {:ok, context} <- normalize(messages),
         {:ok, prepared} <- Context.prepare(context, model: model, options: options),
         {:ok, generate} <- operation(action_context, Keyword.fetch(local, :generate_object)),
         {:ok, services} <- services(action_context, Keyword.fetch(local, :recording)),
         {:ok, response} <- invoke(generate, prepared.request, wire, services),
         {:ok, object} <- parse(closed, wire, response.object) do
      {:ok, %{object: object, usage: Usage.normalize(Map.get(response, :usage))}}
    end
  end

  @spec json_schema(term()) :: {:ok, map()} | {:error, :invalid_object_schema}
  def json_schema(schema) do
    with {:ok, _closed, wire} <- prepare_schema(schema), do: {:ok, wire}
  end

  defp prepare_schema(schema) do
    with :map <- Schema.kind(schema),
         {:ok, [_ | _]} <- Schema.fields(schema),
         closed = Schema.close_json(schema),
         {:ok, wire} <- closed |> Joi.to_json_schema() |> Map.delete(:"$schema") |> normalize_schema() do
      {:ok, closed, wire}
    else
      _ -> {:error, :invalid_object_schema}
    end
  rescue
    _error in [ArgumentError, Protocol.UndefinedError, FunctionClauseError] -> {:error, :invalid_object_schema}
  end

  @spec normalize_schema(term()) :: {:ok, map()} | {:error, :invalid_object_schema}
  def normalize_schema(value) when is_map(value) and not is_struct(value) do
    with {:ok, %{"type" => "object"} = wire} <- json_value(value),
         true <- is_map(Map.get(wire, "properties", %{})),
         required = Map.get(wire, "required", []),
         true <- is_list(required) and Enum.all?(required, &is_binary/1) and Enum.uniq(required) == required,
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

  defp operation(context, _) when not is_map(context), do: {:error, :invalid_action_context}

  defp operation(context, _) when is_map_key(context, :jido_ai_inference_binding),
    do: {:error, :bound_object_call_unsupported}

  defp operation(_, {:ok, fun}) when is_function(fun, 4), do: {:ok, fun}
  defp operation(_, {:ok, _}), do: {:error, :invalid_object_operation}

  # A replay or a refused permit never needs a live client.
  defp operation(context, :error) do
    {:ok,
     fn model, messages, schema, options ->
       client = Selection.client!(context)
       client.generate_object(model, messages, schema, options)
     end}
  end

  defp services(context, :error), do: {:ok, context}
  defp services(%{jido_ai_recording: _}, _), do: {:error, :duplicate_recording}
  defp services(context, {:ok, binding}), do: {:ok, Map.put(context, :jido_ai_recording, binding)}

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
  @spec encode_object(term()) :: {:ok, String.t()} | {:error, :invalid_object_response}
  def encode_object(object) do
    case Jason.encode(object, maps: :strict) do
      {:ok, _} = encoded -> encoded
      {:error, _} -> {:error, :invalid_object_response}
    end
  rescue
    _ in [ArgumentError, FunctionClauseError, Protocol.UndefinedError] -> {:error, :invalid_object_response}
  end

  @doc false
  @spec json_value(term()) :: {:ok, term()} | {:error, :invalid_object_response}
  def json_value(object) do
    with {:ok, encoded} <- encode_object(object),
         {:ok, data} <- Jason.decode(encoded) do
      {:ok, data}
    else
      {:error, _} -> {:error, :invalid_object_response}
    end
  end

  defp parse(schema, wire, object) do
    # Check the original wire value independently of the parsed Joi result.
    with {:ok, data} <- json_value(object),
         {:ok, value} <- Joi.parse(schema, data),
         {:ok, _} <- ReqLLM.Schema.validate(data, wire) do
      {:ok, value}
    else
      {:error, [issue | _]} -> {:error, {:invalid_object, Joi.error_code(issue)}}
      {:error, _} -> {:error, :invalid_object_response}
    end
  end
end
