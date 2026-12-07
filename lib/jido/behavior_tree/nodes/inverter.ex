defmodule Jido.BehaviorTree.Nodes.Inverter do
  @moduledoc """
  A decorator node that inverts the result of its child.

  The Inverter node wraps a single child node and inverts the final status:
  - If the child succeeds, the inverter fails
  - If the child fails, the inverter succeeds
  - Running and error statuses are passed through unchanged

  ## Example

      inverter = Inverter.new(CheckEnemyNearby.new())
      # Returns :success when CheckEnemyNearby returns :failure
      # Returns :failure when CheckEnemyNearby returns :success

  """

  use Jido.BehaviorTree.Nodes.Support,
    kind: :decorator,
    mode: :inverter,
    child_doc: "The child node to invert",
    new_doc: """
    Creates a new Inverter node wrapping the given child.

    ## Examples

        iex> Inverter.new(child_node)
        %Inverter{child: child_node}

    """
end
