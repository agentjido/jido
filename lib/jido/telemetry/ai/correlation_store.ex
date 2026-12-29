defmodule Jido.Telemetry.AI.CorrelationStore do
  @moduledoc false

  use GenServer

  alias Jido.Telemetry.AI
  alias Jido.Telemetry.AI.OpenTelemetry

  @table :jido_ai_telemetry_correlations
  @closing_table :jido_ai_telemetry_correlations_closing
  @handler_owner Module.concat(__MODULE__, HandlerOwner)
  @default_ttl_ms :timer.hours(1)
  @default_sweep_interval_ms :timer.minutes(1)
  @cleanup_event [:jido, :ai, :telemetry, :correlation, :cleanup]

  @type cleanup_callback :: {module(), atom()}
  @type put_option :: {:on_expire, cleanup_callback()}

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @spec available?() :: boolean()
  def available?, do: Process.whereis(__MODULE__) != nil and table() != :undefined

  @spec table() :: :ets.tid() | :undefined
  def table, do: :ets.whereis(@table)

  @spec attach_open_telemetry([[atom(), ...]], keyword()) ::
          :ok | {:error, :correlation_store_unavailable | :open_telemetry_setup_failed}
  def attach_open_telemetry(events, opts) do
    with true <- available?(),
         owner when is_pid(owner) <- Process.whereis(@handler_owner) do
      GenServer.call(owner, {:attach_open_telemetry, events, opts})
    else
      _unavailable -> {:error, :correlation_store_unavailable}
    end
  catch
    :exit, _reason -> {:error, :correlation_store_unavailable}
  end

  @spec put(term(), term(), [put_option()]) :: :ok
  def put(key, value, opts \\ []) do
    true = :ets.insert(@table, entry(key, value, opts))
    :ok
  rescue
    ArgumentError -> :ok
  end

  @spec put_new(term(), term(), [put_option()]) :: boolean()
  def put_new(key, value, opts \\ []), do: put_new(table(), key, value, opts)

  @spec put_new(:ets.tid() | :undefined, term(), term(), [put_option()]) :: boolean()
  def put_new(table, key, value, opts) do
    generation = {:guard, :atomics.new(1, [])}

    # A captured table id stays writable after rename. If shutdown raced the
    # insert, the caller must close the span unless take or expiry claimed it.
    :ets.insert_new(table, entry(key, value, opts, generation)) and
      (table == table() or not claim(generation))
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
      [{^key, generation, value, _inserted_at_ms, _on_expire}] -> if claim(generation), do: value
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

  @impl GenServer
  def init({:watch_handlers, store}) do
    ref = Process.monitor(store)

    :ets.new(@table, [
      :named_table,
      :public,
      read_concurrency: true,
      write_concurrency: true
    ])

    case AI.attach_default_handlers() do
      :ok ->
        {:ok, %{store: store, watch: ref}}

      {:error, reason} ->
        AI.detach_default_handlers()
        {:stop, reason}
    end
  end

  def init(opts) do
    Process.flag(:trap_exit, true)

    case start_handler_owner() do
      {:ok, owner} ->
        state = %{
          handler_owner: owner,
          ttl_ms: positive_option(opts, :ttl_ms, configured_ttl_ms()),
          sweep_interval_ms: positive_option(opts, :sweep_interval_ms, configured_sweep_interval_ms())
        }

        schedule_sweep(state.sweep_interval_ms)
        {:ok, state}

      {:error, reason} ->
        {:stop, reason}
    end
  end

  @impl GenServer
  def handle_call({:attach_open_telemetry, events, opts}, _from, %{store: store} = state) do
    result =
      if Process.alive?(store),
        do: OpenTelemetry.attach(events, opts),
        else: {:error, :correlation_store_unavailable}

    {:reply, result, state}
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
  def terminate(_reason, %{handler_owner: owner}), do: GenServer.stop(owner)

  def terminate(_reason, %{watch: _ref}) do
    table = :ets.rename(@table, @closing_table)
    AI.detach_default_handlers()
    Enum.each(:ets.tab2list(table), &expire(table, &1))
  end

  # A restart waits for the previous owner to finish removing its handlers
  # and ending its spans.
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

  defp entry(key, value, opts, generation \\ make_ref()) do
    {key, generation, value, System.monotonic_time(:millisecond), cleanup_callback(opts)}
  end

  defp claim({:guard, guard}), do: :atomics.compare_exchange(guard, 1, 0, 1) == :ok
  defp claim(_generation), do: true

  defp cleanup_callback(opts) do
    case Keyword.get(opts, :on_expire) do
      {module, function} when is_atom(module) and is_atom(function) -> {module, function}
      _other -> nil
    end
  end

  defp expire(table, {key, generation, value, _inserted_at_ms, on_expire}) do
    match = [{{key, generation, :_, :_, :_}, [], [true]}]

    if :ets.select_delete(table, match) == 1 and claim(generation) do
      run_cleanup(on_expire, key, value)
      true
    else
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
    |> Jido.Telemetry.OpenTelemetry.config_value(key)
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
