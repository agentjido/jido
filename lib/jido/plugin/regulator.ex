defmodule Jido.Plugin.Regulator do
  @moduledoc """
  Runs a control pack after each committed Timer tick. Select
  `plugins: [Jido.Plugin.Regulator]` and declare one `regulate` block
  or pack. This installs the static Timer. The Agent owns the
  latest reports in `Jido.AgentServer.snapshot(pid).agent.state.regulator`.

  Pass the allow list and transient services at startup only.

      Jido.start_agent(MyJido, MyApp.Watcher,
        id: "repo",
        plugin_runtime_options: [
          {Jido.Plugin.Regulator, allow: [branch_protection: GitHub.SetBranchProtection]}
        ]
      )

  Use `:context` in the same options for host services. Only trusted hosts
  should start Agents. A Signal can request a check but cannot supply
  targets, parameters, results, services, or write authority.
  """
  alias Jido.Agent.Schema
  alias Jido.AgentServer
  alias Jido.Joi
  alias Jido.Plugin.Regulator.{Command, Update}
  alias Jido.Plugin.Timer
  alias Jido.Regulator.{DSL, Evaluation}
  alias Jido.Signal

  @section %Spark.Dsl.Section{name: :__regulation__, schema: [definition: [type: :any]]}
  use Jido.Plugin,
    sections: [@section],
    imports: [Jido.Regulator.DSL.Macros],
    id: "jido.regulator",
    option_keys: [agent: [:controls, :mode, :every], agent_server: [:controls, :mode, :allow, :context]]

  @tick "jido.regulator.tick"
  @report "jido.regulator.report"
  @source "/jido/regulator"

  @control_state Joi.object(%{
                   last: Joi.map() |> Joi.nullable(),
                   last_attempt: Joi.enum([:repaired, :conflict, :failed, :unverified]) |> Joi.nullable(),
                   attempts: Joi.integer() |> Joi.min(0),
                   repairs: Joi.integer() |> Joi.min(0),
                   paused: Joi.boolean(),
                   recent: Joi.list(Joi.integer()) |> Joi.max(3)
                 })
  @state Joi.object(%{
           ticks: Joi.integer() |> Joi.min(0),
           pending: Joi.boolean(),
           controls: Joi.map(Joi.atom(), @control_state)
         })

  @doc false
  def timer(interval), do: %{interval: interval, signal_type: @tick, source: @source}

  @impl Jido.Agent.Extension
  def lower(dsl, config) do
    case Spark.Dsl.Extension.get_opt(dsl, [:__regulation__], :definition) do
      nil -> {:ok, config}
      pack when config == %{} -> {:ok, pack}
      _ -> Schema.authoring_error("Declare one regulator configuration")
    end
  end

  @impl Jido.Agent.Extension
  defdelegate normalize(data), to: DSL

  @impl Jido.Agent.Extension
  def verify(config, definition) do
    if config.every && Enum.any?(definition.plugins, &(&1.provider == Timer and &1.data == timer(config.every))) do
      DSL.verify(config)
    else
      Schema.authoring_error("Regulator requires the matching Timer declaration")
    end
  end

  @impl Jido.Agent.Extension
  def derive_routes(_config) do
    for path <- [@tick, @report] do
      %{path: path, handler: %{kind: :action, target: Command}, state: :unchanged}
    end
  end

  @impl true
  def state_spec(opts) do
    controls = Map.new(opts[:controls], &{&1.name, Evaluation.initial()})
    {:regulator, Joi.default(@state, %{ticks: 0, pending: false, controls: controls})}
  end

  @impl true
  def validate_options(opts), do: Evaluation.validate_options(opts[:controls], opts)

  # Only the server handle and one completed batch cross the two Turns.
  # No target runs on this process or in the admission callback.
  @impl true
  def child_spec(init) do
    Supervisor.child_spec({Agent, fn -> {init.agent_server, nil} end}, id: __MODULE__)
  end

  @impl true
  def admit(runtime, %{signal: %{type: type} = signal, plugin_state: state}, _opts) when type in [@tick, @report] do
    completed = Agent.get(runtime, &elem(&1, 1))

    case completed do
      {tick, results, finished} ->
        cond do
          type == @tick and stale?(signal, finished) -> {:ok, :skip}
          state.pending and tick == state.ticks -> {:ok, results}
          true -> {:ok, nil}
        end

      nil ->
        {:ok, nil}
    end
  end

  def admit(_runtime, _admission, _opts), do: {:ok, nil}

  defp stale?(signal, finished) do
    with {:ok, occurrence} <- Timer.Occurrence.from_signal(signal),
         {:ok, scheduled, _} <- DateTime.from_iso8601(occurrence.scheduled_at) do
      # A clock correction can put the previous completion in the future.
      DateTime.compare(finished, DateTime.utc_now()) != :gt and DateTime.compare(scheduled, finished) != :gt
    else
      _ -> false
    end
  end

  @impl true
  def directives(_opts), do: [Update]

  @impl true
  def reduce(%{plugin_state: state, signal: signal, directives: directives}, _opts) do
    case Enum.filter(directives, &is_struct(&1, Update)) do
      [] ->
        {:ok, state}

      [%Update{completed: completed}] when signal.type == @tick ->
        controls = completed || previous(state)
        {:ok, %{ticks: state.ticks + 1, controls: controls, pending: true}}

      [%Update{completed: completed}] when signal.type == @report and is_map(completed) ->
        {:ok, %{state | controls: completed, pending: false}}

      [%Update{completed: nil}] when signal.type == @report ->
        {:ok, state}

      _ ->
        {:error, :invalid_regulator_update}
    end
  end

  # A restart or a lost effect may hide a write. Observe until a fresh
  # compliant reading makes the next regression eligible again.
  defp previous(%{pending: true, controls: controls}) do
    Map.new(controls, fn {name, value} ->
      {name, %{value | paused: true, last: %{status: :unverified}}}
    end)
  end

  defp previous(%{controls: controls}), do: controls

  @impl true
  def dispatch(runtime, %Update{}, %{effective_signal: %{type: @tick}, plugin_state: state} = context, opts) do
    results = Evaluation.run(Map.new(opts), state.controls, opts, context.effect_deadline)
    finished = DateTime.utc_now()
    server = Agent.get_and_update(runtime, fn {server, _} -> {server, {server, {state.ticks, results, finished}}} end)
    AgentServer.cast(server, Signal.new!(@report, %{}, source: @source))
  end

  def dispatch(_runtime, %Update{}, _context, _opts), do: :ok
end
