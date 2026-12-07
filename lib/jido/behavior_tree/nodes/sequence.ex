defmodule Jido.BehaviorTree.Nodes.Sequence do
  @moduledoc """
  A composite node that executes children in sequence.

  The Sequence node executes each child in order. If all children succeed,
  the sequence succeeds. If any child fails, the sequence fails immediately.
  If a child returns running, the sequence returns running and will resume
  from that child on the next tick.

  ## Example

      sequence = Sequence.new([
        CheckCondition.new(),
        PerformAction.new(),
        LogResult.new()
      ])

  """

  use Jido.BehaviorTree.Nodes.Support,
    kind: :composite,
    mode: :sequence,
    children_doc: "List of child nodes to execute in order",
    new_doc: """
    Creates a new Sequence node with the given children.

    ## Examples

        iex> Sequence.new([node1, node2, node3])
        %Sequence{children: [node1, node2, node3], current_index: 0}

    """
end
