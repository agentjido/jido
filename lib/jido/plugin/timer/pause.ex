defmodule Jido.Plugin.Timer.Pause do
  @moduledoc "Pauses one recurring interval without removing its definition."

  alias Jido.Plugin.Timer.CronRules

  @schema Zoi.struct(__MODULE__, %{job_id: Zoi.any(description: "Agent-local job id")},
            coerce: true,
            unrecognized_keys: :error
          )

  @typedoc "A recurring interval pause Directive."
  @type t :: unquote(Zoi.type_spec(@schema))
  @enforce_keys Zoi.Struct.enforce_keys(@schema)
  defstruct Zoi.Struct.struct_fields(@schema)

  @doc false
  def schema, do: @schema

  @doc "Validates one recurring interval pause."
  @spec validate(t()) :: {:ok, t()} | {:error, term()}
  def validate(%__MODULE__{} = directive) do
    with {:ok, directive} <- Jido.Agent.Directive.parse(@schema, Map.from_struct(directive)),
         :ok <- CronRules.to_error(CronRules.validate_job_id(directive.job_id)) do
      {:ok, directive}
    end
  end
end
