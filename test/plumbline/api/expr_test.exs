# credo:disable-for-this-file Credo.Check.Warning.SpecWithStruct
defmodule Jido.PublicAPI.ExprTest do
  use Plumbline.APICase, async: true

  public_api Jido.Expr do
    @function evaluate: 1
    @function evaluate_value: 1
    @function normalize: 1
    @function parse!: 1
    @function parse: 1
    @function parse_value: 1
    @function reduce: 3
    @function validate: 1
    @macro expr(Macro.t()) :: Macro.t()
    @spec evaluate(t(), evaluate_options()) :: {:error, term()} | {:ok, term()}
    @spec evaluate_value(term(), evaluate_options()) :: {:error, term()} | {:ok, term()}
    @spec new!(atom(), [term()]) :: t()
    @spec new(atom(), [term()]) :: {:error, Jido.Expr.Error.t()} | {:ok, t()}
    @spec normalize(term(), normalize_options()) :: {:error, term()} | {:ok, term()}
    @spec operations() :: [{atom(), pos_integer()}]
    @spec parse!(Macro.t(), parse_options()) :: t()
    @spec parse(Macro.t(), parse_options()) :: {:error, term()} | {:ok, t()}
    @spec parse_value(Macro.t(), parse_options()) :: {:error, term()} | {:ok, term()}
    @spec reduce(term(), accumulator, reducer(accumulator), [limit_option()]) ::
            {:error, term()} | {:ok, accumulator}
          when accumulator: term()
    @spec validate(t(), validate_options()) :: :ok | {:error, term()}
    @type evaluate_option() ::
            limit_option() | {:resolve, (term() -> term()) | (term(), path() -> term())}
    @type evaluate_options() :: [evaluate_option()]
    @type limit_option() ::
            {:max_binary_bytes, pos_integer()}
            | {:max_depth, pos_integer()}
            | {:max_integer_bits, pos_integer()}
            | {:max_nodes, pos_integer()}
    @type normalize_option() ::
            limit_option()
            | {:normalize_leaf, (term() -> term()) | (term(), path() -> term())}
            | {:validate_leaf, (term() -> term()) | (term(), path() -> term())}
    @type normalize_options() :: [normalize_option()]
    @type parse_option() :: limit_option() | {:leaf_parser, (Macro.t() -> term())}
    @type parse_options() :: [parse_option()]
    @type path() :: [String.t() | atom() | integer()]
    @type reduce_result(accumulator) :: {:cont, accumulator} | {:error, term()} | {:halt, accumulator}
    @type reducer(accumulator) ::
            (term(), accumulator -> reduce_result(accumulator))
            | (term(), path(), accumulator -> reduce_result(accumulator))
    @type t() :: Jido.Expr.Operation.t()
    @type validate_option() ::
            limit_option() | {:validate_leaf, (term() -> term()) | (term(), path() -> term())}
    @type validate_options() :: [validate_option()]
  end

  public_api Jido.Expr.Error do
    @struct __exception__: :optional,
            details: :optional,
            operator: :optional,
            path: :optional,
            reason: :optional
    @type t() :: %Jido.Expr.Error{
            __exception__: term(),
            details: map(),
            operator: atom() | nil,
            path: list(),
            reason: atom()
          }
  end

  public_api Jido.Expr.Operation do
    @struct operands: :required, operator: :required
    @type t() :: %Jido.Expr.Operation{operands: [term()], operator: atom()}
  end
end
