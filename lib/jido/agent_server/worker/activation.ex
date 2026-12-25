defmodule Jido.AgentServer.Worker.Activation do
  @moduledoc false

  @spec admission_mode(:ets.tid() | nil) :: :open | :quiescing | :quiesced | :blocked
  def admission_mode(nil), do: :open

  def admission_mode(table) do
    case :ets.lookup(table, :admission) do
      [{:admission, mode}] -> mode
      [] -> :open
    end
  end

  @spec persist_admission(:ets.tid() | nil, :open | :quiescing | :quiesced | :blocked) :: :ok | true
  def persist_admission(nil, _mode), do: :ok
  def persist_admission(table, mode), do: :ets.insert(table, {:admission, mode})

  @spec set_admission(map(), :open | :quiescing | :quiesced | :blocked) :: map()
  def set_admission(data, mode) do
    persist_admission(data.activation_state, mode)
    %{data | admission_mode: mode}
  end

  @spec settled?(map()) :: boolean()
  def settled?(data) do
    data.active == nil and data.pending_handoff == nil and data.parent_effect == nil and
      map_size(data.postponed) == 0
  end

  @spec safe_residency_idle?(map()) :: boolean()
  def safe_residency_idle?(data) do
    settled?(data) or
      (data.persistence not in [nil, false] and data.active != nil and
         data.active.worker == nil and data.active.operation == nil and data.active.waits != [])
  end

  @spec cancel_idle(map()) :: map()
  def cancel_idle(%{idle_timer: nil} = data), do: data

  def cancel_idle(data) do
    {timer, _} = data.idle_timer
    Process.cancel_timer(timer)
    %{data | idle_timer: nil}
  end

  @spec arm_idle(map()) :: map()
  def arm_idle(data) do
    data = cancel_idle(data)

    if data.idle_timeout != :infinity and data.admission_mode == :open and
         data.topology_handoffs.outbox == [] and safe_residency_idle?(data) do
      token = make_ref()
      timer = Process.send_after(self(), {:idle_timeout, token}, data.idle_timeout)
      %{data | idle_timer: {timer, token}}
    else
      data
    end
  end

  @spec idle_transition(map(), [:gen_statem.action()]) ::
          {:next_state, :idle, map(), [:gen_statem.action()]}
  def idle_transition(data, replies \\ []) do
    {:next_state, :idle, arm_idle(data),
     replies ++
       [{:next_event, :internal, :recover_turn}, {:next_event, :internal, :control_progress}] ++
       topology_delivery_actions(data)}
  end

  @spec topology_delivery_actions(map()) :: [:gen_statem.action()]
  def topology_delivery_actions(%{
        admission_mode: :open,
        topology_handoffs: %{outbox: [_ | _]},
        topology_delivery: state
      })
      when state in [nil, :ready, :acknowledged] do
    case state do
      nil -> [{{:timeout, :topology_delivery}, 0, :ready}]
      _ready -> [{:next_event, :internal, :topology_delivery}]
    end
  end

  def topology_delivery_actions(_data), do: []

  @spec reconciliation_failure?(term()) :: boolean()
  def reconciliation_failure?(:conflict), do: true
  def reconciliation_failure?(:indeterminate), do: true
  def reconciliation_failure?(:uncertain), do: true
  def reconciliation_failure?({kind, _reason}) when kind in [:indeterminate, :uncertain], do: true

  def reconciliation_failure?(%{details: %{reason: reason}}),
    do: reconciliation_failure?(reason)

  def reconciliation_failure?(_reason), do: false

  @spec mark_reconciliation_required(map(), term()) :: :ok
  def mark_reconciliation_required(%{jido: jido, agent_address: address}, reason)
      when is_atom(jido) and not is_nil(jido) do
    _ = Jido.Instance.RuntimeStore.put(jido, :agent_reconciliation, address, reason)
    :ok
  end

  def mark_reconciliation_required(_data, _reason), do: :ok
end
