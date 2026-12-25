# credo:disable-for-this-file Credo.Check.Warning.SpecWithStruct
defmodule Jido.PublicAPI.TraceTest do
  use Plumbline.APICase, async: true

  public_api Jido.Trace do
    @function child: 1
    @function from_traceparent: 1
    @function new: 0
    @spec child(t(), keyword()) :: t()
    @spec from_traceparent(String.t(), String.t() | nil) ::
            {:error, :invalid_traceparent} | {:ok, t()}
    @spec metadata(t()) :: map()
    @spec new(keyword()) :: t()
    @spec schema() :: Jido.Joi.schema()
    @spec telemetry_context(t()) :: map()
    @spec to_traceparent(t()) :: String.t()
    @spec valid?(String.t() | t() | term()) :: boolean()
    @spec with_causation(t(), String.t() | nil) :: t()
    @struct causation_id: :optional,
            parent_span_id: :optional,
            span_id: :required,
            trace_flags: :required,
            trace_id: :required,
            tracestate: :optional
    @type t() :: %Jido.Trace{
            causation_id: binary() | nil | nil,
            parent_span_id: binary() | nil | nil,
            span_id: binary(),
            trace_flags: binary(),
            trace_id: binary(),
            tracestate: binary() | nil | nil
          }
  end

  public_api Jido.Trace.Context do
  end
end
