# credo:disable-for-this-file Credo.Check.Warning.SpecWithStruct
defmodule Jido.PublicAPI.TelemetryTest do
  use Plumbline.APICase, async: true

  public_api Jido.Telemetry do
    @spec metrics() :: [Telemetry.Metrics.t()]
    @spec open_telemetry?() :: boolean()
    @type event_name() :: [atom(), ...]
    @type measurements() :: %{optional(atom()) => integer()}
    @type metadata() :: %{required(atom()) => term()}
  end

  public_api Jido.Telemetry.AI do
    @function attach: 2
    @function attach_open_telemetry: 0
    @spec attach(term(), :telemetry.handler_function(), term()) :: :ok | {:error, :already_exists}
    @spec attach_open_telemetry(keyword()) ::
            :ok | {:error, :correlation_store_unavailable | :open_telemetry_setup_failed}
    @spec child_spec(keyword()) :: Supervisor.child_spec()
    @spec events() :: [event_name()]
    @spec metrics() :: [Telemetry.Metrics.t()]
    @spec model_events() :: [event_name()]
    @spec open_telemetry?() :: boolean()
    @type event_name() :: [atom(), ...]
  end

  public_api Jido.Telemetry.AgentServer do
    @spec event_names() :: [[atom()]]
    @spec point_metrics() :: [{[atom()], [atom()]}]
    @spec span_metrics() :: [{[atom()], [atom()], [atom()]}]
  end

  public_api Jido.Telemetry.Exec do
    @spec event_names() :: [[atom()]]
    @type kind() :: :action | :flow
  end

  public_api Jido.Telemetry.Signal do
    @function execute: 2
    @spec execute(event_name(), map(), map()) :: :ok
    @spec execute(event_name(), map(), map(), Jido.Signal.t()) :: :ok
    @type event_name() :: [atom()]
  end
end
