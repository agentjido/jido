defmodule Jido.Instance.RestartTest do
  use ExUnit.Case, async: false
  use Covenant.Case, component: "jido.instance", async: false

  import Jido.Test.Eventually

  @tag obligation: "jido.instance.I2"
  test "an immediate restart replaces every named home child" do
    name = __MODULE__.Home
    assert {:ok, original} = Jido.start_link(name: name)
    before = named_children(original)
    assert :ok = Jido.stop(name)
    # Hold every observed name to reproduce the interval between supervisor
    # exit and child exit. A name missing from the wait list must fail here.
    holders =
      for child <- Map.keys(before) do
        {:ok, holder} = Agent.start_link(fn -> nil end, name: child)
        holder
      end

    refute holders == []
    starter = start_replacement(name)
    await_monitors(starter, holders)
    Enum.each(holders, &Agent.stop/1)
    assert {:ok, replacement} = Task.await(starter, 10_000)

    try do
      current = named_children(replacement)
      assert map_size(current) == map_size(before)

      for {child, pid} <- before do
        refute Process.alive?(pid)
        assert Process.whereis(child) == Map.fetch!(current, child)
      end
    after
      Supervisor.stop(replacement)
    end
  end

  defp named_children(supervisor) do
    for {_, pid, _, _} <- Supervisor.which_children(supervisor),
        {:registered_name, name} <- [Process.info(pid, :registered_name)],
        into: %{},
        do: {name, pid}
  end

  @tag obligation: "jido.instance.I2"
  test "replacement waits for the old Flow runner before starting its children" do
    name = :"runner_shutdown_#{System.unique_integer([:positive])}"
    {:ok, original} = Jido.start_link(name: name)
    Process.unlink(original)
    runner = Process.whereis(Jido.Instance.Names.exec_runner(name))
    original_ref = Process.monitor(original)
    true = :erlang.suspend_process(runner)

    try do
      Process.exit(original, :kill)
      assert_receive {:DOWN, ^original_ref, :process, ^original, :killed}, 5_000

      starter = start_replacement(name)
      await_monitors(starter, [runner])

      true = :erlang.resume_process(runner)
      assert {:ok, replacement} = Task.await(starter, 10_000)

      try do
        assert Process.whereis(name) == replacement
        assert Process.whereis(Jido.Instance.Names.exec_runner(name)) != runner
        assert Process.alive?(replacement)
      after
        Supervisor.stop(replacement)
      end
    after
      if Process.alive?(runner), do: :erlang.resume_process(runner)
      if pid = Process.whereis(name), do: Supervisor.stop(pid)
    end
  end

  defp start_replacement(name) do
    Task.async(fn ->
      Process.flag(:trap_exit, true)
      result = Jido.start_link(name: name)
      if match?({:ok, _}, result), do: Process.unlink(elem(result, 1))
      result
    end)
  end

  defp await_monitors(starter, holders) do
    eventually(fn ->
      case Process.info(starter.pid, :monitors) do
        {:monitors, monitors} -> Enum.all?(holders, &({:process, &1} in monitors))
        nil -> flunk("replacement exited before the old children released their names")
      end
    end)
  end
end
