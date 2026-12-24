defmodule Jido.PublicAPI.JoiTest do
  use Plumbline.APICase, async: true

  public_api Jido.Joi do
    @function any: 0
    @function any: 1
    @function array: 0
    @function array: 1
    @function array: 2
    @function atom: 0
    @function atom: 1
    @function boolean: 0
    @function boolean: 1
    @function codec: 3
    @function default: 2
    @function default: 3
    @function discriminated_union: 2
    @function discriminated_union: 3
    @function enum: 1
    @function enum: 2
    @function extend: 2
    @function float: 0
    @function float: 1
    @function from!: 2
    @function from: 2
    @function function: 0
    @function function: 1
    @function integer: 0
    @function integer: 1
    @function intersection: 1
    @function intersection: 2
    @function keyword: 1
    @function lazy: 1
    @function lazy: 2
    @function list: 0
    @function list: 1
    @function list: 2
    @function literal: 1
    @function literal: 2
    @function map_set: 0
    @function map_set: 1
    @function map_set: 2
    @function max: 2
    @function max: 3
    @function min: 2
    @function min: 3
    @function module: 0
    @function module: 1
    @function nullable: 1
    @function nullable: 2
    @function number: 0
    @function number: 1
    @function object: 1
    @function optional: 1
    @function parse!: 2
    @function parse: 2
    @function pid: 0
    @function pid: 1
    @function prettify_errors: 1
    @function refine: 2
    @function required: 1
    @function string: 0
    @function string: 1
    @function string_boolean: 0
    @function string_boolean: 1
    @function struct: 1
    @function struct: 2
    @function transform: 2
    @function tuple: 1
    @function tuple: 2
    @function type_spec: 1
    @function type_spec: 2
    @function union: 1
    @function union: 2
    @spec canonicalize(term()) :: term()
    @spec changed_value?(error()) :: boolean()
    @spec enforce_keys(schema()) :: [atom()]
    @spec error_code(error()) :: atom()
    @spec error_message(error()) :: String.t()
    @spec error_path(error()) :: [term()]
    @spec extend(schema(), map() | schema(), options()) :: schema()
    @spec from!(module(), term(), keyword()) :: schema()
    @spec from(module(), term(), keyword()) :: {:error, term()} | {:ok, schema()}
    @spec initialize(schema(), input()) :: result()
    @spec keyword(keyword() | schema(), options()) :: schema()
    @spec map() :: schema()
    @spec map(map() | options()) :: schema()
    @spec map(map() | schema(), options() | schema()) :: schema()
    @spec map(schema(), schema(), options()) :: schema()
    @spec object(map(), options()) :: schema()
    @spec parse!(schema(), input(), options()) :: term()
    @spec parse(schema(), input(), options()) :: result()
    @spec struct(module(), map() | nil | options(), options()) :: schema()
    @spec struct_fields(schema()) :: [atom() | {atom(), term()}]
    @spec to_json_schema(schema()) :: map()
    @spec validate(schema(), input()) :: :ok | {:error, [error()]}
    @spec validate_static(term()) :: :ok | {:error, String.t()}
    @spec validate_stored_schema(schema()) :: :ok | {:error, String.t()}
    @type error() :: Zoi.Error.t()
    @type input() :: Zoi.input()
    @type options() :: Zoi.options()
    @type result() :: Zoi.result()
    @type schema() :: Zoi.schema()
  end

  public_api Jido.Joi.Adapter do
    @callback schema(source :: term(), opts :: keyword()) :: {:error, term()} | {:ok, Zoi.schema()}
  end

  public_api Jido.Joi.GuardedStruct do
  end

  public_api Jido.Joi.ParseError do
    @struct __exception__: :optional, errors: :optional
  end
end
