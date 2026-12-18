defmodule Jido.Persistence.AgentRowTest do
  use Covenant.Case, component: "jido.persistence.agent_backend", async: true

  @moduletag obligation: "jido.persistence.agent_backend.I1"

  alias Jido.Agent.Address
  alias Jido.Persistence.{Checkpoint, Codec, Config, Record}
  alias Jido.Persistence.Ecto.AgentRow
  alias Jido.Test.Agent.EvolutionFixtures.Custom
  alias Jido.Test.Persistence.CheckpointPortabilityProbe, as: Probe

  setup do
    address = Address.new!(namespace: "billing", partition: "~eu", id: "invoice")
    agent = Probe.instantiate!(id: address.id)
    {:ok, checkpoint} = Checkpoint.dump_agent(agent)
    {:ok, record} = Record.build_active(agent, address, 4, 3, checkpoint)
    %{address: address, record: record}
  end

  test "JSON holds ordinary state once and restores the original keys and types", %{record: record} do
    payload = %{"paid" => true, amount: 31, note: nil, history: [:opened, %{"part" => 1.25}, "ok"]}
    record = put_in(record.checkpoint.agent.state.payload, payload)

    for codec <- [Codec.Term, Codec.JSON] do
      config = config(codec)
      assert {:ok, row} = AgentRow.dump(record, config)

      assert row.state == %{
               "payload" => %{
                 "paid" => true,
                 "amount" => 31,
                 "note" => nil,
                 "history" => ["opened", %{"part" => 1.25}, "ok"]
               }
             }

      assert {:ok, {1, rest, _shape}} = Config.decode(config, row.recovery)
      assert is_nil(rest.checkpoint.agent.state)
      assert {:ok, ^record} = AgentRow.load(json_round_trip(row), config, [])
    end
  end

  test "rich values preserve their types without hiding ordinary siblings", %{record: record} do
    payload = %{
      title: "invoice",
      collision: %{"id" => 1, id: 2},
      bytes: <<0, 255>>,
      data: {:ok, 4},
      large: 9_007_199_254_740_993,
      negative_zero: -0.0,
      zero: 0.0,
      marker: %{"$jido" => "opaque"}
    }

    record = put_in(record.checkpoint.agent.state.payload, payload)
    config = config(Codec.Term)
    assert {:ok, row} = AgentRow.dump(record, config)
    assert row.state["payload"]["title"] == "invoice"
    assert row.state["payload"]["collision"] == %{"$jido" => "opaque"}
    assert {:ok, ^record} = AgentRow.load(json_round_trip(row), config, [])
  end

  test "custom checkpoints expose only the callback payload", %{address: address} do
    agent = Custom.instantiate!(id: address.id, state: %{count: 6})
    {:ok, checkpoint} = Checkpoint.dump_agent(agent)
    {:ok, record} = Record.build_active(agent, address, 6, 6, checkpoint)
    config = config(Codec.Term)
    assert {:ok, row} = AgentRow.dump(record, config)
    assert row.state_format == "custom"
    assert row.state == %{"id" => address.id, "saved" => 6}
    assert {:ok, ^record} = AgentRow.load(json_round_trip(row), config, [])
    assert {:ok, %{state: %{count: 6}}} = Checkpoint.load_agent(Custom, record.checkpoint)
  end

  test "a JSON number with no decimal point can still carry a float", %{record: record} do
    record = put_in(record.checkpoint.agent.state.payload, %{value: 1.0e12})
    config = config(Codec.Term)
    {:ok, row} = AgentRow.dump(record, config)
    # PostgreSQL jsonb can expand a positive exponent to an integer.
    normalized = put_in(row.state["payload"]["value"], 1_000_000_000_000)
    assert {:ok, ^record} = AgentRow.load(normalized, config, [])
  end

  test "the visible turn fields must agree with the stored continuation", %{record: record} do
    turn = %{id: "turn-42", status: :completed, expires_at: :infinity}
    record = Map.put(record, :server_turn, turn)
    config = config(Codec.Term)
    assert {:ok, row} = AgentRow.dump(record, config)
    assert %{turn_id: "turn-42", turn_status: "completed"} = row
    assert {:ok, ^record} = AgentRow.load(row, config, [])
    assert {:error, :invalid_persistence_record} = AgentRow.load(%{row | turn_id: "other"}, config, [])
  end

  test "a tombstone keeps only its identity and revision with reversible binary IDs" do
    address = Address.new!(namespace: "~b64:literal", id: <<255>>, partition: "a\0b")
    {:ok, record} = Record.build_tombstone(address, Probe, 5, 3)
    config = config(Codec.Term)
    assert {:ok, row} = AgentRow.dump(record, config)
    assert %{record_kind: "tombstone", state: nil, state_format: nil, turn_id: nil, turn_status: nil} = row
    assert row.namespace == "~~b64:literal"
    assert row.agent_id == "~b64:_w"
    assert {:ok, ^record} = AgentRow.load(row, config, [])
  end

  test "reject mismatched identity, revision, type, shape and recovery bytes", %{record: record, address: address} do
    config = config(Codec.Term)
    record = put_in(record.checkpoint.agent.state.payload, %{name: "invoice"})
    {:ok, attrs} = AgentRow.dump(record, config)
    row = Map.put(attrs, :key, Record.agent_key(address))
    {:ok, {1, rest, shape}} = Config.decode(config, row.recovery)
    {:ok, bad_snapshot} = Config.encode(config, {1, put_in(rest.checkpoint.references, nil), shape})
    {:ok, bad_shape} = Config.encode(config, {1, rest, %{payload: :string}})

    for change <- [
          %{key: "wrong"},
          %{agent_id: "other"},
          %{agent_revision: 5},
          %{agent_module: "Other"},
          %{state_format: "custom"},
          %{record_kind: "tombstone"},
          %{turn_status: "running"},
          %{state: %{"payload" => %{"name" => 1}}},
          %{state: %{"payload" => %{"different" => "invoice"}}},
          %{state: %{}},
          %{recovery: bad_snapshot},
          %{recovery: bad_shape},
          %{recovery: <<0>>}
        ] do
      assert {:error, :invalid_persistence_record} = AgentRow.load(Map.merge(row, change), config, [])
    end
  end

  defp config(codec), do: %Config{store: {Jido.Persistence.Ecto, []}, codec: codec}
  defp json_round_trip(row), do: %{row | state: row.state |> JSON.encode!() |> JSON.decode!()}
end
