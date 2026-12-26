defmodule Jido.Instance.AddressRuntime do
  @moduledoc false

  alias Jido.Agent.Address
  alias Jido.AgentOwnership
  alias Jido.AgentServer
  alias Jido.Durable.Continuation
  alias Jido.Instance.{Cluster, Mesh, Names, Options, Ownership, RuntimeStore}

  @cluster_operations [:call, :cast, :status, :turn_result, :acknowledge_turn_result]

  @doc "Builds an address in the namespace of the running instance."
  @spec agent_address(atom(), String.t(), keyword()) ::
          {:ok, Address.t()} | {:error, Jido.Error.ValidationError.t()}
  def agent_address(instance, id, opts) do
    with {:ok, namespace} <- require_instance_namespace(instance) do
      Address.new_scoped(namespace, id, opts)
    end
  end

  @doc "Returns the live worker for an address without starting an Agent."
  @spec resolve_agent(atom(), Address.t()) :: {:ok, pid()} | {:error, term()}
  def resolve_agent(instance, %Address{} = address) do
    with {:ok, address} <- validate_instance_address(instance, address),
         false <- Cluster.ingress?(RuntimeStore.instance_cluster(instance)),
         :ok <- ensure_reconciled(instance, address) do
      resolve_address_target(instance, address)
    else
      true -> {:error, :not_found}
      {:error, _reason} = error -> error
    end
  end

  @doc "Reads the ownership record from the worker that holds this address."
  @spec agent_ownership(atom(), Address.t()) ::
          {:ok, AgentOwnership.t() | nil} | {:error, term()}
  def agent_ownership(instance, %Address{} = address) do
    with {:ok, target} <- ownership_target(instance, address),
         do: Ownership.get(target.server)
  end

  @doc "Checks both addresses before transferring ownership between live Agents."
  @spec transfer_agent_ownership(atom(), Address.t(), Address.t(), keyword()) ::
          {:ok, AgentOwnership.t()} | {:error, term()}
  def transfer_agent_ownership(instance, %Address{} = child, %Address{} = owner, opts) do
    with :ok <- Cluster.require_ready_home(instance),
         {:ok, child} <- validate_instance_address(instance, child),
         {:ok, owner} <- validate_instance_address(instance, owner),
         :ok <- validate_ownership_addresses(child, owner),
         {:ok, expected, request_id} <- validate_ownership_options(child, opts),
         {:ok, child_target} <- ownership_target(instance, child),
         {:ok, owner_target} <- ownership_target(instance, owner) do
      Ownership.transfer(instance, child_target, owner_target, expected, request_id)
    end
  end

  def transfer_agent_ownership(_instance, child, owner, opts),
    do:
      Options.invalid_runtime_input(:transfer_agent_ownership, %{
        child_address: child,
        owner_address: owner,
        opts: opts
      })

  @doc "Creates the initial stored Agent at an unused address."
  @spec create_agent(atom(), Address.t(), module() | Jido.Agent.t(), keyword()) ::
          {:ok, Address.t()} | {:error, term()}
  def create_agent(instance, %Address{} = address, agent, opts) do
    with :ok <- Cluster.require_ready_home(instance),
         {:ok, address} <- validate_instance_address(instance, address),
         {:ok, opts} <- Address.operation_options(address, opts, "Agent Address create options"),
         :ok <- validate_create_agent_options(opts),
         {instance_opts, _runtime_opts} = Keyword.split(opts, [:id, :state]),
         {:ok, agent} <- Options.startup_agent(agent, instance_opts, []),
         {:ok, _agent, 0, 0, nil, _handoffs, []} <-
           Jido.Persistence.open_agent(instance, agent, :create,
             instance: instance,
             namespace: address.namespace,
             partition: address.partition,
             reason: :create
           ) do
      {:ok, address}
    end
  end

  @doc "Reuses the local activation or starts one from the stored Agent."
  @spec activate_agent(atom(), Address.t(), keyword()) ::
          DynamicSupervisor.on_start_child()
  def activate_agent(instance, %Address{} = address, opts \\ []) do
    with :ok <- Cluster.require_ready_home(instance),
         {:ok, address} <- validate_instance_address(instance, address),
         {:ok, opts} <- Address.operation_options(address, opts, "Agent Address activation options"),
         :ok <- validate_activate_agent_options(opts),
         :ok <- Cluster.require_local_address(instance, address),
         :ok <- ensure_reconciled(instance, address) do
      case resolve_address_target(instance, address) do
        {:ok, pid} ->
          {:ok, pid}

        {:error, :not_found} ->
          restore_activation(instance, address, opts)

        {:error, :recovering} ->
          await_address_activation(instance, address)

        {:error, :passivating} ->
          await_address_passivation(instance, address)

        {:error, _reason} = error ->
          error
      end
    end
  end

  @doc "Replaces an uncertain activation with one restored from storage."
  @spec reconcile_agent(atom(), Address.t(), keyword()) ::
          DynamicSupervisor.on_start_child() | {:error, term()}
  def reconcile_agent(instance, %Address{} = address, opts) do
    with :ok <- Cluster.require_ready_home(instance),
         {:ok, address} <- validate_instance_address(instance, address),
         :ok <- validate_reconcile_options(opts),
         {:ok, reason} <- reconciliation_reason(instance, address),
         :ok <- terminate_registered_activation(instance, address),
         {:ok, _agent, _persistence_revision, _agent_revision, _turn} <-
           load_record(instance, address),
         :ok <- RuntimeStore.delete(instance, :agent_reconciliation, address) do
      case restore_activation(instance, address, []) do
        {:ok, _pid} = ok ->
          ok

        {:error, activation_reason} = error ->
          _ = RuntimeStore.put(instance, :agent_reconciliation, address, {reason, activation_reason})
          error
      end
    else
      :error -> {:error, :reconciliation_not_required}
      {:error, _reason} = error -> error
    end
  end

  @doc "Applies an upgrade to the stored definition and restores any prior activation."
  @spec upgrade_agent(atom(), Address.t(), term(), keyword()) :: {:ok, Address.t()} | {:error, term()}
  def upgrade_agent(instance, %Address{} = address, action, opts) do
    with :ok <- Cluster.require_ready_home(instance),
         {:ok, address} <- validate_instance_address(instance, address),
         :ok <- validate_upgrade_options(opts),
         :ok <- ensure_reconciled(instance, address),
         {:ok, agent, reactivate?} <- prepare_definition_upgrade(instance, address),
         {:ok, _upgraded, _persistence_revision} <-
           Jido.Persistence.upgrade_agent(instance, agent.module, address.id, action,
             instance: instance,
             partition: address.partition,
             context: Keyword.get(opts, :context, %{})
           ),
         :ok <- restore_after_upgrade(instance, address, reactivate?) do
      {:ok, address}
    end
  end

  @doc "Replaces an inactive Agent after checking its revision and state policy."
  @spec replace_agent(atom(), Address.t(), module() | Jido.Agent.t(), keyword()) ::
          {:ok, Address.t()} | {:error, term()}
  def replace_agent(instance, %Address{} = address, agent, opts) do
    with :ok <- Cluster.require_ready_home(instance),
         {:ok, address} <- validate_instance_address(instance, address),
         {:ok, opts} <- Address.operation_options(address, opts, "Agent Address replace options"),
         {:ok, state_policy, expected} <- validate_replace_options(opts),
         :ok <- ensure_reconciled(instance, address),
         {:error, :not_found} <- resolve_address_target(instance, address),
         {:ok, saved, _, _, turn} = record <- load_record(instance, address),
         :ok <- replaceable_turn(turn),
         {:ok, replacement} <- replacement_agent(agent, address.id, saved.state, state_policy),
         :ok <- replace_agent_record(instance, address, record, replacement, expected, state_policy) do
      {:ok, address}
    else
      {:ok, _pid} ->
        {:error, :agent_running}

      {:error, state} when state in [:recovering, :passivating] ->
        {:error, :agent_running}

      {:error, _reason} = error ->
        error
    end
  end

  defp restore_activation(instance, address, opts) do
    case Jido.Persistence.load_agent_for_activation(instance, address, instance: instance) do
      {:ok, agent, _revision, _agent_revision, _turn} ->
        opts =
          opts
          |> Keyword.put(:id, address.id)
          |> Keyword.put(:partition, address.partition)
          |> Keyword.put(:persistence, :inherit)
          |> Keyword.put(:persistence_mode, :restore)

        case Jido.start_agent(instance, agent, opts) do
          {:error, {:already_started, _root}} -> await_address_activation(instance, address)
          {:ok, pid} when is_pid(pid) -> await_activated(pid)
          result -> result
        end

      {:error, {:topology_owned, owner}} ->
        {:error, AgentServer.Topology.inactive_member_reason(instance, address, owner)}

      error ->
        error
    end
  end

  defp prepare_result_acknowledgement(instance, address) do
    case resolve_address_target(instance, address) do
      {:ok, pid} ->
        with {:ok, _snapshot} <- stop_idle_agent(pid, :result_acknowledged), do: {:ok, true}

      {:error, :not_found} ->
        {:ok, false}

      {:error, state} when state in [:recovering, :passivating] ->
        {:error, :agent_busy}

      {:error, _reason} = error ->
        error
    end
  end

  defp stop_idle_agent(pid, reason) do
    case AgentServer.status(pid) do
      %{work_state: :idle, queue_depth: 0, effects: :none} -> AgentServer.stop(pid, reason, 5_000)
      %{} -> {:error, :agent_busy}
      {:error, _reason} = error -> error
    end
  end

  defp acknowledge_saved_turn_result(instance, address, turn_id) do
    with {:ok, agent, persistence_revision, agent_revision, receipt} <-
           load_record(instance, address),
         {:ok, cleared, changed?} <- Continuation.acknowledge_result(receipt, turn_id) do
      if changed? do
        Jido.Persistence.save_agent(instance, agent,
          instance: instance,
          partition: address.partition,
          reason: :turn_result_acknowledgement,
          revision: persistence_revision + 1,
          expected_revision: persistence_revision,
          agent_revision: agent_revision,
          server_turn: cleared
        )
      else
        :ok
      end
    end
  end

  defp restore_after_result_acknowledgement(_instance, _address, false), do: :ok

  defp restore_after_result_acknowledgement(instance, address, true) do
    case restore_activation(instance, address, []) do
      {:ok, _pid} -> :ok
      {:error, _reason} = error -> error
    end
  end

  defp validate_turn_id(operation, turn_id) do
    if byte_size(turn_id) > 0,
      do: :ok,
      else: Options.invalid_runtime_input(operation, %{turn_id: turn_id})
  end

  defp await_activated(pid) do
    case AgentServer.await_ready(pid, 5_000) do
      :ok -> {:ok, pid}
      {:error, _reason} = error -> error
    end
  end

  @doc "Routes a synchronous Signal to the current owner of an address."
  @spec call(atom(), Address.t(), Jido.Signal.t(), timeout() | keyword()) ::
          {:ok, Jido.AgentServer.TurnResult.t()} | {:error, term()}
  def call(instance, %Address{} = address, signal, timeout_or_opts) do
    route_address(instance, address, :call, [signal, timeout_or_opts])
  end

  @doc false
  @spec __deliver_wake__(atom(), Address.t(), Jido.Signal.t()) :: {:ok, AgentServer.TurnResult.t()} | {:error, term()}
  def __deliver_wake__(instance, address, signal) do
    with :ok <- Cluster.require_home(instance) do
      with_address_server(instance, address, &AgentServer.call(&1, signal))
    end
  end

  @doc "Routes an asynchronous Signal to the current owner of an address."
  @spec cast(atom(), Address.t(), Jido.Signal.t()) :: :ok | {:error, term()}
  def cast(instance, %Address{} = address, signal) do
    route_address(instance, address, :cast, [signal])
  end

  @doc "Submits a Turn and returns the handle for the pending result."
  @spec submit(atom(), Address.t(), Jido.Signal.t(), keyword()) ::
          Jido.AgentServer.Pending.t() | {:error, term()}
  def submit(instance, %Address{} = address, signal, opts) do
    with :ok <- Cluster.require_ready_home(instance),
         do: with_address_server(instance, address, &AgentServer.submit(&1, signal, opts))
  end

  @doc "Reads a retained result by Turn ID or by the ID that started a handoff chain."
  @spec turn_result(atom(), Address.t(), String.t() | {:chain, String.t()}) ::
          {:ok, Jido.AgentServer.TurnResult.t()} | {:error, term()}
  def turn_result(instance, %Address{} = address, turn_id) when is_binary(turn_id) do
    route_address(instance, address, :turn_result, [turn_id])
  end

  def turn_result(instance, %Address{} = address, {:chain, id} = lookup) when is_binary(id) do
    route_address(instance, address, :turn_result, [lookup])
  end

  def turn_result(_instance, address, turn_id),
    do: Options.invalid_runtime_input(:turn_result, %{agent_address: address, turn_id: turn_id})

  defp local_turn_result(instance, address, lookup) do
    turn_id =
      case lookup do
        {:chain, id} -> id
        id -> id
      end

    with {:ok, address} <- validate_instance_address(instance, address),
         :ok <- validate_turn_id(:turn_result, turn_id),
         {:ok, _agent, _persistence_revision, _agent_revision, receipt} <-
           load_record(instance, address),
         {:ok, result} <- Continuation.terminal_result(receipt) do
      chain = Map.get(receipt, :chain_id, result.turn_id)
      if lookup == result.turn_id or lookup == {:chain, chain}, do: {:ok, result}, else: {:error, :not_found}
    else
      :error -> {:error, :not_found}
      {:error, _reason} = error -> error
    end
  end

  @doc "Routes acknowledgement of a stored result to the current owner."
  @spec acknowledge_turn_result(atom(), Address.t(), String.t()) :: :ok | {:error, term()}
  def acknowledge_turn_result(instance, %Address{} = address, turn_id) when is_binary(turn_id) do
    with :ok <- validate_turn_id(:acknowledge_turn_result, turn_id) do
      route_address(instance, address, :acknowledge_turn_result, [turn_id])
    end
  end

  def acknowledge_turn_result(_instance, address, turn_id),
    do:
      Options.invalid_runtime_input(:acknowledge_turn_result, %{
        agent_address: address,
        turn_id: turn_id
      })

  defp local_acknowledge_turn_result(instance, address, turn_id) do
    with {:ok, address} <- validate_instance_address(instance, address),
         :ok <- ensure_reconciled(instance, address),
         {:ok, reactivate?} <- prepare_result_acknowledgement(instance, address) do
      result = acknowledge_saved_turn_result(instance, address, turn_id)
      restore = restore_after_result_acknowledgement(instance, address, reactivate?)

      case {result, restore} do
        {:ok, :ok} -> :ok
        {{:error, _reason} = error, :ok} -> error
        {_result, {:error, _reason} = error} -> error
      end
    end
  end

  @doc "Deletes a stored Agent only when its address has no live activation."
  @spec delete_agent(atom(), Address.t(), keyword()) :: :ok | {:error, term()}
  def delete_agent(instance, %Address{} = address, opts) do
    with :ok <- Cluster.require_ready_home(instance),
         {:ok, address} <- validate_instance_address(instance, address),
         {:ok, _opts} <- validate_address_delete_options(opts),
         {:error, :not_found} <- resolve_address_target(instance, address) do
      Jido.Persistence.delete_agent_address(instance, address, instance: instance)
    else
      {:ok, _pid} -> {:error, :agent_running}
      {:error, state} when state in [:recovering, :passivating] -> {:error, :agent_running}
      {:error, _reason} = error -> error
    end
  end

  @doc "Asks the server at this address to cancel the specified Turn."
  @spec cancel_turn(atom(), Address.t(), String.t(), timeout()) :: :ok | {:error, term()}
  def cancel_turn(instance, %Address{} = address, turn_id, timeout) do
    with :ok <- Cluster.require_ready_home(instance),
         do: with_address_server(instance, address, &AgentServer.cancel_turn(&1, turn_id, timeout))
  end

  @doc "Reads the status of a live or passivated Agent at this address."
  @spec status(atom(), Address.t(), timeout()) :: Jido.AgentServer.Status.t() | {:error, term()}
  def status(instance, %Address{} = address, timeout) do
    route_address(instance, address, :status, [timeout])
  end

  defp local_status(instance, address, timeout) do
    with {:ok, address} <- validate_instance_address(instance, address) do
      case resolve_address_target(instance, address) do
        {:ok, pid} ->
          AgentServer.status(pid, timeout)

        {:error, state} when state in [:recovering, :passivating] ->
          status_for_registered(instance, address, timeout)

        {:error, :reconciliation_required} ->
          status_for_registered(instance, address, timeout)

        {:error, :not_found} ->
          passivated_status(instance, address)

        {:error, _reason} = error ->
          error
      end
    end
  end

  defp status_for_registered(instance, address, timeout) do
    key = AgentServer.RegistrationGuard.registry_key(address.id, address.partition)

    case Registry.lookup(Names.registry(instance), key) do
      [{root, {:activation, _activation_id}}] ->
        worker_status(root, instance, address, timeout)

      _ ->
        passivated_status(instance, address)
    end
  end

  defp worker_status(root, instance, address, timeout) do
    case Jido.AgentServer.Supervisor.live_worker(root) do
      pid when is_pid(pid) ->
        AgentServer.status(pid, timeout)

      nil ->
        if Process.alive?(root),
          do: {:error, :recovering},
          else: passivated_status(instance, address)
    end
  end

  defp passivated_status(instance, address) do
    case load_record(instance, address) do
      {:ok, _agent, persistence_revision, agent_revision, turn} ->
        Jido.AgentServer.Status.passivated(
          address,
          agent_revision,
          persistence_revision,
          turn
        )

      {:error, _reason} = error ->
        error
    end
  end

  defp route_address(instance, address, operation, args) when is_atom(instance) do
    case RuntimeStore.instance_cluster(instance) do
      false ->
        local_address_operation(operation, instance, address, args)

      :unavailable ->
        {:error, :cluster_unavailable}

      {owner, cluster} ->
        with {:ok, address} <- Address.validate_namespace(address, cluster.namespace),
             {:ok, args, timeout} <- cluster_request(operation, args, cluster.rpc_timeout),
             :ok <- Cluster.portable({address, args}, :cluster_nonportable_request) do
          route_cluster(cluster, owner, instance, address, operation, args, timeout)
        end
    end
  end

  defp route_address(instance, address, operation, args),
    do: local_address_operation(operation, instance, address, args)

  defp route_cluster(%{mesh: mesh}, _owner, instance, address, operation, args, timeout) do
    with {:ok, home, epoch} <- Mesh.owner(mesh, address) do
      request = [:jido_mesh_v1, instance, home, {mesh, epoch}, address, operation, args]
      Cluster.remote(home, Jido, request, operation, timeout)
    end
  end

  defp route_cluster(cluster, owner, instance, address, operation, args, timeout) do
    if Cluster.ingress?(cluster) do
      request = [:jido_cluster_v1, instance, cluster.home, cluster.generation, address, operation, args]
      Cluster.remote(cluster.home, Jido, request, operation, timeout)
    else
      serve_cluster_address(instance, address, operation, args, timeout, owner)
    end
  end

  @doc false
  @spec __cluster_dispatch__(term(), atom(), node(), term(), Address.t(), atom(), list()) :: {:jido_cluster_v1, term()}
  def __cluster_dispatch__(:jido_mesh_v1, instance, home, {mesh, epoch}, %Address{} = address, operation, args)
      when is_atom(instance) and home == node() and operation in @cluster_operations do
    result =
      with {owner, %{mesh: ^mesh} = cluster} <- RuntimeStore.instance_cluster(instance),
           {:ok, address} <- Address.validate_namespace(address, cluster.namespace),
           {:ok, args, timeout} <- cluster_request(operation, args, cluster.rpc_timeout),
           :ok <- Cluster.portable({address, args}, :cluster_nonportable_request) do
        serve_mesh_address(mesh, epoch, instance, address, operation, args, timeout, owner)
      else
        {:error, _} = error -> error
        _ -> {:error, :cluster_unavailable}
      end

    {:jido_cluster_v1, result}
  end

  def __cluster_dispatch__(:jido_cluster_v1, instance, home, generation, %Address{} = address, operation, args)
      when is_atom(instance) and not is_pid(generation) and operation in @cluster_operations do
    result =
      with {owner, %{home: ^home, generation: ^generation} = cluster} when home == node() <-
             RuntimeStore.instance_cluster(instance),
           {:ok, address} <- Address.validate_namespace(address, cluster.namespace),
           {:ok, args, timeout} <- cluster_request(operation, args, cluster.rpc_timeout),
           :ok <- Cluster.portable({address, args}, :cluster_nonportable_request) do
        serve_cluster_address(instance, address, operation, args, timeout, owner)
      else
        {:error, _reason} = error -> error
        _ -> {:error, :cluster_unavailable}
      end

    {:jido_cluster_v1, result}
  end

  def __cluster_dispatch__(_protocol, _instance, _home, _generation, _address, _operation, _args),
    do: {:jido_cluster_v1, {:error, :cluster_unavailable}}

  # A cast returns before its Turn ends. A supervised task on the owner holds
  # the admission grant until the Turn settles, so a planned move waits for it
  # and a revoked owner cannot commit it. The cast returns after admission.
  defp serve_mesh_address(mesh, epoch, instance, address, :cast, [signal], timeout, owner) do
    parent = self()
    tag = make_ref()
    {:ok, call_args, call_timeout} = cluster_request(:call, [signal, []], timeout)

    turn = fn ->
      send(parent, {tag, :ok})
      serve_cluster_address(instance, address, :call, call_args, call_timeout, owner)
    end

    case Task.Supervisor.start_child(Names.task_supervisor(instance), fn ->
           result = Mesh.admitted(mesh, address, epoch, turn)
           send(parent, {tag, result})
         end) do
      {:ok, _pid} ->
        receive do
          {^tag, :ok} -> :ok
          {^tag, {:error, _} = error} -> error
        after
          timeout -> Cluster.transport_failure(:cast, :timeout)
        end

      {:error, _reason} ->
        {:error, :cluster_unavailable}
    end
  end

  defp serve_mesh_address(mesh, epoch, instance, address, operation, args, timeout, owner) do
    Mesh.admitted(mesh, address, epoch, fn ->
      serve_cluster_address(instance, address, operation, args, timeout, owner)
    end)
  end

  defp cluster_request(:call, [signal, opts], limit) do
    with {:ok, signal} <- Jido.Agent.Validation.normalize_signal(signal),
         {:ok, opts, _context} <- AgentServer.Worker.call_options(opts) do
      timeout = min(Keyword.get(opts, :timeout, 5_000), limit)
      {:ok, [signal, Keyword.put(opts, :timeout, timeout)], timeout}
    end
  end

  defp cluster_request(:status, [timeout], limit) do
    with :ok <- Jido.AgentServer.Lifecycle.validate_wait(timeout) do
      timeout = min(timeout, limit)
      {:ok, [timeout], timeout}
    end
  end

  defp cluster_request(:cast, [signal], limit) do
    with {:ok, signal} <- Jido.Agent.Validation.normalize_signal(signal),
         do: {:ok, [signal], limit}
  end

  defp cluster_request(operation, [id], limit)
       when operation in [:turn_result, :acknowledge_turn_result] and is_binary(id) and byte_size(id) > 0,
       do: {:ok, [id], limit}

  defp cluster_request(:turn_result, [{:chain, id} = lookup], limit) when is_binary(id) and byte_size(id) > 0,
    do: {:ok, [lookup], limit}

  defp cluster_request(_operation, _args, _limit), do: {:error, :invalid_cluster_request}

  defp serve_cluster_address(instance, address, operation, args, timeout, owner) do
    if Cluster.ready?(instance, owner) do
      result = cluster_address_operation(operation, instance, address, args, timeout, owner)

      case Cluster.portable(result, :cluster_nonportable_reply) do
        :ok -> result
        {:error, reason} -> Cluster.transport_failure(operation, reason)
      end
    else
      {:error, :cluster_unavailable}
    end
  catch
    :exit, _reason -> {:error, :cluster_unavailable}
  end

  defp cluster_address_operation(operation, instance, address, args, timeout, owner)
       when operation in [:call, :cast] do
    started_at = System.monotonic_time(:millisecond)
    {budget, expired} = cluster_resolution_budget(operation, args, timeout)

    with true <- budget > 0,
         {:ok, pid} <- Cluster.before_dispatch(budget, fn -> resolve_or_activate(instance, address) end, expired),
         true <- Cluster.ready?(instance, owner) do
      dispatch_cluster_signal(operation, pid, args, timeout, started_at)
    else
      false when budget == 0 ->
        {:error, expired}

      {:error, reason}
      when reason in [:timeout, :not_running, :unavailable, :activation_timeout, :instance_unavailable] ->
        {:error, :cluster_unavailable}

      {:error, _reason} = error ->
        error

      false ->
        {:error, :cluster_unavailable}
    end
  end

  # The owner must keep its admission until the write and any reactivation
  # finish. A timed-out read helper could leave this work running after release.
  defp cluster_address_operation(:acknowledge_turn_result, instance, address, [turn_id], _timeout, _owner) do
    local_acknowledge_turn_result(instance, address, turn_id)
  end

  defp cluster_address_operation(operation, instance, address, args, timeout, _owner) do
    Cluster.before_dispatch(timeout, fn -> local_address_operation(operation, instance, address, args) end)
  end

  defp cluster_resolution_budget(:call, [_signal, opts], timeout) do
    admission = Keyword.get(opts, :admission_timeout, 5_000)
    if admission <= timeout, do: {admission, :admission_timeout}, else: {timeout, :cluster_unavailable}
  end

  defp cluster_resolution_budget(:cast, _args, timeout), do: {timeout, :cluster_unavailable}

  defp dispatch_cluster_signal(operation, pid, args, timeout, started_at) do
    elapsed = System.monotonic_time(:millisecond) - started_at
    send_cluster_operation(operation, pid, args, timeout - elapsed, elapsed)
  catch
    :exit, {:timeout, _} -> Cluster.transport_failure(operation, :timeout)
    :exit, _reason -> Cluster.transport_failure(operation, :worker_unavailable)
  end

  defp send_cluster_operation(:call, pid, [signal, opts], remaining, elapsed) do
    admission_timeout = Keyword.get(opts, :admission_timeout, 5_000)

    cond do
      elapsed >= admission_timeout ->
        {:error, :admission_timeout}

      remaining <= 0 ->
        {:error, :cluster_unavailable}

      true ->
        opts = Keyword.put(opts, :timeout, remaining)

        opts =
          if admission_timeout == :infinity,
            do: opts,
            else: Keyword.put(opts, :admission_timeout, admission_timeout - elapsed)

        AgentServer.call(pid, signal, opts)
    end
  end

  defp send_cluster_operation(:cast, pid, [signal], remaining, _elapsed) when remaining > 0,
    do: AgentServer.cast(pid, signal)

  defp send_cluster_operation(:cast, _pid, _args, _remaining, _elapsed), do: {:error, :cluster_unavailable}

  defp local_address_operation(:call, instance, address, [signal, opts]),
    do: with_address_server(instance, address, &AgentServer.call(&1, signal, opts))

  defp local_address_operation(:cast, instance, address, [signal]),
    do: with_address_server(instance, address, &AgentServer.cast(&1, signal))

  defp local_address_operation(:status, instance, address, [timeout]),
    do: local_status(instance, address, timeout)

  defp local_address_operation(:turn_result, instance, address, [turn_id]),
    do: local_turn_result(instance, address, turn_id)

  defp local_address_operation(:acknowledge_turn_result, instance, address, [turn_id]),
    do: local_acknowledge_turn_result(instance, address, turn_id)

  defp with_address_server(instance, address, operation) do
    with {:ok, pid} <- resolve_or_activate(instance, address) do
      try do
        operation.(pid)
      catch
        :exit, {:timeout, _} = reason -> exit(reason)
        :exit, _reason -> {:error, :unavailable}
      end
    end
  end

  defp resolve_or_activate(instance, address) do
    with :ok <- ensure_reconciled(instance, address) do
      case resolve_address_target(instance, address) do
        {:ok, pid} -> {:ok, pid}
        {:error, :not_found} -> activate_agent(instance, address)
        {:error, :recovering} -> await_address_activation(instance, address)
        {:error, :passivating} -> await_address_passivation(instance, address)
        {:error, _reason} = error -> error
      end
    end
  end

  defp await_address_activation(instance, address),
    do: await_address_activation(instance, address, System.monotonic_time(:millisecond) + 5_000)

  defp await_address_activation(instance, address, deadline) do
    key = AgentServer.RegistrationGuard.registry_key(address.id, address.partition)

    case Registry.lookup(Names.registry(instance), key) do
      [{root, {:activation, _activation_id}}] ->
        await_worker(root, instance, address, deadline)

      _ ->
        if System.monotonic_time(:millisecond) < deadline do
          resolve_or_activate(instance, address)
        else
          {:error, :activation_timeout}
        end
    end
  end

  defp await_worker(root, instance, address, deadline) do
    case Jido.AgentServer.Supervisor.live_worker(root) do
      pid when is_pid(pid) ->
        await_activated(pid)

      nil ->
        if System.monotonic_time(:millisecond) < deadline do
          Process.sleep(5)
          await_address_activation(instance, address, deadline)
        else
          {:error, :activation_timeout}
        end
    end
  end

  defp await_address_passivation(instance, address) do
    key = AgentServer.RegistrationGuard.registry_key(address.id, address.partition)

    case Registry.lookup(Names.registry(instance), key) do
      [{root, {:activation, _activation_id}}] ->
        monitor = Process.monitor(root)

        receive do
          {:DOWN, ^monitor, :process, ^root, _reason} -> activate_agent(instance, address)
        after
          5_000 ->
            Process.demonitor(monitor, [:flush])
            {:error, :activation_timeout}
        end

      _ ->
        resolve_or_activate(instance, address)
    end
  end

  defp resolve_address_target(instance, address) do
    with {:ok, _address} <- validate_instance_address(instance, address) do
      key = AgentServer.RegistrationGuard.registry_key(address.id, address.partition)

      case Registry.lookup(Names.registry(instance), key) do
        [{root, {:activation, _activation_id}}] -> resolve_registered_agent(root)
        _other -> {:error, :not_found}
      end
    end
  rescue
    ArgumentError -> {:error, :unavailable}
  end

  defp resolve_registered_agent(root) do
    case Jido.AgentServer.Supervisor.live_worker(root) do
      pid when is_pid(pid) ->
        case AgentServer.status(pid, 100) do
          %{work_state: :faulted} -> {:error, :reconciliation_required}
          %{residency: :passivating} -> {:error, :passivating}
          %{ready?: true} -> {:ok, pid}
          %{} -> unresolved_activation(root)
          {:error, _reason} -> unresolved_activation(root)
        end

      nil ->
        unresolved_activation(root)
    end
  catch
    :exit, _reason -> unresolved_activation(root)
  end

  defp unresolved_activation(root) do
    # Registry cleanup can follow the activation's DOWN notification.
    if Process.alive?(root), do: {:error, :recovering}, else: {:error, :not_found}
  end

  defp validate_instance_address(instance, address) do
    with {:ok, namespace} <- require_instance_namespace(instance) do
      Address.validate_namespace(address, namespace)
    end
  end

  defp ownership_target(instance, address) do
    with {:ok, address} <- validate_instance_address(instance, address),
         :ok <- ensure_reconciled(instance, address) do
      key = AgentServer.RegistrationGuard.registry_key(address.id, address.partition)

      case Registry.lookup(Names.registry(instance), key) do
        [{activation, {:activation, activation_id}}] ->
          registered_owner(instance, address, activation, activation_id)

        _other ->
          {:error, :not_found}
      end
    end
  rescue
    ArgumentError -> {:error, :unavailable}
  end

  defp registered_owner(instance, address, activation, activation_id) do
    with {:ok, server} <- resolve_registered_agent(activation) do
      {:ok,
       %{
         address: address,
         activation: activation,
         activation_id: activation_id,
         server: server,
         jido: instance,
         partition: address.partition
       }}
    end
  end

  defp validate_ownership_addresses(child, owner) do
    cond do
      child == owner -> {:error, :self_ownership}
      child.partition != owner.partition -> {:error, :different_partition}
      true -> :ok
    end
  end

  defp validate_ownership_options(child, opts) do
    keys = if Keyword.keyword?(opts), do: Keyword.keys(opts), else: []

    cond do
      Enum.sort(keys) != [:expected, :request_id] ->
        Options.invalid_runtime_input(:transfer_agent_ownership, %{opts: opts})

      not (is_binary(opts[:request_id]) and byte_size(opts[:request_id]) > 0) ->
        Options.invalid_runtime_input(:transfer_agent_ownership, %{request_id: opts[:request_id]})

      is_nil(opts[:expected]) ->
        {:ok, nil, opts[:request_id]}

      match?(%AgentOwnership{}, opts[:expected]) ->
        validate_expected_ownership(child, opts[:expected], opts[:request_id])

      true ->
        Options.invalid_runtime_input(:transfer_agent_ownership, %{expected: opts[:expected]})
    end
  end

  defp validate_expected_ownership(child, expected, request_id) do
    with {:ok, expected_child} <- Address.validate(expected.agent_address),
         {:ok, _expected_owner} <- Address.validate(expected.owner_address),
         true <- expected_child == child,
         true <- is_binary(expected.fence) and byte_size(expected.fence) > 0,
         true <- is_binary(expected.request_id) and byte_size(expected.request_id) > 0 do
      {:ok, expected, request_id}
    else
      _ -> Options.invalid_runtime_input(:transfer_agent_ownership, %{expected: expected})
    end
  end

  defp require_instance_namespace(instance) do
    case RuntimeStore.instance_namespace(instance) do
      namespace when is_binary(namespace) ->
        {:ok, namespace}

      nil ->
        {:error,
         Jido.Error.validation_error("Jido instance does not have a stable namespace",
           kind: :input,
           subject: Jido.Agent.Address,
           details: %{
             code: :jido_namespace_required,
             instance: instance
           }
         )}
    end
  end

  defp validate_address_delete_options(opts) do
    if Keyword.keyword?(opts) and length(Keyword.keys(opts)) == length(Enum.uniq(Keyword.keys(opts))) do
      {:ok, opts}
    else
      {:error,
       Jido.Error.validation_error("Agent Address delete options must be a unique keyword list",
         kind: :input,
         subject: Jido.Agent.Address,
         details: %{code: :jido_instance_invalid_config, value: opts}
       )}
    end
  end

  defp validate_create_agent_options(opts),
    do: validate_address_operation_options(:create_agent, opts, [:id, :partition, :state])

  defp validate_activate_agent_options(opts),
    do: validate_address_operation_options(:activate_agent, opts, [:id, :partition])

  defp validate_reconcile_options(opts),
    do: validate_address_operation_options(:reconcile_agent, opts, [])

  defp validate_upgrade_options(opts),
    do: validate_address_operation_options(:upgrade_agent, opts, [:context])

  defp validate_replace_options(opts) do
    with :ok <-
           validate_address_operation_options(:replace_agent, opts, [
             :expected,
             :id,
             :partition,
             :state_policy
           ]),
         {:ok, policy} <- replace_state_policy(opts),
         {:ok, expected} <- replace_expected_definition(opts) do
      {:ok, policy, expected}
    end
  end

  defp replace_state_policy(opts) do
    case Keyword.get(opts, :state_policy, :preserve) do
      policy when policy in [:preserve, :reset] -> {:ok, policy}
      policy -> Options.invalid_runtime_input(:replace_agent, %{state_policy: policy})
    end
  end

  defp replace_expected_definition(opts) do
    case Keyword.fetch(opts, :expected) do
      {:ok, %Jido.Agent{id: nil, state: nil} = expected} -> {:ok, expected}
      {:ok, expected} -> Options.invalid_runtime_input(:replace_agent, %{expected: expected})
      :error -> Options.invalid_runtime_input(:replace_agent, %{expected: :required})
    end
  end

  defp replacement_agent(source, id, saved_state, state_policy) do
    opts =
      case state_policy do
        :preserve -> [id: id, state: saved_state]
        :reset -> [id: id]
      end

    Jido.Agent.instantiate(source, opts)
  end

  defp replaceable_turn(nil), do: :ok

  defp replaceable_turn(%{terminal_result: %Jido.AgentServer.TurnResult{}}),
    do: {:error, :result_acknowledgement_required}

  defp replaceable_turn(%{status: status}) when status in [:completed, :failed, :cancelled],
    do: :ok

  defp replaceable_turn(_turn), do: {:error, :turn_in_flight}

  defp replace_agent_record(instance, address, record, replacement, expected, state_policy) do
    {:ok, saved, persistence_revision, agent_revision, turn} = record
    saved_definition = Jido.Agent.definition(saved)
    replacement_definition = Jido.Agent.definition(replacement)

    cond do
      saved_definition == replacement_definition and
          replacement_state_applied?(saved, replacement, state_policy) ->
        :ok

      saved_definition == expected ->
        Jido.Persistence.replace_agent(instance, replacement, saved.module,
          instance: instance,
          partition: address.partition,
          reason: :definition_update,
          revision: persistence_revision + 1,
          expected_revision: persistence_revision,
          agent_revision: agent_revision + 1,
          server_turn: turn
        )

      true ->
        {:error, {:agent_definition_conflict, address.id}}
    end
  end

  defp replacement_state_applied?(_saved, _replacement, :preserve), do: true

  defp replacement_state_applied?(saved, replacement, :reset),
    do: saved.state == replacement.state

  defp prepare_definition_upgrade(instance, address) do
    case resolve_address_target(instance, address) do
      {:ok, pid} ->
        with {:ok, snapshot} <- stop_idle_agent(pid, :definition_upgrade), do: {:ok, snapshot.agent, true}

      {:error, :not_found} ->
        with {:ok, agent, _persistence_revision, _agent_revision, _turn} <-
               load_record(instance, address),
             do: {:ok, agent, false}

      {:error, state} when state in [:recovering, :passivating] ->
        {:error, :agent_busy}

      {:error, _reason} = error ->
        error
    end
  end

  defp restore_after_upgrade(_instance, _address, false), do: :ok

  defp restore_after_upgrade(instance, address, true) do
    case activate_agent(instance, address) do
      {:ok, _pid} -> :ok
      {:error, _reason} = error -> error
    end
  end

  defp ensure_reconciled(instance, address) do
    case reconciliation_reason(instance, address) do
      {:ok, _reason} -> {:error, :reconciliation_required}
      :error -> :ok
      {:error, _reason} = error -> error
    end
  end

  defp reconciliation_reason(instance, address),
    do: RuntimeStore.fetch(instance, :agent_reconciliation, address)

  @doc false
  @spec __drain_mesh_worker__(atom(), Address.t(), pid(), reference()) :: :ok | {:error, term()}
  def __drain_mesh_worker__(instance, address, mesh, ref) do
    with {_, %{mesh: ^mesh}} <- RuntimeStore.instance_cluster(instance),
         :ok <- Mesh.request(mesh, {:draining, ref, address}) do
      case resolve_agent(instance, address) do
        {:error, :not_found} -> :ok
        {:ok, pid} -> drain_mesh_activation(instance, address, pid)
        error -> error
      end
    else
      _ -> {:error, :cluster_unavailable}
    end
  end

  defp drain_mesh_activation(instance, address, pid) do
    # stop/3 normally finishes a Turn. A durable wait has no running work to
    # finish. Verify the matching checkpoint before withdrawing its activation.
    case AgentServer.status(pid) do
      %{work_state: :idle, queue_depth: 0, effects: :none, durability: :durable} ->
        Jido.stop_agent(instance, pid, partition: address.partition)

      %{
        work_state: :waiting,
        queue_depth: 0,
        effects: :none,
        durability: :durable,
        active_turn_id: id,
        persistence_revision: rev
      }
      when is_binary(id) ->
        case passivated_status(instance, address) do
          %{work_state: :waiting, active_turn_id: ^id, persistence_revision: ^rev} ->
            terminate_registered_activation(instance, address)

          _ ->
            {:error, :cluster_busy}
        end

      _ ->
        {:error, :cluster_busy}
    end
  end

  defp terminate_registered_activation(instance, address) do
    key = AgentServer.RegistrationGuard.registry_key(address.id, address.partition)

    case Registry.lookup(Names.registry(instance), key) do
      [{root, {:activation, _activation_id}}] ->
        case DynamicSupervisor.terminate_child(Names.agent_supervisor(instance), root) do
          :ok -> :ok
          {:error, :not_found} -> :ok
        end

      _other ->
        :ok
    end
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  defp validate_address_operation_options(operation, opts, allowed) do
    case Keyword.keys(opts) -- allowed do
      [] ->
        :ok

      keys ->
        {:error,
         Jido.Error.validation_error("Agent Address operation options contain unknown keys",
           kind: :input,
           subject: Jido.Agent.Address,
           details: %{
             code: :jido_instance_invalid_config,
             operation: operation,
             keys: Enum.uniq(keys)
           }
         )}
    end
  end

  defp load_record(instance, address), do: Jido.Persistence.load_agent_address(instance, address, instance: instance)
end
