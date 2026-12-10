defmodule Jido.Examples.OpenWorkflow.Batch do
  @moduledoc "Imports a batch workflow and runs it as a Jido Flow value."

  alias Jido.{Exec, OpenWorkflow}

  @workflow Path.join(__DIR__, "fixtures/batch.yaml")
  @external_resource @workflow

  def compile do
    OpenWorkflow.from_yaml(File.read!(@workflow))
  end

  def run(records) do
    with {:ok, flow} <- compile() do
      Exec.run(flow, %{"records" => records})
    end
  end
end
