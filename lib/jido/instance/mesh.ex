defmodule Jido.Instance.Mesh do
  @moduledoc """
  Experimental placement of durable Agents within one namespace.

  Start exactly one authority on the node that owns the Store. Pass its PID to
  `options/1` on every participant. A disconnected authority stops progress.
  Never replace it until the old authority and every participant have stopped.
  The default `:manual` mode requires confirmed stops for changes of ownership.
  With `failover: :automatic`, the authority revokes a disconnected member's
  grants and assigns its Addresses to survivors. A partition also triggers
  this change. A revoked node name cannot rejoin this authority as an owner.
  Use only the routed Address API for commands. Timers and external effects are
  outside this profile. See the distributed Waterpark example.

  With Ecto, the authority decodes Agent records. Install compatible Agent
  and plugin code on the authority and its peers. For an explicit stored
  upgrade, pass retired module names in `:legacy_modules` to
  `Jido.Persistence.upgrade_agent/5`.
  """
  use GenServer, restart: :temporary
  @agent_prefix "jido:agent:v3:"
  @lease_prefix "jido:mesh-lease:v3:"
  alias Jido.Agent.Address
  alias Jido.Instance.{Cluster, RuntimeStore}
  alias Jido.Instance.Mesh.Gateway
  alias Jido.Persistence.{Config, NamespaceManifest, Store}

  @doc """
  Start the sole authority with :instance, :addresses, :members and :store.

  Pass `addresses: :dynamic` with a `:namespace` to admit Addresses through
  `register/2`. The authority then rebuilds its catalogue at start by scanning
  the Store's Agent records, so the Store must support `scan`. The optional
  `key_id: {module, function}` is returned by `catalogue/1` for callers that
  encode application keys as Address IDs.

  Connect all members before starting with `failover: :automatic`. Only the
  authority can change the owner. Loss of the authority stops progress.
  With `standby: 1`, automatic failover also activates each reassigned
  Address on its new owner at once. With `on_authority_loss: :stop`, each
  participant stops its resident activations while it cannot reach the
  authority.

  Pass `rebalance: [candidates: nodes_or_fun, cooldown: ms]` to add a
  candidate node to the membership when it connects. `:candidates` is a list
  of node names or a function that receives a node and returns `true`. The
  authority queues each connected candidate that is neither a member nor
  evicted, including those connected at start. It runs the `reconfigure/3`
  path for one node at a time, at most once per cooldown (default 5000 ms),
  and retries a refused join after the cooldown. A join succeeds once the node
  runs this instance as a participant and no moving key has an admitted
  request.

  Pass `authority_lease: [ttl: ms]` (at least 30) to hold a lease for the
  namespace in the Store through compare-and-swap. Start fails with
  `{:error, :authority_lease_held}` while another authority's lease is
  unexpired. The authority renews every third of the TTL. It stops with
  `{:shutdown, :authority_lease_lost}` when another authority holds the
  record or when the next renewal would be too late. Startup returns
  `{:error, :authority_lease_lost}` if the first renewal would be too late.
  On a clean stop it expires its own lease by compare-and-swap.
  After a crash or an unsuccessful release, the lease expires at its last
  deadline. Node clocks must agree to well within the TTL.
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    case opts[:instance] do
      name when is_atom(name) and name not in [nil, false, true] ->
        GenServer.start_link(__MODULE__, opts, name: Module.concat(name, MeshAuthority))

      _ ->
        {:error, :invalid_instance}
    end
  end

  @doc "Return the Jido child options shared by all participants."
  @spec options(pid()) :: keyword() | {:error, term()}
  def options(mesh), do: request(mesh, :options)

  @doc "Return the current owner and the generation of this Address."
  @spec owner(pid(), Address.t()) :: {:ok, node(), pos_integer()} | {:error, term()}
  def owner(mesh, address), do: request(mesh, {:owner, address})

  @doc """
  Return the instance name, namespace, catalogue mode (`:fixed` or `:dynamic`)
  and key encoder of this authority.
  """
  @spec catalogue(pid()) :: {:ok, map()} | {:error, term()}
  def catalogue(mesh), do: request(mesh, :catalogue)

  @doc """
  Add an Address to a dynamic catalogue and return its owner and generation.

  A fixed catalogue returns `{:error, :not_found}` for an unknown Address.
  """
  @spec register(pid(), Address.t()) :: {:ok, node(), pos_integer()} | {:error, term()}
  def register(mesh, %Address{} = address), do: request(mesh, {:register, address})

  @doc "Return the membership version and sorted nodes. An empty list means all owners were lost."
  @spec topology(pid()) :: {:ok, pos_integer(), [node()]} | {:error, term()}
  def topology(mesh), do: request(mesh, :topology)

  @doc """
  Summarize the authority's placement state.

  The map holds the membership `:version`, the sorted `:members`, the
  `:failover` mode, the sorted `:evicted` node names, the number of
  `:addresses`, the Address count per owner in `:owners`, the number of
  admitted requests in `:active`, whether a planned change is `:pending` and
  the rebalance candidates waiting to join in `:joining`.
  """
  @spec stats(pid()) :: {:ok, map()} | {:error, term()}
  def stats(mesh), do: request(mesh, :stats)

  @doc "Rank candidate nodes by the Jido Cluster rendezvous score, with stable ties."
  @spec rank(term(), term(), [node()]) :: [node()]
  def rank(manager, key, nodes) do
    nodes
    |> Enum.uniq()
    |> Enum.sort_by(&{-score(manager, key, &1), &1})
  end

  defp score(manager, key, candidate) do
    <<score::64, _::binary>> = :crypto.hash(:sha256, :erlang.term_to_binary({manager, key, candidate}))
    score
  end

  # Validated members are sorted and unique. The first maximum wins ties,
  # just as in rank/3, without sorting the membership for every Address.
  defp primary(address, members) do
    key = {address.partition, address.id}
    Enum.max_by(members, &score(address.namespace, key, &1), fn -> nil end)
  end

  @doc """
  Stop only displaced workers and publish the new placement. Restore on the next call.
  Start joining instances first. Stop leaving instances only after success.
  On an uncertain reply check `topology/1` before attempting another change.
  """
  @spec reconfigure(pid(), pos_integer(), [node()]) :: {:ok, [Address.t()]} | {:error, term()}
  def reconfigure(mesh, version, members) do
    ref = make_ref()

    try do
      with {:ok, instance, moves} <- request(mesh, {:prepare, ref, version, members}),
           :ok <- check_each(members, &remote(&1, :check_member, [mesh, instance])),
           :ok <- drain(mesh, instance, ref, moves) do
        request(mesh, {:publish, ref})
      end
    after
      # Send even on a lost prepare reply. Both messages come from this process.
      request(mesh, {:abort, ref})
    end
  end

  defp drain(mesh, instance, ref, moves) do
    check_each(moves, fn {address, old} ->
      remote(old, :stop_local, [mesh, instance, ref, address])
    end)
  end

  defp check_each(items, check) do
    Enum.reduce_while(items, :ok, fn item, _ ->
      case check.(item) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp remote(target, op, args, module \\ __MODULE__) do
    :erpc.call(target, module, op, args, 10_000)
  catch
    _, _ -> {:error, :cluster_unavailable}
  end

  @doc "Confirm that this node runs the instance with the selected authority."
  @spec check_member(pid(), atom()) :: :ok | {:error, :cluster_unavailable}
  def check_member(mesh, instance) do
    with {pid, %{mesh: ^mesh}} <- RuntimeStore.instance_cluster(instance),
         true <- Cluster.ready?(instance, pid) do
      :ok
    else
      _ -> {:error, :cluster_unavailable}
    end
  end

  @doc false
  def stop_local(mesh, instance, ref, address) do
    with :ok <- check_member(mesh, instance),
         :ok <- Jido.__drain_mesh_worker__(instance, address, mesh, ref),
         {:error, :not_found} <- Jido.resolve_agent(instance, address) do
      request(mesh, {:drained, ref, address})
    else
      {:error, _} = error -> error
      _ -> {:error, :cluster_busy}
    end
  end

  @doc false
  def admitted(mesh, address, epoch, fun) do
    with {:ok, ref} <- request(mesh, {:enter, address, epoch}) do
      try do
        fun.()
      after
        request(mesh, {:leave, ref})
      end
    end
  end

  @doc false
  def request(mesh, message) when is_pid(mesh) do
    GenServer.call(mesh, message, 5_000)
  catch
    :exit, _ -> {:error, :cluster_unavailable}
  end

  @impl true
  def init(opts) do
    # A supervisor's shutdown must reach terminate/2 for a leased authority.
    if opts[:authority_lease], do: Process.flag(:trap_exit, true)

    with {:ok, catalogue, namespace, addresses} <- catalogue_option(opts[:addresses], opts[:namespace]),
         {:ok, key_id} <- key_id_option(opts[:key_id]),
         {:ok, on_loss} <- choice(opts, :on_authority_loss, [nil, :stop]),
         {:ok, standby} <- choice(opts, :standby, [0, 1]),
         {:ok, rebalance} <- rebalance_option(opts[:rebalance]),
         {:ok, members} <- validate_members(opts[:members]),
         mode = Keyword.get(opts, :failover, :manual),
         :ok <- watch_nodes(mode, members, rebalance),
         {:ok, %Config{} = config} <- Config.open(opts[:store]),
         true <- config.codec == Jido.Persistence.Codec.Term,
         :ok <- NamespaceManifest.open(config, namespace),
         {:ok, lease} <- acquire_lease(config, namespace, opts[:authority_lease]),
         {:ok, keys} <- load_catalogue(catalogue, addresses, namespace, config) do
      owners = Map.new(keys, fn {_, address} -> {address, {primary(address, members), 1}} end)

      s = %{
        instance: opts[:instance],
        namespace: namespace,
        catalogue: catalogue,
        key_id: key_id,
        on_authority_loss: on_loss,
        standby: standby,
        config: config,
        members: members,
        failover: mode,
        evicted: MapSet.new(),
        version: 1,
        owners: owners,
        keys: keys,
        pending: nil,
        active: %{},
        rebalance: rebalance,
        lease: lease
      }

      state = Enum.reduce(Node.list(:connected), s, &offer(&2, &1))

      case schedule_renewal(lease) do
        :ok -> {:ok, state}
        {:error, reason} -> {:stop, reason}
      end
    else
      {:error, reason} -> {:stop, reason}
      _ -> {:stop, :invalid_mesh}
    end
  end

  @impl true
  def terminate(reason, %{lease: lease}) do
    if lease && clean_stop?(reason) do
      # The authority no longer processes Store requests. A failed release
      # leaves the previous deadline in force. Never delete a successor's lease.
      with {:ok, condition} <- lease_condition(lease) do
        Store.compare_and_swap(lease.store, lease.key, condition, encode_lease(lease, 0))
      end
    end

    :ok
  end

  defp clean_stop?({:shutdown, reason}), do: reason != :authority_lease_lost
  defp clean_stop?(reason), do: reason in [:normal, :shutdown]

  defp catalogue_option(:dynamic, namespace) do
    case Address.new(namespace: namespace, id: "catalogue") do
      {:ok, address} -> {:ok, :dynamic, address.namespace, []}
      _ -> {:error, :invalid_namespace}
    end
  end

  defp catalogue_option([%Address{namespace: ns} | _] = addresses, _) do
    if not List.improper?(addresses) and Enum.uniq(addresses) == addresses and
         Enum.all?(addresses, &match?({:ok, _}, Address.validate_namespace(&1, ns))),
       do: {:ok, :fixed, ns, addresses},
       else: {:error, :invalid_mesh}
  end

  defp catalogue_option(_, _), do: {:error, :invalid_mesh}

  defp choice(opts, key, allowed) do
    value = Keyword.get(opts, key, hd(allowed))
    if value in allowed, do: {:ok, value}, else: {:error, {:invalid_option, key}}
  end

  defp key_id_option(nil), do: {:ok, nil}
  defp key_id_option({module, function} = key_id) when is_atom(module) and is_atom(function), do: {:ok, key_id}
  defp key_id_option(_), do: {:error, :invalid_key_id}

  # The Store is the durable catalogue of a dynamic namespace. Every created
  # Agent has a record, so a new authority recovers its Addresses by scanning.
  defp load_catalogue(:fixed, addresses, _namespace, _config),
    do: {:ok, Map.new(addresses, &{Jido.Persistence.agent_key(&1), &1})}

  defp load_catalogue(:dynamic, [], namespace, config), do: scan_catalogue(config.store, namespace, nil, %{})

  defp scan_catalogue(store, namespace, cursor, acc) do
    with {:ok, entries, next} <- Store.scan(store, @agent_prefix, cursor: cursor, limit: 500) do
      acc = for {key, _} <- entries, address = stored_address(key, namespace), into: acc, do: {key, address}
      if next, do: scan_catalogue(store, namespace, next, acc), else: {:ok, acc}
    end
  end

  defp stored_address(@agent_prefix <> encoded = key, namespace) do
    with {:ok, bytes} <- Base.url_decode64(encoded, padding: false),
         {^namespace, partition, id} <- :erlang.binary_to_term(bytes, [:safe]),
         {:ok, address} <- Address.new(namespace: namespace, partition: partition, id: id),
         ^key <- Jido.Persistence.agent_key(address) do
      address
    else
      _ -> nil
    end
  rescue
    ArgumentError -> nil
  end

  defp watch_nodes(:manual, _, nil), do: :ok
  defp watch_nodes(:manual, _, _rebalance), do: :net_kernel.monitor_nodes(true, node_type: :all)

  defp watch_nodes(:automatic, members, _) do
    # Subscribe once, before the initial snapshot, even when also watching joins.
    with :ok <- :net_kernel.monitor_nodes(true, node_type: :all) do
      connected(members)
    end
  end

  defp watch_nodes(_, _, _), do: {:error, :invalid_failover}

  # The lease record names one authority per namespace and Store. Its expiry
  # uses wall-clock time because a later authority may run on another node.
  defp acquire_lease(_config, _namespace, nil), do: {:ok, nil}

  defp acquire_lease(config, namespace, opts) do
    with true <- Keyword.keyword?(opts),
         ttl when is_integer(ttl) and ttl >= 30 <- opts[:ttl] do
      lease = %{key: @lease_prefix <> namespace, token: :crypto.strong_rand_bytes(16), ttl: ttl, store: config.store}
      claim_free(lease, Store.read(config.store, lease.key))
    else
      _ -> {:error, {:invalid_option, :authority_lease}}
    end
  end

  defp claim_free(lease, {:error, :not_found}), do: claim(lease, :not_found)

  defp claim_free(lease, {:ok, bytes, condition}),
    do: if(expired?(bytes), do: claim(lease, condition), else: {:error, :authority_lease_held})

  defp claim_free(_lease, {:error, _} = error), do: error

  defp claim(lease, condition) do
    started = System.monotonic_time(:millisecond)
    record = encode_lease(lease, System.os_time(:millisecond) + lease.ttl)

    case Store.compare_and_swap(lease.store, lease.key, condition, record) do
      :ok -> {:ok, Map.put(lease, :deadline, started + lease.ttl)}
      {:error, :conflict} -> {:error, :authority_lease_held}
      {:error, _} = error -> error
    end
  end

  defp expired?(bytes) do
    case decode_lease(bytes) do
      {_token, _node, expires} when is_integer(expires) -> expires <= System.os_time(:millisecond)
      _ -> false
    end
  end

  # A fresh VM cannot safely decode a node atom it has never seen. Keep the
  # name as text. Readers only use the token and expiry, including older readers.
  defp encode_lease(lease, expires), do: :erlang.term_to_binary({lease.token, Atom.to_string(node()), expires})

  defp decode_lease(bytes) do
    :erlang.binary_to_term(bytes, [:safe])
  rescue
    ArgumentError -> nil
  end

  defp renew(lease) do
    with {:ok, condition} <- lease_condition(lease), do: claim(lease, condition)
  end

  defp lease_condition(lease) do
    with {:ok, bytes, condition} <- Store.read(lease.store, lease.key),
         {token, _, _} when token == lease.token <- decode_lease(bytes) do
      {:ok, condition}
    else
      {:error, :not_found} -> {:error, :authority_lease_taken}
      {:error, _} = error -> error
      _ -> {:error, :authority_lease_taken}
    end
  end

  # The deadline starts before the Store write. Even a successful reply or
  # catalogue scan can arrive too late to serve until the next renewal.
  defp schedule_renewal(nil), do: :ok

  defp schedule_renewal(lease) do
    interval = div(lease.ttl, 3)

    if System.monotonic_time(:millisecond) + interval < lease.deadline do
      Process.send_after(self(), :renew_lease, interval)
      :ok
    else
      {:error, :authority_lease_lost}
    end
  end

  defp continue_with_lease(state) do
    case schedule_renewal(state.lease) do
      :ok -> {:noreply, state}
      {:error, reason} -> {:stop, {:shutdown, reason}, state}
    end
  end

  defp rebalance_option(nil), do: {:ok, nil}

  defp rebalance_option(opts) do
    with true <- Keyword.keyword?(opts),
         candidates = opts[:candidates],
         true <- is_function(candidates, 1) or node_list?(candidates),
         cooldown when is_integer(cooldown) and cooldown > 0 <- Keyword.get(opts, :cooldown, 5_000) do
      {:ok, %{candidates: candidates, cooldown: cooldown, queue: [], task: nil, last: nil, timer: nil}}
    else
      _ -> {:error, {:invalid_option, :rebalance}}
    end
  end

  defp connected(members) do
    if members -- [node() | Node.list(:connected)] == [], do: :ok, else: {:error, :cluster_unavailable}
  end

  defp node_list?(nodes) do
    is_list(nodes) and not List.improper?(nodes) and Enum.all?(nodes, &(is_atom(&1) and &1 not in [nil, false, true]))
  end

  defp validate_members([_ | _] = nodes) do
    if node_list?(nodes) and Enum.uniq(nodes) == nodes,
      do: {:ok, Enum.sort(nodes)},
      else: {:error, :invalid_members}
  end

  defp validate_members(_), do: {:error, :invalid_members}

  @impl true
  def handle_call(:options, _, s) do
    gateway = {Gateway, authority: self()}

    profile =
      if s.config.execution_layout == :native,
        do: [store: gateway, execution_layout: :native, execution_compression: s.config.execution_compression],
        else: gateway

    cluster = if s.on_authority_loss, do: [mesh: self(), on_authority_loss: :stop], else: [mesh: self()]
    {:reply, [name: s.instance, namespace: s.namespace, cluster: cluster, persistence: profile], s}
  end

  def handle_call(:topology, _, s), do: {:reply, {:ok, s.version, s.members}, s}

  def handle_call(:catalogue, _, s), do: {:reply, {:ok, Map.take(s, [:instance, :namespace, :catalogue, :key_id])}, s}

  def handle_call({:register, address}, _, s) do
    cond do
      Map.has_key?(s.owners, address) ->
        {:reply, grant(s, address), s}

      s.catalogue == :fixed ->
        {:reply, {:error, :not_found}, s}

      not match?({:ok, ^address}, Address.validate_namespace(address, s.namespace)) ->
        {:reply, {:error, :invalid_address}, s}

      s.pending != nil ->
        {:reply, {:error, :cluster_busy}, s}

      s.members == [] ->
        {:reply, {:error, :cluster_unavailable}, s}

      true ->
        add_address(s, address)
    end
  end

  def handle_call(:stats, _, s) do
    stats = %{
      version: s.version,
      members: s.members,
      failover: s.failover,
      evicted: Enum.sort(s.evicted),
      addresses: map_size(s.owners),
      owners: Enum.frequencies_by(s.owners, fn {_, {host, _}} -> host end),
      active: map_size(s.active),
      pending: s.pending != nil,
      joining: if(s.rebalance, do: Enum.sort(s.rebalance.queue), else: [])
    }

    {:reply, {:ok, stats}, s}
  end

  def handle_call({:owner, address}, _, s), do: {:reply, grant(s, address), s}

  def handle_call({:enter, address, epoch}, {pid, _}, s) do
    case grant(s, address) do
      {:ok, host, ^epoch} when host == node(pid) ->
        ref = Process.monitor(pid)
        {:reply, {:ok, ref}, put_in(s.active[ref], address)}

      _ ->
        {:reply, {:error, :cluster_not_home}, s}
    end
  end

  def handle_call({:leave, ref}, _, s) do
    Process.demonitor(ref, [:flush])
    {:reply, :ok, update_in(s.active, &Map.delete(&1, ref))}
  end

  def handle_call({:prepare, ref, version, members}, {pid, _}, s) do
    with true <- version == s.version,
         nil <- s.pending,
         {:ok, nodes} <- validate_members(members),
         :ok <- check_eligible(s, nodes) do
      prepare_changes(s, pid, ref, nodes)
    else
      false -> {:reply, {:error, :conflict}, s}
      {:error, _} = error -> {:reply, error, s}
      _ -> {:reply, {:error, :cluster_busy}, s}
    end
  end

  def handle_call({:draining, ref, address}, {pid, _}, %{pending: %{ref: ref, moves: moves}} = s) do
    home? = is_map_key(moves, address) and match?({host, _} when host == node(pid), s.owners[address])
    reply = if home?, do: :ok, else: {:error, :cluster_not_home}
    {:reply, reply, s}
  end

  def handle_call({:drained, ref, address}, {pid, _}, %{pending: %{ref: ref, remaining: remaining}} = s) do
    if remaining[address] == node(pid) do
      {:reply, :ok, update_in(s.pending.remaining, &Map.delete(&1, address))}
    else
      {:reply, {:error, :cluster_not_home}, s}
    end
  end

  def handle_call({:publish, ref}, {pid, _}, %{pending: %{ref: ref, caller: pid, remaining: left} = p} = s)
      when map_size(left) == 0 do
    case check_eligible(s, p.members) do
      :ok -> {:reply, {:ok, Map.keys(p.moves)}, publish(s, p.members, p.moves)}
      error -> {:reply, error, s}
    end
  end

  def handle_call({:abort, ref}, {pid, _}, %{pending: %{ref: ref, caller: pid} = p} = s) do
    Process.demonitor(p.monitor, [:flush])
    {:reply, :ok, %{s | pending: nil}}
  end

  def handle_call({:execution, id, epoch, op, request}, {pid, _}, s) do
    {:reply, Gateway.execution(s, node(pid), id, epoch, op, request), s}
  end

  def handle_call({:store, key, operation}, {pid, _}, s) do
    {:reply, Gateway.execute(s, node(pid), key, operation), s}
  end

  def handle_call(_, _, s), do: {:reply, {:error, :conflict}, s}

  defp plan_moves(%{members: members}, members), do: %{}

  # Removing members cannot displace a surviving rendezvous winner.
  # A new member can win any key. Losing the last member leaves a nil host.
  defp plan_moves(s, members) do
    retained = if members -- s.members == [], do: Map.from_keys(members, true), else: %{}

    for {address, {old, _}} <- s.owners, not is_map_key(retained, old), reduce: %{} do
      moves ->
        case primary(address, members) do
          ^old -> moves
          host -> Map.put(moves, address, {host, s.version + 1})
        end
    end
  end

  defp prepare_changes(s, pid, ref, nodes) do
    changes = plan_moves(s, nodes)

    if Enum.any?(s.active, fn {_, address} -> Map.has_key?(changes, address) end) do
      {:reply, {:error, :cluster_busy}, s}
    else
      remaining = for {address, _} <- changes, {old, _} = s.owners[address], old != nil, into: %{}, do: {address, old}

      pending = %{
        ref: ref,
        monitor: Process.monitor(pid),
        moves: changes,
        members: nodes,
        remaining: remaining,
        caller: pid
      }

      {:reply, {:ok, s.instance, pending.remaining}, %{s | pending: pending}}
    end
  end

  defp check_eligible(%{failover: :manual}, _), do: :ok

  defp check_eligible(s, members) do
    if Enum.any?(members, &MapSet.member?(s.evicted, &1)), do: {:error, :evicted_member}, else: connected(members)
  end

  # A new Address takes the current version as its epoch, so no earlier grant
  # can match it. Registration waits for any planned change to finish.
  defp add_address(s, address) do
    host = primary(address, s.members)

    s = %{
      s
      | owners: Map.put(s.owners, address, {host, s.version}),
        keys: Map.put(s.keys, Jido.Persistence.agent_key(address), address)
    }

    {:reply, {:ok, host, s.version}, s}
  end

  # The next-ranked member takes over a lost member's Addresses. With a warm
  # standby it restores them at once from the Store instead of on first call.
  # Activation runs outside this mailbox and needs a grant like any other.
  defp warm_standby(%{standby: 1, instance: instance}, moves) when map_size(moves) > 0 do
    Task.start(fn ->
      Enum.each(moves, fn
        {_, {nil, _}} -> :ok
        {address, {host, _}} -> remote(host, :activate_agent, [instance, address], Jido)
      end)
    end)
  end

  defp warm_standby(_s, _moves), do: :ok

  # Store operations and placement changes run in this same mailbox. No old
  # owner can pass a write check between revocation and the new grant.
  defp publish(s, members, moves) do
    if s.pending, do: Process.demonitor(s.pending.monitor, [:flush])
    %{s | owners: Map.merge(s.owners, moves), members: members, version: s.version + 1, pending: nil}
  end

  @impl true
  def handle_info({:nodedown, lost, _}, s) do
    s = forget(s, lost)

    if s.failover == :automatic and lost in s.members do
      # A failed owner cannot acknowledge a drain. Invalidate any competing
      # planned change and keep every surviving Address at its current epoch.
      members = List.delete(s.members, lost)
      moves = plan_moves(s, members)
      s = publish(%{s | evicted: MapSet.put(s.evicted, lost)}, members, moves)
      warm_standby(s, moves)
      {:noreply, s}
    else
      {:noreply, s}
    end
  end

  # A taken lease stops the authority at once. After a failed renewal it keeps
  # serving only while another attempt can still finish before its deadline.
  def handle_info(:renew_lease, %{lease: lease} = s) do
    case renew(lease) do
      {:ok, renewed} ->
        continue_with_lease(%{s | lease: renewed})

      {:error, reason} when reason in [:authority_lease_taken, :authority_lease_held] ->
        {:stop, {:shutdown, :authority_lease_lost}, s}

      {:error, _} ->
        continue_with_lease(s)
    end
  end

  def handle_info({:nodeup, joined, _}, s), do: {:noreply, offer(s, joined)}

  def handle_info(:rebalance, %{rebalance: r} = s) do
    case Enum.filter(r.queue, &joinable?(s, &1)) do
      [] ->
        {:noreply, %{s | rebalance: %{r | queue: [], timer: nil}}}

      [joined | rest] ->
        ref = start_join(s, joined)
        last = System.monotonic_time(:millisecond)
        {:noreply, %{s | rebalance: %{r | queue: rest ++ [joined], task: {ref, joined}, last: last, timer: nil}}}
    end
  end

  def handle_info({:DOWN, ref, :process, _, reason}, %{rebalance: %{task: {ref, joined}} = r} = s) do
    queue = if match?({:rebalanced, {:ok, _}}, reason), do: List.delete(r.queue, joined), else: r.queue
    {:noreply, schedule(%{s | rebalance: %{r | queue: queue, task: nil}})}
  end

  def handle_info({:DOWN, ref, :process, _, _}, %{pending: %{monitor: ref}} = s), do: {:noreply, %{s | pending: nil}}
  def handle_info({:DOWN, ref, :process, _, _}, s), do: {:noreply, update_in(s.active, &Map.delete(&1, ref))}

  # Preserve link semantics for exits from processes other than the parent.
  def handle_info({:EXIT, _pid, :normal}, s), do: {:noreply, s}
  def handle_info({:EXIT, _pid, reason}, s), do: {:stop, reason, s}

  # The join drains through this mailbox, so it runs in its own process. Its
  # exit reason carries the result. Checking the candidate first keeps an
  # unready node from holding moving keys busy.
  defp start_join(s, joined) do
    {authority, instance, version, members} = {self(), s.instance, s.version, [joined | s.members]}

    {_, ref} =
      spawn_monitor(fn ->
        result =
          with :ok <- remote(joined, :check_member, [authority, instance]),
               do: reconfigure(authority, version, members)

        exit({:rebalanced, result})
      end)

    ref
  end

  defp offer(%{rebalance: %{} = r} = s, joined) do
    if joinable?(s, joined) and joined not in r.queue and candidate?(r.candidates, joined),
      do: schedule(%{s | rebalance: %{r | queue: r.queue ++ [joined]}}),
      else: s
  end

  defp offer(s, _), do: s

  defp forget(%{rebalance: %{} = r} = s, lost), do: %{s | rebalance: %{r | queue: List.delete(r.queue, lost)}}
  defp forget(s, _), do: s

  defp joinable?(s, joined), do: joined not in s.members and not MapSet.member?(s.evicted, joined)

  defp candidate?(candidates, joined) when is_list(candidates), do: joined in candidates

  defp candidate?(candidates, joined) do
    candidates.(joined) == true
  catch
    _, _ -> false
  end

  # One join runs at a time, and joins start at least one cooldown apart.
  defp schedule(%{rebalance: %{queue: [_ | _], task: nil, timer: nil} = r} = s) do
    wait = if r.last, do: max(r.last + r.cooldown - System.monotonic_time(:millisecond), 0), else: 0
    %{s | rebalance: %{r | timer: Process.send_after(self(), :rebalance, wait)}}
  end

  defp schedule(s), do: s

  @doc false
  def grant(s, address, operation \\ :admit)

  def grant(%{pending: %{moves: moves}}, address, operation) when operation != :read and is_map_key(moves, address),
    do: {:error, :cluster_busy}

  def grant(%{members: []}, _, _), do: {:error, :cluster_unavailable}

  def grant(s, address, _) do
    case Map.fetch(s.owners, address) do
      {:ok, {host, epoch}} -> {:ok, host, epoch}
      :error -> {:error, :not_found}
    end
  end
end
