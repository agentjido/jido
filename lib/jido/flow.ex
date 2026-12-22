defmodule Jido.Flow do
  field_docs =
    for entity <- hd(Jido.Flow.DSL.Schema.sections()).entities do
      children = for {_, children} <- entity.entities, child <- children, do: {child, "####"}

      for {entry, heading} <- [{entity, "###"} | children] do
        name = entry.name |> to_string() |> String.trim("_") |> String.capitalize()

        [
          "#{heading} #{name}\n\n#{entry.describe}\n\n",
          Spark.Options.docs(Keyword.delete(entry.schema, :__source__))
        ]
      end
    end

  @moduledoc """
  Defines the canonical Jido Flow data artifact and compile-time module DSL.

  A Flow is a declarative control program. Small call records identify its
  targets and parameter expressions. Actions provide its executable behavior.

  A Flow contains named canonical components and one required output
  expression. Execution is delegated through `Jido.Exec`.

  Generated Flow modules share the `Jido.Action` module contract for metadata,
  schemas, validation, and JSON-safe module descriptions. They retain a Flow
  target kind. `Jido.Exec` compiles them to native Runic graphs. The generated
  `run/2` function is a convenience call to Exec.

  Flow has three supported authoring inputs:

  * the compile-time Flow module DSL;
  * data definitions through `new/1` or the pipe API in `Jido.Flow.Builder`; and
  * versioned stored JSON documents through `Jido.Codec`.

  Use the Flow module DSL as the primary developer authoring surface:

      defmodule MyApp.ProcessOrder do
        use Jido.Flow, name: "process_order"

        flow do
          step "load",
            action: MyApp.LoadOrder,
            params: %{id: input(:id)}

          step "save",
            action: MyApp.SaveOrder,
            params: %{order: result("load")}

          output result("save")
        end
      end

  A compile-time extension can add macros that expand to normal Flow
  declarations. Configure extensions as a static module list:

      use Jido.Flow,
        name: "process_order",
        extensions: [MyApp.Flows.Helpers]

  Define each extension with `Jido.Flow.Extension`. Extensions change only
  module DSL source authoring. Data definitions and Codec do not load
  extensions. The compiled result remains one canonical Flow value.

  For a small operation, bind data and write an inline Step body:

      defmodule MyApp.Greeting do
        use Jido.Flow, name: "greeting"

        flow do
          step "greet", name <- input(:name) do
            {:ok, %{message: "Hello, " <> name <> "!"}}
          end

          output result("greet")
        end
      end

  Every Flow authoring form requires an explicit, non-nil `output`. In the
  module DSL, it must be the final declaration.

  A binding source accepts direct Flow references or data, but not Flow
  operations. The body is normal Elixir in the owning module's function scope.
  Put calculations in that body. Use `ctx <- context()` to bind context as a
  parameter. Use a binding list for two or more inputs, a sole map pattern
  for complete params, or `[]` for no input. Use one binding argument. Put
  pattern selection in a `case` expression inside the body; top-level clause
  bodies are not supported.

  Use `inline:` to set the Action name, description, schemas, or
  `context: ctx`. Keep `needs:` and `meta:` at the Step level. Flow supports
  inline Actions for Step and for named Action calls inside Parallel. Map,
  Reduce, Choice targets, Invoke, and Handoff use Action modules. Iterate
  accepts an Action or Flow module. All targets use normal Exec validation
  and result rules. See
  [Inline Actions](inline-actions.md).

  After the owner compiles, `MyApp.Greeting.step_action("greet")` returns its
  Action target for map-based definitions or trusted Catalog reuse.
  It does not copy parameters, dependencies, or metadata. Map-based definitions and stored
  JSON do not accept body code, anonymous functions, or MFA targets.

  `step_action/1` stays Step-only, including explicit Action-backed Steps but
  excluding Subflows. `context: ctx` binds the current callback context; it
  does not retain the original Flow context in the target's parameters.

  Deploy the owning module and generated Action BEAM files together. A body
  edit can retain the same target and semantic graph identity; graph identity
  does not identify a deployed code version.

  Result references create data dependencies. `needs:` keeps only explicit
  author control order. Source order does not create a dependency. The Spark
  compiler keeps source locations outside the canonical Flow value.

  Use `Jido.Codec.encode/2` and `Jido.Codec.decode/2` with a trusted
  `Jido.Catalog` for database or transport storage.

  Flow modules also accept `id:` and `vsn:` options for runtime authoring
  discovery. Use an explicit stable ID for any Flow referenced by stored JSON.

  A Flow module returns one stable canonical value from `flow/0` for the life
  of the loaded module version. Each validation, compilation, or execution
  operation materializes it once. Put changing runtime data in Flow input or
  context.

  Flow modules provide their definition through `flow/0`. The generated
  `run/2` delegates to `Jido.Exec` with default options.

  A Choice is one Flow component. It evaluates data-only conditions in authored
  order, runs the first matching target, and uses a required routing fallback
  when no option matches.

  A Scope runs one or more nested Flow values with the same `params`. With
  multiple branches, the first successful branch supplies the result and
  effects. Exec cancels the remaining owned work and uses the host concurrency
  limit. If every branch fails, the first declared branch supplies the error.
  An optional `on_failure` Flow receives `%{"input" => params, "error" => error}`.
  Its result and effects become the Scope result. A false `condition` returns
  an empty map. Scope branches and their failure Flow cannot suspend or hand off.

  Flow collects the optional effect list from every successful executed
  component and returns it with its final output. The third success element
  must be a proper list. Failed execution returns no effect list. Effect order
  uses canonical dependency order, then component name. Nested Flows occupy
  their parent position; collections use input or iteration order.

  ## DSL field reference

  These fields describe the module DSL, not map definitions or stored JSON.
  Positional arguments are identified below. Choice, Parallel, and Iterate
  require field blocks; their nested declarations have their own references.
  Step and named Action declarations inside Parallel support inline Action
  bodies. The field types, required flags, and defaults come from the Spark
  schemas; Jido also validates graph and cross-field rules.

  #{IO.iodata_to_binary(field_docs)}
  """

  alias Jido.Error
  alias Jido.Flow.Defaults
  alias Jido.Flow.Definition
  alias Jido.Flow.DSL.ModuleCompiler
  alias Jido.Flow.Identity
  alias Jido.Flow.Inspection
  alias Jido.Flow.Ref
  alias Jido.Instruction
  alias Jido.Instruction.Config
  alias Jido.Joi

  @jido_errors [
    Error.ValidationError,
    Error.ExecutionError,
    Error.RoutingError,
    Error.TimeoutError,
    Error.InternalError
  ]

  @schema Joi.struct(
            __MODULE__,
            %{
              name: Joi.string(description: "Flow name"),
              description: Joi.string(description: "Flow description") |> Joi.optional(),
              schema: Joi.any(description: "Flow input schema") |> Joi.default(Joi.map()),
              output_schema: Joi.any(description: "Flow output schema") |> Joi.default(Joi.map()),
              components: Joi.map(description: "Canonical named Flow component graph") |> Joi.default(%{}),
              output: Joi.any(description: "Declared output expression")
            },
            coerce: true
          )

  @type t :: unquote(Joi.type_spec(@schema))
  @type dependency_info :: %{
          needs: [String.t()],
          references: [String.t()],
          effective: [String.t()]
        }
  @type reference_site :: %{
          producer: String.t(),
          result_path: Ref.path(),
          consumer: String.t() | :output,
          field_path: Ref.path()
        }
  @type source_location :: %{optional(:file) => String.t(), optional(:line) => pos_integer()}
  @type source_map :: %{optional([term()]) => source_location()}

  @enforce_keys Joi.enforce_keys(@schema)
  defstruct Joi.struct_fields(@schema)

  @doc "Returns the stable canonical Flow value owned by a Flow module."
  @callback flow() :: t()

  @doc "Validates Flow input parameters without running Flow work."
  @callback validate_params(term()) :: {:ok, map()} | {:error, term()}

  @doc "Validates normal Flow output or an explicit output envelope."
  @callback validate_output(map() | Jido.Action.Output.t()) ::
              {:ok, map() | Jido.Action.Output.t()} | {:error, term()}

  defmacro __using__(opts_ast) do
    quote do
      use unquote(ModuleCompiler), unquote(opts_ast)
    end
  end

  @doc """
  Validates partial, portable input defaults for one Flow module.

  This function validates only supplied fields. It does not add schema
  defaults or require fields that each Flow call must supply. String field
  names resolve to the canonical keys from a field-based object schema.
  """
  @spec normalize_defaults(term(), module()) ::
          {:ok, map()} | {:error, Error.ValidationError.t()}
  def normalize_defaults(defaults, target), do: Defaults.normalize(defaults, target)

  @doc """
  Encodes partial Flow defaults as JSON data after schema validation.

  Atom map keys and atom values become strings. The result contains no module
  references and does not need a Catalog.
  """
  @spec encode_defaults(term(), module()) ::
          {:ok, map()} | {:error, Error.ValidationError.t()}
  def encode_defaults(defaults, target), do: Defaults.encode(defaults, target)

  @doc """
  Decodes JSON Flow defaults with the selected Flow input schema.

  String field names resolve to the canonical schema keys. Schema coercion
  restores supported atom values and other canonical values.
  """
  @spec decode_defaults(term(), module()) ::
          {:ok, map()} | {:error, Error.ValidationError.t()}
  def decode_defaults(defaults, target), do: Defaults.decode(defaults, target)

  @doc """
  Builds and validates one canonical Flow value from a data definition.

  Components use a `kind` of `:step`, `:subflow`, `:choice`, `:map`,
  `:parallel`, `:scope`, `:reduce`, `:iterate`, `:invoke`, `:handoff`, `:timer`, `:await`, or
  `:selection`. Action targets use `action` and `params`; Subflow targets use
  `flow` and `params`. Parallel uses an ordered `actions` list of named Action
  calls. Invoke uses module targets in `decision` and `expander`, with
  `params` for the decision. Handoff uses a `selector` module and `params`.
  Validation is inert.
  See the [data guide](flow-data.md) for component fields.
  """
  @spec new(map()) :: {:ok, t()} | {:error, Exception.t()}
  def new(attrs) do
    with {:ok, attrs} <- Definition.validate(attrs) do
      {:ok, struct!(__MODULE__, attrs)}
    end
  end

  @doc "Builds one canonical Flow value or raises its validation error."
  @spec new!(map()) :: t() | no_return()
  def new!(attrs) do
    case new(attrs) do
      {:ok, flow} -> flow
      {:error, error} when is_exception(error) -> raise error
    end
  end

  @doc """
  Builds the canonical one-step Flow for an Action module.

  Agent routes use this conversion when an author supplies an Action as
  convenience syntax. The returned Flow passes its complete input to the
  Action and returns that Action's result.
  """
  @spec from_action(module()) :: {:ok, t()} | {:error, Exception.t()}
  def from_action(action) when is_atom(action) and action not in [nil, true, false] do
    with {:ok, %Instruction{kind: :action} = instruction} <- resolve_action(action),
         :ok <- Instruction.validate_resolved(instruction),
         {:ok, name} <- one_step_name(action) do
      new(%{
        name: name,
        output_schema: Joi.any(),
        components: [%{kind: :step, name: "action", action: action, params: Ref.input([])}],
        output: Ref.result("action")
      })
    else
      {:ok, %Instruction{kind: kind}} ->
        {:error,
         Error.validation_error("one-step Flow requires an Action module", %{
           kind: kind,
           target: action
         })}

      {:callback_error, error} ->
        {:error, error}

      {:error, error} ->
        {:error,
         Error.validation_error("one-step Flow requires an Action module", %{
           target: action,
           reason: error
         })}
    end
  end

  def from_action(action) do
    {:error,
     Error.validation_error("one-step Flow requires an Action module", %{
       target: action
     })}
  end

  defp resolve_action(action) do
    Instruction.resolve(action)
  rescue
    error -> action_callback_error(action, error)
  end

  defp one_step_name(action) do
    raw = "one_step_#{action_name(action)}"

    if Config.validate_name(raw) == :ok do
      {:ok, raw}
    else
      digest = :crypto.hash(:sha256, raw) |> Base.encode16(case: :lower) |> binary_part(0, 16)
      {:ok, "one_step_" <> digest}
    end
  rescue
    error -> action_callback_error(action, error)
  end

  defp action_callback_error(_action, %module{} = error) when module in @jido_errors,
    do: {:callback_error, error}

  defp action_callback_error(action, error) do
    {:callback_error,
     Error.validation_error("one-step Flow requires an Action module", %{
       target: action,
       exception: error.__struct__,
       reason: Exception.message(error)
     })}
  end

  defp action_name(action) do
    with true <- function_exported?(action, :name, 0),
         name when is_binary(name) <- action.name(),
         true <- String.valid?(name) and String.trim(name) != "" do
      name
    else
      _ -> Atom.to_string(action)
    end
  end

  @doc "Builds the canonical one-step Flow for an Action module, or raises."
  @spec from_action!(module()) :: t() | no_return()
  def from_action!(action) do
    case from_action(action) do
      {:ok, flow} -> flow
      {:error, error} when is_exception(error) -> raise error
    end
  end

  @doc """
  Projects a Flow artifact as canonical inspection data.

  Components use dependency order, then component name. A Step appears as a
  `:call`, with its Action target and parameters in `:call`. Keep the authored
  `:step` record for editing and rebuild it with `new/1`. Use `Jido.Codec` for
  database storage.

  This function does not validate. It raises `ArgumentError` when the
  components are not a valid graph. Use `explain/1` for a result tuple.
  """
  @spec to_map(t()) :: map()
  def to_map(%__MODULE__{} = flow),
    do: projection(flow, Definition.to_definition(flow.components))

  defp projection(flow, components) do
    %{
      name: flow.name,
      description: flow.description,
      schema: flow.schema,
      output_schema: flow.output_schema,
      components: components,
      output: flow.output
    }
  end

  defp prepare(%__MODULE__{} = flow), do: Definition.prepare_canonical(Map.from_struct(flow))
  defp prepare(value), do: Definition.invalid_subject(value)

  @doc """
  Returns explicit, reference, and effective dependencies for each component.
  """
  @spec dependencies(t()) ::
          {:ok, %{String.t() => dependency_info()}}
          | {:error, Error.ValidationError.t()}
  def dependencies(flow) do
    with {:ok, _attrs, analysis} <- prepare(flow), do: {:ok, analysis.dependency_info}
  end

  @doc """
  Lists every use of a component result in one canonical Flow graph.

  `result_path` selects a value in the producer's result. `field_path`
  locates the reference inside the consumer's canonical component or, for
  `:output`, inside the Flow output. List and operand indexes start at zero.
  An empty path denotes the whole value.

  Components follow canonical dependency order. Within each consumer, sites
  are sorted by field path. Output sites come last. Repeated uses and all
  Choice options are included. Use `dependencies/1` for explicit `needs`.
  Inspect each Scope branch or nested Flow separately.
  """
  @spec references(t()) :: {:ok, [reference_site()]} | {:error, Error.ValidationError.t()}
  def references(flow) do
    with {:ok, attrs, analysis} <- prepare(flow), do: {:ok, Inspection.references(attrs.output, analysis.ordered)}
  end

  @doc """
  Returns the versioned canonical inspection data for a Flow.

  Lists built Reduce and Iterate bodies under `:bodies`, keyed by component name.
  Reports requirements for authored components and advisory reference checks
  based on available producer schemas. Dynamic targets can add requirements
  at runtime. Exec still checks the actual values and the selected host.
  """
  @spec explain(t()) :: {:ok, map()} | {:error, Error.ValidationError.t()}
  def explain(flow) do
    with {:ok, attrs, analysis} <- prepare(flow) do
      components = Enum.map(analysis.ordered, &Definition.component_to_definition/1)

      {:ok,
       attrs
       |> projection(components)
       |> Map.merge(%{
         version: 1,
         kind: :flow,
         dependencies: analysis.dependency_info,
         requirements: Inspection.requirements(analysis.ordered),
         advisories: Inspection.advisories(attrs.output, analysis.ordered),
         identity: Identity.for_flow(attrs, analysis.ordered)
       })
       |> explain_bodies(analysis.ordered)}
    end
  end

  defp explain_bodies(report, ordered) do
    bodies =
      for {name, %{call: %{kind: :flow, target: %__MODULE__{} = body}}} <- ordered, into: %{} do
        {:ok, child} = explain(body)
        {name, child}
      end

    if map_size(bodies) == 0, do: report, else: Map.put(report, :bodies, bodies)
  end

  @doc """
  Returns the deterministic SHA-256 and UUIDv8 identity for a Flow.
  """
  @spec semantic_identity(t()) ::
          {:ok, map()} | {:error, Error.ValidationError.t()}
  def semantic_identity(flow) do
    with {:ok, attrs, analysis} <- prepare(flow) do
      {:ok, Identity.for_flow(attrs, analysis.ordered)}
    end
  end

  @doc """
  Validates the exact canonical Flow structure.

  This function checks schemas, components, expressions, references,
  dependencies, and graph cycles. It applies the same checks to each Flow
  that a Scope, Reduce or Iterate contains. It is inert: it does not load or check Action
  targets. `Jido.Exec.compile/2` checks executable target contracts.

  In an error path, a component is identified by its name.
  """
  @spec validate(t()) :: {:ok, t()} | {:error, Exception.t()}
  def validate(flow) do
    with {:ok, attrs, _analysis} <- prepare(flow), do: {:ok, struct!(__MODULE__, attrs)}
  end
end

defimpl Runic.Identity.Projectable, for: Jido.Flow do
  def identity_document(flow) do
    %{
      kind: :jido_flow,
      version: 1,
      digest: Jido.Flow.Identity.semantic_digest(flow)
    }
  end
end
