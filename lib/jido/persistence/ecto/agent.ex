if Code.ensure_loaded?(Ecto.Schema) do
  defmodule Jido.Persistence.Ecto.Agent do
    @moduledoc """
    Current persisted Agent records, including tombstones.

    Use the namespace, partition and Agent ID to find an address. An active
    record can belong to a stopped Agent. The timestamps describe storage
    writes. Only Jido should write this table.
    """

    use Ecto.Schema

    @primary_key {:key, :binary, autogenerate: false}
    schema "jido_agents" do
      field(:namespace, :string)
      field(:partition, :string)
      field(:agent_id, :string)
      field(:agent_module, :string)
      field(:record_kind, :string)
      field(:revision, :integer)
      field(:agent_revision, :integer)
      field(:state, :map, redact: true)
      field(:state_format, :string)
      field(:turn_id, :string)
      field(:turn_status, :string)
      field(:recovery, :binary, redact: true)
      field(:write_token, :binary, redact: true)
      timestamps(type: :utc_datetime_usec)
    end

    @doc "Returns the Agent table name for a byte table source and an Ecto adapter."
    @spec table_name(String.t(), module()) :: String.t()
    def table_name(source, Ecto.Adapters.SQLite3), do: name(String.downcase(source, :ascii))

    # Leave space for "_agents_address" in the PostgreSQL identifier limit.
    # Otherwise the index name can truncate to the same name as its table.
    def table_name(source, Ecto.Adapters.Postgres) when byte_size(source) > 48 do
      id = :crypto.hash(:sha256, source) |> Base.url_encode64(padding: false)
      "jido_" <> id <> "_rows"
    end

    def table_name(source, _adapter), do: name(source)

    # The default name is also the natural suffix of a custom table called
    # "jido". These byte stores must never share an Agent table.
    defp name("jido_persistence_records"), do: "jido_agents"
    defp name("jido"), do: "jido_agent_rows"
    defp name(source), do: source <> "_agents"
  end
end
