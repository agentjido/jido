defmodule Jido.BehaviorTree.Nodes.Failer do
  @moduledoc """
  A decorator node that always returns failure when its child completes.

  - If child returns `:success` or `:failure`, failer returns `:failure`
  - If child returns `:running`, failer returns `:running`
  - Errors are passed through unchanged

  ## Example

      failer = Failer.new(some_action)
      # Always fails even if some_action succeeds

  """

  use Jido.BehaviorTree.Nodes.Support,
    kind: :decorator,
    mode: :failer,
    child_doc: "The child node to wrap",
    new_doc: """
    Creates a new Failer node wrapping the given child.

    ## Examples

        iex> Failer.new(child_node)
        %Failer{child: child_node}

    """
end
