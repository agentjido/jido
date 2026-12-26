defmodule Jido.Cluster.InstanceManager do
  @moduledoc """
  Place and call durable Agents by key across connected Jido nodes.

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

  @typedoc "A string key, or any term when the manager has a `:key_id` encoder."
  @type key :: term()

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

  Pass `standby: 1` with automatic failover to activate a lost member's keys
  on their new owners at once. Pass `on_authority_loss: :stop` to make each
  participant stop its resident activations while it cannot reach this
  authority; they restore on the next call after the link returns.

  Pass `keys: :dynamic` to admit each key when `create/3` creates it. A new
  authority then recovers the keys from the Store's Agent records, so the
  Store must support `scan`. Keys are strings by default. Pass
  `key_id: {module, function}` to encode other application keys: the
  function receives the key and returns a stable, nonempty string ID.

  Pass `rebalance: [candidates: nodes_or_fun, cooldown: ms]` to add a
  candidate node as a member once it connects and runs this instance. Only
  the keys that the new node wins move, through the same drain as
  `reconfigure/3`. Joins start at least one cooldown apart, a busy key delays
  a join until a later attempt, and an evicted node never joins. See
  `Jido.Instance.Mesh.start_link/1`.

  Pass `authority_lease: [ttl: ms]` to hold a lease record in the Store. A
  second manager for the same namespace and Store cannot start while the
  lease is held. The manager renews it every third of the TTL and stops when
  it cannot renew before expiry. If startup takes too long for the first
  renewal, it returns `{:error, :authority_lease_lost}`. Node clocks must
  agree to well within the TTL. A clean stop releases the manager's own
  lease. After a crash or a failed release, a replacement must wait for
  the last lease to expire.
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    namespace = Keyword.fetch!(opts, :namespace)
    key_id = Keyword.get(opts, :key_id)

    with {:ok, addresses} <- addresses(Keyword.fetch!(opts, :keys), namespace, key_id) do
      Mesh.start_link(
        instance: Keyword.fetch!(opts, :name),
        namespace: namespace,
        addresses: addresses,
        key_id: key_id,
        members: Keyword.fetch!(opts, :members),
        failover: Keyword.get(opts, :failover, :manual),
        standby: Keyword.get(opts, :standby, 0),
        on_authority_loss: Keyword.get(opts, :on_authority_loss),
        rebalance: Keyword.get(opts, :rebalance),
        authority_lease: Keyword.get(opts, :authority_lease),
        store: Keyword.fetch!(opts, :store)
      )
    end
  end

  defp addresses(:dynamic, _namespace, _key_id), do: {:ok, :dynamic}

  defp addresses(keys, namespace, key_id) when is_list(keys) do
    Enum.reduce_while(Enum.reverse(keys), {:ok, []}, fn key, {:ok, acc} ->
      case encode(key_id, key) do
        {:ok, id} -> {:cont, {:ok, [Address.new!(namespace: namespace, id: id) | acc]}}
        error -> {:halt, error}
      end
    end)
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
  @spec owner_node(manager(), key()) :: node() | {:error, term()}
  def owner_node(manager, key) do
    with {:ok, mesh, _, address} <- resolve(manager, key), {:ok, owner, _} <- Mesh.owner(mesh, address), do: owner
  end

  @doc "Create a durable Agent once on its current primary."
  @spec create(manager(), key(), module()) :: {:ok, Address.t()} | {:error, term()}
  def create(manager, key, module), do: on_owner(manager, key, :create, [module])

  @doc """
  Activate the key's Agent on its owner and return its PID.

  The PID stays valid until the key moves. Route later work by key.
  """
  @spec get(manager(), key()) :: {:ok, pid()} | {:error, term()}
  def get(manager, key), do: on_owner(manager, key, :get, [])

  @doc "Return the resident activation on the key's owner without starting it."
  @spec whereis(manager(), key()) :: {:ok, pid()} | {:error, term()}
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
  @spec stop(manager(), key()) :: :ok | {:error, term()}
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
  @spec call(manager(), key(), Jido.Signal.t(), timeout() | keyword()) ::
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
  @spec cast(manager(), key(), Jido.Signal.t()) :: :ok | {:error, term()}
  def cast(manager, key, signal) do
    with {:ok, mesh, instance, address} <- resolve(manager, key),
         :ok <- Mesh.check_member(mesh, instance),
         do: Jido.cast(instance, address, signal)
  end

  @doc """
  Move affected keys to the supplied membership after a controlled stop.
  Returns the moved Address IDs.

  Pass `warm: true` to activate each moved key on its new owner after the
  change is published, so the first call does not wait for a restore. A
  failed warm activation leaves the change in place; the next call restores.
  """
  @spec reconfigure(manager(), pos_integer(), [node()], keyword()) :: {:ok, [String.t()]} | {:error, term()}
  def reconfigure(manager, version, nodes, opts \\ []) do
    with {:ok, mesh} <- authority(manager),
         {:ok, moved} <- Mesh.reconfigure(mesh, version, nodes) do
      if Keyword.get(opts, :warm, false), do: warm(mesh, moved)
      {:ok, Enum.sort(Enum.map(moved, & &1.id))}
    end
  end

  defp warm(mesh, addresses) do
    with {:ok, %{instance: instance}} <- Mesh.catalogue(mesh) do
      for address <- addresses, {:ok, owner, _} <- [Mesh.owner(mesh, address)] do
        try do
          :erpc.call(owner, __MODULE__, :local, [:get, mesh, instance, address, []], @owner_timeout)
        catch
          _, _ -> {:error, :cluster_unavailable}
        end
      end
    end
  end

  defp on_owner(manager, key, op, args) do
    with {:ok, mesh, instance, address} <- resolve(manager, key),
         {:ok, owner, _} <- owner(op, mesh, address) do
      :erpc.call(owner, __MODULE__, :local, [op, mesh, instance, address, args], @owner_timeout)
    end
  catch
    _, _ -> {:error, {:cluster_outcome_unknown, op}}
  end

  # Only creation admits a new key to a dynamic catalogue.
  defp owner(:create, mesh, address) do
    with {:error, :not_found} <- Mesh.owner(mesh, address), do: Mesh.register(mesh, address)
  end

  defp owner(_op, mesh, address), do: Mesh.owner(mesh, address)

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
         {:ok, catalogue} <- Mesh.catalogue(mesh),
         {:ok, id} <- encode(catalogue.key_id, key),
         {:ok, address} <- Address.new(namespace: catalogue.namespace, id: id) do
      {:ok, mesh, catalogue.instance, address}
    end
  end

  defp encode(nil, key) when is_binary(key), do: {:ok, key}
  defp encode(nil, _key), do: {:error, :invalid_key}

  defp encode({module, function}, key) do
    case apply(module, function, [key]) do
      id when is_binary(id) and id != "" -> {:ok, id}
      _ -> {:error, :invalid_key}
    end
  end
end
