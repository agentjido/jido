Code.require_file("../support/flow_meter.exs", __DIR__)
Code.require_file("../../external/support/docker.exs", __DIR__)

defmodule Jido.Test.Perf.Durable.Repo do
  use Ecto.Repo, otp_app: :jido, adapter: Ecto.Adapters.Postgres
end

defmodule Jido.Test.Perf.Durable.Storage do
  @moduledoc false
  alias Jido.Test.Perf.Durable.{Repo, Step, Workload}
  alias Jido.Test.Perf.Flow.Meter
  alias Jido.Test.Perf.Runner

  def with_instance(mode, fun) do
    tasks = Runner.task_children()
    :ets.new(Step, [:public, :named_table, write_concurrency: true])
    Meter.open()

    try do
      config = [name: Workload.instance(), namespace: "perf/durable/#{mode}", persistence: persistence(mode)]
      {:ok, sup} = Supervisor.start_link([{Jido, config}], strategy: :one_for_one)

      try do
        result = fun.()
        Runner.await_task_children!(tasks)
        0 = :ets.info(Step, :size)
        result
      after
        Supervisor.stop(sup)
      end
    after
      Meter.close()
      :ets.delete(Step)
    end
  end

  defp persistence(mode) when mode in [:exec, :ets], do: {Meter, table: Meter}

  defp persistence(:native), do: [store: {Jido.Persistence.Ecto, repo: Repo}, execution_layout: :native]

  defp persistence(layout), do: [store: {Jido.Persistence.Ecto, repo: Repo}, direct_execution_layout: layout]

  @image "postgres:17-alpine"
  @pool 8

  def with_postgres(fun) do
    password = Base.url_encode64(:crypto.strong_rand_bytes(24))
    opts = [env: [POSTGRES_PASSWORD: password, POSTGRES_DB: "jido_perf"]]

    try do
      container = Jido.Test.External.Docker.start!(@image, 5432, opts, fn stop -> Process.put(__MODULE__, stop) end)

      with_repo(container.port, password, fn ->
        :ok = Ecto.Migrator.up(Repo, 2_026_090_901, Jido.Persistence.Ecto.Migration, log: false)
        fun.(%{port: container.port, password: password})
      end)
    after
      if stop = Process.delete(__MODULE__), do: stop.()
    end
  end

  def with_repo(port, password, fun) do
    {:ok, repo} =
      Repo.start_link(
        hostname: "127.0.0.1",
        port: port,
        username: "postgres",
        password: password,
        database: "jido_perf",
        pool_size: @pool,
        log: false
      )

    :ets.new(__MODULE__, [:named_table, :public])

    try do
      # The migration needs more than one connection. An early SELECT can
      # succeed while the rest of the pool is still authenticating.
      %{pid: pool} = Ecto.Adapter.lookup_meta(Repo)

      Jido.Test.Eventually.eventually(
        fn ->
          match?([%{ready_conn_count: @pool}], DBConnection.get_connection_metrics(pool))
        end,
        timeout: 30_000
      )

      :ets.insert(__MODULE__, {:sql, 0, 0, 0, 0})
      :ok = :telemetry.attach(__MODULE__, Repo.config()[:telemetry_prefix] ++ [:query], &__MODULE__.query/4, nil)
      fun.()
    after
      :telemetry.detach(__MODULE__)
      :ets.delete(__MODULE__)
      Supervisor.stop(repo)
    end
  end

  def info do
    [[version, fsync, commit]] =
      Repo.query!("SELECT version(),current_setting('fsync'),current_setting('synchronous_commit')").rows

    %{image: @image, version: version, pool_size: @pool, fsync: fsync, synchronous_commit: commit}
  end

  def reset do
    Meter.reset_io()
    if Process.whereis(Repo), do: :ets.insert(__MODULE__, {:sql, 0, 0, 0, 0})
  end

  def query(_event, time, meta, _) do
    bytes = value_bytes(meta)

    :ets.update_counter(__MODULE__, :sql, [
      {2, 1},
      {3, time[:queue_time] || 0},
      {4, bytes || 0},
      {5, if(bytes, do: 0, else: 1)}
    ])
  end

  # Count confirmed payload fields once. Ignore IDs, tokens, SQL syntax,
  # timestamps and conditional parameters. JSON uses its compact UTF-8 size.
  @payload ~w(input result error events value recovery)

  def value_bytes(%{
        result: {:ok, %{command: :insert, num_rows: n}},
        query: "INSERT INTO \"jido_execution" <> _ = sql,
        params: params
      })
      when n > 0 do
    with [_, fields] <- Regex.run(~r/^INSERT INTO "jido_execution\w*" \(([^)]+)\) VALUES/, sql),
         columns = fields |> String.split(",") |> Enum.map(&String.trim(&1, "\"")),
         true <- length(params) == length(columns) * n do
      params
      |> Enum.chunk_every(length(columns))
      |> Enum.reduce(0, fn values, total ->
        Enum.zip(columns, values)
        |> Enum.reduce(total, fn {column, value}, count ->
          if column in @payload, do: count + payload_size(value), else: count
        end)
      end)
    else
      _ -> nil
    end
  end

  def value_bytes(%{
        result: {:ok, %{command: :update, num_rows: 1}},
        query: "UPDATE \"jido_executions\"" <> _ = sql,
        params: params
      }) do
    for [_, index] <- Regex.scan(~r/"(?:result|error)" = \$(\d+)/, sql), reduce: 0 do
      total -> total + payload_size(Enum.at(params, String.to_integer(index) - 1))
    end
  end

  # An UPDATE of a binary record also binds the old value.
  def value_bytes(%{result: {:ok, %{command: :insert, num_rows: 1}}, query: sql, params: params}) do
    with [_, columns] <- Regex.run(~r/^INSERT INTO "jido_persistence_records" \(([^)]+)\)/, sql),
         index when is_integer(index) <-
           columns |> String.split(",") |> Enum.find_index(&(String.trim(&1) == ~s("value"))),
         value when is_binary(value) <- Enum.at(params, index) do
      byte_size(value)
    else
      _ -> nil
    end
  end

  def value_bytes(%{result: {:ok, %{command: :update, num_rows: 1}}, query: sql, params: params}) do
    case Regex.run(~r/SET "value" = \$(\d+)/, sql) do
      [_, index] ->
        case Enum.at(params, String.to_integer(index) - 1) do
          value when is_binary(value) -> byte_size(value)
          _ -> nil
        end

      _ ->
        nil
    end
  end

  def value_bytes(_), do: 0
  defp payload_size(nil), do: 0
  defp payload_size(value) when is_binary(value), do: byte_size(value)
  defp payload_size(value) when is_map(value), do: byte_size(JSON.encode!(value))

  def metrics do
    {calls, wait, bytes} =
      if Process.whereis(Repo) do
        [{:sql, calls, wait, bytes, 0}] = :ets.lookup(__MODULE__, :sql)
        {calls, System.convert_time_unit(wait, :native, :microsecond), bytes}
      else
        {0, 0, Meter.io_counts().written_bytes}
      end

    %{sql_calls: calls, written_bytes: bytes, pool_wait_us: wait, memory_bytes: :erlang.memory(:total)}
  end
end
