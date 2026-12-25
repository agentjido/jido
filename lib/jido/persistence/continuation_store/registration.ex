defmodule Jido.Persistence.ContinuationStore.Registration do
  @moduledoc false

  alias Jido.Instance.RuntimeStore
  alias Jido.Persistence.ContinuationStore

  @typep id :: ContinuationStore.execution_id()

  # Keep the original RuntimeStore key and lock identity across code upgrades.
  @spec fetch(atom(), id()) :: {:ok, {pid(), map()}} | :error | {:error, :not_running | :timeout}
  def fetch(jido, id), do: RuntimeStore.fetch(jido, ContinuationStore, id)

  @spec put(atom(), id(), pid(), map()) :: :ok | {:error, term()}
  def put(jido, id, owner, entry), do: RuntimeStore.put(jido, ContinuationStore, id, {owner, entry})

  @spec release(atom(), id(), pid()) :: :ok | {:error, :not_running | :timeout}
  def release(jido, id, owner), do: RuntimeStore.delete_owned(jido, ContinuationStore, id, owner)

  @spec replace(atom(), id(), pid(), map(), map()) :: :ok | {:error, term()}
  def replace(jido, id, owner, current, next),
    do: RuntimeStore.compare_and_swap_owned(jido, ContinuationStore, id, owner, current, next)

  @spec live(atom(), id()) :: {:ok, pid(), map()} | {:error, :execution_owner_lost | :execution_store_unavailable}
  def live(jido, id) do
    case fetch(jido, id) do
      {:ok, {owner, entry}} ->
        if Process.alive?(owner), do: {:ok, owner, entry}, else: {:error, :execution_owner_lost}

      _ ->
        {:error, :execution_store_unavailable}
    end
  end

  @spec update(atom(), id(), pid(), (map() -> map())) :: :ok | {:error, term()}
  def update(jido, id, owner, fun) do
    case live(jido, id) do
      {:ok, ^owner, current} ->
        case fun.(current) do
          next when next == current -> :ok
          next -> replace_or_retry(jido, id, owner, current, next, fun)
        end

      {:ok, _replaced, _entry} ->
        {:error, :execution_owner_replaced}

      error ->
        error
    end
  end

  defp replace_or_retry(jido, id, owner, current, next, fun) do
    case replace(jido, id, owner, current, next) do
      {:error, :conflict} -> update(jido, id, owner, fun)
      result -> result
    end
  end

  @spec collect_unowned(atom(), id(), (-> result)) :: result | :aborted | {:error, term()} when result: term()
  def collect_unowned(jido, id, collect) do
    with_lock(
      jido,
      id,
      fn ->
        case fetch(jido, id) do
          :error ->
            collect.()

          {:ok, {owner, _entry}} ->
            collect_if_dead(jido, id, owner, collect)

          error ->
            error
        end
      end,
      0
    )
  end

  defp collect_if_dead(jido, id, owner, collect) do
    if Process.alive?(owner) do
      {:error, :execution_owner_replaced}
    else
      with :ok <- release(jido, id, owner),
           do: collect.()
    end
  end

  # A collector must finish before another owner can register the same execution.
  @spec with_lock(atom(), id(), (-> result), non_neg_integer() | :infinity) :: result | :aborted when result: term()
  def with_lock(jido, id, fun, retries \\ :infinity),
    do: :global.trans({{ContinuationStore, jido, id}, self()}, fun, [node()], retries)
end
