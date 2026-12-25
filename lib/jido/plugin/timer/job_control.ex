defmodule Jido.Plugin.Timer.JobControl do
  @moduledoc false

  alias Jido.Joi
  alias Jido.Plugin.Timer.CronRules

  defmacro __using__(opts) do
    typedoc = Keyword.fetch!(opts, :typedoc)
    validate_doc = Keyword.fetch!(opts, :validate_doc)

    header_ast =
      quote do
        @schema Jido.Joi.struct(
                  __MODULE__,
                  %{job_id: Jido.Joi.any(description: "Agent-local job id")},
                  coerce: true
                )

        @typedoc unquote(typedoc)
      end

    struct_ast =
      quote unquote: false do
        @type t :: unquote(Jido.Joi.type_spec(@schema))
        @enforce_keys Jido.Joi.enforce_keys(@schema)
        defstruct Jido.Joi.struct_fields(@schema)

        @doc false
        @spec schema() :: Jido.Joi.schema()
        def schema, do: @schema
      end

    validate_ast =
      quote do
        @doc unquote(validate_doc)
        @spec validate(t()) :: {:ok, t()} | {:error, term()}
        def validate(%__MODULE__{} = directive) do
          Jido.Plugin.Timer.JobControl.validate(@schema, directive)
        end
      end

    quote do
      unquote(header_ast)
      unquote(struct_ast)
      unquote(validate_ast)
    end
  end

  @spec validate(Joi.schema(), struct()) :: {:ok, struct()} | {:error, term()}
  def validate(schema, %_{} = directive) do
    with {:ok, %_{job_id: job_id} = validated} <- Jido.Agent.Directive.parse(schema, Map.from_struct(directive)),
         :ok <- CronRules.to_error(CronRules.validate_job_id(job_id)) do
      {:ok, validated}
    end
  end
end
