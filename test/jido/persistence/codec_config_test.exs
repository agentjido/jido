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
  end

  test "inspection projects every execution record kind by shape", %{store: store} do
    {:ok, config} = Config.open(store)
    digest = :binary.copy(<<0xAB>>, 32)

    events = [
      %{"text" => 1, 2 => :non_string},
      URI.parse("https://jido.run"),
      {:ok, 1, 2},
      [1, 2, 3],
      "four",
      :five,
      6,
      7.5
    ]

    for {key, value, expected} <- [
          {"jido:execution:v3:shape:batches:1", events,
           %{
             kind: "execution_batch",
             event_count: 8,
             events: [
               %{kind: "map", fields: ["[non-string-key]", "text"]},
               %{
                 kind: "struct",
                 type: "Elixir.URI",
                 fields: ["authority", "fragment", "host", "path", "port", "query", "scheme", "userinfo"]
               },
               %{kind: "tuple", size: 3},
               %{kind: "list", size: 3},
               %{kind: "binary", bytes: 4},
               %{kind: "atom"},
               %{kind: "integer"},
               %{kind: "float"}
             ]
           }},
          {"jido:execution:v3:shape:prepared", {:jido_execution_prepared, 3, %{secret: "VISIBLE"}},
           %{kind: "execution_prepared", version: 3, value: %{kind: "map", fields: ["secret"]}}},
          {"jido:execution:v3:shape:facts:one", {:jido_fact_value, 1, 0, digest, :full, "VISIBLE"},
           %{
             kind: "execution_fact",
             version: 1,
             sequence: 0,
             digest: String.duplicate("ab", 32),
             value: %{kind: "binary", bytes: 7}
           }},
          {"jido:execution:v3:shape:cursor", 12, 12}
        ] do
      put_record(config, key, value)
      assert Inspector.read(config, key) == {:ok, expected}
      assert Inspector.read(config, key, full: true) == {:ok, value}
    end

    for {key, value} <- [
          {"jido:execution:v3:bad:batches:2", 3},
          {"jido:execution:v3:bad:facts:3", 3},
          {"jido:execution:v3:bad:other", [%{event: "started"}]},
          {"jido:execution:v3:bad:map", %{event: "started"}},
          {"jido:execution:v3:bad:facts:receipt", {:jido_tool_result, 1, "signature", [], "body"}},
          {"jido:execution:v3:bad:result", {:jido_tool_result, 1, "signature", [], "body"}},
          {"jido:execution:v3:bad:other-prepared", {:jido_execution_prepared, 3, %{}}},
          {"jido:execution:v3:bad:facts:digest", {:jido_fact_value, 1, 0, "short", :full, 1}},
          {"jido:execution:v3:bad:facts:index", {:jido_fact_value, 1, 0, digest, :full, 1}}
        ] do
      put_record(config, key, value)
      assert Inspector.read(config, key) == {:error, :invalid_execution_checkpoint}, key
    end
  end

  test "inspection validates wake records and namespace manifests", %{store: store} do
    {:ok, config} = Config.open(store)

    index = %{format: 3, buckets: %{"1" => [0]}}
    shard = %{format: 3, bucket: 1, shard: 63, generation: 2, entries: [%{state: "VISIBLE"}]}
    put_record(config, "jido:wake:v3:index", index)
    put_record(config, "jido:wake:v3:shard", shard)

    assert Inspector.read(config, "jido:wake:v3:index") == {:ok, index}
    assert Inspector.read(config, "jido:wake:v3:shard") == {:ok, %{shard | entries: [%{state: "[REDACTED]"}]}}
    assert Inspector.read(config, "jido:wake:v3:shard", full: true) == {:ok, shard}

    for {key, value} <- [
          {"jido:wake:v3:bad-format", %{format: 2, buckets: %{}}},
          {"jido:wake:v3:bad-shard", %{shard | shard: 64}},
          {"jido:wake:v3:bad-generation", %{shard | generation: 0}}
        ] do
      put_record(config, key, value)
      assert Inspector.read(config, key) == {:error, :invalid_wake_record}
    end

    {:ok, manifest} = Codec.JSON.encode(%{format: 1, namespace: "manifest"})
    assert :ok = Store.compare_and_swap(store, "jido:namespace:v3:manifest", :not_found, manifest)

    assert Inspector.read(config, "jido:namespace:v3:manifest") ==
             {:error, :invalid_persistence_namespace_manifest}

    {:ok, io} = StringIO.open("")
    assert {:error, :invalid_persistence_namespace_manifest} = Inspector.export_jsonl(config, "jido:namespace:", io)
    assert {:error, :not_found} = Inspector.read(config, "jido:wake:v3:missing")
  end

  test "redaction replaces state, topology handoffs, and full execution values" do
    digest = :binary.copy(<<1>>, 32)

    assert Inspector.redact({:jido_execution_prepared, 3, %{secret: 1}}) ==
             {:jido_execution_prepared, 3, "[REDACTED]"}

    assert Inspector.redact({:jido_fact_value, 1, 4, digest, :full, %{secret: 1}}) ==
             {:jido_fact_value, 1, 4, digest, :full, "[REDACTED]"}

    assert Inspector.redact([
             %{"state" => 1, topology_handoffs: [2], nested: {%{state: 3}, :keep}},
             URI.parse("https://jido.run")
           ]) == [
             %{"state" => "[REDACTED]", topology_handoffs: "[REDACTED]", nested: {%{state: "[REDACTED]"}, :keep}},
             URI.parse("https://jido.run")
           ]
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

  defp put_record(config, key, value) do
    {:ok, bytes} = Config.encode(config, value)
    assert :ok = Store.compare_and_swap(config.store, key, :not_found, bytes)
  end
end
