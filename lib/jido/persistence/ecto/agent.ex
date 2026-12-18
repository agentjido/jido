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

    @doc false
    def table_name("jido_persistence_records"), do: "jido_agents"
    def table_name(source), do: source <> "_agents"
  end
end
