defmodule Jido.Persistence.ContinuationStore.Native do
  @moduledoc false

  alias Jido.Instance.Mesh.Gateway
  alias Jido.Persistence.{Config, ContinuationStore, Ecto, Store}
  alias Jido.Persistence.ContinuationStore.{NativeBatch, Replay}
  alias Jido.Persistence.Ecto.ExecutionRow, as: Row

  @enforce_keys [:config, :id, :cursor]
  defstruct [:config, :id, :cursor, :metadata, :access]

  @type cursor :: %{optional(:run_id | :revision | :write_token) => term()}
  @type t :: %__MODULE__{
          config: Config.t(),
          id: ContinuationStore.execution_id(),
          cursor: cursor() | nil,
          metadata: map() | nil,
          access: :read | :write | nil
        }

  @spec open(Config.t(), ContinuationStore.execution_id(), :read | :write) :: {:ok, t()} | {:error, term()}
  def open(config, id, access) do
    with {:ok, row} <- read(config, id, :root),
         {:ok, metadata} <- Row.metadata(config, id, row) do
      {:ok, %__MODULE__{config: pin(config, row), id: id, cursor: cursor(row), metadata: metadata, access: access}}
    end
  end

  # The runtime table is read on each fact and append. Keep large Signals and
  # prepared contexts out of the hot path once admission has validated them.
  @spec compact(t()) :: t()
  def compact(scope), do: %{scope | metadata: nil}

  @spec same_run(t(), t()) :: :ok | {:error, :execution_owner_replaced}
  def same_run(%{config: config, cursor: %{run_id: run}}, %{config: config, cursor: %{run_id: run}}), do: :ok
  def same_run(%{cursor: nil}, %{cursor: nil}), do: :ok
  def same_run(_, _), do: {:error, :execution_owner_replaced}

  @spec register(Config.t(), ContinuationStore.execution_id()) :: {:ok, t()} | {:error, term()}
  def register(config, id) do
    case open(config, id, :write) do
      {:error, :not_found} -> {:ok, %__MODULE__{config: config, id: id, cursor: nil, access: :write}}
      result -> result
    end
  end

  @spec insert(Config.t(), ContinuationStore.execution_id(), map()) :: {:ok, t()} | {:error, term()}
  def insert(config, id, metadata) do
    with {:ok, row} <- Row.root(config, id, metadata),
         :ok <- write(config, id, {:insert, row}) do
      case config.store do
        {Gateway, _} -> open(config, id, :write)
        _ -> {:ok, %__MODULE__{config: config, id: id, cursor: cursor(row), metadata: metadata, access: :write}}
      end
    end
  end

  @spec prepare(t(), map()) :: {:ok, t()} | {:error, term()}
  def prepare(%{cursor: nil} = scope, metadata) do
    case insert(scope.config, scope.id, metadata) do
      {:error, :conflict} ->
        with {:ok, existing} <- open(scope.config, scope.id, :write), do: prepare(existing, metadata)

      result ->
        result
    end
  end

  def prepare(%{metadata: nil} = scope, metadata) do
    with {:ok, current} <- open(scope.config, scope.id, :write),
         :ok <- same_run(scope, current),
         do: prepare(current, metadata)
  end

  def prepare(%{metadata: metadata} = scope, metadata), do: {:ok, scope}
  def prepare(_, _), do: {:error, :execution_prepare_conflict}

  defp pin(%{store: {Gateway, opts}} = config, %{epoch: epoch}),
    do: %{config | store: {Gateway, Keyword.put(opts, :epoch, epoch)}}

  defp pin(config, _), do: config

  defp cursor(row), do: Map.take(row, [:run_id, :revision, :write_token])

  @spec read_fact(t(), term()) :: {:ok, term()} | {:error, term()}
  def read_fact(%{cursor: nil}, _), do: {:error, :invalid_execution_checkpoint}

  def read_fact(%{metadata: nil} = scope, {:jido_durable, 1, :execution}) do
    with {:ok, current} <- open(scope.config, scope.id, :read),
         :ok <- same_run(scope, current),
         do: {:ok, current.metadata}
  end

  def read_fact(scope, {:jido_durable, 1, :execution}), do: {:ok, scope.metadata}

  def read_fact(scope, hash) do
    with {:ok, row} <- read(scope.config, scope.id, {:fact, scope.cursor.run_id, scope.cursor.revision, Row.key(hash)}),
         do: Row.value(scope.config, row)
  end

  @spec tool(t(), term(), binary(), (-> {map(), list()})) :: {:ok, {map(), list()}} | {:error, term()}
  def tool(scope, slot, signature, execute) do
    case receipt(scope, slot, signature) do
      {:error, :not_found} -> save_receipt(scope, slot, signature, execute.())
      other -> other
    end
  end

  defp save_receipt(scope, slot, signature, result) do
    with {:ok, row} <- Row.tool(scope.config, slot, signature, result) do
      case write(scope.config, scope.id, {:save_receipt, scope.cursor.run_id, row}) do
        :ok -> {:ok, result}
        {:error, :conflict} -> receipt(scope, slot, signature)
        error -> error
      end
    end
  end

  defp receipt(scope, slot, signature) do
    with {:ok, row} <- read(scope.config, scope.id, {:receipt, scope.cursor.run_id, Row.key(slot)}),
         do: Row.tool_result(scope.config, slot, signature, row)
  end

  @spec delete(t()) :: :ok | {:error, term()}
  def delete(%{cursor: nil}), do: {:error, :invalid_execution_checkpoint}
  def delete(scope), do: write(scope.config, scope.id, {:delete, scope.cursor})

  @spec collect(Config.t(), ContinuationStore.execution_id()) :: :ok | {:error, term()}
  def collect(config, id) do
    case read(config, id, :root) do
      {:ok, row} -> write(pin(config, row), id, {:delete, cursor(row)})
      {:error, :not_found} -> :ok
      error -> error
    end
  end

  # The public read is fixed to the validated root. At the end of a write,
  # independently reload the published head of this same run.
  @spec read_workflow(t()) :: {:ok, Runic.Workflow.t()} | {:error, term()}
  def read_workflow(%{access: :read} = scope), do: workflow(scope)

  def read_workflow(scope) do
    with {:ok, current} <- open(scope.config, scope.id, :read),
         true <- current.cursor.run_id == scope.cursor.run_id do
      workflow(current)
    else
      false -> {:error, :conflict}
      error -> error
    end
  end

  defp workflow(scope) do
    with {:ok, view} <- view(scope), do: {:ok, view.workflow}
  end

  @spec view(t()) :: {:ok, NativeBatch.view()} | {:error, term()}
  def view(scope) do
    with {:ok, events, digests} <- snapshot(scope),
         {:ok, workflow} <- Replay.workflow(events, scope.id, scope),
         do: {:ok, %{workflow: workflow, digests: digests}}
  end

  @spec stream(t()) :: {:ok, list()} | {:error, term()}
  def stream(scope) do
    with {:ok, events, _} <- snapshot(scope), do: {:ok, events}
  end

  defp snapshot(%{cursor: nil}), do: {:error, :invalid_execution_checkpoint}
  defp snapshot(%{cursor: %{revision: 0}}), do: {:error, :not_found}

  defp snapshot(scope) do
    request = {:snapshot, scope.cursor.run_id, scope.cursor.revision}

    with {:ok, rows} <- read(scope.config, scope.id, request),
         {:ok, events, digests} <- NativeBatch.restore(scope, rows),
         {:ok, events} <- Replay.reference_join_values(events),
         do: {:ok, events, digests}
  end

  @spec append(t(), list(), [{term(), term()}], :worker | :host | {:host, NativeBatch.view()}) ::
          {:ok, t()} | {:error, term()}
  def append(%{cursor: nil}, _, _, _), do: {:error, :invalid_execution_checkpoint}
  def append(scope, [], _, _), do: {:ok, scope}

  def append(scope, events, staged, source) do
    with {:ok, view} <- previous(scope, source),
         token = Row.token(),
         {:ok, request, next} <- NativeBatch.build(scope, view, events, staged, token),
         :ok <- commit(scope, request) do
      cursor = %{scope.cursor | write_token: token, revision: scope.cursor.revision + 1}
      if source == :worker, do: Process.put(__MODULE__, {cursor, next})
      {:ok, %{scope | cursor: cursor}}
    end
  end

  defp previous(scope, :worker) do
    case Process.get(__MODULE__) do
      {cursor, view} when cursor == scope.cursor -> {:ok, view}
      nil -> previous(scope, :host)
      _ -> {:error, :conflict}
    end
  end

  defp previous(_, {:host, view}), do: {:ok, view}
  defp previous(%{cursor: %{revision: 0}}, :host), do: {:ok, NativeBatch.empty()}
  defp previous(scope, :host), do: view(scope)

  # On a lost commit reply, accept only this exact batch, at its original
  # position and with this writer's token. Never run an Action to retry SQL.
  defp commit(scope, {:append, _, _, batch, _, _} = request) do
    case write(scope.config, scope.id, request) do
      {:error, {:indeterminate, _}} = error ->
        check = {:confirm, batch.run_id, batch.revision, batch.write_token, batch.digest}

        case read(scope.config, scope.id, check) do
          {:ok, _} -> :ok
          _ -> error
        end

      result ->
        result
    end
  end

  defp read(%{store: {adapter, _}} = config, id, request) do
    Store.observed_read(:load, :get, adapter, fn -> perform(config, id, :read, request) end)
  end

  defp write(%{store: {adapter, _}} = config, id, request) do
    Store.conditional_write(adapter, fn -> perform(config, id, :write, request) end)
  end

  defp perform(%{store: {Ecto, opts}}, id, operation, request),
    do: Ecto.execution(opts, Row.key(id), operation, request)

  defp perform(%{store: {Gateway, opts}}, id, operation, request),
    do: Jido.Instance.Mesh.request(opts[:authority], {:execution, id, opts[:epoch], operation, request})
end
