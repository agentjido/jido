defmodule Jido.Persistence.RedisTest do
  use ExUnit.Case, async: true

  alias Jido.Persistence.Redis

  defp start_store do
    start_supervised!({Elixir.Agent, fn -> %{data: %{}, commands: []} end})
  end

  defp command_fn(pid, override \\ fn _command -> :next end) do
    fn command ->
      case override.(command) do
        :next -> handle_command(pid, command)
        result -> result
      end
    end
  end

  defp handle_command(pid, command) do
    Elixir.Agent.get_and_update(pid, fn state ->
      state = update_in(state.commands, &[command | &1])

      case command do
        ["GET", key] -> {{:ok, Map.get(state.data, key)}, state}
        ["SET", key, value] -> {{:ok, "OK"}, put_in(state.data[key], value)}
        ["DEL", key] -> {{:ok, 1}, update_in(state.data, &Map.delete(&1, key))}
      end
    end)
  end

  defp opts(pid, extra \\ []), do: Keyword.merge([command_fn: command_fn(pid)], extra)

  test "gets, replaces, and deletes binary values" do
    pid = start_store()
    opts = opts(pid)

    assert {:error, :not_found} = Redis.get("key", opts)
    assert :ok = Redis.put("key", <<1>>, opts)
    assert {:ok, <<1>>} = Redis.get("key", opts)
    assert :ok = Redis.put("key", <<2>>, opts)
    assert {:ok, <<2>>} = Redis.get("key", opts)
    assert :ok = Redis.delete("key", opts)
    assert {:error, :not_found} = Redis.get("key", opts)
  end

  test "uses the configured prefix without automatic TTL" do
    pid = start_store()
    opts = opts(pid, prefix: "custom")

    assert :ok = Redis.put("key", "value", opts)

    assert [["SET", "custom:key", "value"]] =
             pid |> Elixir.Agent.get(&Enum.reverse(&1.commands))
  end

  test "requires a command function" do
    assert_raise ArgumentError, ~r/requires a :command_fn/, fn ->
      Redis.get("key", [])
    end
  end

  test "compares binary values in one EVAL command with a prefix" do
    observer = self()

    command_fn = fn command ->
      send(observer, {:command, command})
      {:ok, 1}
    end

    opts = [command_fn: command_fn, prefix: "custom"]
    assert :ok = Redis.compare_and_swap("key", <<0, 255>>, <<1, 0>>, opts)

    assert_receive {:command, ["EVAL", script, "1", "custom:key", "value", <<0, 255>>, <<1, 0>>]}

    assert :ok = Redis.compare_and_swap("key", :not_found, <<1>>, command_fn: command_fn)
    assert_receive {:command, ["EVAL", ^script, "1", "jido:key", "missing", "", <<1>>]}
  end

  test "maps atomic write conflicts and rejects invalid replies" do
    assert {:error, :conflict} =
             Redis.compare_and_swap("key", :not_found, "value", command_fn: fn _ -> {:ok, 0} end)

    for reply <- [{:ok, "OK"}, {:ok, nil}, :invalid] do
      assert {:error, {:indeterminate, {:invalid_redis_result, ^reply}}} =
               Redis.compare_and_swap("key", :not_found, "value", command_fn: fn _ -> reply end)
    end
  end

  test "rejects TTL because records do not expire automatically" do
    observer = self()

    for ttl <- [1, 0, -1, "1000"] do
      assert_raise ArgumentError, ~r/supports only :command_fn and :prefix/, fn ->
        Redis.compare_and_swap("key", :not_found, "value",
          ttl: ttl,
          command_fn: fn command -> send(observer, {:unexpected, command}) end
        )
      end

      assert_raise ArgumentError, ~r/supports only :command_fn and :prefix/, fn ->
        Redis.put("key", "value",
          ttl: ttl,
          command_fn: fn command -> send(observer, {:unexpected, command}) end
        )
      end
    end

    refute_received {:unexpected, _}
  end

  test "validates SET and DEL replies" do
    for reply <- [{:ok, nil}, {:ok, 1}, {:ok, "QUEUED"}, :invalid] do
      assert {:error, {:invalid_redis_result, ^reply}} =
               Redis.put("key", "value", command_fn: fn _command -> reply end)
    end

    for reply <- [{:ok, "1"}, {:ok, -1}, {:ok, nil}, :invalid] do
      assert {:error, {:invalid_redis_result, ^reply}} =
               Redis.delete("key", command_fn: fn _command -> reply end)
    end

    assert :ok = Redis.put("key", "value", command_fn: fn _command -> {:ok, "OK"} end)
    assert :ok = Redis.delete("key", command_fn: fn _command -> {:ok, 0} end)
    assert :ok = Redis.delete("key", command_fn: fn _command -> {:ok, 2} end)
  end

  test "validates adapter options" do
    command_fn = fn _command -> {:ok, "OK"} end

    assert :ok = Redis.validate_options(command_fn: command_fn, prefix: "custom")
    assert {:error, _reason} = Redis.validate_options(command_fn: command_fn, ttl: 1)

    assert {:error, "options must be unique"} =
             Redis.validate_options(command_fn: command_fn, prefix: "a", prefix: "b")

    assert {:error, _reason} = Redis.validate_options([])
    assert {:error, _reason} = Redis.validate_options(command_fn: command_fn, prefix: :invalid)
    assert {:error, _reason} = Redis.validate_options([:not_keyword])
  end

  test "propagates Redis command errors" do
    failing = [command_fn: fn _command -> {:error, :connection_closed} end]

    assert {:error, :connection_closed} = Redis.get("key", failing)
    assert {:error, :connection_closed} = Redis.put("key", "value", failing)

    assert {:error, {:indeterminate, :connection_closed}} =
             Redis.compare_and_swap("key", :not_found, "value", failing)

    assert {:error, :connection_closed} = Redis.delete("key", failing)
  end
end
