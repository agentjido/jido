defmodule Jido.Examples.Collaboration.NestedOrganization.Worker do
  use Jido.Agent, name: "example_nested_organization_worker"

  state do
    schema Zoi.object(%{completed: Zoi.integer() |> Zoi.default(0)}, unrecognized_keys: :preserve)
  end

  routes do
    signal_source "/examples/collaboration/nested-worker"

    route "examples.organization.work", as: :work do
      action input,
        schema: Zoi.object(%{fail: Zoi.boolean()}, unrecognized_keys: :preserve),
        context: context do
        if input.fail do
          {:error, Jido.Error.execution_error("injected worker failure")}
        else
          {:ok, %{completed: context.agent_state.completed + 1}}
        end
      end
    end
  end
end

defmodule Jido.Examples.Collaboration.NestedOrganization.Team do
  use Jido.Agent, name: "example_nested_organization_team"

  topology do
    agent :workers, Jido.Examples.Collaboration.NestedOrganization.Worker do
      count 2
    end
  end
end

defmodule Jido.Examples.Collaboration.NestedOrganization.Department do
  use Jido.Agent, name: "example_nested_organization_department"

  topology do
    agent :teams, Jido.Examples.Collaboration.NestedOrganization.Team do
      count 2
    end
  end
end

defmodule Jido.Examples.Collaboration.NestedOrganization.Company do
  use Jido.Agent, name: "example_nested_organization_company"

  topology do
    agent :departments, Jido.Examples.Collaboration.NestedOrganization.Department do
      count 2
    end
  end

  @doc "Removes one department subtree from the current company activation."
  def remove_department(server, slot, opts \\ []) do
    Jido.AgentServer.remove_topology_member(server, :departments, slot, opts)
  end
end
