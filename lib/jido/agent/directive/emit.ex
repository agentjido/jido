defmodule Jido.Agent.Directive.Emit do
  alias Jido.Joi
  @moduledoc "Dispatches one Signal after the Agent state commit."

  @schema Joi.struct(
            __MODULE__,
            %{
              signal: Joi.any(description: "Signal to dispatch"),
              dispatch: Joi.any(description: "Optional Signal dispatch configuration") |> Joi.optional()
            },
            coerce: true
          )

  @type t :: unquote(Joi.type_spec(@schema))
  @enforce_keys Joi.enforce_keys(@schema)
  defstruct Joi.struct_fields(@schema)

  @doc false
  @spec schema() :: Joi.schema()
  def schema, do: @schema
end
