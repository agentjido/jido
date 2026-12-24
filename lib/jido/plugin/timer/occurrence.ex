defmodule Jido.Plugin.Timer.Occurrence do
  alias Jido.Joi

  @moduledoc """
  Identity for one logical recurring schedule occurrence.

  The ID covers the Jido instance, Agent ID and partition, job ID, explicit
  generation, and scheduled UTC instant. It excludes process, node, arrival
  time, and Signal ID. Repeating those coordinates produces the same ID.

  Signals carry flat CloudEvents context attributes. Read them with
  `from_signal/1`. Identity does not provide saved pending work,
  acknowledgement, or automatic redelivery.
  """
  alias Jido.Signal

  @attributes ["jidooccurrenceid", "jidoschedulegen", "jidoscheduledat"]
  @reserved @attributes
  @schema Joi.struct(
            __MODULE__,
            %{
              id: Joi.string() |> Joi.min(1),
              generation: Joi.integer() |> Joi.min(0) |> Joi.max(2_147_483_647),
              scheduled_at: Joi.string() |> Joi.refine({__MODULE__, :validate_utc, []})
            },
            coerce: true
          )
  @typedoc "Validated identity metadata for one recurring schedule occurrence."
  @type t :: unquote(Joi.type_spec(@schema))
  @enforce_keys Joi.enforce_keys(@schema)
  defstruct Joi.struct_fields(@schema)

  @doc "Returns the occurrence metadata schema."
  @spec schema() :: Joi.schema()
  def schema, do: @schema

  @doc false
  @spec validate_utc(String.t(), term()) :: :ok | {:error, String.t()}
  def validate_utc(value, _opts) do
    case DateTime.from_iso8601(value) do
      {:ok, _datetime, 0} -> :ok
      _ -> {:error, "scheduled_at must be a UTC timestamp"}
    end
  end

  @doc false
  @spec validate_template(Signal.t()) :: :ok | {:error, :reserved_occurrence_metadata}
  def validate_template(signal) do
    if Enum.any?(@reserved, &(Signal.get_context(signal, &1) != nil)),
      do: {:error, :reserved_occurrence_metadata},
      else: :ok
  end

  @doc false
  @spec attach(Signal.t(), term(), term(), non_neg_integer(), DateTime.t()) ::
          {:ok, Signal.t()} | {:error, String.t()}
  def attach(signal, scope, job_id, generation, %DateTime{} = scheduled_at) do
    instant = DateTime.to_unix(scheduled_at, :microsecond)
    coordinates = {:jido_schedule_occurrence, 1, scope, job_id, generation, instant}
    bytes = :erlang.term_to_binary(coordinates, [:deterministic, {:minor_version, 2}])
    id = "occ_" <> Base.url_encode64(:crypto.hash(:sha256, bytes), padding: false)
    utc = instant |> DateTime.from_unix!(:microsecond) |> DateTime.to_iso8601()

    with {:ok, signal} <- Signal.put_context(signal, "jidooccurrenceid", id),
         {:ok, signal} <- Signal.put_context(signal, "jidoschedulegen", generation) do
      Signal.put_context(signal, "jidoscheduledat", utc)
    end
  end

  @doc "Reads validated occurrence metadata from a Signal."
  @spec from_signal(Signal.t()) :: {:ok, t()} | {:error, term()}
  def from_signal(%Signal{} = signal) do
    case Enum.map(@attributes, &Signal.get_context(signal, &1)) do
      [nil, nil, nil] ->
        {:error, :not_found}

      [id, generation, scheduled_at] ->
        Joi.parse(@schema, %{id: id, generation: generation, scheduled_at: scheduled_at})
    end
  end
end
