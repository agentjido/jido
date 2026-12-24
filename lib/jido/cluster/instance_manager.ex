defmodule Jido.Cluster.InstanceManager do
  @moduledoc """
  Manage a fixed catalogue of string keys across connected Jido nodes.

  Each key maps to the stable `Jido.Agent.Address` with the manager's
  namespace and the key as its ID. A `Jido.Instance.Mesh` authority owns
  placement, admission and Store writes for those Addresses.

  Start one manager on the Store node. Add a Jido child with `options/1` on
  each node, then create each Agent once. A manager is referenced by its PID
  or by its `:name`. The name resolves on the manager's node and on every
  participant that runs the Jido instance it configures. A lost authority
  requires a coordinated restart of every participant. Planned moves are the
  default. Pass `failover: :automatic` to revoke a disconnected member and
  assign its keys to survivors.

  Unclustered applications do not start this process. The clustering guide in
  `docs/guides/fixed-home-clustering.md` covers recovery limits and migration
  from the standalone `jido_cluster` package.
  """
  alias Jido.Agent.Address
  alias Jido.Instance.{Mesh, RuntimeStore}

  @typedoc "The manager PID, or the `:name` given to `start_link/1`."
  @type manager :: pid() | atom()

  @owner_timeout 10_000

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
  @spec options(manager()) :: keyword() | {:error, term()}
  def options(manager), do: with_authority(manager, &Mesh.options/1)

  @doc "Read the topology version and member nodes."
  @spec topology(manager()) :: {:ok, pos_integer(), [node()]} | {:error, term()}
  def topology(manager), do: with_authority(manager, &Mesh.topology/1)

  @doc """
  Summarize placement: version, members, failover mode, evicted nodes, the
  number of keys in `:addresses`, the key count per owner, admitted requests
  and whether a planned change is pending. See `Jido.Instance.Mesh.stats/1`.
  """
  @spec stats(manager()) :: {:ok, map()} | {:error, term()}
  def stats(manager), do: with_authority(manager, &Mesh.stats/1)

  @doc "Locate the primary for a configured key."
  @spec owner_node(manager(), String.t()) :: node() | {:error, term()}
  def owner_node(manager, key) do
    with {:ok, mesh, _, address} <- resolve(manager, key), {:ok, owner, _} <- Mesh.owner(mesh, address), do: owner
  end

  @doc "Create a durable Agent once on its current primary."
  @spec create(manager(), String.t(), module()) :: {:ok, Address.t()} | {:error, term()}
  def create(manager, key, module), do: on_owner(manager, key, :create, [module])

  @doc """
  Activate the key's Agent on its owner and return its PID.

  The PID stays valid until the key moves. Route later work by key.
  """
  @spec get(manager(), String.t()) :: {:ok, pid()} | {:error, term()}
  def get(manager, key), do: on_owner(manager, key, :get, [])

  @doc "Return the resident activation on the key's owner without starting it."
  @spec whereis(manager(), String.t()) :: {:ok, pid()} | {:error, term()}
  def whereis(manager, key) do
    case on_owner(manager, key, :whereis, []) do
      {:error, {:cluster_outcome_unknown, :whereis}} -> {:error, :cluster_unavailable}
      result -> result
    end
  end

  @doc """
  Stop the key's resident activation and keep its durable record.

  A running Turn finishes first. The next call restores the Agent.
  """
  @spec stop(manager(), String.t()) :: :ok | {:error, term()}
  def stop(manager, key), do: on_owner(manager, key, :stop, [])

  @doc false
  @spec create_local(pid(), atom(), Address.t(), module()) :: {:ok, Address.t()} | {:error, term()}
  def create_local(manager, instance, address, module), do: local(:create, manager, instance, address, [module])

  @doc false
  @spec local(atom(), pid(), atom(), Address.t(), list()) :: term()
  def local(op, mesh, instance, address, args) do
    with :ok <- Mesh.check_member(mesh, instance), do: run_local(op, mesh, instance, address, args)
  end

  defp run_local(:create, _mesh, instance, address, [module]), do: Jido.create_agent(instance, address, module)
  defp run_local(:get, _mesh, instance, address, []), do: Jido.activate_agent(instance, address)
  defp run_local(:whereis, _mesh, instance, address, []), do: Jido.resolve_agent(instance, address)

  defp run_local(:stop, mesh, instance, address, []) do
    case Mesh.owner(mesh, address) do
      {:ok, host, epoch} when host == node() ->
        Mesh.admitted(mesh, address, epoch, fn -> stop_resident(instance, address) end)

      {:ok, _other, _epoch} ->
        {:error, :cluster_not_home}

      error ->
        error
    end
  end

  defp stop_resident(instance, address) do
    case Jido.resolve_agent(instance, address) do
      {:ok, pid} -> Jido.stop_agent(instance, pid, partition: address.partition)
      {:error, :not_found} -> :ok
    end
  end

  @doc "Send one Signal from a participant. Returns the v3 TurnResult."
  @spec call(manager(), String.t(), Jido.Signal.t(), timeout() | keyword()) ::
          {:ok, Jido.AgentServer.TurnResult.t()} | {:error, term()}
  def call(manager, key, signal, opts \\ 5_000) do
    with {:ok, mesh, instance, address} <- resolve(manager, key),
         :ok <- Mesh.check_member(mesh, instance),
         do: Jido.call(instance, address, signal, opts)
  end

  @doc """
  Send one Signal from a participant without waiting for its Turn.

  Returns `:ok` after the owner admits the Signal. The owner holds the
  admission until the Turn settles, so a planned move waits for it.
  """
  @spec cast(manager(), String.t(), Jido.Signal.t()) :: :ok | {:error, term()}
  def cast(manager, key, signal) do
    with {:ok, mesh, instance, address} <- resolve(manager, key),
         :ok <- Mesh.check_member(mesh, instance),
         do: Jido.cast(instance, address, signal)
  end

  @doc "Move affected keys to the supplied membership after a controlled stop."
  @spec reconfigure(manager(), pos_integer(), [node()]) :: {:ok, [String.t()]} | {:error, term()}
  def reconfigure(manager, version, nodes) do
    with {:ok, mesh} <- authority(manager),
         {:ok, moved} <- Mesh.reconfigure(mesh, version, nodes),
         do: {:ok, Enum.sort(Enum.map(moved, & &1.id))}
  end

  defp on_owner(manager, key, op, args) do
    with {:ok, mesh, instance, address} <- resolve(manager, key),
         {:ok, owner, _} <- Mesh.owner(mesh, address) do
      :erpc.call(owner, __MODULE__, :local, [op, mesh, instance, address, args], @owner_timeout)
    end
  catch
    _, _ -> {:error, {:cluster_outcome_unknown, op}}
  end

  defp with_authority(manager, fun) do
    with {:ok, mesh} <- authority(manager), do: fun.(mesh)
  end

  defp authority(mesh) when is_pid(mesh), do: {:ok, mesh}

  defp authority(name) when is_atom(name) do
    with nil <- Process.whereis(Module.concat(name, MeshAuthority)),
         {_, %{mesh: mesh}} <- RuntimeStore.instance_cluster(name) do
      {:ok, mesh}
    else
      mesh when is_pid(mesh) -> {:ok, mesh}
      _ -> {:error, :cluster_unavailable}
    end
  end

  defp resolve(manager, key) do
    with {:ok, mesh} <- authority(manager),
         options when is_list(options) <- Mesh.options(mesh),
         {:ok, address} <- Address.new(namespace: options[:namespace], id: key) do
      {:ok, mesh, options[:name], address}
    end
  end
end
