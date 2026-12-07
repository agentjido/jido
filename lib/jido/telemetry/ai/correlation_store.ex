defmodule Jido.Telemetry.AI.CorrelationStore do
  @moduledoc false

  use GenServer

  alias Jido.Telemetry.{AI, OpenTelemetry}

  @table :jido_ai_telemetry_correlations
  @closing_table :jido_ai_telemetry_correlations_closing
  @default_ttl_ms :timer.hours(1)
  @default_sweep_interval_ms :timer.minutes(1)
  @cleanup_event [:jido, :ai, :telemetry, :correlation, :cleanup]

  @type cleanup_callback :: {module(), atom()}
  @type put_option :: {:on_expire, cleanup_callback()}

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @spec put(term(), term(), [put_option()]) :: :ok
  def put(key, value, opts \\ []) do
    true = :ets.insert(@table, entry(key, value, opts))
    :ok
  rescue
    ArgumentError -> :ok
  end

  @spec put_new(term(), term(), [put_option()]) :: boolean()
  def put_new(key, value, opts \\ []) do
    :ets.insert_new(@table, entry(key, value, opts))
  rescue
    ArgumentError -> false
  end

  @spec get(term()) :: term() | nil
  def get(key) do
    case :ets.lookup(@table, key) do
      [{^key, _generation, value, _inserted_at_ms, _on_expire}] -> value
      [] -> nil
    end
  rescue
    ArgumentError -> nil
  end

  @spec take(term()) :: term() | nil
  def take(key) do
    case :ets.take(@table, key) do
      [{^key, _generation, value, _inserted_at_ms, _on_expire}] -> value
      [] -> nil
    end
  rescue
    ArgumentError -> nil
  end

  @doc false
  @spec prune_stale(non_neg_integer()) :: non_neg_integer()
  def prune_stale(ttl_ms) when is_integer(ttl_ms) and ttl_ms >= 0 do
    cutoff_ms = System.monotonic_time(:millisecond) - ttl_ms

    expired =
      :ets.select(@table, [
        {
          {:"$1", :"$2", :"$3", :"$4", :"$5"},
          [{:"=<", :"$4", cutoff_ms}],
          [:"$_"]
        }
      ])

    count = Enum.count(expired, &expire(@table, &1))
    emit_cleanup(count)
    count
  rescue
    ArgumentError -> 0
  end

  @doc false
  @spec size() :: non_neg_integer()
  def size do
    case :ets.info(@table, :size) do
      size when is_integer(size) and size >= 0 -> size
      _other -> 0
    end
  rescue
    ArgumentError -> 0
  end

  @handler_owner Module.concat(__MODULE__, HandlerOwner)

  @impl GenServer
  def init({:watch_handlers, owner}) do
    {:ok, %{watch: Process.monitor(owner)}}
  end

  def init(opts) do
    Process.flag(:trap_exit, true)

    _table =
      :ets.new(@table, [
        :named_table,
        :public,
        :set,
        keypos: 1,
        read_concurrency: true,
        write_concurrency: true
      ])

    state = %{
      ttl_ms: positive_option(opts, :ttl_ms, configured_ttl_ms()),
      sweep_interval_ms: positive_option(opts, :sweep_interval_ms, configured_sweep_interval_ms())
    }

    {:ok, owner} = start_handler_owner()

    try do
      AI.attach_default_handlers()
      schedule_sweep(state.sweep_interval_ms)
      {:ok, Map.put(state, :handler_owner, owner)}
    catch
      kind, reason ->
        GenServer.stop(owner)
        :erlang.raise(kind, reason, __STACKTRACE__)
    end
  end

  @impl GenServer
  def handle_info(:sweep, state) do
    _expired = prune_stale(state.ttl_ms)
    schedule_sweep(state.sweep_interval_ms)
    {:noreply, state}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{watch: ref} = state) do
    {:stop, :normal, state}
  end

  @impl GenServer
  def terminate(_reason, %{watch: _ref}), do: AI.detach_default_handlers()

  def terminate(_reason, %{handler_owner: owner}) do
    # Remove the live table name before detaching. In-flight handlers can no
    # longer admit a span once shutdown starts to drain the table.
    table = :ets.rename(@table, @closing_table)
    GenServer.stop(owner)
    Enum.each(:ets.tab2list(table), &expire(table, &1))
  end

  # A kill skips the correlation store's terminate callback. The monitor
  # detaches its fixed handler IDs before a new store can attach them.
  defp start_handler_owner do
    case GenServer.start(__MODULE__, {:watch_handlers, self()}, name: @handler_owner) do
      {:error, {:already_started, previous}} ->
        ref = Process.monitor(previous)

        receive do
          {:DOWN, ^ref, :process, ^previous, _reason} -> start_handler_owner()
        end

      result ->
        result
    end
  end

  defp entry(key, value, opts) do
    {key, make_ref(), value, System.monotonic_time(:millisecond), cleanup_callback(opts)}
  end

  defp cleanup_callback(opts) do
    case Keyword.get(opts, :on_expire) do
      {module, function} when is_atom(module) and is_atom(function) -> {module, function}
      _other -> nil
    end
  end

  defp expire(table, {key, generation, value, _inserted_at_ms, on_expire}) do
    case :ets.select_delete(table, [
           {{key, generation, :_, :_, :_}, [], [true]}
         ]) do
      1 ->
        run_cleanup(on_expire, key, value)
        true

      0 ->
        false
    end
  end

  defp run_cleanup(nil, _key, _value), do: :ok

  defp run_cleanup({module, function}, key, value) do
    _result = apply(module, function, [key, value])
    :ok
  rescue
    _error -> :ok
  catch
    _kind, _reason -> :ok
  end

  defp emit_cleanup(0), do: :ok

  defp emit_cleanup(count) do
    :telemetry.execute(@cleanup_event, %{expired: count, size: size()}, %{})
  rescue
    _error -> :ok
  catch
    _kind, _reason -> :ok
  end

  defp schedule_sweep(interval_ms), do: Process.send_after(self(), :sweep, interval_ms)

  defp configured_ttl_ms do
    configured_option(:correlation_ttl_ms, @default_ttl_ms)
  end

  defp configured_sweep_interval_ms do
    configured_option(:correlation_sweep_interval_ms, @default_sweep_interval_ms)
  end

  defp configured_option(key, default) do
    :jido
    |> Application.get_env(:ai_telemetry, [])
    |> OpenTelemetry.config_value(key)
    |> positive_integer(default)
  end

  defp positive_option(opts, key, default) do
    opts
    |> Keyword.get(key, default)
    |> positive_integer(default)
  end

  defp positive_integer(value, _default) when is_integer(value) and value > 0, do: value
  defp positive_integer(_value, default), do: default
end
