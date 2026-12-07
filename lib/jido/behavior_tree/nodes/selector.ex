defmodule Jido.BehaviorTree.Nodes.Selector do
  @moduledoc """
  A composite node that selects the first successful child.

  The Selector node executes each child in order until one succeeds.
  If any child succeeds, the selector succeeds immediately.
  If all children fail, the selector fails.
  If a child returns running, the selector returns running and will resume
  from that child on the next tick.

  Also known as a "fallback" or "priority" node.

  ## Example

      selector = Selector.new([
        TryOption1.new(),
        TryOption2.new(),
        FallbackOption.new()
      ])

  """

  use Jido.BehaviorTree.Nodes.Support,
    kind: :composite,
    mode: :selector,
    children_doc: "List of child nodes to try in order",
    new_doc: """
    Creates a new Selector node with the given children.

    ## Examples

        iex> Selector.new([node1, node2, node3])
        %Selector{children: [node1, node2, node3], current_index: 0}

    """
end
