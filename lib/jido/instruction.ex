defmodule Jido.Instruction do
  alias Jido.Joi

  @moduledoc """
  Defines the invocation value for one Action or Flow target.

  A resolved Instruction identifies the target kind and keeps the exact target,
  parameters, context, and descriptive metadata:

      %Jido.Instruction{
        kind: :action,
        target: MyApp.Actions.SendEmail,
        params: %{to: "user@example.com"},
        context: %{tenant_id: "tenant_123"},
        metadata: %{request_id: "req_123"}
      }

  An Action target is a module that implements `Jido.Action`. A Flow target is
  a module authored with `Jido.Flow`, a module that implements its behaviour,
  or a runtime `Jido.Flow` value. Generated Action and Flow modules share the
  Action behaviour and retain an explicit target kind.
  Resolution checks the currently loaded module on every execution. A stored
  `kind` value does not remain authoritative after code reload.

  `resolve/3` accepts a target or an existing Instruction. Use `new!/1`
  when construction must raise on invalid call data. `normalize!/3` is an
  internal raising helper, not a separate authoring API.
  Existing Instructions are flattened. Their parameters and context are merged
  with shallow, right-biased call data. Metadata remains an annotation and has
  no meaning to the target or to Exec.

  Bound Instructions can be direct Exec targets or Invoke continuation
  targets. The map constructor accepts map parameters. A bound call can
  deliver raw parameters to the target's input validator.

  `template/3` creates an inert module reference with a declared target kind.
  It does not load or inspect the module. `bind/4` turns a template into a
  resolved Instruction after it checks the current module kind and executable
  callbacks. Canonical Flow components use small call records. Exec creates
  Instructions at the execution boundary. Bound runtime context stays outside
  portable Flow data.

  Use `:target` for every target kind. The removed `:action`, `:flow`, and
  `:opts` inputs return construction errors. Pass execution options directly to
  `Jido.Exec`.

  Constructor maps are not a stored or JSON representation. Module atoms and
  runtime Flow values do not have one general JSON form.
  """

  alias Jido.Codec.Term
  alias Jido.Error

  @flow_module Module.concat(["Jido", "Flow"])

  @allowed_fields [:kind, :target, :params, :context, :metadata]
  @removed_fields [:id, :action, :flow, :opts]

  @schema Joi.struct(
            __MODULE__,
            %{
              kind:
                Joi.enum([:action, :flow], description: "Resolved target kind")
                |> Joi.optional(),
              target: Joi.any(description: "Action or Flow target") |> Joi.optional(),
              params: Joi.any(description: "Resolved target parameters") |> Joi.default(%{}),
              context: Joi.map(description: "Execution context") |> Joi.default(%{}),
              metadata: Joi.map(description: "Instruction metadata") |> Joi.default(%{})
            },
            coerce: true
          )

  @typedoc "The resolved target kind."
  @type kind :: :action | :flow
  @typedoc "An Action module, Flow module, or runtime Flow value."
  @type target :: module() | struct()
  @typedoc "A resolved call value for one Action or Flow target."
  @type t :: unquote(Joi.type_spec(@schema))
  @typedoc "An inert module target with a declared kind and no bound call data."
  @type template_t :: %__MODULE__{
          kind: kind(),
          target: module(),
          params: map(),
          context: map(),
          metadata: metadata()
        }
  @typedoc "Resolved input parameters before target validation."
  @type params :: term()
  @typedoc "Caller-supplied execution context."
  @type context :: map()
  @typedoc "Caller metadata with no execution meaning."
  @type metadata :: map()

  @enforce_keys Joi.enforce_keys(@schema)
  defstruct Joi.struct_fields(@schema)

  @doc """
  Creates an inert Instruction template for a module target.

  This function does not load or inspect `target`. The declared `kind` is
  checked when `bind/4` prepares the template for execution.

  A template has empty parameters and context. Metadata is portable authoring
  data and must be a map.
  """
  @spec template(kind(), module(), metadata()) :: template_t()
  def template(kind, target, metadata \\ %{}) do
    unless kind in [:action, :flow] do
      raise ArgumentError, "expected Instruction template kind to be :action or :flow"
    end

    unless is_atom(target) and not is_nil(target) do
      raise ArgumentError, "expected Instruction template target to be a module atom"
    end

    unless is_map(metadata) and not is_struct(metadata) do
      raise ArgumentError, "expected Instruction template metadata to be a map"
    end

    unless Term.valid?(metadata) do
      raise ArgumentError, "expected Instruction template metadata to be portable data"
    end

    %__MODULE__{
      kind: kind,
      target: target,
      params: %{},
      context: %{},
      metadata: metadata
    }
  end

  @doc """
  Binds concrete call data to an inert Instruction template.

  Parameters remain raw until target input validation. Context and runtime
  metadata must be maps. Runtime metadata replaces equal keys in template
  metadata. Binding loads and classifies the target, confirms its declared
  kind, and validates its executable callbacks.
  """
  @spec bind(template_t() | term(), params(), map(), map()) ::
          {:ok, t()} | {:error, Exception.t()}
  def bind(template, params, context, metadata \\ %{}) do
    with :ok <- validate_template(template),
         {:ok, context} <- require_map_field(context, :context),
         {:ok, metadata} <- require_map_field(metadata, :metadata),
         {:ok, actual_kind} <- classify(template.target),
         :ok <- validate_declared_kind(template.kind, actual_kind) do
      instruction = %__MODULE__{
        kind: actual_kind,
        target: template.target,
        params: params,
        context: context,
        metadata: Map.merge(template.metadata, metadata)
      }

      case validate_resolved(instruction) do
        :ok -> {:ok, instruction}
        {:error, _error} = error -> error
      end
    end
  end

  @doc """
  Resolves a target or Instruction and applies call-site data.

  Call-site parameters and context replace equal map keys from a bound
  Instruction. Empty call-site parameters keep a raw bound value. Non-empty
  call-site parameters replace the complete raw value.
  Resolution refreshes `kind` from the current target module.
  """
  @spec resolve(target() | t() | term(), map() | keyword() | nil, map() | keyword() | nil) ::
          {:ok, t()} | {:error, Exception.t()}
  def resolve(target_or_instruction, params \\ %{}, context \\ %{}) do
    with {:ok, params} <- normalize_map_field(params, :params),
         {:ok, context} <- normalize_map_field(context, :context),
         {:ok, instruction} <- flatten(target_or_instruction, :resolve),
         {:ok, kind} <- classify(instruction.target) do
      {:ok,
       %{
         instruction
         | kind: kind,
           params: override_params(instruction.params, params),
           context: Map.merge(instruction.context, context)
       }}
    end
  end

  @doc false
  @spec normalize!(target() | t(), map() | keyword() | nil, map() | keyword() | nil) :: t()
  def normalize!(target_or_instruction, params \\ %{}, context \\ %{}) do
    params = normalize_map!(params, :params)
    context = normalize_map!(context, :context)

    case resolve(target_or_instruction, params, context) do
      {:ok, instruction} ->
        instruction

      {:error, error} when is_exception(error) ->
        raise error

      {:error, error} ->
        raise Error.validation_error("Invalid instruction configuration", %{reason: error})
    end
  end

  @doc """
  Validates the current target contract.

  This function resolves the target again before it checks callbacks. It does
  not trust a `kind` value retained across a module reload.
  """
  @spec validate(t() | target() | term()) :: :ok | {:error, Exception.t()}
  def validate(target_or_instruction) do
    with {:ok, instruction} <- resolve(target_or_instruction) do
      validate_resolved(instruction)
    end
  end

  @doc false
  @spec validate_resolved(t()) :: :ok | {:error, Exception.t()}
  def validate_resolved(%__MODULE__{kind: :flow, target: %{__struct__: @flow_module}}), do: :ok

  def validate_resolved(%__MODULE__{kind: kind, target: module})
      when kind in [:action, :flow] and is_atom(module) and not is_nil(module) do
    callback = if kind == :action, do: {:run, 2}, else: {:flow, 0}
    validate_module_callbacks(module, [callback, {:validate_params, 1}, {:validate_output, 1}])
  end

  def validate_resolved(%__MODULE__{} = instruction) do
    {:error,
     Error.validation_error("invalid Instruction target", %{
       instruction: instruction,
       reason: :invalid_target
     })}
  end

  @doc """
  Creates an Instruction from a map or keyword list.

  `:target` identifies an Action module, Flow module, runtime Flow value, or an
  existing Instruction. An existing Instruction is flattened. Outer parameters,
  context, and metadata replace equal inner keys.
  """
  @spec new(map() | keyword()) :: {:ok, t()} | {:error, Exception.t()}
  def new(attrs) when is_list(attrs) do
    if Keyword.keyword?(attrs) do
      attrs |> Map.new() |> new()
    else
      invalid_attributes()
    end
  end

  def new(%{} = attrs) when not is_struct(attrs) do
    with :ok <- reject_removed_fields(attrs),
         :ok <- reject_unknown_fields(attrs),
         {:ok, target} <- fetch_target(attrs),
         :ok <- validate_kind(Map.get(attrs, :kind)),
         {:ok, params} <- normalize_map_field(Map.get(attrs, :params, %{}), :params),
         {:ok, context} <- normalize_map_field(Map.get(attrs, :context, %{}), :context),
         {:ok, metadata} <- normalize_map_field(Map.get(attrs, :metadata, %{}), :metadata),
         {:ok, instruction} <- flatten(target, :new),
         {:ok, kind} <- classify(instruction.target),
         :ok <- validate_declared_kind(Map.get(attrs, :kind), kind) do
      {:ok,
       %__MODULE__{
         kind: kind,
         target: instruction.target,
         params: Map.merge(instruction.params, params),
         context: Map.merge(instruction.context, context),
         metadata: Map.merge(instruction.metadata, metadata)
       }}
    end
  end

  def new(_attrs), do: invalid_attributes()

  @doc "Creates an Instruction or raises on failure."
  @spec new!(map() | keyword()) :: t() | no_return()
  def new!(attrs) do
    case new(attrs) do
      {:ok, instruction} ->
        instruction

      {:error, error} when is_exception(error) ->
        raise error

      {:error, error} ->
        raise Error.validation_error("Invalid instruction configuration", %{reason: error})
    end
  end

  defp flatten(%__MODULE__{} = instruction, mode) do
    raw? =
      mode == :resolve and instruction.kind in [:action, :flow] and
        (not is_map(instruction.params) or is_struct(instruction.params)) and
        not Keyword.keyword?(instruction.params)

    params = if raw?, do: {:ok, instruction.params}, else: normalize_map_field(instruction.params, :params)

    with {:ok, params} <- params,
         {:ok, context} <- normalize_map_field(instruction.context, :context),
         {:ok, metadata} <- normalize_map_field(instruction.metadata, :metadata) do
      case instruction.target do
        %__MODULE__{} = inner ->
          merge_inner(inner, mode, raw?, params, context, metadata)

        target ->
          {:ok,
           %__MODULE__{
             kind: instruction.kind,
             target: target,
             params: params,
             context: context,
             metadata: metadata
           }}
      end
    end
  end

  defp flatten(target, _mode) do
    {:ok, %__MODULE__{kind: nil, target: target, params: %{}, context: %{}, metadata: %{}}}
  end

  defp merge_inner(inner, mode, raw?, params, context, metadata) do
    with {:ok, inner} <- flatten(inner, mode) do
      {:ok,
       %{
         inner
         | params: if(raw?, do: params, else: override_params(inner.params, params)),
           context: Map.merge(inner.context, context),
           metadata: Map.merge(inner.metadata, metadata)
       }}
    end
  end

  defp override_params(bound, overrides) when map_size(overrides) == 0, do: bound

  defp override_params(bound, overrides) when is_map(bound) and not is_struct(bound),
    do: Map.merge(bound, overrides)

  defp override_params(_bound, overrides), do: overrides

  @doc false
  @spec target_kind(target() | term()) :: {:ok, kind()} | {:error, Exception.t()}
  def target_kind(target), do: classify(target)

  @doc false
  @spec validate_template(term()) :: :ok | {:error, Exception.t()}
  def validate_template(
        %__MODULE__{
          kind: kind,
          target: target,
          params: params,
          context: context,
          metadata: metadata
        } = template
      ) do
    cond do
      kind not in [:action, :flow] ->
        invalid_template(template, :invalid_kind)

      not (is_atom(target) and not is_nil(target)) ->
        invalid_template(template, :invalid_target)

      params != %{} ->
        invalid_template(template, :bound_params)

      context != %{} ->
        invalid_template(template, :bound_context)

      not valid_template_metadata?(metadata) ->
        invalid_template(template, :invalid_metadata)

      true ->
        :ok
    end
  end

  def validate_template(template), do: invalid_template(template, :invalid_template)

  defp valid_template_metadata?(metadata), do: is_map(metadata) and not is_struct(metadata) and Term.valid?(metadata)

  defp classify(%{__struct__: @flow_module}), do: {:ok, :flow}

  defp classify(module) when is_atom(module) and not is_nil(module) do
    case Code.ensure_compiled(module) do
      {:module, ^module} -> classify_loaded_module(module)
      {:error, reason} -> unknown_target(module, reason)
    end
  end

  defp classify(target), do: unknown_target(target, nil)

  defp classify_loaded_module(module) do
    behaviours =
      module.module_info(:attributes)
      |> Keyword.get_values(:behaviour)
      |> List.flatten()

    case {Jido.Action in behaviours, @flow_module in behaviours} do
      {true, false} -> {:ok, authored_kind(module)}
      {false, true} -> {:ok, :flow}
      {true, true} -> ambiguous_target(module)
      {false, false} -> unknown_target(module, :missing_behaviour)
    end
  end

  defp authored_kind(module) do
    if function_exported?(module, :__jido_codec_kind__, 0) and
         module.__jido_codec_kind__() == :flow do
      :flow
    else
      :action
    end
  end

  defp validate_kind(kind) when kind in [nil, :action, :flow], do: :ok

  defp validate_kind(kind) do
    {:error,
     Error.validation_error("Instruction kind must be :action or :flow", %{
       kind: :input,
       subject: :kind,
       field: :kind,
       value: kind,
       reason: :invalid_kind
     })}
  end

  defp validate_declared_kind(nil, _actual), do: :ok
  defp validate_declared_kind(kind, kind), do: :ok

  defp validate_declared_kind(declared, actual) do
    {:error,
     Error.config_error("Instruction target kind does not match the current module", %{
       declared: declared,
       actual: actual,
       reason: :target_kind_changed
     })}
  end

  defp validate_module_callbacks(module, callbacks) do
    Code.ensure_loaded(module)

    Enum.reduce_while(callbacks, :ok, fn {callback, arity}, :ok ->
      if function_exported?(module, callback, arity) do
        {:cont, :ok}
      else
        {:halt, invalid_target_contract(module, "missing #{callback}/#{arity}")}
      end
    end)
  end

  defp fetch_target(%{target: target}), do: {:ok, target}

  defp fetch_target(_attrs) do
    {:error,
     Error.validation_error("Invalid instruction configuration", %{
       kind: :input,
       subject: :target,
       field: :target,
       reason: :missing
     })}
  end

  defp reject_removed_fields(attrs) do
    fields = Enum.filter(@removed_fields, &Map.has_key?(attrs, &1))

    case fields do
      [] ->
        :ok

      fields ->
        {:error,
         Error.validation_error("Removed Instruction fields are not supported", %{
           fields: fields,
           reason: :removed_instruction_fields
         })}
    end
  end

  defp reject_unknown_fields(attrs) do
    fields =
      attrs
      |> Map.keys()
      |> Enum.reject(&(&1 in @allowed_fields))
      |> Enum.sort_by(&{&1, :erlang.term_to_binary(&1)})

    case fields do
      [] ->
        :ok

      fields ->
        {:error,
         Error.validation_error("Unknown Instruction fields are not supported", %{
           fields: fields,
           reason: :unknown_instruction_fields
         })}
    end
  end

  defp normalize_map!(value, field) do
    case normalize_map_field(value, field) do
      {:ok, map} -> map
      {:error, _error} -> raise ArgumentError, normalize_map_message(value, field)
    end
  end

  defp normalize_map_field(nil, _field), do: {:ok, %{}}
  defp normalize_map_field(value, _field) when is_map(value) and not is_struct(value), do: {:ok, value}

  defp normalize_map_field(value, field) when is_list(value) do
    if Keyword.keyword?(value), do: {:ok, Map.new(value)}, else: invalid_map_field(field, value)
  end

  defp normalize_map_field(value, field), do: invalid_map_field(field, value)

  defp require_map_field(value, _field) when is_map(value) and not is_struct(value), do: {:ok, value}

  defp require_map_field(value, field) do
    {:error,
     Error.validation_error("Instruction binding #{field} must be a map", %{
       kind: :input,
       subject: field,
       field: field,
       value: value,
       reason: :invalid_binding_data
     })}
  end

  defp invalid_map_field(field, value) do
    label = Atom.to_string(field)

    {:error,
     Error.validation_error(
       "Invalid #{label} format. #{String.capitalize(label)} must be a map or keyword list.",
       %{field => value, expected_format: "%{key: value} or [key: value]"}
     )}
  end

  defp normalize_map_message(value, _field) when is_list(value),
    do: "expected a map or keyword list, got: #{inspect(value)}"

  defp normalize_map_message(value, field),
    do: "expected #{field} to be a map or keyword list, got: #{inspect(value)}"

  defp invalid_attributes do
    {:error,
     Error.validation_error("Invalid instruction configuration", %{
       reason: :invalid_attributes
     })}
  end

  defp invalid_target_contract(target, reason) do
    {:error,
     Error.validation_error("module is not a valid Instruction target", %{
       target: target,
       reason: reason
     })}
  end

  defp invalid_template(template, reason) do
    {:error,
     Error.validation_error("Invalid Instruction template", %{
       template: template,
       reason: reason
     })}
  end

  defp ambiguous_target(module) do
    {:error,
     Error.config_error("Instruction target implements both Jido.Action and Jido.Flow", %{
       target: module,
       reason: :ambiguous_behaviour
     })}
  end

  defp unknown_target(target, nil) do
    {:error, Error.config_error("unknown Instruction target: #{inspect(target)}", %{target: target})}
  end

  defp unknown_target(target, reason) do
    {:error,
     Error.config_error("unknown Instruction target: #{inspect(target)}", %{
       target: target,
       reason: reason
     })}
  end
end
