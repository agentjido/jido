defmodule Jido.Examples.DirectiveAgent.Record do
  @moduledoc false

  @schema Zoi.struct(
            __MODULE__,
            %{
              label: Zoi.string() |> Zoi.min(1),
              fail?: Zoi.boolean() |> Zoi.default(false)
            },
            coerce: true,
            unrecognized_keys: :error
          )

  @type t :: unquote(Zoi.type_spec(@schema))
  @enforce_keys Zoi.Struct.enforce_keys(@schema)
  defstruct Zoi.Struct.struct_fields(@schema)

  def schema, do: @schema

  def validate(%__MODULE__{} = directive) do
    case Zoi.parse(@schema, Map.from_struct(directive)) do
      {:ok, validated} -> {:ok, validated}
      {:error, errors} -> {:error, Jido.Error.validation_error("invalid record", details: errors)}
    end
  end
end

defmodule Jido.Examples.DirectiveAgent.Effects do
  @moduledoc "A real Plugin runtime that records post-commit dispatch observations."

  use Jido.Plugin

  @impl true
  def directives(_opts), do: [Jido.Examples.DirectiveAgent.Record]

  @impl true
  def dispatch(runtime, directive, context, _opts),
    do: GenServer.call(runtime, {:record, directive, context})

  @impl true
  def child_spec(init),
    do: Supervisor.child_spec({Jido.Examples.DirectiveAgent.EffectRuntime, init}, id: __MODULE__)

  @doc "Returns the application-owned Registry child for this Plugin runtime."
  def registry_child_spec(instance) do
    Supervisor.child_spec(
      {Registry, keys: :unique, name: registry(instance)},
      id: {__MODULE__, instance}
    )
  end

  def runtime(jido, id) do
    case Registry.lookup(registry(jido), {__MODULE__, id}) do
      [{pid, _}] -> pid
      [] -> nil
    end
  end

  def records(jido, id), do: GenServer.call(runtime(jido, id), :records)

  @doc false
  def registry(instance), do: Module.concat(instance, DirectiveEffectRuntimeRegistry)
end

defmodule Jido.Examples.DirectiveAgent.EffectRuntime do
  @moduledoc false

  use GenServer

  def start_link(init) do
    name =
      {:via, Registry,
       {Jido.Examples.DirectiveAgent.Effects.registry(init.jido), {Jido.Examples.DirectiveAgent.Effects, init.agent_id}}}

    GenServer.start_link(__MODULE__, init, name: name)
  end

  @impl true
  def init(init), do: {:ok, %{server: init.agent_server, records: []}}

  @impl true
  def handle_call(:records, _from, state), do: {:reply, state.records, state}

  def handle_call({:record, directive, context}, _from, state) do
    # Read through the same public API an external capability can use.
    record = %{
      label: directive.label,
      snapshot: Jido.AgentServer.snapshot(state.server),
      context: context
    }

    result =
      if directive.fail?,
        do: {:error, Jido.Error.execution_error("record dispatch failed")},
        else: :ok

    {:reply, result, %{state | records: state.records ++ [record]}}
  end
end
