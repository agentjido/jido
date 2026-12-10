defmodule Jido.Persistence.ETSOwnerTest do
  use ExUnit.Case, async: false

  alias Jido.Persistence.ETS

  setup do
    base = :"ets_owner_test_#{System.unique_integer([:positive])}"
    table = :"#{base}_records"

    on_exit(fn ->
      if :ets.whereis(table) != :undefined, do: :ets.delete(table)
    end)

    {:ok, opts: [table: base], table: table, owner: Process.whereis(ETS.Owner)}
  end

  for reason <- [:normal, :killed] do
    @tag exit_reason: reason
    test "the owner keeps data after a caller exits with #{reason}", c do
      test_pid = self()

      {caller, monitor} =
        spawn_monitor(fn ->
          :ok = ETS.put("key", "saved", c.opts)
          send(test_pid, {:written, self()})

          receive do
            :stop -> :ok
          end
        end)

      assert_receive {:written, ^caller}
      assert :ets.info(c.table, :owner) == c.owner

      if c.exit_reason == :normal, do: send(caller, :stop), else: Process.exit(caller, :kill)

      assert_receive {:DOWN, ^monitor, :process, ^caller, reason}
      assert reason == c.exit_reason
      assert {:ok, "saved"} = ETS.get("key", c.opts)
    end
  end

  test "a live caller can write to the replacement owner before exiting", c do
    test_pid = self()

    {caller, caller_monitor} =
      spawn_monitor(fn ->
        :ok = ETS.put("key", "old", c.opts)
        send(test_pid, {:written, self()})

        receive do
          :replace -> :ok = ETS.put("key", "new", c.opts)
        end
      end)

    assert_receive {:written, ^caller}
    assert :ets.info(c.table, :owner) == c.owner
    monitor = Process.monitor(c.owner)

    on_exit(fn ->
      if Process.whereis(ETS.Owner) == nil,
        do: Supervisor.restart_child(Jido.Test.Host, ETS)
    end)

    assert :ok = Supervisor.terminate_child(Jido.Test.Host, ETS)
    assert_receive {:DOWN, ^monitor, :process, _, :shutdown}, 1_000
    assert :ets.whereis(c.table) == :undefined

    assert_raise ArgumentError, ~r/add Jido.Persistence.ETS to your supervision tree/, fn ->
      ETS.get("key", c.opts)
    end

    assert {:ok, replacement} = Supervisor.restart_child(Jido.Test.Host, ETS)
    assert replacement != c.owner
    assert {:error, :not_found} = ETS.get("key", c.opts)
    assert :ets.info(c.table, :owner) == replacement
    send(caller, :replace)
    assert_receive {:DOWN, ^caller_monitor, :process, ^caller, :normal}
    assert {:ok, "new"} = ETS.get("key", c.opts)
  end
end
