defmodule Jido.SessionTest do
  use Covenant.Case, component: "jido.conversation", async: true

  alias Jido.{Agent, Session, Thread}
  alias Jido.Test.AI.SimpleAgent
  alias Jido.Thread.Entry

  @tag obligation: "jido.conversation.I1"
  test "owns one Agent Thread without an AI or runtime owner" do
    session = Session.new(id: "agent-session", now: 10, metadata: %{purpose: "orders"})

    assert session.id == "agent-session"
    assert session.thread.id == "agent-session:thread"
    assert session.rev == 0
    assert Session.open?(session)

    next =
      Session.append(session, %{
        id: "command",
        at: 11,
        kind: :command,
        payload: %{name: "reserve"}
      })

    assert next.rev == 1
    assert next.thread.rev == 1
    assert next.thread.entries |> List.first() |> Map.fetch!(:kind) == :command
  end

  @tag obligation: "jido.conversation.I1"
  test "builds from an existing Thread and keeps lifecycle immutable" do
    thread =
      Thread.new(id: "existing-thread", now: 10)
      |> Thread.append(%{id: "entry", at: 11, kind: :observation})

    session = Session.from_thread(thread, id: "existing-session", created_at: 9)
    changed = Session.put_metadata(session, %{owner: "application"})
    closed = Session.close(changed)

    assert session.thread == thread
    assert changed.metadata == %{owner: "application"}
    assert changed.rev == session.rev + 1
    refute Session.open?(closed)
    assert Session.close(closed) == closed

    assert_raise ArgumentError, "cannot append to a closed session", fn ->
      Session.append(closed, %{kind: :command})
    end

    for empty <- [[], nil] do
      assert_raise ArgumentError, "cannot append to a closed session", fn ->
        Session.append(closed, empty)
      end
    end

    relabelled = Session.put_metadata(closed, %{archived_reason: "rollover"})
    refute Session.open?(relabelled)
    assert relabelled.status == :closed
    assert relabelled.rev == closed.rev + 1
    assert relabelled.metadata == %{archived_reason: "rollover"}
    assert relabelled.thread == closed.thread
    assert relabelled.updated_at >= closed.updated_at
    assert {:ok, ^relabelled} = relabelled |> Session.encode() |> Session.decode()

    assert_raise ArgumentError, "invalid session metadata", fn ->
      Session.put_metadata(closed, %{caller: self()})
    end
  end

  @tag obligation: "jido.conversation.I1"
  test "round-trips a portable Session without runtime state" do
    session =
      Session.new(id: "portable-session", now: 10)
      |> Session.append(%{id: "event", at: 11, kind: "domain.event"})

    assert {:ok, ^session} = session |> Session.encode() |> Session.decode()
    assert Session.decode!(Session.encode(session)) == session
    assert Runic.Identity.Projectable.identity_document(session) == Session.encode(session)

    assert_raise ArgumentError, "invalid session metadata", fn ->
      Session.put_metadata(session, %{caller: self()})
    end
  end

  @tag obligation: ["jido.conversation.I1", "jido.conversation.I2"]
  test "a conversation-sized Session still encodes for a request and round-trips" do
    entries =
      Enum.map(1..1_000, fn index ->
        fields = Map.new(1..48, fn field -> {"field_#{field}", index + field} end)
        %{kind: "turn.note", payload: Map.put(fields, "index", index)}
      end)

    session = Session.new(id: "large-session", now: 10) |> Session.append(entries)

    assert {:ok, document} = Session.encode_for_runic(session)
    assert {:ok, ^session} = Session.decode(document)
  end

  @tag obligation: "jido.conversation.I2"
  test "request encoding rejects Session values that cannot cross a storage boundary" do
    session = Session.new(id: "session", now: 10)

    for metadata <- [
          %{pid: self()},
          %{reference: make_ref()},
          %{function: fn -> :ok end},
          %{improper: [1 | :tail]}
        ] do
      assert {:error, :invalid_session} = Session.encode_for_runic(%{session | metadata: metadata})
    end
  end

  @tag obligation: "jido.conversation.I1"
  test "constructors keep their identity and time defaults" do
    %Session{id: "session_" <> suffix} = created = Session.new(now: 10)
    assert Jido.Id.uuid7?(suffix)
    assert created.thread.id == created.id <> ":thread"

    thread =
      Thread.new(id: "existing", now: 5)
      |> Thread.append(%{id: "event", kind: :note, at: 6})

    assert %Session{id: "explicit", thread: ^thread, rev: 1, created_at: 10, updated_at: 10} =
             Session.new(id: "explicit", now: 10, thread: thread)

    assert %Session{id: "session:existing", thread: ^thread, rev: 1, created_at: 5} =
             wrapped = Session.from_thread(thread)

    assert wrapped.updated_at == thread.updated_at
  end

  @tag obligation: "jido.conversation.I2"
  test "Agent state enforces portable Session and Thread invariants" do
    session = Session.new(id: "session", now: 10)
    closed = Session.close(session)
    assert {:ok, agent} = SimpleAgent.instantiate(id: "agent")
    assert agent.state.session == nil
    assert {:ok, %{state: %{session: ^closed}}} = Agent.set(agent, session: closed)
    assert {:ok, %{state: %{session: ^session}}} = SimpleAgent.instantiate(id: "agent", state: %{session: session})

    with_entry = Session.append(session, %{id: "entry", kind: :note, at: 11})

    for invalid <- [
          %{session | version: 2},
          %{with_entry | rev: 0},
          %{session | updated_at: 9},
          %{session | metadata: %{pid: self()}},
          %{with_entry | thread: %{with_entry.thread | stats: %{entry_count: 0}}}
        ] do
      assert {:error, :invalid_session} = Session.decode(invalid)

      assert {:error, %Jido.Error.ValidationError{code: :invalid_state}} =
               SimpleAgent.instantiate(id: "agent", state: %{session: invalid})

      assert {:error, %Jido.Error.ValidationError{code: :invalid_state}} = Agent.set(agent, session: invalid)
    end
  end

  @tag obligation: "jido.conversation.I2"
  test "version 1 accepts both field key forms and equal duplicates" do
    session = Session.new(id: "session", now: 10)
    document = Session.encode(session)
    atom_keys = Map.new(document, fn {key, value} -> {String.to_existing_atom(key), value} end)
    mixed_keys = document |> Map.delete("id") |> Map.put(:id, session.id)

    for input <- [
          document,
          atom_keys,
          mixed_keys,
          Map.put(document, :id, session.id),
          Map.drop(document, ["rev", "metadata"]),
          Map.merge(document, %{"rev" => nil, "metadata" => nil})
        ] do
      assert {:ok, ^session} = Session.decode(input)
    end
  end

  @tag obligation: "jido.conversation.I2"
  test "version 1 rejects conflicting keys, false defaults, and document struct markers" do
    session = Session.new(id: "session", now: 10)
    document = Session.encode(session)

    for input <- [
          Map.put(document, :id, "different"),
          Map.put(document, :version, 2),
          Map.put(document, :rev, 0.0),
          Map.put(document, :rev, nil),
          Map.put(document, "rev", false),
          Map.put(document, "metadata", false),
          Map.put(document, "__struct__", "Other"),
          Map.put(document, :__struct__, Thread),
          Thread.new(id: "foreign", now: 10),
          URI.parse("https://example.com"),
          %{__struct__: Session},
          Map.put(session, "__struct__", "Other")
        ] do
      assert {:error, :invalid_session} = Session.decode(input)
    end
  end

  @tag obligation: "jido.conversation.I2"
  test "decode returns tagged errors for malformed Threads and unsupported versions" do
    session =
      Session.new(id: "session", now: 10)
      |> Session.append(%{id: "entry", kind: :note, at: 11})

    document = Session.encode(session)
    [encoded] = document["thread"]["entries"]
    [entry] = session.thread.entries

    for malformed <- [
          put_in(document, ["thread", "entries"], [encoded | :invalid]),
          put_in(session.thread.entries, [entry | :invalid]),
          %{session | thread: Map.delete(session.thread, :entries)}
        ] do
      assert {:error, :invalid_session} = Session.decode(malformed)
      assert_raise ArgumentError, "invalid session: :invalid_session", fn -> Session.decode!(malformed) end
    end

    assert_raise ArgumentError, "invalid session", fn ->
      Session.encode(%{session | thread: Map.delete(session.thread, :entries)})
    end

    for unsupported <- [
          Map.merge(document, %{"version" => 2, "new_field" => true}),
          put_in(document, ["thread", "version"], 2)
        ] do
      assert {:error, :unsupported_version} = Session.decode(unsupported)
      assert_raise ArgumentError, "invalid session: :unsupported_version", fn -> Session.decode!(unsupported) end
    end
  end

  @tag obligation: "jido.conversation.I1"
  test "Session and Thread revisions survive versioned encoding" do
    session = Session.new(id: "contract-session", now: 1)

    session =
      Session.append(session, [
        %{kind: :note, payload: %{"value" => 1}, at: 2},
        %{kind: :note, payload: %{"value" => 2}, at: 3}
      ])

    assert session.rev == 2
    assert session.thread.rev == 2
    assert Enum.map(session.thread.entries, & &1.seq) == [0, 1]
    assert {:ok, ^session} = session |> Session.encode() |> Session.decode()

    thread = session.thread
    assert {:ok, ^thread} = thread |> Thread.encode() |> Thread.decode()
  end

  @tag obligation: "jido.conversation.I1"
  test "Session construction, encoding, and decoding keep exact ownership values" do
    session = Session.new(id: "session-1", now: 10, metadata: %{"owner" => "contract"})

    assert session == %Session{
             version: 1,
             id: "session-1",
             rev: 0,
             thread: Thread.new(id: "session-1:thread", now: 10),
             status: :open,
             created_at: 10,
             updated_at: 10,
             metadata: %{"owner" => "contract"}
           }

    thread =
      Thread.new(id: "thread-existing", now: 20)
      |> Thread.append(%{id: "entry-existing", kind: :note, at: 21})

    session =
      Session.from_thread(thread,
        id: "session-existing",
        created_at: 19,
        updated_at: thread.updated_at,
        metadata: %{source: "contract"}
      )

    assert session.id == "session-existing"
    assert session.rev == 1
    assert session.thread == thread
    assert session.status == :open
    assert session.created_at == 19
    assert session.updated_at == thread.updated_at
    assert session.metadata == %{source: "contract"}

    encoded = Session.encode(session)

    assert encoded == %{
             "type" => "jido.session",
             "version" => 1,
             "id" => "session-existing",
             "rev" => 1,
             "thread" => Thread.encode(thread),
             "status" => "open",
             "created_at" => 19,
             "updated_at" => thread.updated_at,
             "metadata" => %{source: "contract"}
           }

    assert {:ok, ^session} = Session.decode(encoded)
    assert Session.decode!(encoded) == session

    empty_encoded = Session.new(id: "session-defaults", now: 30) |> Session.encode()
    without_defaults = empty_encoded |> Map.delete("rev") |> Map.delete("metadata")
    assert {:ok, decoded} = Session.decode(without_defaults)
    assert decoded.rev == 0
    assert decoded.metadata == %{}

    assert {:error, :invalid_session} = Session.validate(%{session | version: 2})
    assert {:error, :invalid_session} = Session.validate(%{session | rev: 0})
    assert {:error, :invalid_session} = Session.validate(%{session | updated_at: 18})
  end

  @tag obligation: "jido.conversation.I1"
  test "Session, Thread, and Entry expose complete immutable value operations" do
    assert is_map(Session.schema())
    assert is_map(Session.state_schema())
    assert is_map(Thread.schema())
    assert is_map(Entry.schema())

    thread = Thread.new(id: "codec-thread", now: 10, metadata: %{source: "contract"})
    assert Thread.entry_count(thread) == 0
    assert Thread.last(thread) == nil
    assert Thread.get_entry(thread, 0) == nil
    assert Thread.to_list(thread) == []
    assert Thread.filter_by_kind(nil, :note) == []
    assert Thread.append(thread, nil) == thread
    assert Thread.append(thread, []) == thread

    thread =
      Thread.append(thread, [
        %{kind: :note, payload: %{value: 1}, at: 11},
        %{kind: "audit", payload: %{value: 2}, at: 12}
      ])

    assert Thread.entry_count(thread) == 2
    assert Thread.last(thread).seq == 1
    assert Thread.get_entry(thread, 0).payload == %{value: 1}
    assert Enum.map(Thread.to_list(thread), & &1.seq) == [0, 1]
    assert Enum.map(Thread.filter_by_kind(thread, [:note, "audit"]), & &1.seq) == [0, 1]
    assert Enum.map(Thread.filter_by_kind(thread, :note), & &1.seq) == [0]
    assert Enum.map(Thread.slice(thread, 1, 1), & &1.seq) == [1]
    assert Runic.Identity.Projectable.identity_document(thread) == Thread.encode(thread)

    assert Runic.Identity.Projectable.identity_document(List.first(thread.entries)) ==
             Entry.encode(List.first(thread.entries))

    session =
      Session.from_thread(thread,
        id: "codec-session",
        created_at: 9,
        updated_at: 12,
        metadata: %{owner: "contract"}
      )

    assert Session.open?(session)
    assert Session.append(session, nil) == session
    assert Session.append(session, []) == session

    session = Session.put_metadata(session, %{owner: "updated"})
    assert session.metadata == %{owner: "updated"}
    assert session.rev == 3

    closed = Session.close(session)
    refute Session.open?(closed)
    assert Session.close(closed) == closed

    assert_raise ArgumentError, "cannot append to a closed session", fn ->
      Session.append(closed, %{kind: :note, payload: %{}})
    end

    assert Runic.Identity.Projectable.identity_document(closed) == Session.encode(closed)
  end

  @tag obligation: "jido.conversation.I1"
  test "portable codecs reject unknown versions, fields, shapes, and unsafe values" do
    entry = Entry.new(kind: "custom", payload: %{"ok" => true}, refs: %{"request_id" => "r1"}, at: 1)
    assert {:ok, ^entry} = Entry.decode(entry)
    assert {:ok, %{kind: "custom"}} = entry |> Entry.encode() |> Entry.decode()
    assert {:error, :invalid_entry} = Entry.decode(:invalid)
    assert {:error, :invalid_entry} = Entry.decode(%{"id" => "e", "extra" => true})

    unknown_kind =
      entry
      |> Entry.encode()
      |> Map.put("kind", %{"type" => "atom", "value" => "not_a_loaded_contract_atom"})

    assert {:error, :invalid_entry} = Entry.decode(unknown_kind)
    assert {:error, :invalid_entry} = Entry.validate(:invalid)

    thread = Thread.new(id: "codec-invalid-thread", now: 1) |> Thread.append(entry)
    encoded_thread = Thread.encode(thread)
    assert {:ok, ^thread} = Thread.decode(thread)
    assert {:error, :unsupported_version} = Thread.decode(Map.put(encoded_thread, "version", 2))
    assert {:error, :invalid_thread} = Thread.decode(Map.put(encoded_thread, "entries", %{}))

    assert {:error, :invalid_thread} =
             Thread.decode(Map.put(encoded_thread, "entries", [%{"invalid" => true}]))

    assert {:error, :invalid_thread} = Thread.decode(Map.put(encoded_thread, "extra", true))
    assert {:error, :invalid_thread} = Thread.decode(:invalid)
    assert {:error, :invalid_thread} = Thread.validate(:invalid)
    assert_raise ArgumentError, "invalid thread", fn -> Thread.new(id: "", now: 1) end

    session = Session.from_thread(thread, id: "codec-invalid-session")
    encoded_session = Session.encode(session)
    assert {:ok, ^session} = Session.decode(session)
    assert {:ok, %{status: :open}} = Session.decode(Map.put(encoded_session, "status", :open))
    assert {:ok, %{status: :closed}} = Session.decode(Map.put(encoded_session, "status", :closed))
    assert {:ok, %{status: :closed}} = Session.decode(Map.put(encoded_session, "status", "closed"))
    assert {:error, :unsupported_version} = Session.decode(Map.put(encoded_session, "version", 2))
    assert {:error, :invalid_session} = Session.decode(Map.put(encoded_session, "status", "paused"))
    assert {:error, :invalid_session} = Session.decode(Map.put(encoded_session, "extra", true))
    assert {:error, :invalid_session} = Session.decode(:invalid)
    assert {:error, :invalid_session} = Session.validate(:invalid)

    assert_raise ArgumentError, ~r/invalid session: :unsupported_version/, fn ->
      Session.decode!(Map.put(encoded_session, "version", 2))
    end

    assert_raise ArgumentError, "invalid session metadata", fn ->
      Session.put_metadata(session, %{pid: self()})
    end

    assert_raise ArgumentError, "invalid session", fn ->
      Session.new(id: "", now: 1)
    end
  end
end
