# credo:disable-for-this-file Credo.Check.Warning.SpecWithStruct
defmodule Jido.PublicAPI.StatechartTest do
  use Plumbline.APICase, async: true

  public_api Jido.Statechart do
    @function initialize: 1
    @function initialize: 2
    @macro __using__: 1
    @macro sigil_SCXML: 2
    @spec compile!(String.t()) :: chart()
    @spec compile(term()) :: {:error, Jido.Statechart.Error.InvalidChart.t()} | {:ok, chart()}
    @spec initialize(Jido.AgentServer.server(), map(), keyword()) ::
            {:error, term()} | {:ok, Jido.AgentServer.TurnResult.t()}
    @spec session(Jido.AgentServer.server()) :: map() | nil
    @spec spawn(atom(), chart() | module(), keyword()) :: DynamicSupervisor.on_start_child()
    @type chart() :: map()
  end

  public_api Jido.Statechart.BasicHTTP do
    @function receive_post: 2
    @spec receive_post(Jido.AgentServer.server(), binary(), String.t()) :: :ok | {:error, term()}
  end

  public_api Jido.Statechart.Error do
  end

  public_api Jido.Statechart.Error.InvalidChart do
    @function exception: 0
    @spec exception(opts :: Keyword.t()) :: %Jido.Statechart.Error.InvalidChart{
            __exception__: term(),
            bread_crumbs: term(),
            class: term(),
            path: term(),
            reason: term(),
            splode: term(),
            stacktrace: term(),
            vars: term()
          }
    @struct __exception__: :optional,
            bread_crumbs: :optional,
            class: :optional,
            path: :optional,
            reason: :optional,
            splode: :optional,
            stacktrace: :optional,
            vars: :optional
    @type t() :: %Jido.Statechart.Error.InvalidChart{
            __exception__: term(),
            bread_crumbs: term(),
            class: term(),
            path: term(),
            reason: String.t(),
            splode: term(),
            stacktrace: term(),
            vars: term()
          }
  end
end
