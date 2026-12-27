defmodule Jido.Plugin.Input do
  @moduledoc """
  Package-owned input for one Agent Turn.

  The pure Agent Plugin facet owns `prepared`. The live Agent Server Plugin
  facet owns `runtime`. Jido keeps the two values separate so that live
  admission cannot replace pure preparation.

  Durable Turns retain portable inputs for recovery. A Plugin can supply a
  `revalidate` token at admission to keep its runtime value out of storage.
  Recovery repeats admission and requires the same token.
  """

  defstruct prepared: nil, runtime: nil, revalidate: nil

  @type t :: %__MODULE__{prepared: term(), runtime: term(), revalidate: term()}

  @doc false
  @spec checkpoint(map()) :: map()
  def checkpoint(inputs) do
    Map.new(inputs, fn
      {module, %{revalidate: token} = input} when not is_nil(token) -> {module, %{input | runtime: nil}}
      entry -> entry
    end)
  end

  @doc false
  @spec put_prepared(t(), term()) :: t()
  def put_prepared(%__MODULE__{} = input, value), do: %{input | prepared: value}

  @doc false
  @spec put_runtime(t(), term()) :: t()
  def put_runtime(%__MODULE__{} = input, value), do: %{input | runtime: value}
end
