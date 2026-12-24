# credo:disable-for-this-file Credo.Check.Warning.SpecWithStruct
defmodule Jido.PublicAPI.ActionTest do
  use Plumbline.APICase, async: true

  public_api Jido.Action do
    @callback on_before_validate_params(params :: term()) :: {:error, term()} | {:ok, map()}
    @callback run(params :: map(), context :: map()) :: result()
    @callback validate_output(Jido.Action.Output.t() | map()) ::
                {:error, term()} | {:ok, Jido.Action.Output.t() | map()}
    @callback validate_params(params :: term()) :: {:error, term()} | {:ok, map()}
    @macro __using__: 1
    @optional_callbacks on_before_validate_params: 1
    @type effect_result() :: {:ok, Jido.Action.Output.t() | map(), effects()}
    @type effects() :: [term()]
    @type result() ::
            effect_result()
            | {:continue, map(), Jido.Instruction.t() | Jido.Instruction.target()}
            | {:error, term(), effects()}
            | {:error, term()}
            | {:handoff, map(), Jido.Instruction.target()}
            | {:ok, Jido.Action.Output.t() | map()}
    @type schema() :: Jido.Joi.schema()
  end

  public_api Jido.Action.Inline do
    @macro __using__: 1
    @spec compile!(Macro.t(), t(), Macro.Env.t()) :: compilation()
    @spec compile!(Macro.t(), t(), Macro.Env.t(), [compiler_option()]) :: compilation()
    @spec parse_bound!(Macro.t(), [action_option()], Macro.Env.t()) :: t()
    @spec parse_callback!(Macro.t() | nil, [action_option()], Macro.Env.t()) :: t()
    @spec setup!(Macro.Env.t()) :: :ok
    @spec target!(module(), path()) :: module()
    @struct body_ast: :required,
            clauses: :optional,
            context_ast: :required,
            mode: :required,
            options: :required,
            params_ast: :required,
            pattern_ast: :required
    @type action_option() ::
            {:context, Macro.t()}
            | {:description, Macro.t()}
            | {:do, Macro.t()}
            | {:name, Macro.t()}
            | {:output_schema, Macro.t()}
            | {:schema, Macro.t()}
    @type clause() :: {Macro.t(), Macro.t() | nil, Macro.t()}
    @type compilation() :: %{target_ast: Macro.t(), declaration_ast: Macro.t()}
    @type compiler_option() :: {:default_name, Macro.t()} | {:remove_imports, remove_imports()}
    @type mode() :: :bound | :callback
    @type path() :: [{atom(), String.t() | atom() | integer()}]
    @type remove_imports() :: [{module(), [{atom(), non_neg_integer()}]}]
    @type t() :: %Jido.Action.Inline{
            body_ast: Macro.t(),
            clauses: [clause()] | nil,
            context_ast: Macro.t() | nil,
            mode: mode(),
            options: keyword(Macro.t()),
            params_ast: Macro.t() | nil,
            pattern_ast: Macro.t() | nil
          }
  end

  public_api Jido.Action.Output do
    @function batch: 1
    @function opaque: 1
    @function preserve: 1
    @function raw: 1
    @function stream: 1
    @spec batch(list(), keyword()) :: t()
    @spec opaque(term(), keyword()) :: t()
    @spec preserve(term(), keyword()) :: t()
    @spec raw(term(), keyword()) :: t()
    @spec stream(Enumerable.t(), keyword()) :: t()
    @struct kind: :required, meta: :optional, value: :required
    @type kind() :: :batch | :opaque | :preserve | :raw | :stream
    @type t() :: %Jido.Action.Output{
            kind: :batch | :opaque | :preserve | :raw | :stream,
            meta: map(),
            value: any()
          }
  end
end
