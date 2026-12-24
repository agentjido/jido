defmodule Jido.AgentServer.Worker.Projection do
  @moduledoc false

  alias Jido.Agent.Directive.Reply
  alias Jido.AgentServer.{Effects, Status, TurnResult}
  alias Jido.Durable.Continuation

  @spec public_status(atom(), map()) :: Status.t()
  def public_status(phase, data) do
    status = Status.new(phase, data)

    case Continuation.terminal_result(data.server_turn) do
      {:ok, _result} -> %{status | admission: :blocked}
      :error -> status
    end
  end

  @spec redact_status({term(), term()}) :: {term(), term()}
  def redact_status({:data, %{agent: agent} = data}) do
    {:data,
     %{
       agent_id: agent.id,
       agent_module: agent.module,
       state_version: data.state_version,
       redacted: true
     }}
  end

  def redact_status({:data, _data}), do: {:data, :redacted}

  def redact_status({key, events}) when key in [:queue, :postponed, :timeouts] and is_list(events),
    do: {key, Enum.map(events, &redact_event/1)}

  def redact_status({:log, _log}), do: {:log, []}
  def redact_status({:reason, reason}), do: {:reason, log_reason(reason)}
  def redact_status(entry), do: entry

  defp redact_event({type, _content}), do: {type, :redacted}
  defp redact_event(_event), do: :redacted

  # Logs name a failure without carrying the values inside its reason.
  @spec log_reason(term()) :: atom()
  def log_reason(reason) when is_atom(reason), do: reason
  def log_reason(%{code: code}) when is_atom(code) and not is_nil(code), do: code
  def log_reason(%{details: %{code: code}}) when is_atom(code) and not is_nil(code), do: code
  def log_reason(%{__struct__: module}), do: module
  def log_reason(reason) when is_tuple(reason) and is_atom(elem(reason, 0)), do: elem(reason, 0)
  def log_reason(_reason), do: :unknown

  @spec execution_error(String.t(), term()) :: Jido.Error.ExecutionError.t()
  def execution_error(message, reason),
    do: Jido.Error.execution_error(message, %{reason: reason})

  @spec commit_replies(map()) :: [:gen_statem.reply_action()]
  def commit_replies(%{active: %{result: {:handoff, _, _, _}}}), do: []
  def commit_replies(data), do: accepted_reply(data) ++ cancel_replies(data.active, :ok)

  @spec accepted_reply(map()) :: [:gen_statem.reply_action()]
  def accepted_reply(%{active: %{from: nil}}), do: []
  def accepted_reply(data), do: reply(data.active.from, {:ok, reply_turn_result(data)})
  @spec accepted_reply(map(), TurnResult.status() | nil) :: [:gen_statem.reply_action()]
  def accepted_reply(%{active: %{from: nil}}, _status), do: []
  def accepted_reply(data, status), do: reply(data.active.from, {:ok, turn_result(data, status)})

  @spec turn_result(map(), TurnResult.status() | nil, integer() | nil) :: TurnResult.t()
  def turn_result(data, status \\ nil, completed_at \\ nil) do
    active = data.active
    status = status || turn_status(active.result)

    %TurnResult{
      turn_id: active.turn_id,
      agent_address: data.agent_address,
      agent_activation_id: data.agent_activation_id,
      status: status,
      durability:
        cond do
          data.persistence in [nil, false] -> :memory
          status == :uncertain -> :unknown
          true -> :durable
        end,
      agent_revision: data.agent_revision,
      persistence_revision: data.persistence_revision,
      completed_at:
        completed_at ||
          if(status == :waiting, do: nil, else: System.system_time(:millisecond)),
      reply: Map.get(active, :reply),
      waits: if(status == :waiting, do: active.waits, else: []),
      effects: if(active.effects == [], do: :none, else: :pending),
      error: turn_error(active.result, status)
    }
  end

  @spec reply_turn_result(map()) :: TurnResult.t()
  def reply_turn_result(data) do
    turn_id = data.active.turn_id

    case Continuation.terminal_result(data.server_turn) do
      {:ok, %{turn_id: ^turn_id} = result} ->
        result

      _other ->
        case data.server_turn do
          %{resume: %{result: %{turn_id: ^turn_id} = result}} -> result
          _receipt -> turn_result(data)
        end
    end
  end

  @spec completed_retry_result(map(), String.t()) :: TurnResult.t()
  def completed_retry_result(data, turn_id) do
    %TurnResult{
      turn_id: turn_id,
      agent_address: data.agent_address,
      agent_activation_id: data.agent_activation_id,
      status: :committed,
      durability: if(data.persistence in [nil, false], do: :memory, else: :durable),
      agent_revision: data.agent_revision,
      persistence_revision: data.persistence_revision,
      completed_at: System.system_time(:millisecond),
      reply: nil,
      waits: [],
      effects: :none,
      error: nil
    }
  end

  @spec projected_turn_result(map(), tuple(), non_neg_integer(), non_neg_integer() | nil) ::
          TurnResult.t()
  def projected_turn_result(data, result, agent_revision, persistence_revision) do
    {reply_signal, effects} =
      case result do
        result when elem(result, 0) in [:ok, :handoff] ->
          {_candidate, directives} = success_candidate_and_directives(result)
          take_reply(directives)

        _other ->
          {nil, []}
      end

    active = %{data.active | result: result, reply: reply_signal, effects: effects}

    turn_result(
      %{
        data
        | active: active,
          agent_revision: agent_revision,
          persistence_revision: persistence_revision
      },
      nil,
      System.system_time(:millisecond)
    )
  end

  @spec take_reply([Jido.Agent.Directive.t()]) :: {Jido.Signal.t() | nil, [Jido.Agent.Directive.t()]}
  def take_reply(directives) do
    {replies, effects} = Enum.split_with(directives, &match?(%Reply{}, &1))

    reply =
      case replies do
        [%Reply{signal: signal}] -> signal
        [] -> nil
      end

    {reply, effects}
  end

  @spec prepared_reply(Jido.Signal.t() | nil, map()) :: Jido.Signal.t() | nil
  def prepared_reply(nil, _context), do: nil

  def prepared_reply(signal, context) do
    case Effects.prepare_reply(signal, context) do
      {:ok, prepared} -> prepared
      {:error, _reason} -> nil
    end
  end

  @spec effect_context(map()) :: map()
  def effect_context(data) do
    active = data.active

    %{
      agent: data.agent,
      activation_state: data.activation_state,
      parent: data.parent,
      jido: data.jido,
      partition: data.partition,
      server: self(),
      turn_id: active.turn_id,
      signal_id: active.signal_id,
      state_version: data.state_version,
      default_dispatch: data.default_dispatch,
      plugin_specs: data.plugin_specs,
      plugin_refs: data.plugin_refs,
      source_signal: active.source_signal,
      effective_signal: active.prepared.signal,
      turn_context: active.turn_context,
      requester: active.requester
    }
  end

  @spec success_candidate_and_directives(
          {:ok, Jido.Agent.t(), [Jido.Agent.Directive.t()]}
          | {:handoff, Jido.Agent.t(), Jido.Instruction.t(), [Jido.Agent.Directive.t()]}
        ) :: {Jido.Agent.t(), [Jido.Agent.Directive.t()]}
  def success_candidate_and_directives({:ok, candidate, directives}), do: {candidate, directives}
  def success_candidate_and_directives({:handoff, candidate, _instruction, directives}), do: {candidate, directives}

  @spec handoff_result?(term()) :: boolean()
  def handoff_result?({:handoff, _candidate, %Jido.Instruction{}, _directives}), do: true
  def handoff_result?(_result), do: false

  @spec handoff_turn_id(map()) :: String.t() | nil
  def handoff_turn_id(%{handoff_receipt: %{id: id}}), do: id
  def handoff_turn_id(_active), do: nil

  @spec handoff_predecessor_id(map()) :: String.t() | nil
  def handoff_predecessor_id(%{handoff_predecessor_id: id}), do: id
  def handoff_predecessor_id(_active), do: nil

  @spec reply(:gen_statem.from() | nil, term()) :: [:gen_statem.reply_action()]
  def reply(nil, _result), do: []
  def reply(from, result), do: [{:reply, from, result}]

  @spec cancel_replies(map(), term()) :: [:gen_statem.reply_action()]
  def cancel_replies(active, result),
    do: Enum.flat_map(active.cancel_waiters, &reply(&1, result))

  defp turn_status({status, _candidate, _directives}) when status in [:ok, :handoff],
    do: :committed

  defp turn_status({:error, :cancelled}), do: :cancelled
  defp turn_status({:error, :turn_timeout}), do: :timed_out
  defp turn_status({:error, reason}) when reason in [:indeterminate, :uncertain], do: :uncertain

  defp turn_status({:error, {reason, _details}}) when reason in [:indeterminate, :uncertain],
    do: :uncertain

  defp turn_status({:error, _reason}), do: :failed

  defp turn_error({:error, reason}, status)
       when status in [:failed, :cancelled, :timed_out, :uncertain] do
    if Status.process_neutral?(reason), do: reason, else: log_reason(reason)
  end

  defp turn_error(_result, _status), do: nil
end
