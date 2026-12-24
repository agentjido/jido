defmodule Jido.Persistence.AgentBackend do
  @moduledoc false

  alias Jido.Agent.Address
  alias Jido.Persistence.{Binary, Config, Ecto, NamespaceManifest, Store}

  # The persistence layer owns record invariants. Backends own their representation
  # and the opaque condition returned by a single authoritative read.
  @callback read(Config.t(), Address.t(), keyword()) ::
              {:ok, map(), Store.condition()} | {:error, term()}
  @callback prepare(Config.t(), Address.t(), Store.condition(), map()) :: {:ok, map() | binary()} | {:error, term()}
  @callback write(Config.t(), Address.t(), Store.condition(), map() | binary()) ::
              :ok | {:error, term()}

  defp backend(%Config{store: {Ecto, _opts}}), do: Ecto.Agents
  defp backend(%Config{}), do: Binary

  @spec read(Config.t(), Address.t(), keyword()) :: {:ok, map(), Store.condition()} | {:error, term()}
  def read(config, address, opts \\ []) do
    backend(config).read(config, address, opts)
  end

  @spec write(Config.t(), Address.t(), :pinned | :missing, Store.condition(), map()) :: :ok | {:error, term()}
  def write(config, address, manifest, condition, record) do
    adapter = backend(config)

    with {:ok, value} <- adapter.prepare(config, address, condition, record),
         :ok <- NamespaceManifest.confirm(config, address.namespace, manifest) do
      adapter.write(config, address, condition, value)
    end
  end
end
