# credo:disable-for-this-file Credo.Check.Warning.SpecWithStruct
defmodule Jido.PublicAPI.InstructionTest do
  use Plumbline.APICase, async: true

  public_api Jido.Instruction do
    @function bind: 3
    @function resolve: 1
    @function resolve: 2
    @function template: 2
    @spec bind(template_t() | term(), params(), map(), map()) :: {:error, Exception.t()} | {:ok, t()}
    @spec new!(keyword() | map()) :: no_return() | t()
    @spec new(keyword() | map()) :: {:error, Exception.t()} | {:ok, t()}
    @spec resolve(t() | target() | term(), keyword() | map() | nil, keyword() | map() | nil) ::
            {:error, Exception.t()} | {:ok, t()}
    @spec template(kind(), module(), metadata()) :: template_t()
    @spec validate(t() | target() | term()) :: :ok | {:error, Exception.t()}
    @struct context: :optional,
            kind: :optional,
            metadata: :optional,
            params: :optional,
            target: :optional
    @type context() :: map()
    @type kind() :: :action | :flow
    @type metadata() :: map()
    @type params() :: term()
    @type t() :: %Jido.Instruction{
            context: map(),
            kind: :action | :flow | nil,
            metadata: map(),
            params: any(),
            target: any() | nil
          }
    @type target() :: module() | struct()
    @type template_t() :: %Jido.Instruction{
            context: map(),
            kind: kind(),
            metadata: metadata(),
            params: map(),
            target: module()
          }
  end
end
