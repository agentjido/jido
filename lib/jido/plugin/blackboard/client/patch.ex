defmodule Jido.Plugin.Blackboard.Client.Patch do
  @moduledoc """
  Requests a conditional board patch after the owning Agent commits.

  Set `:revision` to the token from the snapshot used for the decision.
  Set `:request_id` to a caller-chosen identifier for the result Signal.
  """

  use Jido.Agent.Directive

  alias Jido.{Blackboard, Error}

  @schema Zoi.struct(
            __MODULE__,
            %{
              request_id: Zoi.string() |> Zoi.min(1),
              revision: Zoi.string() |> Zoi.min(1),
              put: Zoi.map(unrecognized_keys: :preserve) |> Zoi.default(%{}),
              delete: Zoi.list(Zoi.string()) |> Zoi.default([])
            },
            coerce: true,
            unrecognized_keys: :error
          )

  @enforce_keys Zoi.Struct.enforce_keys(@schema)
  defstruct Zoi.Struct.struct_fields(@schema)

  @doc "Returns the Directive schema."
  @spec schema() :: Zoi.schema()
  def schema, do: @schema

  @impl true
  def validate(%__MODULE__{} = patch) do
    with {:ok, patch} <- super(patch),
         :ok <- Blackboard.validate_changes(patch.put, patch.delete) do
      {:ok, patch}
    else
      {:error, :invalid_request} ->
        Error.validation_result(:invalid_directive, [], "Blackboard patch contains invalid changes", %{})

      {:error, _reason} = error ->
        error
    end
  end

  def validate(other), do: super(other)
end
