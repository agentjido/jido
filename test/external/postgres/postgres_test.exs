Code.require_file("../support/docker.exs", __DIR__)

defmodule Jido.Persistence.External.PostgresTest do
  use Jido.Test.Case, async: false

  @moduletag :service
  @moduletag timeout: 120_000

  use Jido.Test.Persistence.Contracts.Store

  defmodule Repo do
    use Ecto.Repo, otp_app: :jido, adapter: Ecto.Adapters.Postgres
  end

  defmodule CustomRecord do
    use Ecto.Schema

    @primary_key {:key, :binary, autogenerate: false, source: :id}
    schema "custom_records" do
      field(:value, :binary, source: :payload)
      field(:write_token, :binary, source: :version)
    end
  end

  defmodule Increment do
    use Jido.Action, name: "postgres_increment"

    @impl true
    def run(%{value: value}, _context), do: {:ok, %{value: value + 1}}
  end

  defmodule ExampleFlow do
    use Jido.Flow, name: "postgres_delete_flow"

    flow do
      step "increment", action: Increment, params: %{value: input(:value)}
      output result("increment")
    end
  end

  for layout <- [:separate, :packed] do
    test "a separate job deletes all #{layout} standalone execution rows", %{store: store} do
      persistence = [store: store, direct_execution_layout: unquote(layout)]
      name = :postgres_delete_test
      start_supervised!({Jido, name: name, namespace: "postgres-delete", persistence: persistence}, id: name)
      before_count = Repo.aggregate(Jido.Persistence.Ecto.Record, :count)
      assert {:ok, %{ref: ref}} = Jido.Durable.start(name, ExampleFlow, signal("run", %{value: 1}))
      assert {:ok, %{value: 2}} = Jido.Durable.result(name, ref)
      assert Repo.aggregate(Jido.Persistence.Ecto.Record, :count) > before_count
      assert :ok = Task.await(Task.async(fn -> Jido.Durable.delete(name, ref) end))
      assert {:error, :not_found} = Jido.Durable.delete(name, ref)
      assert Repo.aggregate(Jido.Persistence.Ecto.Record, :count) == before_count
    end
  end

  test "the packed insert checks and writes the configured table in the same schema" do
    Repo.query!("CREATE SCHEMA packed_test")

    Repo.query!(
      "CREATE TABLE packed_test.custom_records (id bytea PRIMARY KEY, payload bytea NOT NULL, version bytea NOT NULL)"
    )

    opts = [repo: Repo, schema: CustomRecord, repo_options: [prefix: "packed_test"]]
    persistence = [store: {Jido.Persistence.Ecto, opts}, direct_execution_layout: :packed]
    name = :postgres_packed_prefix
    start_supervised!({Jido, name: name, namespace: "postgres-prefix", persistence: persistence}, id: name)

    assert {:ok, %{state: :completed, ref: ref}} = Jido.Durable.start(name, ExampleFlow, signal("run", %{value: 1}))
    assert {:ok, %{value: 2}} = Jido.Durable.result(name, ref)
    assert :ok = Jido.Durable.delete(name, ref)
  end

  setup_all do
    container =
      Jido.Test.External.Docker.start!(
        "postgres:17-alpine",
        5432,
        [
          env: [
            POSTGRES_PASSWORD: "jido-system-only",
            POSTGRES_DB: "jido_system"
          ]
        ],
        &on_exit/1
      )

    start_supervised!(
      {Repo,
       hostname: "127.0.0.1",
       port: container.port,
       username: "postgres",
       password: "jido-system-only",
       database: "jido_system",
       pool_size: 4,
       log: false}
    )

    eventually(
      fn ->
        case Ecto.Adapters.SQL.query(Repo, "SELECT 1", []) do
          {:ok, %{rows: [[1]]}} -> true
          _other -> nil
        end
      end,
      timeout: 30_000
    )

    Ecto.Migrator.up(Repo, 2_026_090_901, Jido.Persistence.Ecto.Migration, log: false)
    {:ok, store: {Jido.Persistence.Ecto, repo: Repo}}
  end
end
