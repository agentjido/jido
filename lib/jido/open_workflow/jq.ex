defmodule Jido.OpenWorkflow.JQ do
  @moduledoc false

  @timeout 1_000
  @max_bytes 256_000
  @max_filter_bytes 16_000

  @doc false
  @spec evaluate(String.t(), term(), map()) :: {:ok, term()} | {:error, atom()}
  def evaluate(filter, data, bindings) when byte_size(filter) in 1..@max_filter_bytes do
    with executable when is_binary(executable) <- System.find_executable("jq"),
         json when byte_size(json) <= @max_bytes <- JSON.encode!(%{data: data, bindings: bindings}) do
      evaluate(executable, program(filter, Map.keys(bindings)), json, System.monotonic_time(:millisecond) + @timeout)
    else
      nil -> {:error, :jq_unavailable}
      _ -> {:error, :expression_input_limit}
    end
  rescue
    _error in [Protocol.UndefinedError, ArgumentError] -> {:error, :invalid_expression_input}
  end

  def evaluate(_filter, _data, _bindings), do: {:error, :invalid_expression}

  defp program(filter, names) do
    bindings = names |> Enum.map(&to_string/1) |> Enum.sort() |> Enum.map_join(", ", &("$" <> &1))
    "input | .bindings as {#{bindings}} | .data | (\n#{filter}\n)"
  end

  defp evaluate(executable, program, json, deadline) do
    # Use a short-lived owner so timeouts and late port messages stay local.
    caller = self()

    {pid, monitor} =
      spawn_monitor(fn ->
        owner = Process.monitor(caller)
        exit({:jq_result, run(executable, program, json, deadline, owner)})
      end)

    receive do
      {:DOWN, ^monitor, :process, ^pid, {:jq_result, result}} -> result
      {:DOWN, ^monitor, :process, ^pid, _reason} -> {:error, :jq_runner_failed}
    after
      @timeout ->
        Process.exit(pid, :kill)
        Process.demonitor(monitor, [:flush])
        {:error, :expression_timeout}
    end
  end

  defp run(executable, program, json, deadline, owner) do
    port =
      Port.open({:spawn_executable, "/usr/bin/env"}, [
        :binary,
        :exit_status,
        :use_stdio,
        :hide,
        :stderr_to_stdout,
        args: [
          "-i",
          "/bin/sh",
          "-c",
          ~s(ulimit -t 2 && exec "$@"),
          "jido-jq",
          executable,
          "-cn",
          "--unbuffered",
          "-L",
          "/dev/null",
          program
        ]
      ])

    try do
      true = Port.command(port, [json, "\n"])
      collect(port, [], 0, deadline, owner)
    after
      if Port.info(port), do: Port.close(port)
    end
  end

  defp collect(port, chunks, size, deadline, owner) do
    receive do
      {:DOWN, ^owner, :process, _pid, _reason} ->
        {:error, :expression_canceled}

      {^port, {:data, chunk}} when size + byte_size(chunk) <= @max_bytes ->
        collect(port, [chunk | chunks], size + byte_size(chunk), deadline, owner)

      {^port, {:data, _chunk}} ->
        {:error, :expression_output_limit}

      {^port, {:exit_status, 0}} ->
        chunks |> Enum.reverse() |> IO.iodata_to_binary() |> decode_stream()

      {^port, {:exit_status, _code}} ->
        {:error, :jq_failed}
    after
      max(0, deadline - System.monotonic_time(:millisecond)) -> {:error, :expression_timeout}
    end
  end

  defp decode_stream(output) do
    case Enum.map(String.split(output, "\n", trim: true), &JSON.decode/1) do
      [] -> {:ok, nil}
      [{:ok, value}] -> {:ok, value}
      results -> decode_values(results, [])
    end
  end

  defp decode_values([{:ok, value} | rest], values), do: decode_values(rest, [value | values])
  defp decode_values([], values), do: {:ok, Enum.reverse(values)}
  defp decode_values([{:error, _} | _], _values), do: {:error, :jq_failed}
end
