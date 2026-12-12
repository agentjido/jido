defmodule Jido.Test.Perf.Flow.Meter do
  @moduledoc false
  @behaviour Jido.Persistence.Store

  alias Jido.Persistence.ETS

  # One isolated VM, one sample at a time. The caller owns both tables.
  # Pre-create the private fixture's ordered set as allowed by the ETS adapter.
  @records :"#{__MODULE__}_records"

  def open do
    :ets.new(@records, [:named_table, :public, :ordered_set, read_concurrency: true])
    :ets.new(__MODULE__, [:named_table, :public])
    reset_io()
  end

  def initial_records, do: :ets.tab2list(@records)

  def stored_bytes do
    :ets.foldl(fn {_, value}, total -> total + byte_size(value) end, 0, @records)
  end

  def reset(records) do
    :ets.delete_all_objects(@records)
    :ets.insert(@records, records)
    :ets.delete_all_objects(__MODULE__)
    reset_io()
  end

  def reset_io, do: :ets.insert(__MODULE__, {:io, 0, 0, 0, 0})

  def close do
    :ets.delete(@records)
    :ets.delete(__MODULE__)
  end

  def io_counts do
    [{:io, read, writes, written, index}] = :ets.lookup(__MODULE__, :io)
    %{read_bytes: read, writes: writes, written_bytes: written, fact_index_bytes: index}
  end

  def growth_limit, do: 1.1

  # Use the measured costs before rounding exponents for display.
  def growth_violations(cases, sizes) do
    rows = Map.new(cases, &{&1.id, &1})

    for mode <- ["exec", "durable"],
        shape <- ["chain", "wide"],
        [a, b] <- Enum.chunk_every(sizes, 2, 1, :discard),
        from = "#{mode}/#{shape}/#{a}",
        to = "#{mode}/#{shape}/#{b}",
        exceeds_limit?(rows[from], rows[to], b / a) do
      %{from: from, to: to}
    end
  end

  defp exceeds_limit?(%{median: %{system_reductions: x}}, %{median: %{system_reductions: y}}, ratio)
       when x > 0 and y > 0,
       do: y / x > :math.pow(ratio, growth_limit())

  defp exceeds_limit?(_missing, _other, _ratio), do: true

  def mark(key), do: :ets.insert(__MODULE__, {key, 1, stamp()})

  @impl true
  defdelegate validate_options(opts), to: ETS
  @impl true
  defdelegate delete(key, opts), to: ETS

  @impl true
  def get(key, opts) do
    with {:ok, bytes} <- ETS.get(key, opts) do
      :ets.update_counter(__MODULE__, :io, {2, byte_size(bytes)})
      {:ok, bytes}
    end
  end

  @impl true
  def compare_and_swap(key, expected, bytes, opts) do
    with :ok <- ETS.compare_and_swap(key, expected, bytes, opts) do
      size = byte_size(bytes)
      index = if String.ends_with?(key, ":facts:index"), do: size, else: 0
      :ets.update_counter(__MODULE__, :io, [{3, 1}, {4, size}, {5, index}])
      :ok
    end
  end

  # Each authored Action has a unique index. Preserve its first entry and
  # count repeats, including those in a restored prefix.
  def enter(index) do
    :ets.update_counter(__MODULE__, index, {2, 1}, {index, 0, stamp()})
  end

  defp stamp do
    {System.monotonic_time(:microsecond), elem(:erlang.statistics(:reductions), 0),
     :ets.lookup_element(__MODULE__, :io, 4)}
  end

  def check_entries!(indices) do
    Enum.each(indices, fn index ->
      case :ets.lookup(__MODULE__, index) do
        [{^index, 1, _}] -> :ok
        _ -> raise "missing or repeated Action #{index}"
      end
    end)
  end

  def windows(size) do
    width = div(size, 4)
    {before_us, before_work, _} = window(:start, 1)
    {early_us, early_work, early_bytes} = window(1, 1 + width)
    {late_us, late_work, late_bytes} = window(size - width, size)
    {after_us, after_work, _} = window(size, :stop)

    %{
      intervals: width,
      before_first_us: before_us,
      before_first_reductions: before_work,
      from_last_us: after_us,
      from_last_reductions: after_work,
      early_us: early_us,
      late_us: late_us,
      early_reductions: early_work,
      late_reductions: late_work,
      early_written_bytes: early_bytes,
      late_written_bytes: late_bytes
    }
  end

  defp window(start, finish) do
    {t0, r0, b0} = :ets.lookup_element(__MODULE__, start, 3)
    {t1, r1, b1} = :ets.lookup_element(__MODULE__, finish, 3)
    {t1 - t0, r1 - r0, b1 - b0}
  end
end
