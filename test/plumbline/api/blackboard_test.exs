# credo:disable-for-this-file Credo.Check.Warning.SpecWithStruct
defmodule Jido.PublicAPI.BlackboardTest do
  use Plumbline.APICase, async: true

  public_api Jido.Blackboard do
    @function patch: 4
    @function patch: 5
    @function read: 2
    @spec delete(atom(), Jido.Agent.Address.t(), String.t()) ::
            :ok | {:error, :not_found | :running | error()}
    @spec patch(target(), String.t(), String.t(), map(), [String.t()], timeout_ms()) ::
            {:error, error()} | {:ok, snapshot()}
    @spec read(target(), String.t(), timeout_ms()) :: {:error, error()} | {:ok, snapshot()}
    @type error() :: :conflict | :indeterminate | :invalid_request | :timeout | :unavailable
    @type snapshot() :: %{values: %{optional(String.t()) => term()}, revision: String.t()}
    @type target() :: atom() | {node(), atom()}
    @type timeout_ms() :: 1..4_294_967_295
  end
end
