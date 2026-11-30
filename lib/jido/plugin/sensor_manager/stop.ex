defmodule Jido.Plugin.SensorManager.Stop do
  @moduledoc "Removes one desired sensor process."

  alias Jido.Plugin.SensorManager.Start

  @schema Zoi.struct(
            __MODULE__,
            %{tag: Zoi.any(description: "Stable sensor tag")},
            coerce: true,
            unrecognized_keys: :error
          )

  @typedoc "A Directive that removes one managed sensor."
  @type t :: unquote(Zoi.type_spec(@schema))
  @enforce_keys Zoi.Struct.enforce_keys(@schema)
  defstruct Zoi.Struct.struct_fields(@schema)

  @doc false
  @spec schema() :: Zoi.schema()
  def schema, do: @schema

  @doc "Validates one desired sensor removal."
  @spec validate(t()) :: {:ok, t()} | {:error, term()}
  def validate(%__MODULE__{} = directive) do
    with {:ok, directive} <- Jido.Agent.Directive.parse(@schema, Map.from_struct(directive)),
         :ok <- Start.validate_tag(directive.tag) do
      {:ok, directive}
    end
  end
end
