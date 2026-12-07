defmodule Jido.Persistence.RecordLifecycleTest do
  use Jido.Test.Case, async: false
  use Covenant.Case, component: "jido.persistence", async: false

  alias Jido.Persistence
  alias Jido.Persistence.ETS
  alias Jido.Test.AgentServer.RuntimeFixtures.RuntimeAgent

  defmodule BarrierAdapter do
    @behaviour Jido.Persistence.Store

    @impl true
    def validate_options(opts) do
      if Keyword.keyword?(opts) and Keyword.keys(opts) -- [:observer, :table] == [] and
           Keyword.keys(opts) == Enum.uniq(Keyword.keys(opts)),
         do: ETS.validate_options(Keyword.delete(opts, :observer)),
         else: {:error, :invalid_options}
    end

    @impl true
    def get("jido:agent:v3:" <> _ = key, opts) do
      result = ETS.get(key, Keyword.delete(opts, :observer))
      send(Keyword.fetch!(opts, :observer), {:persistence_read, self(), result})

      receive do
        :continue -> result
      after
        5_000 -> {:error, {:rejected, :barrier_timeout}}
      end
    end

    def get(key, opts), do: ETS.get(key, Keyword.delete(opts, :observer))

    @impl true
    def compare_and_swap(key, expected, value, opts),
      do: ETS.compare_and_swap(key, expected, value, Keyword.delete(opts, :observer))

    @impl true
    def delete(key, opts), do: ETS.delete(key, Keyword.delete(opts, :observer))
  end

  defp persistence(name) do
    {ETS, table: :"record_lifecycle_#{name}_#{System.unique_integer([:positive])}"}
  end

  @tag obligation: "jido.persistence.I13"
  test "logical deletion writes compact tombstones and fences delayed writers", %{jido: jido} do
    persistence = persistence(:tombstone)

    active =
      RuntimeAgent.instantiate!(id: unique_id("deleted"), state: %{events: [:saved], ticks: 2})

    assert :ok = Persistence.save_agent(persistence, active, instance: jido, revision: 3)
    assert :ok = Persistence.delete_agent(persistence, RuntimeAgent, active.id, instance: jido)

    assert {:error, :deleted} =
             Persistence.load_agent(persistence, RuntimeAgent, active.id, instance: jido)

    {ETS, opts} = persistence

    key =
      Persistence.agent_key(
        Jido.Agent.Address.new!(namespace: Jido.Instance.RuntimeStore.instance_namespace(jido), id: active.id)
      )

    assert {:ok, bytes} = ETS.get(key, opts)
    assert {:ok, tombstone} = Jido.Persistence.Codec.Term.decode(bytes, [])

    assert tombstone == %{
             fmt: 3,
             kind: :tombstone,
             namespace: Jido.Instance.RuntimeStore.instance_namespace(jido),
             agent_module: RuntimeAgent,
             agent_id: active.id,
             partition: nil,
             rev: 4,
             agent_rev: 3
           }

    assert {:error, :conflict} =
             Persistence.save_agent(persistence, active,
               instance: jido,
               revision: 4,
               expected_revision: 3
             )

    missing_id = unique_id("missing-delete")
    assert :ok = Persistence.delete_agent(persistence, RuntimeAgent, missing_id, instance: jido)

    missing_key =
      Persistence.agent_key(
        Jido.Agent.Address.new!(namespace: Jido.Instance.RuntimeStore.instance_namespace(jido), id: missing_id)
      )

    assert {:ok, missing_bytes} = ETS.get(missing_key, opts)
    assert {:ok, missing_tombstone} = Jido.Persistence.Codec.Term.decode(missing_bytes, [])

    assert %{fmt: 3, kind: :tombstone, rev: 0, agent_rev: 0} =
             missing_tombstone
  end

  @tag obligation: "jido.persistence.I13"
  test "a delete race preserves a newer active revision", %{jido: jido} do
    {ETS, opts} = persistence = persistence(:delete_race)
    agent = RuntimeAgent.instantiate!(id: unique_id("delete-race"), state: %{events: [:old]})
    winner = %{agent | state: %{agent.state | events: [:winner]}}

    assert :ok = Persistence.save_agent(persistence, agent, instance: jido, revision: 1)
    barrier = {BarrierAdapter, Keyword.put(opts, :observer, self())}

    task =
      Task.async(fn ->
        Persistence.delete_agent(barrier, RuntimeAgent, agent.id, instance: jido)
      end)

    assert_receive {:persistence_read, reader, {:ok, _bytes}}, 1_000

    assert :ok =
             Persistence.save_agent(persistence, winner,
               instance: jido,
               revision: 2,
               expected_revision: 1
             )

    send(reader, :continue)
    assert {:error, :conflict} = Task.await(task)

    assert {:ok, ^winner, 2} =
             Persistence.load_agent_with_revision(persistence, RuntimeAgent, agent.id, instance: jido)
  end

  @tag obligation: "jido.persistence.I5"
  test "old record formats fail without changing stored bytes" do
    {ETS, opts} = persistence = persistence(:old_formats)
    agent = RuntimeAgent.instantiate!(id: unique_id("old-formats"))
    assert {:ok, checkpoint} = Jido.Persistence.snapshot(agent)
    key = Persistence.agent_key(Jido.Agent.Address.new!(namespace: "persistence-test", id: agent.id))

    for format <- [1, 2, 3, 4] do
      record = %{
        format: format,
        kind: if(format == 1, do: :agent, else: :active),
        instance: nil,
        agent_module: RuntimeAgent,
        agent_id: agent.id,
        partition: nil,
        revision: 7,
        checkpoint: checkpoint
      }

      {:ok, bytes} = Jido.Persistence.Codec.Term.encode(record)
      assert :ok = ETS.put(key, bytes, opts)

      assert {:error, {:invalid_persistence_record, :fmt}} =
               Persistence.load_agent(persistence, RuntimeAgent, agent.id, namespace: "persistence-test")

      assert {:error, {:invalid_persistence_record, :fmt}} =
               Persistence.save_agent(persistence, agent,
                 namespace: "persistence-test",
                 revision: 8
               )

      assert {:error, {:invalid_persistence_record, :fmt}} =
               Persistence.delete_agent(persistence, RuntimeAgent, agent.id, namespace: "persistence-test")

      assert {:ok, ^bytes} = ETS.get(key, opts)
    end
  end

  @tag obligation: ["jido.persistence.I5", "jido.persistence.I12"]
  test "outer definition and record changes fail closed without a replacement write" do
    {ETS, opts} = persistence = persistence(:fail_closed)
    agent = RuntimeAgent.instantiate!(id: unique_id("fail-closed"))
    key = Persistence.agent_key(Jido.Agent.Address.new!(namespace: "persistence-test", id: agent.id))
    assert :ok = Persistence.save_agent(persistence, agent, namespace: "persistence-test")
    assert {:ok, original} = ETS.get(key, opts)
    assert {:ok, record} = Jido.Persistence.Codec.Term.decode(original, [])

    different_definition = %{record | vsn: RuntimeAgent.vsn() + 1}
    assert {:ok, different_bytes} = Jido.Persistence.Codec.Term.encode(different_definition)
    assert :ok = ETS.put(key, different_bytes, opts)

    assert {:error, {:invalid_persistence_record, :vsn}} =
             Persistence.load_agent(persistence, RuntimeAgent, agent.id, namespace: "persistence-test")

    for changed <- [
          %{record | fmt: 99},
          %{record | kind: :future},
          Map.put(record, :future_field, true)
        ] do
      {:ok, bytes} = Jido.Persistence.Codec.Term.encode(changed)
      assert :ok = ETS.put(key, bytes, opts)

      assert {:error, _reason} =
               Persistence.load_agent(persistence, RuntimeAgent, agent.id, namespace: "persistence-test")

      assert {:error, _reason} =
               Persistence.save_agent(persistence, agent,
                 namespace: "persistence-test",
                 revision: 1
               )

      assert {:ok, ^bytes} = ETS.get(key, opts)
    end
  end
end
