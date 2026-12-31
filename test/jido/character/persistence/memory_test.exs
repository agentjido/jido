defmodule Jido.Character.Persistence.MemoryTest do
  # The first-use tests stop the shared table owner.
  use Covenant.Case, component: "jido.plugin.character", async: false
  @moduletag obligation: "jido.plugin.character.I3"

  alias Jido.Character.Persistence.Memory
  alias Jido.Character.Test.SimpleCharacter

  @defn SimpleCharacter.definition()

  test "save/2 stores a character that get/2 returns" do
    {:ok, char} = SimpleCharacter.new(%{id: "mem-get"})

    assert {:ok, %{id: "mem-get"}} = Memory.save(@defn, char)
    assert {:ok, %{id: "mem-get", name: "Simple"}} = Memory.get(@defn, "mem-get")
  end

  test "save/2 keeps partial years across a save and reload" do
    char = SimpleCharacter.new!(%{identity: %{age: 30, age_days: 0}})
    first = SimpleCharacter.evolve!(char, days: 200)
    assert {:ok, saved} = SimpleCharacter.save(first)
    assert {:ok, loaded} = Memory.get(@defn, saved.id)
    assert %{age: 31, age_days: 35} = SimpleCharacter.evolve!(loaded, days: 200).identity
  end

  test "save/2 saves a map with a string id under that id" do
    assert {:ok, %{"id" => "mem-str", id: "mem-str"}} = Memory.save(@defn, %{"id" => "mem-str", "name" => "S"})
    assert {:ok, %{"name" => "S"}} = Memory.get(@defn, "mem-str")
  end

  test "save/2 overwrites a character with the same id" do
    {:ok, char} = SimpleCharacter.new(%{id: "mem-overwrite", name: "First"})
    {:ok, _} = Memory.save(@defn, char)

    {:ok, updated} = SimpleCharacter.update(char, %{name: "Second"})
    {:ok, _} = Memory.save(@defn, updated)

    assert {:ok, %{name: "Second"}} = Memory.get(@defn, "mem-overwrite")
  end

  test "get/2 returns not_found for an unknown id" do
    assert {:error, :not_found} = Memory.get(@defn, "mem-never-saved")
  end

  test "delete/2 removes a character and succeeds when none exists" do
    {:ok, char} = SimpleCharacter.new(%{id: "mem-del"})
    {:ok, _} = Memory.save(@defn, char)

    assert :ok = Memory.delete(@defn, "mem-del")
    assert {:error, :not_found} = Memory.get(@defn, "mem-del")
    assert :ok = Memory.delete(@defn, "mem-never-existed")
  end

  test "the table is owned by a dedicated process, not the caller" do
    assert {:error, :not_found} = Memory.get(@defn, "mem-owner-check")
    owner = Process.whereis(Memory.TableOwner)
    assert is_pid(owner)
    assert owner != self()
    assert :ets.info(Memory, :owner) == owner
  end

  describe "first use" do
    setup do
      if owner = Process.whereis(Memory.TableOwner), do: GenServer.stop(owner)
      assert :ets.whereis(Memory) == :undefined
      :ok
    end

    test "concurrent first saves survive the exit of every caller" do
      tasks =
        for n <- 1..8 do
          char = SimpleCharacter.new!(%{id: "mem-short-lived-#{n}"})

          task =
            Task.async(fn ->
              receive do
                :save -> Memory.save(@defn, char)
              end
            end)

          {task, Process.monitor(task.pid), char}
        end

      for {task, _, _} <- tasks, do: send(task.pid, :save)

      for {task, ref, char} <- tasks do
        assert {:ok, ^char} = Task.await(task)
        assert_receive {:DOWN, ^ref, :process, _, :normal}, 1_000
      end

      for {_, _, char} <- tasks do
        assert {:ok, ^char} = Memory.get(@defn, char.id)
      end
    end

    test "clear_all/0 creates a fresh table after the dedicated owner exits" do
      assert {:ok, _} = Memory.save(@defn, %{id: "mem-restart"})
      owner = :ets.info(Memory, :owner)
      :ok = GenServer.stop(owner)
      assert :ets.whereis(Memory) == :undefined

      assert :ok = Memory.clear_all()
      assert :ets.info(Memory, :owner) == Process.whereis(Memory.TableOwner)
      assert {:error, :not_found} = Memory.get(@defn, "mem-restart")
    end

    test "an old table remains readable until its original owner exits" do
      legacy = start_supervised!({Agent, fn -> :ets.new(Memory, [:named_table, :set, :public]) end})
      :ets.insert(Memory, {{@defn.module, "legacy"}, %{id: "legacy"}})

      assert {:ok, %{id: "legacy"}} = Memory.get(@defn, "legacy")
      owner = Process.whereis(Memory.TableOwner)
      assert is_pid(owner)

      assert :ets.info(Memory, :owner) == legacy
      assert :ok = stop_supervised(Agent)
      assert {:error, :not_found} = Memory.get(@defn, "legacy")
      assert :ets.info(Memory, :owner) == owner
    end
  end

  test "save/1 on a character module uses its configured adapter" do
    {:ok, char} = SimpleCharacter.new(%{id: "mem-macro"})

    assert {:ok, %{id: "mem-macro"}} = SimpleCharacter.save(char)
    assert {:ok, %{id: "mem-macro"}} = Memory.get(@defn, "mem-macro")
  end
end
