defmodule Jido.Durable.Inspection do
  @moduledoc """
  A read-only view of a stored direct Flow execution.

  The revision counts storage commits within this execution. It is independent
  of the number of Actions. The state describes saved work, even if a worker
  is active. Use `Jido.Durable.status/2` to check live activity.

  Confirmed paths identify root components with a saved output. An open wait
  has no output. Composite components expose only their outer boundary.
  The paths are sorted by name and do not give a timeline or prove an external
  effect. Inputs record acceptance. Resolutions identify the winning option
  by wait ID. A timer resolution has a nil input ID.

  This projection omits values, match data and context. Treat identifiers
  and component names as operational data. Times are UTC Unix milliseconds.
  """

  alias Jido.Durable.{Execution, Ref, Status}
  alias Jido.Persistence.ContinuationStore
  alias Runic.Workflow

  @type wait :: %{
          id: String.t(),
          path: [String.t()],
          opened_at: non_neg_integer(),
          options: [%{name: String.t(), event: String.t() | nil, deadline: non_neg_integer() | nil}]
        }
  @type input :: %{id: String.t(), wait_id: String.t(), accepted_at: non_neg_integer()}
  @type resolution :: %{
          wait_id: String.t(),
          path: [String.t()],
          selected: String.t(),
          resolved_at: non_neg_integer(),
          input_id: String.t() | nil
        }

  @type t :: %{
          required(:ref) => Ref.t(),
          required(:revision) => non_neg_integer(),
          required(:fingerprint) => String.t(),
          required(:compatibility) => :compatible | :execution_definition_changed,
          optional(:state) => Status.state(),
          optional(:confirmed_paths) => [[String.t()]],
          optional(:waits) => [wait()],
          optional(:next_wake_at) => non_neg_integer() | nil,
          optional(:inputs) => [input()],
          optional(:resolutions) => [resolution()]
        }

  @doc false
  @spec read(ContinuationStore.profile(), Execution.t()) :: {:ok, t()} | {:error, term()}
  def read(profile, execution) do
    with {:ok, mode, compatibility} <- check(execution),
         id = Ref.execution_id(execution.ref),
         {:ok, revision, workflow} <- ContinuationStore.read_checkpoint(profile, id, mode) do
      head = %{ref: execution.ref, revision: revision, fingerprint: execution.fingerprint, compatibility: compatibility}
      {:ok, project(head, workflow)}
    end
  end

  defp check(execution) do
    case Execution.validate(execution) do
      :ok -> {:ok, :workflow, :compatible}
      {:error, :execution_definition_changed} -> {:ok, :metadata, :execution_definition_changed}
      {:error, _} -> {:error, :invalid_execution_checkpoint}
    end
  end

  defp project(head, nil), do: head

  defp project(head, workflow) do
    status = Status.new(head.ref, workflow)
    records = for %Workflow.Fact{meta: %{jido_wait_record: true}, value: record} <- Workflow.facts(workflow), do: record

    Map.merge(head, %{
      state: status.state,
      next_wake_at: status.next_wake_at,
      confirmed_paths: confirmed_paths(workflow),
      waits: Enum.map(status.waits, &wait/1),
      inputs: inputs(records),
      resolutions: resolutions(records)
    })
  end

  # Cold facts can remain references. Their ancestry identifies the producer
  # without fetching its payload. Wait requests are state records, not outputs.
  defp confirmed_paths(workflow) do
    paths =
      for %{ancestry: {producer, _}, meta: meta} <- Workflow.productions(workflow),
          not match?(%{jido_wait_record: true}, meta),
          %{id: {:flow, _, _}, node_path: path} <- [Map.get(workflow.graph.vertices, producer)],
          do: path

    Enum.sort(Enum.uniq(paths))
  end

  defp wait(w) do
    options = Enum.map(w.options, &Map.take(&1, [:name, :event, :deadline]))
    %{id: w.id, path: w.path, opened_at: w.opened_at, options: options}
  end

  defp inputs(records) do
    for %{type: :jido_wait_input, input: input, accepted_at: at} <- Enum.sort_by(records, &Map.get(&1, :order)),
        do: %{id: input.id, wait_id: input.wait_id, accepted_at: at}
  end

  defp resolutions(records) do
    choices =
      for %{type: :jido_wait_resolution} = r <- records,
          do: %{
            wait_id: r.wait_id,
            path: r.path,
            selected: r.selected,
            resolved_at: r.accepted_at,
            input_id: r.input_id
          }

    Enum.sort_by(choices, &{&1.resolved_at, &1.wait_id})
  end
end
