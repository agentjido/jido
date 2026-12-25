# credo:disable-for-this-file Credo.Check.Warning.SpecWithStruct
defmodule Jido.PublicAPI.FlowTest do
  use Plumbline.APICase, async: true

  public_api Jido.Flow do
    @callback flow() :: t()
    @callback validate_output(Jido.Action.Output.t() | map()) ::
                {:error, term()} | {:ok, Jido.Action.Output.t() | map()}
    @callback validate_params(term()) :: {:error, term()} | {:ok, map()}
    @spec decode_defaults(term(), module()) :: {:error, Jido.Error.ValidationError.t()} | {:ok, map()}
    @spec dependencies(t()) ::
            {:error, Jido.Error.ValidationError.t()}
            | {:ok, %{required(String.t()) => dependency_info()}}
    @spec encode_defaults(term(), module()) :: {:error, Jido.Error.ValidationError.t()} | {:ok, map()}
    @spec explain(t()) :: {:error, Jido.Error.ValidationError.t()} | {:ok, map()}
    @spec from_action!(module()) :: no_return() | t()
    @spec from_action(module()) :: {:error, Exception.t()} | {:ok, t()}
    @spec new!(map()) :: no_return() | t()
    @spec new(map()) :: {:error, Exception.t()} | {:ok, t()}
    @spec normalize_defaults(term(), module()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, map()}
    @spec references(t()) :: {:error, Jido.Error.ValidationError.t()} | {:ok, [reference_site()]}
    @spec semantic_identity(t()) :: {:error, Jido.Error.ValidationError.t()} | {:ok, map()}
    @spec to_map(t()) :: map()
    @spec validate(t()) :: {:error, Exception.t()} | {:ok, t()}
    @struct components: :optional,
            description: :optional,
            name: :required,
            output: :required,
            output_schema: :optional,
            schema: :optional
    @type dependency_info() :: %{
            needs: [String.t()],
            references: [String.t()],
            effective: [String.t()]
          }
    @type reference_site() :: %{
            producer: String.t(),
            result_path: Jido.Flow.Ref.path(),
            consumer: :output | String.t(),
            field_path: Jido.Flow.Ref.path()
          }
    @type source_location() :: %{optional(:file) => String.t(), optional(:line) => pos_integer()}
    @type source_map() :: %{optional([term()]) => source_location()}
    @type t() :: %Jido.Flow{
            components: map(),
            description: binary() | nil,
            name: binary(),
            output: any(),
            output_schema: any(),
            schema: any()
          }
  end

  public_api Jido.Flow.Builder do
    @function build!: 1
    @function build: 1
    @function map: 3
    @function new: 1
    @function reduce: 3
    @function step: 3
    @function subflow: 3
    @opaque t: 0
    @spec await(t(), name(), keyword()) :: t()
    @spec build!(t(), keyword()) :: Jido.Flow.t()
    @spec build(t(), keyword()) :: {:error, Exception.t()} | {:ok, Jido.Flow.t()}
    @spec choice(t(), name(), keyword()) :: t()
    @spec handoff(t(), name(), keyword()) :: t()
    @spec invoke(t(), name(), keyword()) :: t()
    @spec iterate(t(), name(), keyword()) :: t()
    @spec map(t(), name(), module(), keyword()) :: t()
    @spec new(String.t(), keyword()) :: t()
    @spec output(t(), term()) :: t()
    @spec parallel(t(), name(), keyword()) :: t()
    @spec reduce(t(), name(), Jido.Flow.t() | module(), keyword()) :: t()
    @spec scope(t(), name(), keyword()) :: t()
    @spec selection(t(), name(), keyword()) :: t()
    @spec step(t(), name(), module(), keyword()) :: t()
    @spec subflow(t(), name(), module(), keyword()) :: t()
    @spec timer(t(), name(), keyword()) :: t()
    @struct attrs: :required, last_over: :optional, nodes: :optional
    @type name() :: String.t() | atom()
  end

  public_api Jido.Flow.Extension do
    @macro __using__(keyword()) :: Macro.t()
  end

  public_api Jido.Flow.Inline do
    @macro __using__: 1
    @spec compile!(Macro.t(), Macro.t(), Macro.t(), Macro.Env.t()) :: compilation()
    @spec setup!(Macro.Env.t()) :: :ok
    @spec target!(module(), path()) :: module()
    @type compilation() :: %{target_ast: Macro.t(), declaration_ast: Macro.t()}
    @type path() :: [{atom(), path_value()}]
    @type path_value() :: String.t() | atom() | integer()
  end

  public_api Jido.Flow.Ref do
    @function accumulator: 0
    @function body_result: 0
    @function context: 0
    @function item: 0
    @function result: 1
    @function state: 0
    @spec accumulator(term()) :: t()
    @spec body_result(term()) :: t()
    @spec context(term()) :: t()
    @spec input(term()) :: t()
    @spec item(term()) :: t()
    @spec item_id() :: t()
    @spec item_index() :: t()
    @spec iteration_index() :: t()
    @spec result(String.t() | atom(), term()) :: t()
    @spec select(t(), term()) :: no_return() | t()
    @spec state(term()) :: t()
    @struct component: :optional, path: :optional, source: :required
    @type path() :: [String.t() | atom() | non_neg_integer()]
    @type scope() ::
            :any
            | :flow
            | :iterate_completion
            | :iterate_initial
            | :iterate_params
            | :iterate_update
            | :map_collection
            | :map_params
            | :reduce_collection
            | :reduce_initial
            | :reduce_params
    @type source() ::
            :accumulator
            | :body_result
            | :context
            | :input
            | :item
            | :item_id
            | :item_index
            | :iteration_index
            | :result
            | :state
    @type t() :: %Jido.Flow.Ref{
            component: binary() | nil,
            path: [any()],
            source:
              :accumulator
              | :body_result
              | :context
              | :input
              | :item
              | :item_id
              | :item_index
              | :iteration_index
              | :result
              | :state
          }
  end

  public_api Jido.Flow.Value do
    @spec validate_data(term()) :: :ok | {:error, Jido.Error.ValidationError.t()}
    @spec validate_object(term()) :: :ok | {:error, Jido.Error.ValidationError.t()}
    @type data() :: %{optional(key()) => data()} | [data()] | scalar()
    @type key() :: String.t() | atom() | non_neg_integer()
    @type object() :: %{optional(key()) => data()}
    @type scalar() :: String.t() | atom() | boolean() | nil | number()
    @type t() :: %{optional(key()) => t()} | Jido.Expr.t() | Jido.Flow.Ref.t() | [t()] | scalar()
  end
end
