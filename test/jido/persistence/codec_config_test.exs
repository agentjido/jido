defmodule Jido.Persistence.CodecConfigTest do
  use ExUnit.Case, async: true

  alias Jido.Persistence
  alias Jido.Persistence.{Codec, Config, ETS, File, Inspector, NamespaceManifest, Store}
  alias Jido.Test.AgentServer.Fixtures.CounterAgent

  setup do
    table = :"codec_config_#{System.unique_integer([:positive])}"
    %{store: {ETS, table: table}}
  end

  test "Store declarations use Term and JSON is opt-in", %{store: store} do
    assert {:ok, %Config{store: ^store, codec: Codec.Term}} = Config.open(store)

    assert {:ok, %Config{store: ^store, codec: Codec.JSON}} =
             Config.open(store: store, codec: Codec.JSON)

    assert {:error, {:duplicate_persistence_profile_options, [:codec]}} =
             Config.open(store: store, codec: Codec.Term, codec: Codec.JSON)

    assert {:error, {:unknown_persistence_profile_options, [:unknown]}} =
             Config.open(store: store, unknown: true)
  end

  test "execution compression requires an explicit Term profile", %{store: store} do
    assert {:ok, %Config{execution_compression: false}} = Config.open(store)
    assert {:ok, %Config{execution_compression: false}} = Config.open(store: store, execution_compression: false)

    assert {:ok, %Config{execution_compression: true} = compact} =
             Config.open(store: store, execution_compression: true)

    assert {:ok, ^compact} = Config.open(compact)

    assert {:error, {:invalid_execution_compression, :yes}} =
             Config.open(store: store, execution_compression: :yes)

    assert {:error, {:execution_compression_requires_term_codec, Codec.JSON}} =
             Config.open(store: store, codec: Codec.JSON, execution_compression: true)
  end

  test "JSON round-trips supported Elixir values and rejects release-local values" do
    value = %{
      atom: :ok,
      binary: <<0, 255>>,
      list: [1, true, nil],
      module: CounterAgent,
      tuple: {:ok, 2},
      struct: URI.parse("https://jido.run/path")
    }

    assert {:ok, bytes} = Codec.JSON.encode(value)
    assert {:ok, ^value} = Codec.JSON.decode(bytes, [])
    assert {:error, {:unsupported_persistence_value, :pid}} = Codec.JSON.encode(self())

    unknown = "persistence_unknown_atom_#{System.unique_integer([:positive])}"

    encoded =
      JSON.encode!(%{
        "codec" => "jido.json",
        "codec_version" => 1,
        "value" => %{"$jido" => "atom", "name" => unknown}
      })

    assert {:error, {:unknown_persistence_atom, ^unknown}} = Codec.JSON.decode(encoded, [])
  end

  test "Agent records use the selected JSON codec", %{store: store} do
    profile = [store: store, codec: Codec.JSON]
    agent = CounterAgent.instantiate!(id: "json-agent")

    assert :ok = Persistence.save_agent(profile, agent, namespace: "json-profile")
    assert {:ok, ^agent} = Persistence.load_agent(profile, CounterAgent, agent.id, namespace: "json-profile")

    address = Jido.Agent.Address.new!(namespace: "json-profile", id: agent.id)
    assert {:ok, raw, _condition} = Store.read(store, Persistence.agent_key(address))
    assert {:ok, %{"codec" => "jido.json", "codec_version" => 1}} = JSON.decode(raw)
  end

  test "namespace manifest pins codec and formats", %{store: store} do
    {:ok, term} = Config.open(store)
    {:ok, json} = Config.open(store: store, codec: Codec.JSON)

    assert :ok = NamespaceManifest.open(term, "manifest")
    assert :ok = NamespaceManifest.open(term, "manifest")

    assert {:ok,
            %{
              codec: %{id: "jido.term", version: 1},
              records: %{agent: 3, execution: 3, wake: 3},
              wake: %{bucket_ms: 60_000, shards: 64}
            }} = NamespaceManifest.read(term, "manifest")

    assert {:error, {:persistence_namespace_mismatch, _expected, _actual}} =
             NamespaceManifest.open(json, "manifest")
  end

  test "inspection redacts state and export emits paged JSONL", %{store: store} do
    {:ok, config} = Config.open(store)
    agent = CounterAgent.instantiate!(id: "inspected-agent", state: %{count: 7})
    address = Jido.Agent.Address.new!(namespace: "inspection", id: agent.id)
    key = Persistence.agent_key(address)
    assert :ok = Persistence.save_agent(config, agent, namespace: address.namespace)

    assert {:ok, redacted} = Inspector.read(config, key)
    assert redacted.checkpoint.agent.state == "[REDACTED]"

    assert {:ok, full} = Inspector.read(config, key, full: true)
    assert full.checkpoint.agent.state.count == 7

    {:ok, io} = StringIO.open("")
    assert {:ok, 1} = Inspector.export_jsonl(config, "jido:agent:v3:", io, limit: 1)
    {_input, output} = StringIO.contents(io)
    assert {:ok, %{"key" => ^key, "record" => record}} = JSON.decode(output)
    assert record["entries"] != nil
  end

  test "inspection projects execution values unless full output is explicit", %{store: store} do
    {:ok, config} = Config.open(store)
    key = "jido:execution:v3:test:batches:1"
    events = [%{event: "started", init_value: %{secret: "VISIBLE"}}]
    {:ok, bytes} = Config.encode(config, events)
    assert :ok = Store.compare_and_swap(store, key, :not_found, bytes)

    assert {:ok,
            %{
              kind: "execution_batch",
              event_count: 1,
              events: [%{kind: "map", fields: ["event", "init_value"]}]
            }} = Inspector.read(config, key)

    refute inspect(elem(Inspector.read(config, key), 1)) =~ "VISIBLE"
    assert {:ok, ^events} = Inspector.read(config, key, full: true)

    shapes_key = "jido:execution:v3:test:batches:2"

    shaped = [
      %URI{host: "secret.example"},
      {:secret, 1},
      [1, 2, 3],
      "VISIBLE",
      :secret,
      42,
      4.2,
      self(),
      %{1 => "VISIBLE"}
    ]

    {:ok, bytes} = Config.encode(config, shaped)
    assert :ok = Store.compare_and_swap(store, shapes_key, :not_found, bytes)

    assert {:ok, %{kind: "execution_batch", event_count: 9, events: projected}} = Inspector.read(config, shapes_key)

    assert [
             %{kind: "struct", type: "Elixir.URI", fields: uri_fields},
             %{kind: "tuple", size: 2},
             %{kind: "list", size: 3},
             %{kind: "binary", bytes: 7},
             %{kind: "atom"},
             %{kind: "integer"},
             %{kind: "float"},
             %{kind: "other"},
             %{kind: "map", fields: ["[non-string-key]"]}
           ] = projected

    assert "host" in uri_fields
    refute inspect(projected) =~ "VISIBLE"
  end

  test "inspection rejects invalid and old record formats", %{store: store} do
    {:ok, config} = Config.open(store)
    invalid_key = "jido:agent:v3:invalid"
    {:ok, invalid_bytes} = Config.encode(config, %{format: 3})
    assert :ok = Store.compare_and_swap(store, invalid_key, :not_found, invalid_bytes)
    assert {:error, :invalid_persistence_record} = Inspector.read(config, invalid_key)

    old_key = "jido:agent:v2:old"
    {:ok, old_bytes} = Config.encode(config, %{format: 2})
    assert :ok = Store.compare_and_swap(store, old_key, :not_found, old_bytes)
    assert {:error, :unsupported_persistence_record} = Inspector.read(config, old_key)

    manifest_key = "jido:namespace:v3:invalid"
    {:ok, manifest_bytes} = Codec.JSON.encode(%{format: 2, namespace: "invalid"})
    assert :ok = Store.compare_and_swap(store, manifest_key, :not_found, manifest_bytes)
    assert {:error, :invalid_persistence_namespace_manifest} = Inspector.read(config, manifest_key)

    wake_key = "jido:wake:v3:invalid"
    {:ok, wake_bytes} = Config.encode(config, %{format: 3, buckets: []})
    assert :ok = Store.compare_and_swap(store, wake_key, :not_found, wake_bytes)
    assert {:error, :invalid_wake_record} = Inspector.read(config, wake_key)

    {:ok, io} = StringIO.open("")
    assert {:error, :invalid_wake_record} = Inspector.export_jsonl(config, "jido:wake:", io)
  end

  test "File with JSON stores parseable documents and supports JSONL export" do
    path = Path.join(System.tmp_dir!(), "jido-json-file-#{System.unique_integer([:positive])}")
    on_exit(fn -> Elixir.File.rm_rf!(path) end)

    {:ok, config} = Config.open(store: {File, path: path}, codec: Codec.JSON)
    assert :ok = NamespaceManifest.open(config, "json-file")

    agent = CounterAgent.instantiate!(id: "json-file-agent", state: %{count: 4})
    assert :ok = Persistence.save_agent(config, agent, namespace: "json-file")

    for record_file <- Path.wildcard(Path.join(path, "records/*.bin")) do
      assert {:ok, %{"codec" => "jido.json"}} = record_file |> Elixir.File.read!() |> JSON.decode()
    end

    {:ok, io} = StringIO.open("")
    assert {:ok, 2} = Inspector.export_jsonl(config, "jido:", io, limit: 1)
    {_input, output} = StringIO.contents(io)

    assert output
           |> String.split("\n", trim: true)
           |> Enum.all?(fn line -> match?({:ok, %{"key" => _, "record" => _}}, JSON.decode(line)) end)
  end

  test "JSON names each unsupported value it refuses to encode" do
    deep = Enum.reduce(1..101, :leaf, fn _level, acc -> [acc] end)

    for {value, reason} <- [
          {<<1::3>>, {:unsupported_persistence_value, :bitstring}},
          {make_ref(), {:unsupported_persistence_value, :reference}},
          {&String.upcase/1, {:unsupported_persistence_value, :function}},
          {hd(Port.list()), {:unsupported_persistence_value, :port}},
          {[1 | 2], {:unsupported_persistence_value, :improper_list}},
          {%{key: self()}, {:unsupported_persistence_value, :pid}},
          {deep, {:persistence_json_limit, :depth}}
        ] do
      assert Codec.JSON.encode(value) == {:error, reason}
    end

    assert {:ok, bytes} = Codec.JSON.encode(%{ratio: 0.25, nested: [{:ok, [1.5]}]})
    assert {:ok, %{ratio: 0.25, nested: [{:ok, [1.5]}]}} = Codec.JSON.decode(bytes, [])
  end

  test "JSON names the malformed part of a document it refuses to decode" do
    envelope = fn value -> JSON.encode!(%{"codec" => "jido.json", "codec_version" => 1, "value" => value}) end
    entry = %{"key" => 1, "value" => 2}
    deep = Enum.reduce(1..101, 1, fn _level, acc -> [acc] end)

    for {bytes, reason} <- [
          {envelope.(%{"$jido" => "binary", "base64" => "not base64!"}), {:invalid_persistence_json, :binary}},
          {envelope.(%{"$jido" => "atom", "name" => 7}), {:invalid_persistence_atom, 7}},
          {envelope.(%{"$jido" => "map", "entries" => [%{"key" => 1}]}), {:invalid_persistence_json, :map_entry}},
          {envelope.(%{"$jido" => "map", "entries" => [entry, entry]}), {:invalid_persistence_json, :duplicate_key}},
          {envelope.(%{
             "$jido" => "struct",
             "module" => "Elixir.Jido.Persistence.CodecConfigTest.Missing",
             "fields" => []
           }), {:unavailable_persistence_module, "Elixir.Jido.Persistence.CodecConfigTest.Missing"}},
          {envelope.(%{"$jido" => "struct", "module" => "ok", "fields" => []}),
           {:unavailable_persistence_module, "ok"}},
          {envelope.(%{"$jido" => "struct", "module" => 7, "fields" => []}), {:invalid_persistence_module, 7}},
          {envelope.(%{"$jido" => "unknown"}), {:invalid_persistence_json, :value}},
          {envelope.(deep), {:persistence_json_limit, :depth}},
          {JSON.encode!(%{"codec" => "jido.json", "codec_version" => 2, "value" => 1}),
           {:invalid_persistence_json, :envelope}}
        ] do
      assert Codec.JSON.decode(bytes, []) == {:error, reason}
    end

    assert Codec.JSON.decode(:not_bytes, []) == {:error, {:invalid_persistence_bytes, :not_bytes}}
    assert {:error, {:unexpected_end, _offset}} = Codec.JSON.decode("{", [])
  end

  test "JSON rejects a struct with missing fields" do
    {:ok, encoded} = Codec.JSON.encode(URI.parse("https://jido.run/path"))
    {:ok, envelope} = JSON.decode(encoded)
    fields = get_in(envelope, ["value", "fields"])
    truncated = put_in(envelope, ["value", "fields"], tl(fields))

    assert {:error, {:invalid_persistence_struct_fields, "Elixir.URI"}} =
             truncated |> JSON.encode!() |> Codec.JSON.decode([])
  end
end
