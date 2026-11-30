defmodule Jido.Plugin.Context do
  @moduledoc """
  Phase-tagged context for one Plugin runtime callback.

  `:signal` contexts prepare one outbound Signal and include its `target`.
  `:directive` contexts dispatch one post-commit Directive. Both phases keep
  the admitted caller context transient and separate from Agent state.
  """

  @common_fields %{
    turn_id: Zoi.string(description: "Source Turn identifier"),
    agent_id: Zoi.string(description: "Owning Agent identifier"),
    source_signal: Zoi.struct(Jido.Signal, description: "Signal received by the Server", unrecognized_keys: :error),
    effective_signal: Zoi.struct(Jido.Signal, description: "Signal used for the Agent Turn", unrecognized_keys: :error),
    state_version: Zoi.integer(description: "Committed Agent state version") |> Zoi.min(0),
    plugin_state: Zoi.any(description: "Committed value from the Plugin-owned Agent field"),
    turn_context:
      Zoi.map(description: "Admitted transient Turn context", unrecognized_keys: :preserve) |> Zoi.default(%{}),
    jido: Zoi.atom(description: "Optional Jido instance") |> Zoi.optional(),
    partition: Zoi.any(description: "Optional Agent partition") |> Zoi.optional()
  }

  @signal_schema Zoi.struct(
                   __MODULE__,
                   Map.merge(@common_fields, %{
                     phase: Zoi.literal(:signal),
                     target: Zoi.any(description: "Outbound Signal target")
                   }),
                   coerce: true,
                   unrecognized_keys: :error
                 )

  @directive_schema Zoi.struct(
                      __MODULE__,
                      Map.put(@common_fields, :phase, Zoi.literal(:directive)),
                      coerce: true,
                      unrecognized_keys: :error
                    )

  @type phase :: :signal | :directive
  @type t :: %__MODULE__{
          phase: phase(),
          turn_id: String.t(),
          agent_id: String.t(),
          source_signal: Jido.Signal.t(),
          effective_signal: Jido.Signal.t(),
          state_version: non_neg_integer(),
          plugin_state: term(),
          turn_context: map(),
          target: term() | nil,
          jido: atom() | nil,
          partition: term() | nil
        }
  @type signal_t :: %__MODULE__{phase: :signal, target: term()}
  @type directive_t :: %__MODULE__{phase: :directive, target: nil}

  @enforce_keys [
    :phase,
    :turn_id,
    :agent_id,
    :source_signal,
    :effective_signal,
    :state_version,
    :plugin_state
  ]
  defstruct @enforce_keys ++ [turn_context: %{}, target: nil, jido: nil, partition: nil]

  @doc "Returns the schema for one Plugin callback phase."
  @spec schema(phase()) :: Zoi.schema()
  def schema(:signal), do: @signal_schema
  def schema(:directive), do: @directive_schema
end
