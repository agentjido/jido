defmodule Jido.Durable.DiscoveryTest do
  use Covenant.Case, component: "jido.durable.debugging", async: false
  @moduletag obligation: "jido.durable.debugging.I2"

  alias Jido.{Durable, Signal}
  alias Jido.Test.Persistence.{EctoRepo, EctoSupport}

  defmodule Migration do
    use Ecto.Migration
    def up, do: Jido.Persistence.Ecto.Migration.up(version: 3)
  end

  defmodule Review do
    use Jido.Flow, name: "discovery_review"

    flow do
      selection "review" do
        await "accept", event: "discovery.accept"
        timer "expired", after_ms: 100
      end

      await "finish", event: "discovery.finish", needs: ["review"]
      output result("finish")
    end
  end

  defmodule Reviewer do
    use Jido.Agent, name: "discovery_reviewer"

    routes do
      route "discovery.start", Review
    end
  end

  defmodule Block do
    use Jido.Action, name: "discovery_block"

    @impl true
    def run(_, _) do
      send(Jido.Durable.DiscoveryTest, {:blocked, self()})

      receive do
        :continue -> {:ok, %{}}
      end
    end
  end

  defmodule Parallel do
    use Jido.Flow, name: "discovery_parallel"

    flow do
      await "permission", event: "discovery.accept"
      timer "alarm", after_ms: 200
      step "work", action: Block, params: %{}, needs: ["permission"]
      output %{timer: result("alarm"), work: result("work")}
    end
  end

  setup do
    path = EctoSupport.database_path(:discovery)
    opts = Keyword.put(EctoSupport.repo_start_options(path), :foreign_keys, :on)
    start_supervised!({EctoRepo, opts})
    on_exit(fn -> EctoSupport.remove_database(path) end)
    :ok = Ecto.Migrator.up(EctoRepo, 1, Migration, log: false)
    %{instance: native(__MODULE__.Orders, "~orders")}
  end

  defp native(name, namespace) do
    config = [store: {Jido.Persistence.Ecto, repo: EctoRepo}, execution_layout: :native]
    start_supervised!({Jido, name: name, namespace: namespace, persistence: config}, id: name)
    name
  end

  defp signal(event), do: Signal.new!("discovery." <> event, %{private: "no export"}, source: "/test")

  test "discovers saved references after restart and excludes other namespaces and Agent Turns", %{instance: i} do
    other = native(__MODULE__.Other, "other")
    assert {:ok, _} = Durable.start(other, Review, signal("start"), id: "same")

    refs =
      for id <- ["same", "~escaped", <<0, 255>>] do
        assert {:ok, %{ref: ref}} = Durable.start(i, Review, signal("start"), id: id, now: 0)
        ref
      end

    stop_supervised!(i)
    ^i = native(i, "~orders")
    address = Jido.Agent.Address.new!(namespace: "~orders", id: "reviewer")
    assert {:ok, _} = Jido.create_agent(i, address, Reviewer)
    assert {:ok, pid} = Jido.activate_agent(i, address)
    assert :ok = Jido.AgentServer.await_ready(pid)
    assert {:ok, %{status: :waiting}} = Jido.call(i, address, signal("start"))

    assert {:ok, %{entries: [a, b], next_cursor: cursor}} = Durable.list_executions(i, limit: 2)
    assert is_binary(cursor)
    assert {:ok, %{entries: [c], next_cursor: nil}} = Durable.list_executions(i, cursor: cursor)
    assert Enum.sort(Enum.map([a, b, c], & &1.ref)) == Enum.sort(refs)

    for row <- [a, b, c] do
      assert map_size(row) == 4
      assert %{state: :waiting, ref: ref, revision: rev, next_wake_at: 100} = row
      assert rev > 0
      assert {:ok, %{ref: ^ref, state: :waiting}} = Durable.status(i, ref)
    end

    assert {:error, %Jido.Error.ValidationError{}} = Durable.list_executions(other, cursor: cursor)
    assert {:error, %Jido.Error.ValidationError{}} = Durable.list_executions(i, filter: :ready, cursor: cursor)
  end

  test "only unresolved requests contribute to open or due work", %{instance: i} do
    assert {:ok, %{ref: ref, waits: [review]}} = Durable.start(i, Review, signal("start"), now: 1_000)
    assert {:ok, %{entries: []}} = Durable.list_executions(i, filter: {:due_before, 1_099})
    assert {:ok, %{entries: [%{ref: ^ref}]}} = Durable.list_executions(i, filter: {:due_before, 1_100})
    assert {:ok, %{waits: [finish]}} = Durable.signal(i, ref, review.id, signal("accept"), now: 1_010)
    assert {:ok, %{entries: []}} = Durable.list_executions(i, filter: {:due_before, 2_000})
    assert {:ok, %{entries: [%{ref: ^ref, next_wake_at: nil}]}} = Durable.list_executions(i, filter: :open_waits)
    assert {:ok, %{state: :completed}} = Durable.signal(i, ref, finish.id, signal("finish"), now: 1_020)
    assert {:ok, %{entries: []}} = Durable.list_executions(i, filter: :open_waits)
    assert {:ok, %{entries: [%{state: :completed, ref: ^ref}]}} = Durable.list_executions(i)
  end

  test "ready work and independent timer remain discoverable together after interruption", %{instance: i} do
    Process.register(self(), __MODULE__)
    assert {:ok, %{ref: ref, waits: waits}} = Durable.start(i, Parallel, signal("start"), now: 100)
    assert [_, _] = waits

    assert {:ok, %{entries: [%{ref: ^ref}], next_cursor: nil}} =
             Durable.list_executions(i, filter: :open_waits, limit: 1)

    permission = Enum.find(waits, &(&1.path == ["permission"]))
    input = signal("accept")
    {pid, mon} = spawn_monitor(fn -> Durable.signal(i, ref, permission.id, input, now: 101) end)
    assert_receive {:blocked, action}, 2_000
    action_mon = Process.monitor(action)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^mon, :process, ^pid, :killed}, 2_000
    assert_receive {:DOWN, ^action_mon, :process, ^action, _}, 2_000
    assert {:ok, %{state: :ready, next_wake_at: 300}} = Durable.status(i, ref)

    for filter <- [:ready, :open_waits, {:due_before, 300}] do
      assert {:ok, %{entries: [%{ref: ^ref, state: :ready, next_wake_at: 300}]}} =
               Durable.list_executions(i, filter: filter)
    end

    refute_received {:blocked, _}
  end

  test "rejects an execution ID that does not match the stored key", %{instance: i} do
    assert {:ok, _} = Durable.start(i, Review, signal("start"), id: "original")
    EctoRepo.query!("UPDATE jido_executions SET execution_id = 'different'")
    assert {:error, :invalid_execution_checkpoint} = Durable.list_executions(i)
  end

  test "rejects invalid filters and cursors and reports unsupported layouts", %{instance: i} do
    for opts <- [
          [limit: 0],
          [limit: 101],
          [filter: {:due_before, -1}],
          [filter: :unknown],
          [cursor: "invalid"],
          [cursor: Base.url_encode64(<<0::376>>)],
          [limit: 1, limit: 2],
          [namespace: "other"],
          nil
        ] do
      assert {:error, %Jido.Error.ValidationError{}} = Durable.list_executions(i, opts)
    end

    binary = __MODULE__.Binary

    start_supervised!({Jido, name: binary, namespace: "binary", persistence: {Jido.Persistence.Ecto, repo: EctoRepo}},
      id: binary
    )

    assert {:error, :discovery_not_supported} = Durable.list_executions(binary)
  end
end
