defmodule Jido.Persistence.TokenTest do
  use Covenant.Case, component: "jido.persistence", async: true

  alias Jido.Persistence
  alias Jido.Persistence.{Record, Store}
  alias Jido.Test.AgentServer.Fixtures.CounterAgent

  defmodule TokenAdapter do
    @behaviour Jido.Persistence.Store

    @impl true
    def validate_options(opts) do
      allowed = [:before_cas, :observer, :read_override, :store]

      if Keyword.keyword?(opts) and Keyword.keys(opts) -- allowed == [] and
           Keyword.keys(opts) == Enum.uniq(Keyword.keys(opts)) and is_pid(opts[:store]),
         do: :ok,
         else: {:error, :invalid_options}
    end

    @impl true
    def get(key, opts) do
      case Keyword.get(opts, :read_override) do
        nil ->
          read_token(key, opts)

        reply ->
          reply
      end
    end

    defp read_token(key, opts) do
      Elixir.Agent.get(Keyword.fetch!(opts, :store), fn values ->
        case Map.get(values, key) do
          nil -> {:error, :not_found}
          {bytes, token} -> {:ok, bytes, token}
        end
      end)
    end

    @impl true
    def compare_and_swap(key, expected, bytes, opts) do
      if observer = Keyword.get(opts, :observer), do: send(observer, {:cas, key, expected})
      if hook = Keyword.get(opts, :before_cas), do: hook.(key)

      Elixir.Agent.get_and_update(Keyword.fetch!(opts, :store), fn values ->
        current = Map.get(values, key)

        matched? =
          case {expected, current} do
            {:not_found, nil} -> true
            {{:token, wanted}, {_bytes, wanted}} -> true
            _ -> false
          end

        if matched? do
          {:ok, Map.put(values, key, {bytes, new_token()})}
        else
          {{:error, :conflict}, values}
        end
      end)
    end

    @impl true
    def put(key, bytes, opts) do
      Elixir.Agent.update(Keyword.fetch!(opts, :store), fn values ->
        Map.put(values, key, {bytes, new_token()})
      end)
    end

    @impl true
    def delete(key, opts), do: Elixir.Agent.update(Keyword.fetch!(opts, :store), &Map.delete(&1, key))

    defp new_token, do: "opaque-#{System.unique_integer([:positive])}"
  end

  setup do
    store = start_supervised!({Elixir.Agent, fn -> %{} end})

    agent = CounterAgent.instantiate!(id: "token-#{System.unique_integer([:positive])}")
    %{agent: agent, store: {TokenAdapter, store: store, observer: self()}}
  end

  @tag obligation: ["jido.persistence.I13", "jido.persistence.I14"]
  test "validated token reads drive save and tombstone writes", c do
    namespace = "token-test"
    opts = [namespace: namespace]
    agent = c.agent
    key = agent_key(c.agent, namespace)
    assert :ok = Persistence.save_agent(c.store, c.agent, opts)
    assert_receive {:cas, ^key, :not_found}

    assert {:ok, bytes, first_token} = get(c.store, key)
    assert {:ok, ^agent} = Persistence.load_agent(c.store, CounterAgent, c.agent.id, opts)

    assert :ok = Persistence.save_agent(c.store, c.agent, opts ++ [revision: 1])
    assert_receive {:cas, ^key, {:token, ^first_token}}

    assert {:ok, _bytes, second_token} = get(c.store, key)
    assert :ok = Persistence.delete_agent(c.store, CounterAgent, c.agent.id, opts)
    assert_receive {:cas, ^key, {:token, ^second_token}}
    assert {:error, :deleted} = Persistence.load_agent(c.store, CounterAgent, c.agent.id, opts)
    assert :ok = Persistence.delete_agent(c.store, CounterAgent, c.agent.id, opts)
    refute_received {:cas, ^key, _condition}

    assert {:ok, tombstone_bytes, _token} = get(c.store, key)
    assert {:ok, tombstone} = Record.decode(tombstone_bytes)
    assert Record.kind(tombstone) == :tombstone
    assert :binary.match(bytes, first_token) == :nomatch
    assert :binary.match(tombstone_bytes, first_token) == :nomatch
  end

  @tag obligation: "jido.persistence.I14"
  test "a changed token rejects the old candidate even when bytes match", c do
    namespace = "persistence-test"
    key = agent_key(c.agent, namespace)
    assert :ok = Persistence.save_agent(c.store, c.agent, namespace: namespace)
    assert_receive {:cas, ^key, :not_found}
    assert {:ok, bytes, first_token} = get(c.store, key)

    {adapter, options} = c.store
    hook = fn ^key -> adapter.put(key, bytes, options) end
    racing = {adapter, Keyword.put(options, :before_cas, hook)}

    assert {:error, :conflict} =
             Persistence.save_agent(racing, c.agent, namespace: "persistence-test", revision: 1)

    assert_receive {:cas, ^key, {:token, ^first_token}}
    assert {:ok, ^bytes, new_token} = get(c.store, key)
    assert new_token != first_token
    refute_received {:cas, ^key, {:token, ^new_token}}
  end

  @tag obligation: ["jido.persistence.I13", "jido.persistence.I14"]
  test "Address deletion uses the opaque condition from the Agent read", c do
    address = Jido.Agent.Address.new!(namespace: "address-delete", id: c.agent.id)
    key = Persistence.agent_key(address)
    assert :ok = Persistence.save_agent(c.store, c.agent, namespace: address.namespace)
    assert_receive {:cas, ^key, :not_found}
    assert {:ok, _bytes, {:token, token}} = Store.read(c.store, key)
    assert :ok = Persistence.delete_agent_address(c.store, address)
    assert_receive {:cas, ^key, {:token, ^token}}
  end

  defp agent_key(agent, namespace) do
    Jido.Agent.Address.new!(namespace: namespace, id: agent.id)
    |> Persistence.agent_key()
  end

  @tag obligation: ["jido.persistence.I3", "jido.persistence.I12"]
  test "malformed token reads and read failures do not write", c do
    {adapter, options} = c.store

    for reply <- [
          {:ok, "bytes", nil},
          {:ok, "bytes", ""},
          {:ok, "bytes", {:secret, "raw-token"}},
          {:ok, "bytes", "raw-token", :extra},
          {:ok, :not_binary, "token"}
        ] do
      source = {adapter, Keyword.put(options, :read_override, reply)}

      assert {:error, %Jido.Error.ExecutionError{details: details}} =
               Persistence.save_agent(source, c.agent, namespace: "persistence-test")

      assert details.code == :persistence_invalid_callback_result
      assert details.result == :invalid_token_read
      refute_received {:cas, _key, _condition}
    end

    source = {adapter, Keyword.put(options, :read_override, {:error, :offline})}

    assert {:error, :offline} =
             Persistence.save_agent(source, c.agent, namespace: "persistence-test")

    refute_received {:cas, _key, _condition}
  end

  @tag obligation: "jido.persistence.I14"
  test "a token stays out of restore output and semantic telemetry", c do
    assert :ok = Persistence.save_agent(c.store, c.agent, namespace: "persistence-test")
    key = agent_key(c.agent, "persistence-test")
    assert_receive {:cas, ^key, :not_found}
    assert {:ok, _bytes, token} = get(c.store, key)

    handler = {:token_telemetry, make_ref()}
    owner = self()

    :ok =
      :telemetry.attach_many(
        handler,
        [
          [:jido, :persistence, :operation, :start],
          [:jido, :persistence, :operation, :stop]
        ],
        fn _event, measurements, metadata, _config ->
          send(owner, {:telemetry, measurements, metadata})
        end,
        nil
      )

    on_exit(fn -> :telemetry.detach(handler) end)

    assert {:ok, restored, 0} =
             Persistence.load_agent_with_revision(c.store, CounterAgent, c.agent.id, namespace: "persistence-test")

    assert restored == c.agent
    assert_receive {:telemetry, measurements, metadata}
    refute inspect(measurements) =~ token
    refute inspect(metadata) =~ token
    assert_receive {:telemetry, measurements, metadata}
    refute inspect(measurements) =~ token
    refute inspect(metadata) =~ token
  end

  defp get({adapter, opts}, key), do: adapter.get(key, opts)
end
