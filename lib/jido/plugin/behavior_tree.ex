defmodule Jido.Plugin.BehaviorTree do
  @moduledoc """
  Runs a Behavior Tree as part of a Jido Agent Turn.

  Use a `behavior_tree` block from `Jido.BehaviorTree.DSL` in the Agent body.
  For a shared tree, use `plugins: [{Jido.Plugin.BehaviorTree, %{tree: tree}}]`.
  The Plugin contributes the five `jido.bt.*` routes and stores the tree
  continuation, blackboard, status, and tick count in `state.behavior_tree`.
  Send one tick Signal for each traversal.
  """

  use Jido.Plugin, option_keys: [agent: [:tree, :blackboard, :reset_on_completion]]

  alias Jido.Agent.Schema
  alias Jido.BehaviorTree.{Blackboard, Tree}
  alias Jido.Error
  alias Jido.Plugin.BehaviorTree.{Command, StateUpdate}

  @routes [
    {"jido.bt.tick", :bt_tick},
    {"jido.bt.halt", :bt_halt},
    {"jido.bt.reset", :bt_reset},
    {"jido.bt.blackboard.put", :bt_blackboard_put},
    {"jido.bt.blackboard.merge", :bt_blackboard_merge}
  ]

  @config_keys [:tree, :blackboard, :reset_on_completion]
  @config_schema Zoi.object(
                   %{
                     tree: Zoi.struct(Tree, unrecognized_keys: :error),
                     blackboard: Zoi.map(unrecognized_keys: :preserve) |> Zoi.default(%{}),
                     reset_on_completion: Zoi.boolean() |> Zoi.default(false)
                   },
                   unrecognized_keys: :error
                 )

  @doc false
  @impl Jido.Agent.Extension
  def normalize(data) do
    with {:ok, config} <- Schema.fields(data, @config_keys, %{}),
         {:ok, config} <- Jido.Agent.Directive.parse(@config_schema, config),
         :ok <- Error.prefix_result_path(Tree.validate(config.tree), :tree),
         :ok <- Schema.plain_map(config.blackboard),
         :ok <- Schema.static(config) do
      {:ok, config}
    end
  end

  @doc false
  @impl Jido.Agent.Extension
  def derive_routes(_data) do
    Enum.map(@routes, fn {path, name} ->
      %{path: path, as: name, handler: %{kind: :action, target: Command}}
    end)
  end

  @doc false
  @impl true
  def prepare(%{signal: %{type: type}}, opts) when type in ["jido.bt.tick", "jido.bt.reset"] do
    {:ok, Map.new(opts)}
  end

  def prepare(_preparation, _opts), do: {:ok, nil}

  @doc false
  @impl true
  def state_spec(opts) do
    initial = %{
      tree: Keyword.fetch!(opts, :tree),
      blackboard: Blackboard.new(Keyword.fetch!(opts, :blackboard)),
      status: :idle,
      tick_count: 0
    }

    {:behavior_tree, StateUpdate.state_schema() |> Zoi.default(initial)}
  end

  @doc false
  @impl true
  def directives(_opts), do: [StateUpdate]

  @doc false
  @impl true
  def reduce(reduction, _opts) do
    case Enum.filter(reduction.directives, &is_struct(&1, StateUpdate)) do
      [] ->
        {:ok, reduction.plugin_state}

      [%StateUpdate{state: state}] ->
        {:ok, state}

      _updates ->
        Error.validation_result(:duplicate_tree_update, [], "A Turn can update the behavior tree once")
    end
  end

  @doc false
  @impl true
  def dispatch(_runtime, %StateUpdate{}, _context, _opts), do: :ok
end
