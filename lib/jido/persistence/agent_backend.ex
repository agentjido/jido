defmodule Jido.Persistence.AgentBackend do
  @moduledoc false

  alias Jido.Agent.Address
  alias Jido.Persistence.{Binary, Config, Ecto, NamespaceManifest, Store}

  # The persistence layer owns record invariants. Backends own their representation
  # and the opaque condition returned by a single authoritative read.
  @callback read(Config.t(), Address.t(), keyword()) ::
              {:ok, map(), Store.condition()} | {:error, term()}
  @callback prepare(Config.t(), map()) :: {:ok, map() | binary()} | {:error, term()}
  @callback write(Config.t(), Address.t(), Store.condition(), map() | binary()) ::
              :ok | {:error, term()}

  defp backend(%Config{store: {Ecto, _opts}}), do: Ecto.Agents
  defp backend(%Config{}), do: Binary

  def read(config, address, opts \\ []) do
    case backend(config).read(config, address, opts) do
      {:error, :not_found} when elem(config.store, 0) == Ecto ->
        # Never mistake a pre-SQL namespace for an empty set of Agents.
        with {:ok, _status} <- NamespaceManifest.check(config, address.namespace), do: {:error, :not_found}

      result ->
        result
    end
  end

  def write(config, address, manifest, condition, record) do
    adapter = backend(config)

    with {:ok, value} <- adapter.prepare(config, record),
         :ok <- NamespaceManifest.confirm(config, address.namespace, manifest) do
      adapter.write(config, address, condition, value)
    end
  end
end
