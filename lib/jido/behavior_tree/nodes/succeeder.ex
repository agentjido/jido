defmodule Jido.BehaviorTree.Nodes.Succeeder do
  @moduledoc """
  A decorator node that always returns success when its child completes.

  - If child returns `:success` or `:failure`, succeeder returns `:success`
  - If child returns `:running`, succeeder returns `:running`
  - Errors are passed through unchanged

  ## Example

      succeeder = Succeeder.new(risky_action)
      # Always succeeds even if risky_action fails

  """

  use Jido.BehaviorTree.Nodes.Support,
    kind: :decorator,
    mode: :succeeder,
    child_doc: "The child node to wrap",
    new_doc: """
    Creates a new Succeeder node wrapping the given child.

    ## Examples

        iex> Succeeder.new(child_node)
        %Succeeder{child: child_node}

    """
end
