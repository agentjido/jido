defmodule Jido.AI.Context.Snapshot do
  @moduledoc "A portable inspection record for one Context lifecycle stage."

  alias Jido.AI.Context
  alias Jido.AI.Context.Identity
  alias ReqLLM.Message

  import Jido.AI.Context.Identity, only: [portable: 1]

  @schema Zoi.struct(
            __MODULE__,
            %{
              type: Zoi.literal("jido.ai.context.snapshot") |> Zoi.default("jido.ai.context.snapshot"),
              version: Zoi.integer() |> Zoi.default(1),
              context_id: Zoi.string(),
              stage: Zoi.enum([:open, :prepared, :completed]),
              digest: Zoi.string() |> Zoi.nullable() |> Zoi.default(nil),
              request: Zoi.map(unrecognized_keys: :preserve) |> Zoi.default(%{}),
              response: Zoi.any() |> Zoi.default(nil),
              metadata: Zoi.map(unrecognized_keys: :preserve) |> Zoi.default(%{}),
              operations: Zoi.map(unrecognized_keys: :preserve) |> Zoi.default(%{}),
              shape: Zoi.map(unrecognized_keys: :preserve) |> Zoi.default(%{}),
              content: Zoi.enum([:none, :redacted, :full]) |> Zoi.default(:redacted),
              captured_at_ms: Zoi.integer()
            },
            coerce: true,
            unrecognized_keys: :error
          )

  @type t :: unquote(Zoi.type_spec(@schema))

  @enforce_keys Zoi.Struct.enforce_keys(@schema)
  defstruct Zoi.Struct.struct_fields(@schema)

  @doc "Returns the Zoi schema for a context snapshot."
  @spec schema() :: Zoi.schema()
  def schema, do: @schema

  @doc false
  @spec new(Context.t(), keyword()) :: t()
  def new(%Context{} = context, opts \\ []) do
    content = Keyword.get(opts, :content, :redacted)
    build(context, Keyword.get(opts, :stage), content, content)
  end

  @doc false
  @spec for_attempt(Context.t(), keyword()) :: t()
  def for_attempt(%Context{} = context, opts \\ []) do
    build(context, Keyword.get(opts, :stage), :none, :summary)
  end

  defp build(context, requested_stage, content, detail) do
    stage = snapshot_stage(context, requested_stage)
    req_llm_context = context.request.context

    %__MODULE__{
      type: "jido.ai.context.snapshot",
      version: 1,
      context_id: context.id,
      stage: stage,
      digest: context.digest,
      request: request_summary(context.request, detail),
      response: response_summary(snapshot_result(context, stage), detail, context.metadata),
      metadata: snapshot_metadata(context.metadata, detail),
      operations: portable(context.operations),
      shape: context_shape(req_llm_context),
      content: content,
      captured_at_ms: captured_at(context, stage)
    }
  end

  @doc "Converts a snapshot to a portable map."
  @spec to_map(t()) :: map()
  def to_map(%__MODULE__{} = snapshot), do: snapshot |> Map.from_struct() |> portable()

  @doc "Encodes a snapshot as a portable JSON document."
  @spec encode(t()) :: String.t()
  def encode(%__MODULE__{} = snapshot), do: snapshot |> to_map() |> JSON.encode!()

  @doc "Decodes a portable snapshot JSON document."
  @spec decode(String.t()) :: {:ok, map()} | {:error, term()}
  def decode(document) when is_binary(document) do
    with {:ok, %{"type" => "jido.ai.context.snapshot", "version" => 1} = snapshot} <-
           JSON.decode(document) do
      {:ok, snapshot}
    else
      {:ok, _document} -> {:error, :invalid_context_snapshot}
      error -> error
    end
  end

  def decode(_document), do: {:error, :invalid_context_snapshot}

  @doc "Decodes a portable snapshot JSON document or raises."
  @spec decode!(String.t()) :: map()
  def decode!(document) when is_binary(document) do
    case decode(document) do
      {:ok, snapshot} -> snapshot
      {:error, reason} -> raise ArgumentError, "invalid context snapshot: #{inspect(reason)}"
    end
  end

  @doc "Compares two lifecycle snapshots."
  @spec diff(t(), t()) :: map()
  def diff(%__MODULE__{} = before, %__MODULE__{} = later) do
    before_messages = get_in(before.request, [:context, :messages]) || []
    after_messages = get_in(later.request, [:context, :messages]) || []

    %{
      before: %{stage: before.stage, digest: before.digest},
      after: %{stage: later.stage, digest: later.digest},
      request_changed: before.request != later.request,
      messages_changed: before_messages != after_messages,
      message_count: %{before: length(before_messages), after: length(after_messages)},
      response_changed: before.response != later.response,
      metadata_changed: before.metadata != later.metadata,
      operations_changed: before.operations != later.operations,
      shape_changed: before.shape != later.shape
    }
  end

  @doc false
  @spec identity_document(Context.t()) :: map()
  def identity_document(%Context{} = context) do
    # Preserve the identity document used by existing Runic facts.
    context
    |> build(nil, :none, :identity)
    |> to_map()
    |> Map.delete(:captured_at_ms)
  end

  defp request_summary(request, content) do
    %{
      model: portable(request.model),
      context: req_llm_summary(request.context, content),
      options: options_summary(request.options, content)
    }
  end

  defp options_summary(options, content) do
    options
    |> Map.new()
    |> Map.update(:tools, nil, fn tools -> Enum.map(tools || [], &tool_summary(&1, content)) end)
    |> Map.update(:output, nil, &output_summary(&1, content))
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
    |> Map.new()
    |> portable()
  end

  defp output_summary(%ReqLLM.Output{} = output, :full), do: portable(output)

  defp output_summary(%ReqLLM.Output{} = output, _content) do
    contract = output.schema || output.element || output.choices

    %{
      type: output.type,
      name: output.name,
      description: output.description,
      contract_digest: Identity.term_digest(contract)
    }
  end

  defp output_summary(output, _content), do: portable(output)

  # Keep the tool definitions. Conversation history stays in the Thread.
  defp req_llm_summary(%ReqLLM.Context{} = context, :summary) do
    %{
      message_count: length(context.messages),
      tool_count: length(context.tools),
      tools: Enum.map(context.tools, &tool_summary(&1, :summary))
    }
  end

  defp req_llm_summary(%ReqLLM.Context{} = context, content) do
    %{
      messages: Enum.map(context.messages, &message_summary(&1, content)),
      tools: Enum.map(context.tools, &tool_summary(&1, content))
    }
  end

  defp message_summary(%Message{} = message, content) do
    base = %{
      role: message.role,
      name: message.name,
      tool_call_id: message.tool_call_id,
      metadata: message_metadata(message.metadata, content),
      content_digest: Identity.term_digest(portable(message.content)),
      content_shape: content_shape(message.content),
      tool_calls: Enum.map(message.tool_calls || [], &tool_call_summary(&1, content)),
      reasoning_details_count: length(message.reasoning_details || [])
    }

    case content do
      mode when mode in [:none, :identity] ->
        base

      :redacted ->
        if message.content == [], do: base, else: Map.put(base, :content, "[REDACTED]")

      :full ->
        base
        |> Map.put(:content, portable(message.content))
        |> Map.put(:reasoning_details, portable(message.reasoning_details))
    end
  end

  defp message_metadata(metadata, mode) when mode in [:full, :identity], do: portable(metadata)

  defp message_metadata(metadata, _content) do
    # ReqLLM also carries tool content in metadata for provider adapters.
    key = ReqLLM.ToolResult.metadata_key()

    case portable(metadata) do
      value when is_map(value) ->
        value
        |> Map.replace_lazy(key, &%{digest: Identity.term_digest(&1)})
        |> Map.replace_lazy(Atom.to_string(key), &%{digest: Identity.term_digest(&1)})

      value ->
        value
    end
  end

  defp snapshot_metadata(metadata, :summary) do
    metadata
    |> Map.replace_lazy(:projection, fn
      projection when is_map(projection) -> Map.drop(projection, [:decisions, "decisions"])
      projection -> projection
    end)
    |> portable()
  end

  defp snapshot_metadata(metadata, _detail), do: portable(metadata)

  defp tool_call_summary(call, :full), do: portable(call)

  defp tool_call_summary(call, _content) do
    %{
      id: field(call, :id),
      name: tool_call_name(call),
      arguments_digest: Identity.term_digest(tool_call_arguments(call)),
      metadata: portable(ReqLLM.ToolCall.metadata(call))
    }
  end

  defp tool_call_name(%ReqLLM.ToolCall{function: function}), do: field(function, :name)
  defp tool_call_name(call), do: field(call, :name)

  defp tool_call_arguments(%ReqLLM.ToolCall{function: function}), do: field(function, :arguments)
  defp tool_call_arguments(call), do: field(call, :arguments)

  defp tool_summary(%ReqLLM.Tool{} = tool, content) do
    schema = ReqLLM.Tool.to_json_schema(tool)

    summary = %{
      name: tool.name,
      description: tool.description,
      strict: tool.strict,
      provider_options: portable(tool.provider_options),
      schema_digest: Identity.term_digest(schema)
    }

    if content == :full, do: Map.put(summary, :schema, portable(schema)), else: summary
  rescue
    _error -> %{name: tool.name, description: tool.description, strict: tool.strict}
  end

  defp tool_summary(tool, :full), do: portable(tool)

  defp tool_summary(tool, _content) do
    %{
      name: field(tool, :name),
      description: field(tool, :description),
      strict: field(tool, :strict) == true,
      schema_digest: Identity.term_digest(field(tool, :parameter_schema))
    }
  end

  defp response_summary(nil, _content, _metadata), do: nil

  defp response_summary({:ok, %ReqLLM.Response{} = response}, content, metadata) do
    call_metadata =
      response
      |> ReqLLM.Response.call_metadata()
      |> put_observed_request_id(metadata)
      |> portable()

    summary = %{
      status: :ok,
      call_metadata: call_metadata,
      context: response_context(response, content)
    }

    case {content, response.object} do
      {:full, output} when not is_nil(output) -> Map.put(summary, :output, portable(output))
      {:redacted, output} when not is_nil(output) -> Map.put(summary, :output, "[REDACTED]")
      _other -> summary
    end
  end

  defp response_summary({:error, reason}, :full, metadata) do
    %{status: :error, error: portable(reason), call_metadata: error_call_metadata(metadata)}
  end

  defp response_summary({:error, reason}, _content, metadata) do
    %{status: :error, error: error_summary(reason), call_metadata: error_call_metadata(metadata)}
  end

  defp put_observed_request_id(call_metadata, metadata) do
    case field(call_metadata, :request_id) do
      request_id when is_binary(request_id) and request_id != "" -> call_metadata
      _other -> maybe_put(call_metadata, :request_id, completion_request_id(metadata))
    end
  end

  defp error_call_metadata(metadata) do
    %{}
    |> maybe_put(:request_id, completion_request_id(metadata))
    |> portable()
  end

  defp completion_request_id(metadata) do
    metadata |> field(:completion) |> field(:req_llm_request_id)
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, _key, ""), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp response_context(%ReqLLM.Response{context: %ReqLLM.Context{} = context}, content) do
    req_llm_summary(context, content)
  end

  defp response_context(_response, _content), do: nil

  defp error_summary(reason) when is_exception(reason) do
    %{type: inspect(reason.__struct__), message: Exception.message(reason)}
  end

  defp error_summary(reason), do: %{type: inspect(reason)}

  defp context_shape(%ReqLLM.Context{} = context) do
    %{
      message_count: length(context.messages),
      tool_count: length(context.tools),
      content_part_count:
        Enum.reduce(context.messages, 0, fn message, total ->
          total + length(message.content || [])
        end),
      content_bytes: Enum.reduce(context.messages, 0, fn message, total -> total + content_bytes(message) end),
      roles: context.messages |> Enum.map(& &1.role) |> Enum.frequencies(),
      reasoning_message_count: Enum.count(context.messages, fn message -> (message.reasoning_details || []) != [] end)
    }
  end

  defp content_shape(parts) when is_list(parts) do
    %{count: length(parts), types: parts |> Enum.map(&field(&1, :type)) |> Enum.frequencies()}
  end

  defp content_shape(_content), do: %{count: 0, types: %{}}

  defp content_bytes(message) do
    message.content
    |> portable()
    |> JSON.encode!()
    |> byte_size()
  rescue
    _error -> byte_size(:erlang.term_to_binary(message.content))
  end

  defp snapshot_stage(%Context{stage: :completed}, :prepared), do: :prepared
  defp snapshot_stage(%Context{stage: stage}, nil), do: stage
  defp snapshot_stage(%Context{stage: stage}, stage), do: stage

  defp snapshot_stage(_context, stage) do
    raise ArgumentError, "context has no #{inspect(stage)} snapshot"
  end

  defp snapshot_result(%Context{result: result}, :completed), do: result
  defp snapshot_result(_context, _stage), do: nil

  defp captured_at(context, :open), do: context.created_at_ms
  defp captured_at(context, :prepared), do: context.prepared_at_ms || context.created_at_ms

  defp captured_at(context, :completed),
    do: context.completed_at_ms || context.prepared_at_ms || context.created_at_ms

  defp field(nil, _key), do: nil
  defp field(map, key) when is_map(map), do: Map.get(map, key, Map.get(map, Atom.to_string(key)))
  defp field(_value, _key), do: nil
end
