defmodule Jido.AgentServer.Worker.Client do
  @moduledoc false

  alias Jido.Agent.Validation
  alias Jido.AgentServer.{Lifecycle, Pending, RegistrationGuard, ReplyGate, Snapshot}
  alias Jido.AgentServer.Supervisor, as: ServerSupervisor
  alias Jido.AgentServer.Worker.Options

  @spec whereis(atom(), String.t(), keyword()) :: pid() | nil
  def whereis(jido, id, opts \\ []) do
    with true <- is_atom(jido) and not is_nil(jido) and is_binary(id),
         true <- Lifecycle.unique_keyword?(opts) and Keyword.keys(opts) -- [:partition] == [],
         true <- Options.valid_partition?(opts[:partition]),
         [{root, {:activation, _activation_id}}] <-
           Registry.lookup(
             Jido.Instance.Names.registry(jido),
             RegistrationGuard.registry_key(id, opts[:partition])
           ),
         pid when is_pid(pid) <- ServerSupervisor.live_worker(root),
         true <- alive?(pid) do
      pid
    else
      _ -> nil
    end
  rescue
    ArgumentError -> nil
  end

  @spec alive?(Jido.AgentServer.Worker.server()) :: boolean()
  def alive?(server) do
    case GenServer.whereis(server) do
      pid when is_pid(pid) and node(pid) == node() ->
        Process.alive?(pid) and :proc_lib.translate_initial_call(pid) == {Jido.AgentServer.Worker, :init, 1}

      _ ->
        false
    end
  rescue
    _ -> false
  catch
    :exit, _ -> false
  end

  @spec stop(Jido.AgentServer.Worker.server(), term(), timeout()) :: {:ok, Snapshot.t()} | {:error, term()}
  def stop(server, reason \\ :shutdown, timeout \\ 5_000) do
    with :ok <- Lifecycle.validate_timeout([timeout: timeout], :timeout),
         {:ok, worker, root} <- :gen_statem.call(server, :stop_target, Lifecycle.control_wait(timeout)) do
      reason = shutdown_reason(reason)
      ref = Process.monitor(root)

      try do
        with {:ok, %Snapshot{} = snapshot} <- request_control(worker, {:stop, reason}, :finish, timeout) do
          receive do
            {:DOWN, ^ref, :process, ^root, _} -> {:ok, snapshot}
          after
            timeout -> exit({:timeout, {Jido.AgentServer.Worker, :stop, [server, reason, timeout]}})
          end
        end
      after
        Process.demonitor(ref, [:flush])
      end
    end
  end

  @spec cancel_turn(Jido.AgentServer.Worker.server(), String.t(), timeout()) :: :ok | {:error, term()}
  def cancel_turn(server, turn_id, timeout \\ 5_000) when is_binary(turn_id) do
    with :ok <- Lifecycle.validate_wait(timeout), do: :gen_statem.call(server, {:cancel, turn_id}, timeout)
  end

  @spec quiesce(Jido.AgentServer.Worker.server(), keyword()) ::
          {:ok, Jido.AgentServer.Status.t()} | {:error, term()}
  def quiesce(server, opts \\ []) do
    with {:ok, active, timeout} <- Lifecycle.control_options(opts),
         do: request_control(server, :quiesce, active, timeout)
  end

  @spec resume(Jido.AgentServer.Worker.server(), timeout()) ::
          {:ok, Jido.AgentServer.Status.t()} | {:error, term()}
  def resume(server, timeout \\ 5_000) do
    with :ok <- Lifecycle.validate_wait(timeout), do: :gen_statem.call(server, :resume, timeout)
  end

  @spec plugin_state(Jido.AgentServer.Worker.server(), module(), timeout()) :: {:ok, term()} | {:error, term()}
  def plugin_state(server, plugin, timeout \\ 5_000) do
    with :ok <- Lifecycle.validate_wait(timeout),
         do: :gen_statem.call(server, {:plugin_state, plugin}, timeout)
  end

  @spec call(Jido.AgentServer.Worker.server(), Jido.Signal.t(), timeout() | keyword()) ::
          Jido.AgentServer.Worker.signal_result()
  def call(server, signal, timeout_or_opts \\ 5_000) do
    with {:ok, signal} <- Validation.normalize_signal(signal),
         {:ok, opts, context} <- Options.call_options(timeout_or_opts),
         {:ok, deadline} <- Lifecycle.admission_deadline(opts) do
      timeout = Keyword.get(opts, :timeout, 5_000)
      target = opts[:resume_wait] || opts[:turn_id] || Jido.Id.uuid7()
      reply_gate = ReplyGate.start(self(), server)

      try do
        result =
          :gen_statem.call(
            server,
            turn_event(target, signal, context, deadline, reply_gate, Keyword.get(opts, :result_handoff, false)),
            timeout
          )

        :ok = ReplyGate.open(reply_gate)
        result
      catch
        kind, reason ->
          ReplyGate.abandon(reply_gate)
          :erlang.raise(kind, reason, __STACKTRACE__)
      end
    end
  end

  @spec submit(Jido.AgentServer.Worker.server(), Jido.Signal.t(), keyword()) :: Pending.t() | {:error, term()}
  def submit(server, signal, opts \\ []) do
    with {:ok, signal} <- Validation.normalize_signal(signal),
         {:ok, context} <-
           Lifecycle.turn_context(opts, [
             :context,
             :admission_timeout,
             :result_handoff,
             :turn_id
           ]),
         :ok <- Options.validate_result_options(opts),
         {:ok, deadline} <- Lifecycle.admission_deadline(opts) do
      turn_id = Keyword.get(opts, :turn_id) || Jido.Id.uuid7()
      reply_gate = ReplyGate.start(self(), server)
      public_request_id = Jido.Id.uuid7()

      request_id =
        :gen_statem.send_request(
          server,
          turn_event(
            turn_id,
            signal,
            context,
            deadline,
            reply_gate,
            Keyword.get(opts, :result_handoff, false)
          )
        )

      Process.put(
        {Pending, public_request_id},
        %{request_id: request_id, reply_gate: reply_gate}
      )

      %Pending{
        turn_id: turn_id,
        request_id: public_request_id
      }
    end
  end

  @spec cast(Jido.AgentServer.Worker.server(), Jido.Signal.t(), keyword()) :: :ok | {:error, term()}
  def cast(server, signal, opts \\ []) do
    with {:ok, signal} <- Validation.normalize_signal(signal),
         {:ok, context} <- Lifecycle.turn_context(opts, [:context]) do
      :gen_statem.cast(
        server,
        turn_event(Jido.Id.uuid7(), signal, context, :infinity, nil, false)
      )
    end
  end

  @spec await(Pending.t(), timeout()) :: Jido.AgentServer.Worker.signal_result()
  def await(pending, timeout \\ 5_000)

  def await(%Pending{request_id: public_request_id}, timeout) do
    with :ok <- Lifecycle.validate_wait(timeout),
         %{request_id: request_id, reply_gate: reply_gate} <-
           Process.get({Pending, public_request_id}) do
      case :gen_statem.wait_response(request_id, timeout) do
        {:reply, result} ->
          Process.delete({Pending, public_request_id})
          ReplyGate.open(reply_gate)
          result

        :timeout ->
          {:error, :timeout}

        {:error, {reason, _server}} ->
          Process.delete({Pending, public_request_id})
          ReplyGate.abandon(reply_gate)

          {:error,
           Jido.Error.execution_error("Agent server stopped before the turn replied", %{
             reason: reason
           })}
      end
    else
      nil -> Lifecycle.invalid_options("await must run once in the process that submitted the turn")
      {:error, _reason} = error -> error
    end
  end

  @spec abandon(Pending.t()) :: :ok | {:error, term()}
  def abandon(%Pending{request_id: public_request_id}) do
    case Process.delete({Pending, public_request_id}) do
      %{request_id: request_id, reply_gate: reply_gate} ->
        ReplyGate.abandon(reply_gate)
        _response = :gen_statem.receive_response(request_id, 0)
        :ok

      nil ->
        Lifecycle.invalid_options("abandon must run once in the process that submitted the turn")
    end
  end

  @spec status(Jido.AgentServer.Worker.server(), timeout()) :: Jido.AgentServer.Status.t() | {:error, term()}
  def status(server, timeout \\ 5_000) do
    with :ok <- Lifecycle.validate_wait(timeout), do: :gen_statem.call(server, :status, timeout)
  end

  @spec snapshot(Jido.AgentServer.Worker.server(), timeout()) :: Snapshot.t() | {:error, term()}
  def snapshot(server, timeout \\ 5_000) do
    with :ok <- Lifecycle.validate_wait(timeout), do: :gen_statem.call(server, :snapshot, timeout)
  end

  @spec ownership(Jido.AgentServer.Worker.server(), timeout()) ::
          {:ok, Jido.AgentOwnership.t() | nil} | {:error, term()}
  def ownership(server, timeout) do
    with :ok <- Lifecycle.validate_wait(timeout),
         do: safe_runtime_call(server, :ownership, timeout)
  end

  @spec ownership_context(Jido.AgentServer.Worker.server(), timeout()) :: {:ok, map()} | {:error, term()}
  def ownership_context(server, timeout) do
    with :ok <- Lifecycle.validate_wait(timeout),
         do: safe_runtime_call(server, :ownership_context, timeout)
  end

  @spec transfer_ownership(
          Jido.AgentServer.Worker.server(),
          map(),
          Jido.AgentOwnership.t() | nil,
          String.t(),
          timeout()
        ) :: {:ok, Jido.AgentOwnership.t()} | {:error, term()}
  def transfer_ownership(server, owner, expected, request_id, timeout) do
    with :ok <- Lifecycle.validate_wait(timeout),
         do: safe_runtime_call(server, {:transfer_ownership, owner, expected, request_id}, timeout)
  end

  @spec await_ready(Jido.AgentServer.Worker.server(), timeout()) :: :ok | {:error, term()}
  def await_ready(server, timeout \\ 5_000) do
    with :ok <- Lifecycle.validate_wait(timeout) do
      try do
        :gen_statem.call(server, :await_ready, timeout)
      catch
        :exit, reason -> Lifecycle.ready_exit(server, reason)
      end
    end
  end

  defp shutdown_reason(reason) when reason in [:normal, :shutdown], do: reason
  defp shutdown_reason({:shutdown, _} = reason), do: reason
  defp shutdown_reason(reason), do: {:shutdown, reason}

  defp request_control(server, kind, active, timeout) do
    # Give the worker time to report its deadline and bound the caller's wait.
    :gen_statem.call(server, {:control, kind, active, timeout}, Lifecycle.control_wait(timeout))
  end

  defp turn_event(target, signal, context, deadline, reply_gate, false),
    do: {:turn, {target, make_ref()}, signal, context, deadline, reply_gate}

  defp turn_event(turn_id, signal, context, deadline, reply_gate, true),
    do: {:turn, {turn_id, make_ref()}, signal, context, deadline, reply_gate, true}

  defp safe_runtime_call(server, request, timeout) do
    :gen_statem.call(server, request, timeout)
  catch
    :exit, _reason -> {:error, :unavailable}
  end
end
