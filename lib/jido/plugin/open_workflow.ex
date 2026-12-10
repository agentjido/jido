defmodule Jido.Plugin.OpenWorkflow do
  @moduledoc """
  Adds an exact Signal route to an Open Workflow Flow module.

  Configure `:workflow` with the Flow module and `:signal` with the request
  Signal type. The route runs through the normal Agent Turn. A successful
  object result becomes the data for the reply Signal. The default reply
  type is the request type with `.completed` appended.
  """

  use Jido.Plugin, id: "jido.open_workflow"

  alias Jido.{Error, Instruction}

  @impl Jido.Agent.Extension
  def normalize(%{workflow: workflow, signal: signal} = config)
      when is_atom(workflow) and is_binary(signal) do
    case {Instruction.target_kind(workflow), Map.keys(config) -- [:workflow, :signal, :reply, :as]} do
      {{:ok, :flow}, []} ->
        if String.contains?(signal, "*") do
          invalid_config()
        else
          {:ok, config |> Map.put_new(:reply, signal <> ".completed") |> Map.put_new(:as, nil)}
        end

      _ ->
        invalid_config()
    end
  end

  def normalize(_config), do: invalid_config()

  @impl Jido.Agent.Extension
  def derive_routes(%{workflow: workflow, signal: signal, reply: reply, as: as}) do
    [
      %{
        path: signal,
        as: as,
        handler: %{kind: :flow, target: workflow},
        state: :unchanged,
        reply: %{type: reply, from: %{source: :output, path: []}}
      }
    ]
  end

  defp invalid_config do
    {:error, Error.validation_error("Open Workflow plugin requires a Flow module and exact request Signal type")}
  end
end
