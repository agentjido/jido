defmodule Jido.Plugin.Timer.Schedule do
  @moduledoc "Sends one delayed Signal to the Agent."

  @schema Zoi.struct(
            __MODULE__,
            %{
              delay_ms: Zoi.integer(description: "Delay in milliseconds") |> Zoi.min(0),
              signal: Zoi.struct(Jido.Signal, description: "Signal to send", unrecognized_keys: :error)
            },
            coerce: true,
            unrecognized_keys: :error
          )

  @typedoc "A delayed Signal Directive."
  @type t :: unquote(Zoi.type_spec(@schema))
  @enforce_keys Zoi.Struct.enforce_keys(@schema)
  defstruct Zoi.Struct.struct_fields(@schema)

  @doc false
  def schema, do: @schema

  @doc "Validates one delayed Signal request."
  @spec validate(t()) :: {:ok, t()} | {:error, term()}
  def validate(%__MODULE__{} = directive),
    do: Jido.Agent.Directive.parse(@schema, Map.from_struct(directive))
end
