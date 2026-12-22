defmodule Jido.Persistence.ETSTest do
  use ExUnit.Case, async: true

  alias Jido.Persistence.ETS

  defp unique_table(name) do
    table = :"test_persistence_#{name}_#{System.unique_integer([:positive])}"
    records = :"#{table}_records"

    on_exit(fn ->
      if :ets.whereis(records) != :undefined, do: :ets.delete(records)
    end)

    table
  end

  test "conditional writes require the exact bytes or an absent key" do
    opts = [table: unique_table(:cas)]
    assert {:error, :conflict} = ETS.compare_and_swap("key", <<0>>, <<1>>, opts)
    assert :ok = ETS.compare_and_swap("key", :not_found, <<0, 255>>, opts)
    assert {:error, :conflict} = ETS.compare_and_swap("key", :not_found, <<1>>, opts)
    assert {:error, :conflict} = ETS.compare_and_swap("key", <<0>>, <<1>>, opts)
    assert {:ok, <<0, 255>>} = ETS.get("key", opts)
    assert :ok = ETS.compare_and_swap("key", <<0, 255>>, <<1>>, opts)
    assert {:ok, <<1>>} = ETS.get("key", opts)
    assert :ok = ETS.delete("key", opts)
    assert {:error, :conflict} = ETS.compare_and_swap("key", <<1>>, <<2>>, opts)
  end

  test "one concurrent writer wins for each expected value" do
    opts = [table: unique_table(:cas)]

    for {expected, round} <- [{:not_found, 1}, {<<0, 255>>, 2}] do
      if round == 2, do: assert(:ok = ETS.put("key", expected, opts))

      results =
        1..8
        |> Task.async_stream(
          fn n ->
            value = <<round, n>>
            {ETS.compare_and_swap("key", expected, value, opts), value}
          end,
          max_concurrency: 8,
          timeout: 10_000
        )
        |> Enum.map(fn {:ok, result} -> result end)

      assert [{:ok, winner}] = Enum.filter(results, &match?({:ok, _}, &1))
      assert Enum.count(results, &match?({{:error, :conflict}, _}, &1)) == 7
      assert {:ok, ^winner} = ETS.get("key", opts)
    end
  end

  test "gets, replaces, and deletes binary values" do
    opts = [table: unique_table(:lifecycle)]

    assert {:error, :not_found} = ETS.get("key", opts)
    assert :ok = ETS.put("key", <<1>>, opts)
    assert {:ok, <<1>>} = ETS.get("key", opts)
    assert :ok = ETS.put("key", <<2>>, opts)
    assert {:ok, <<2>>} = ETS.get("key", opts)
    assert :ok = ETS.delete("key", opts)
    assert {:error, :not_found} = ETS.get("key", opts)
    assert :ok = ETS.delete("key", opts)
  end

  test "isolates persistence tables" do
    opts_a = [table: unique_table(:a)]
    opts_b = [table: unique_table(:b)]

    assert :ok = ETS.put("key", "a", opts_a)
    assert :ok = ETS.put("key", "b", opts_b)
    assert {:ok, "a"} = ETS.get("key", opts_a)
    assert {:ok, "b"} = ETS.get("key", opts_b)
  end

  test "the supervised ETS owner creates the table on demand" do
    opts = [table: unique_table(:on_demand)]
    table = :"#{Keyword.fetch!(opts, :table)}_records"
    owner = Process.whereis(Jido.Persistence.ETS.Owner)

    caller = spawn(fn -> :ok = ETS.put("key", "value", opts) end)

    monitor = Process.monitor(caller)
    assert_receive {:DOWN, ^monitor, :process, ^caller, _reason}
    assert :ets.info(table, :owner) == owner
    assert {:ok, "value"} = ETS.get("key", opts)
  end

  test "validates keyword options without creating dynamic atoms" do
    assert :ok = ETS.validate_options([])
    assert :ok = ETS.validate_options(table: :valid_table)
    assert {:error, _reason} = ETS.validate_options(table: "invalid")
    assert {:error, "options must be unique"} = ETS.validate_options(table: :a, table: :b)
    assert {:error, "supports only the :table option"} = ETS.validate_options(table: :a, path: "/tmp")
    assert {:error, _reason} = ETS.validate_options([:not_keyword])
  end

  test "operations reject binary table names without creating derived atoms" do
    operations = [
      {:get, fn opts -> ETS.get("key", opts) end},
      {:put, fn opts -> ETS.put("key", "value", opts) end},
      {:compare_and_swap, fn opts -> ETS.compare_and_swap("key", :not_found, "value", opts) end},
      {:delete, fn opts -> ETS.delete("key", opts) end}
    ]

    for {operation, call} <- operations do
      table = "test_persistence_invalid_#{operation}_#{System.unique_integer([:positive])}"
      records = "#{table}_records"

      assert_raise ArgumentError, fn -> String.to_existing_atom(records) end

      assert_raise ArgumentError, "Jido.Persistence.ETS :table must be an atom", fn ->
        call.(table: table)
      end

      assert_raise ArgumentError, fn -> String.to_existing_atom(records) end
    end
  end

  test "does not disguise an ETS access error as a missing value" do
    table = unique_table(:private)
    records = :"#{table}_records"
    owner = self()

    pid =
      spawn(fn ->
        :ets.new(records, [:named_table, :private, :set])
        send(owner, {:ready, self()})

        receive do
          :stop -> :ok
        end
      end)

    assert_receive {:ready, ^pid}

    assert_raise ArgumentError, fn ->
      ETS.get("key", table: table)
    end

    monitor = Process.monitor(pid)
    send(pid, :stop)
    assert_receive {:DOWN, ^monitor, :process, ^pid, :normal}, 1_000
  end
end
