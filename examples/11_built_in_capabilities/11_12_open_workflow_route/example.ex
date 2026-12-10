defmodule Jido.Examples.OpenWorkflow.Triage do
  @moduledoc "Routes a request Signal to an Open Workflow document."

  alias Jido.Joi

  defmodule Escalate do
    @moduledoc "Builds the escalation reply for the requested ticket."

    use Jido.Action,
      name: "open_workflow_escalate",
      schema: Joi.object(%{"id" => Joi.string()}),
      output_schema: Joi.object(%{"id" => Joi.string(), "queue" => Joi.string()})

    @impl Jido.Action
    def run(%{"id" => id}, _context), do: {:ok, %{"id" => id, "queue" => "urgent"}}
  end

  defmodule Workflow do
    @moduledoc "Routes an urgent ticket to the escalation Action."

    use Jido.Flow, name: "ticket-triage", extensions: [Jido.OpenWorkflow.Extension]

    flow do
      open_workflow_file("fixtures/triage.yaml", calls: %{"escalate" => Escalate})
    end
  end

  use Jido.Agent,
    name: "open_workflow_triage",
    plugins: [
      {Jido.Plugin.OpenWorkflow,
       %{workflow: Workflow, signal: "examples.ows.triage.requested", reply: "examples.ows.triage.completed"}}
    ]

  routes do
    signal_source "/examples/ows/triage"
  end
end
