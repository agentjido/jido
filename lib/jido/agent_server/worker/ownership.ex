defmodule Jido.AgentServer.Worker.Ownership do
  @moduledoc false

  alias Jido.AgentOwnership
  alias Jido.AgentServer.Lifecycle
  alias Jido.AgentServer.Supervisor, as: ServerSupervisor
  alias Jido.AgentServer.Worker.{Execution, Projection}
  alias Jido.Signal

  @spec monitor_parent(:ets.tid() | nil) :: map() | nil
  def monitor_parent(nil), do: nil

  def monitor_parent(state) do
    case ServerSupervisor.parent(state) do
      nil -> nil
      parent -> Map.put(parent, :monitor, Process.monitor(parent.activation))
    end
  end

  @spec monitor_children(:ets.tid() | nil) :: %{
          optional(reference()) => {:root | :reservation, term(), reference()}
        }
  def monitor_children(nil), do: %{}

  def monitor_children(state) do
    Map.new(ServerSupervisor.records(state), fn {{:child, tag}, record} ->
      {kind, pid} =
        case record do
          %{root: root} -> {:root, root}
          %{caller: caller} -> {:reservation, caller}
        end

      {Process.monitor(pid), {kind, tag, record.token}}
    end)
  end

  @spec child_context(atom(), map()) :: map()
  def child_context(phase, data) do
    %{
      ready?: phase not in [:restoring, :initializing],
      activation: data.activation,
      state: data.activation_state,
      agent_id: data.agent.id,
      jido: data.jido,
      partition: data.partition,
      opts:
        Enum.map(Lifecycle.runtime_keys(), &{&1, Map.fetch!(data, &1)}) ++
          [runner: data.runner, jido: data.jido, partition: data.partition]
    }
  end

  @spec reserve_child(:gen_statem.from(), term(), reference(), map()) ::
          {:keep_state, map(), [:gen_statem.reply_action()]}
  def reserve_child(from, tag, token, data) do
    {caller, _} = from
    result = ServerSupervisor.reserve(data.activation_state, tag, token, caller)

    data =
      if result == :ok,
        do: %{
          data
          | child_monitors: Map.put(data.child_monitors, Process.monitor(caller), {:reservation, tag, token})
        },
        else: data

    {:keep_state, data, Projection.reply(from, result)}
  end

  @spec forget_child(:gen_statem.from(), term(), pid(), map()) ::
          {:keep_state_and_data, [:gen_statem.reply_action()]}
  def forget_child(from, tag, root, data) do
    case :ets.lookup(data.activation_state, {:child, tag}) do
      [{_, %{root: ^root, token: token}}] ->
        ServerSupervisor.release(data.activation_state, tag, token)

      _ ->
        :ok
    end

    {:keep_state_and_data, Projection.reply(from, :ok)}
  end

  @spec ownership_status(map()) ::
          {:ok, AgentOwnership.t() | nil} | {:error, :ownership_not_transferable}
  def ownership_status(data) do
    case data.parent do
      nil -> {:ok, nil}
      %{kind: :dynamic_ownership} = parent -> {:ok, public_ownership(data.agent_address, parent)}
      _other -> {:error, :ownership_not_transferable}
    end
  end

  @spec ownership_context(map()) :: %{
          activation: pid() | nil,
          jido: atom() | nil,
          partition: term(),
          parent_activation: pid() | nil
        }
  def ownership_context(data) do
    %{
      activation: data.activation,
      jido: data.jido,
      partition: data.partition,
      parent_activation: if(data.parent, do: data.parent.activation)
    }
  end

  @spec transfer_ownership(:gen_statem.from(), map(), AgentOwnership.t() | nil, String.t(), map()) ::
          {:keep_state, map(), [:gen_statem.reply_action()]}
          | {:keep_state_and_data, [:gen_statem.reply_action()]}
  def transfer_ownership(from, owner, expected, request_id, data) do
    case change_ownership(data, owner, expected, request_id) do
      {:ok, ownership, data} -> {:keep_state, data, Projection.reply(from, {:ok, ownership})}
      {:error, reason} -> {:keep_state_and_data, Projection.reply(from, {:error, reason})}
    end
  end

  @spec handle_parent_down(term(), map()) ::
          {:stop, {:shutdown, :parent_down}, map()} | {:keep_state, map()}
  def handle_parent_down(reason, data) do
    parent = data.parent
    :ets.insert(data.activation_state, {:parent, nil})
    data = %{data | parent: nil}

    case parent.policy do
      :stop ->
        {:stop, {:shutdown, :parent_down}, data}

      :continue ->
        {:keep_state, data}

      :emit_orphan ->
        signal =
          Signal.new!(
            "jido.agent_server.orphaned",
            %{parent_id: parent.agent_id, tag: parent.tag, reason: inspect(reason)},
            source: "/agent/" <> data.agent.id
          )

        dispatch = Signal.Dispatch.inherit_bus_scope(parent.dispatch, data.jido)
        task = Task.async(fn -> Jido.Signal.Dispatch.dispatch(signal, dispatch) end)
        timer = Process.send_after(self(), {:orphan_timeout, task.ref}, data.directive_timeout)

        {:keep_state,
         %{
           data
           | parent_effect: %{
               task: task,
               timer: timer,
               deadline: System.monotonic_time(:millisecond) + data.directive_timeout
             }
         }}
    end
  end

  @spec handle_parent_effect_result(term(), map()) ::
          {:keep_state, map(), [:gen_statem.action()]}
          | {:stop, {:shutdown, :orphan_dispatch_failed}, map()}
  def handle_parent_effect_result(result, data) do
    Execution.complete_task(data.parent_effect.task)
    Process.cancel_timer(data.parent_effect.timer)
    expired = System.monotonic_time(:millisecond) >= data.parent_effect.deadline
    data = %{data | parent_effect: nil}

    if result == :ok and not expired,
      do: {:keep_state, data, [{:next_event, :internal, :control_progress}]},
      else: {:stop, {:shutdown, :orphan_dispatch_failed}, data}
  end

  @spec handle_child_registered(term(), reference(), pid(), map()) ::
          {:keep_state, map()} | :keep_state_and_data
  def handle_child_registered(tag, token, root, data) do
    case :ets.lookup(data.activation_state, {:child, tag}) do
      [{_, %{token: ^token, root: ^root}}] ->
        monitors = forget_child_monitors(data.child_monitors, tag, token)
        monitors = Map.put(monitors, Process.monitor(root), {:root, tag, token})
        {:keep_state, %{data | child_monitors: monitors}}

      _ ->
        :keep_state_and_data
    end
  end

  @spec handle_child_released(term(), reference(), map()) :: {:keep_state, map()}
  def handle_child_released(tag, token, data) do
    {:keep_state, %{data | child_monitors: forget_child_monitors(data.child_monitors, tag, token)}}
  end

  @spec handle_child_down(reference(), pid(), term(), map()) :: {:keep_state, map()}
  def handle_child_down(ref, pid, reason, data) do
    {{kind, tag, token}, monitors} = Map.pop(data.child_monitors, ref)

    case {kind, :ets.lookup(data.activation_state, {:child, tag})} do
      {:reservation, [{_, %{root: _root}}]} ->
        :ok

      {:reservation, [{_, %{token: ^token, caller: ^pid} = record}]} ->
        :ets.delete_object(data.activation_state, {{:child, tag}, record})

      {_kind, [{_, %{token: ^token, root: ^pid} = record}]} ->
        if record.restart? == false or
             (Map.get(record, :restart, :transient) != :permanent and
                (reason in [:normal, :shutdown] or match?({:shutdown, _}, reason))),
           do: :ets.delete_object(data.activation_state, {{:child, tag}, record})

      _ ->
        :ok
    end

    {:keep_state, %{data | child_monitors: monitors}}
  end

  defp change_ownership(%{parent: parent} = data, owner, expected, request_id) do
    request = %{expected: expected, owner_address: owner.address, request_id: request_id}

    cond do
      not is_nil(parent) and not match?(%{kind: :dynamic_ownership}, parent) ->
        {:error, :ownership_not_transferable}

      data.parent_effect != nil ->
        {:error, :ownership_transition_pending}

      idempotent_ownership_request?(parent, request) ->
        {:ok, public_ownership(data.agent_address, parent), data}

      conflicting_ownership_request?(parent, request_id) ->
        {:error, :request_id_conflict}

      public_ownership(data.agent_address, parent) != expected ->
        {:error, :stale_ownership}

      true ->
        validate_new_owner(data, parent, owner, request)
    end
  end

  defp validate_new_owner(data, parent, owner, request) do
    cond do
      not Process.alive?(owner.activation) ->
        {:error, :owner_unavailable}

      match?(%{activation: activation} when activation == owner.activation, parent) ->
        {:error, :same_owner}

      true ->
        install_ownership(data, owner, request)
    end
  end

  defp idempotent_ownership_request?(%{kind: :dynamic_ownership, last_request: request}, request),
    do: true

  defp idempotent_ownership_request?(_parent, _request), do: false

  defp conflicting_ownership_request?(%{kind: :dynamic_ownership, request_id: request_id}, request_id),
    do: true

  defp conflicting_ownership_request?(_parent, _request_id), do: false

  defp install_ownership(data, owner, request) do
    sequence = ownership_sequence(data.activation_state) + 1
    fence = data.agent_activation_id <> ":" <> Integer.to_string(sequence)

    stored = %{
      kind: :dynamic_ownership,
      activation: owner.activation,
      agent_id: owner.address.id,
      address: owner.address,
      policy: :stop,
      dispatch: nil,
      jido: owner.jido,
      partition: owner.partition,
      fence: fence,
      request_id: request.request_id,
      last_request: request
    }

    monitor = Process.monitor(owner.activation)

    try do
      true =
        :ets.insert(data.activation_state, [
          {:parent, stored},
          {:ownership_sequence, sequence}
        ])

      release_parent_monitor(data.parent)
      parent = Map.put(stored, :monitor, monitor)
      ownership = public_ownership(data.agent_address, parent)
      {:ok, ownership, %{data | parent: parent}}
    rescue
      ArgumentError ->
        Process.demonitor(monitor, [:flush])
        {:error, :ownership_unavailable}
    end
  end

  defp ownership_sequence(state) do
    case :ets.lookup(state, :ownership_sequence) do
      [{:ownership_sequence, sequence}] when is_integer(sequence) and sequence >= 0 -> sequence
      _other -> 0
    end
  end

  defp release_parent_monitor(%{monitor: monitor}) when is_reference(monitor),
    do: Process.demonitor(monitor, [:flush])

  defp release_parent_monitor(_parent), do: true

  defp public_ownership(_agent_address, nil), do: nil

  defp public_ownership(agent_address, %{kind: :dynamic_ownership} = parent) do
    %AgentOwnership{
      agent_address: agent_address,
      owner_address: parent.address,
      fence: parent.fence,
      request_id: parent.request_id
    }
  end

  defp public_ownership(_agent_address, _parent), do: :not_transferable

  defp forget_child_monitors(monitors, tag, token) do
    Enum.reduce(monitors, %{}, fn {ref, value}, acc ->
      case value do
        {_, ^tag, ^token} ->
          Process.demonitor(ref, [:flush])
          acc

        _ ->
          Map.put(acc, ref, value)
      end
    end)
  end
end
