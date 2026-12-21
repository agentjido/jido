defmodule Jido.AI.StructuredOutput do
  @moduledoc false
  alias Jido.AI.Budget.Run
  alias Jido.AI.{Context, Recording, Usage}
  alias Jido.AI.InferenceClient.Selection
  alias Jido.Joi
  alias Jido.Joi.Schema

  def generate_object(model, messages, schema, opts) do
    {local, options} = Keyword.split(opts, [:context, :generate_object, :recording])
    options = Keyword.put(options, :output_validation, :strict)

    with {:ok, wire} <- json_schema(schema),
         {:ok, context} <- normalize(messages),
         {:ok, prepared} <- Context.prepare(context, model: model, options: options),
         {:ok, generate} <- operation(local),
         {:ok, response} <- invoke(generate, prepared.request, wire, local),
         {:ok, object} <- parse(schema, wire, response.object) do
      {:ok, %{object: object, usage: Usage.normalize(Map.get(response, :usage))}}
    end
  end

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
        client = Selection.client!(context)
        {:ok, &client.generate_object/4}
    end
  end

  defp invoke(generate, request, wire, local) do
    result =
      Run.call(local[:context], request.options, fn options ->
        Recording.invoke(local, request, wire, fn ->
          generate.(request.model, request.context, wire, options)
        end)
      end)

    case result do
      {:ok, %{object: object} = response} when is_map(object) and not is_struct(object) -> {:ok, response}
      {:error, _} = error -> error
      _ -> {:error, :invalid_object_response}
    end
  end

  defp parse(schema, wire, object) do
    # The wire check prevents key coercion from also accepting stringified numbers.
    with {:ok, encoded} <- Jason.encode(object, maps: :strict),
         {:ok, data} <- Jason.decode(encoded),
         {:ok, value} <- Joi.parse(Schema.close(schema), data, coerce: true),
         {:ok, _} <- ReqLLM.Schema.validate(data, wire) do
      {:ok, value}
    else
      {:error, [issue | _]} -> {:error, {:invalid_object, Joi.error_code(issue)}}
      {:error, _} -> {:error, :invalid_object_response}
    end
  end
end
