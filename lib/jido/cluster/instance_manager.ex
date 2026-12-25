defmodule Jido.Cluster.InstanceManager do
  @moduledoc """
  Manage a fixed catalogue of string keys across connected Jido nodes.

  Each key maps to the stable `Jido.Agent.Address` with the manager's
  namespace and the key as its ID. A `Jido.Instance.Mesh` authority owns
  placement, admission and Store writes for those Addresses.

  Start one manager on the Store node. Add a Jido child with `options/1` on
  each node, then create each Agent once. Keep the manager PID for the life
  of the group. A lost authority requires a coordinated restart of every
  participant. Planned moves are the default. Pass `failover: :automatic` to
  revoke a disconnected member and assign its keys to survivors.

  Unclustered applications do not start this process. The clustering guide in
  `docs/guides/fixed-home-clustering.md` covers recovery limits and migration
  from the standalone `jido_cluster` v3 profile.
  """
  alias Jido.Agent.Address
  alias Jido.Instance.Mesh

  @doc "Supervise the authority without silently replacing its identity."
  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts) do
    %{id: {__MODULE__, Keyword.fetch!(opts, :name)}, start: {__MODULE__, :start_link, [opts]}, restart: :temporary}
  end

  @doc """
  Start one authority with :name, :namespace, :keys, :members and :store.

  Set `failover: :automatic` to revoke disconnected members and restore
  their Agents on survivors. Leave it unset for planned moves only.
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    addresses =
      for key <- Keyword.fetch!(opts, :keys), do: Address.new!(namespace: Keyword.fetch!(opts, :namespace), id: key)

    Mesh.start_link(
      instance: Keyword.fetch!(opts, :name),
      addresses: addresses,
      members: Keyword.fetch!(opts, :members),
      failover: Keyword.get(opts, :failover, :manual),
      store: Keyword.fetch!(opts, :store)
    )
  end

  @doc "Get the Jido instance options for a participant."
  @spec options(pid()) :: keyword() | {:error, term()}
  defdelegate options(manager), to: Mesh

  @doc "Read the topology version and member nodes."
  @spec topology(pid()) :: {:ok, pos_integer(), [node()]} | {:error, term()}
  defdelegate topology(manager), to: Mesh

  @doc "Locate the primary for a configured key."
  @spec owner_node(pid(), String.t()) :: node() | {:error, term()}
  def owner_node(manager, key) do
    with {:ok, _, address} <- resolve(manager, key), {:ok, owner, _} <- Mesh.owner(manager, address), do: owner
  end

  @doc "Create a durable Agent once on its current primary."
  @spec create(pid(), String.t(), module()) :: {:ok, Address.t()} | {:error, term()}
  def create(manager, key, module) do
    with {:ok, instance, address} <- resolve(manager, key),
         {:ok, owner, _} <- Mesh.owner(manager, address) do
      :erpc.call(owner, __MODULE__, :create_local, [manager, instance, address, module], 10_000)
    end
  catch
    _, _ -> {:error, {:cluster_outcome_unknown, :create}}
  end

  @doc false
  @spec create_local(pid(), atom(), Address.t(), module()) :: {:ok, Address.t()} | {:error, term()}
  def create_local(manager, instance, address, module) do
    with :ok <- Mesh.check_member(manager, instance), do: Jido.create_agent(instance, address, module)
  end

  @doc "Send one Signal from a participant. Returns the v3 TurnResult."
  @spec call(pid(), String.t(), Jido.Signal.t(), timeout() | keyword()) ::
          {:ok, Jido.AgentServer.TurnResult.t()} | {:error, term()}
  def call(manager, key, signal, opts \\ 5_000) do
    with {:ok, instance, address} <- resolve(manager, key),
         :ok <- Mesh.check_member(manager, instance),
         do: Jido.call(instance, address, signal, opts)
  end

  @doc "Move affected keys to the supplied membership after a controlled stop."
  @spec reconfigure(pid(), pos_integer(), [node()]) :: {:ok, [String.t()]} | {:error, term()}
  def reconfigure(manager, version, nodes) do
    with {:ok, moved} <- Mesh.reconfigure(manager, version, nodes), do: {:ok, Enum.sort(Enum.map(moved, & &1.id))}
  end

  defp resolve(manager, key) do
    with options when is_list(options) <- options(manager),
         {:ok, address} <- Address.new(namespace: options[:namespace], id: key) do
      {:ok, options[:name], address}
    end
  end
end
