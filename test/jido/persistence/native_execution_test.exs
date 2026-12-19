defmodule Jido.Persistence.NativeExecutionTest do
  use ExUnit.Case, async: false

  alias Jido.Persistence.{Config, NamespaceManifest}
  alias Jido.Persistence.Ecto, as: SQL
  alias Jido.Test.Persistence.{EctoRepo, EctoSupport}

  defmodule Upgrade do
    use Ecto.Migration
    def up, do: SQL.Migration.up(from: 2, version: 3)
    def down, do: SQL.Migration.down(from: 2, version: 3)
  end

  setup do
    path = EctoSupport.database_path(:native_execution)
    start_supervised!({EctoRepo, EctoSupport.repo_start_options(path)})
    EctoSupport.migrate!()
    on_exit(fn -> EctoSupport.remove_database(path) end)
    %{store: {SQL, repo: EctoRepo}}
  end

  test "native execution storage is opt-in and cannot reinterpret a binary namespace", %{store: store} do
    assert {:ok, profile} = Config.open(store: store, execution_layout: :native)
    assert {:ok, binary} = Config.open(store)
    assert {:error, _} = Config.open(store: Jido.Persistence.ETS, execution_layout: :native)
    assert {:error, _} = Config.open(store: store, execution_layout: :native, direct_execution_layout: :packed)
    assert :ok = NamespaceManifest.open(binary, "existing")
    assert {:error, {:persistence_namespace_mismatch, _, _}} = NamespaceManifest.open(profile, "existing")
    assert :ok = NamespaceManifest.open(profile, "fresh")
    assert {:error, {:persistence_namespace_mismatch, _, _}} = NamespaceManifest.open(binary, "fresh")
  end

  test "migration three adds and removes only the execution tables" do
    before = tables()
    assert :ok = Ecto.Migrator.up(EctoRepo, 2_026_090_902, Upgrade, log: false)

    assert tables() -- before ==
             ~w(jido_execution_checkpoints jido_execution_facts jido_execution_tool_receipts jido_execution_waits jido_executions)

    assert :ok = Ecto.Migrator.down(EctoRepo, 2_026_090_902, Upgrade, log: false)
    assert tables() == before
  end

  defp tables do
    EctoRepo.query!("SELECT name FROM sqlite_master WHERE type='table' ORDER BY name").rows |> List.flatten()
  end
end
