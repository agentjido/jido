defmodule Jido.Durable do
  @moduledoc """
  Runs persisted Flows with `Jido.Signal` input.

  Durable execution is independent of Agents and AgentServer. It uses the
  Runner and persistence adapter of a running named Jido instance. Durable
  operations always use the persistence adapter configured on that instance.
  The execution reference is portable and contains no process identity.

  By default, `start/4` and `resume/3` run until the Flow completes, fails, becomes
  uncertain, or opens a wait. Each authored Flow component boundary is
  checkpointed before the next component starts. Work inside an unfinished
  composite component can repeat after recovery.

  `signal/5` saves one Signal as input to an open wait, then continues the Flow
  until its next durable stop. Retrying the same Signal reuses its input
  receipt and can advance any remaining work.

  To step a Flow, pass `:max_components` to `start/4`, `resume/3` or
  `signal/5`. A positive integer limits the top-level components that this
  call can run. The default is `:infinity`. A composite counts once, including
  its inner Actions and retries. Opening a wait counts once. Resolving an
  existing wait, internal routing and final output processing use no budget.

  When the limit is reached, the call confirms the checkpoint before it
  returns. A `:ready` execution can continue with `resume/3`. A wait or a
  terminal result can also occur at the limit. Each call has a new budget,
  even when it retries an input. The limit does not change the Flow.

  Each execution reference admits one direct operation at a time. A competing
  operation returns `{:error, :execution_busy}` and can retry later.
  Use `delete/2` after you save a completed or failed result.
  Set `:operation_timeout` in milliseconds to limit the operation. The
  default is `:infinity`. An in-progress storage call and worker cleanup can
  finish after expiry. A timeout stops the worker and leaves the last
  confirmed checkpoint available for retry.

  Timed waits expose `Jido.Durable.Status.next_wake_at`. A host can call
  `resume/3` at or after that UTC Unix time. A cron host calculates an
  occurrence and delivers it as a Signal; Durable does not own a scheduler.
  """

  alias Jido.Durable.{Execution, Operation, Ref, Runtime, Status}
  alias Jido.Exec.Runtime, as: ExecRuntime
  alias Jido.Persistence.ContinuationStore
  alias Jido.Signal

  @metadata_fact {:jido_durable, 1, :execution}
  @start_option_keys [:id, :context, :exec_opts, :operation_timeout, :now, :max_components]
  @resume_option_keys [:operation_timeout, :now, :max_components]
  @signal_option_keys [:operation_timeout, :now, :max_components]

  @typedoc "One durable operation result."
  @type operation_result :: {:ok, Status.t()} | {:error, term()}

  @doc "Builds a portable reference without starting work."
  @spec ref(atom(), String.t()) :: {:ok, Ref.t()} | {:error, term()}
  def ref(jido, id), do: Ref.new(jido, id)

  @doc "Starts or idempotently resumes one durable Flow for the initial Signal."
  @spec start(atom(), term(), Signal.t(), keyword()) :: operation_result()
  def start(jido, target, signal, opts \\ [])

  def start(jido, target, %Signal{} = signal, opts) do
    with :ok <- validate_options(opts, @start_option_keys),
         {:ok, config} <- persistence(jido),
         {:ok, ref} <- Ref.new(jido, Keyword.get(opts, :id, signal.id)) do
      Operation.with_owner(jido, ref, opts, fn deadline ->
        start_owned(jido, ref, target, signal, config, opts, deadline)
      end)
    end
  end

  def start(_jido, _target, _signal, _opts),
    do: {:error, Jido.Error.validation_error("durable input must be a Jido.Signal")}

  defp start_owned(jido, ref, target, signal, config, opts, deadline) do
    with {:ok, params} <- signal_params(signal),
         {:ok, context} <- durable_context(signal, Keyword.get(opts, :context, %{})),
         {:ok, exec_opts} <- exec_options(Keyword.get(opts, :exec_opts, [])),
         {:ok, instruction} <- durable_instruction(target, params, context),
         {:ok, execution} <- Execution.new(ref, instruction, signal, context, exec_opts),
         {:ok, profile, registration} <- prepare_execution(jido, config, execution) do
      Operation.execute(jido, execution, profile, Keyword.put(opts, :new_registration, registration), deadline)
    end
  end

  @doc "Resumes a stored execution and runs until its next durable stop."
  @spec resume(atom(), Ref.t(), keyword()) :: operation_result()
  def resume(jido, ref, opts \\ [])

  def resume(jido, %Ref{} = ref, opts) do
    with :ok <- validate_options(opts, @resume_option_keys),
         :ok <- validate_ref_instance(jido, ref),
         {:ok, config} <- persistence(jido) do
      Operation.with_owner(jido, ref, opts, fn deadline ->
        resume_owned(jido, ref, config, opts, deadline)
      end)
    end
  end

  def resume(_jido, _ref, _opts), do: invalid_ref()

  defp resume_owned(jido, ref, config, opts, deadline) do
    with {:ok, config} <- execution_profile(config, ref, :write),
         {:ok, execution} <- load_execution(config, ref),
         do: Operation.execute(jido, execution, config, opts, deadline)
  end

  @doc "Saves one Signal for an addressed wait and continues the durable Flow."
  @spec signal(atom(), Ref.t(), Jido.Exec.Wait.id(), Signal.t(), keyword()) ::
          operation_result()
  def signal(jido, ref, wait_id, signal, opts \\ [])

  def signal(jido, %Ref{} = ref, wait_id, %Signal{} = signal, opts) do
    with :ok <- validate_options(opts, @signal_option_keys),
         :ok <- validate_ref_instance(jido, ref),
         {:ok, config} <- persistence(jido) do
      Operation.with_owner(jido, ref, opts, fn deadline ->
        signal_owned(jido, ref, config, wait_id, signal, opts, deadline)
      end)
    end
  end

  def signal(_jido, _ref, _wait_id, _signal, _opts),
    do: {:error, Jido.Error.validation_error("durable wait input must be a Jido.Signal")}

  defp signal_owned(jido, ref, config, wait_id, signal, opts, deadline) do
    with {:ok, config} <- execution_profile(config, ref, :write),
         {:ok, execution} <- load_execution(config, ref),
         {:ok, input} <- Jido.Exec.Wait.input(wait_id, signal),
         :ok <- Runtime.accept_input(jido, Ref.execution_id(ref), config, input, now_option(opts)) do
      Operation.execute(jido, execution, config, opts, deadline)
    else
      {:rejected, reason} -> {:error, reason}
      error -> error
    end
  end

  @doc "Reads the last committed durable execution status."
  @spec status(atom(), Ref.t()) :: operation_result()
  def status(jido, %Ref{} = ref) do
    with {:ok, workflow} <- read_checkpoint(jido, ref) do
      {:ok, Status.new(ref, workflow, active?(jido, ref))}
    end
  end

  def status(_jido, _ref), do: invalid_ref()

  @doc """
  Reads a payload-free summary of a direct execution at one committed revision.

  A definition mismatch returns only the reference, revision, saved fingerprint
  and compatibility reason. It does not enable execution with changed code.
  See `Jido.Durable.Inspection` for the fields and their limits.
  """
  @spec inspect_execution(atom(), Ref.t()) :: {:ok, Jido.Durable.Inspection.t()} | {:error, term()}
  def inspect_execution(jido, %Ref{} = ref) do
    with :ok <- validate_ref_instance(jido, ref),
         {:ok, config} <- persistence(jido),
         {:ok, profile} <- execution_profile(config, ref, :read),
         {:ok, execution} <- stored_execution(profile, ref) do
      Jido.Durable.Inspection.read(profile, execution)
    end
  end

  def inspect_execution(_jido, _ref), do: invalid_ref()

  @doc """
  Lists saved direct executions in the instance namespace on native Ecto storage.

  Pass `filter: :all` (default), `:ready`, `:open_waits` or `{:due_before, unix_ms}`
  (inclusive). Pass a `:limit` from 1 to 100 (default 50) and the previous
  page's `next_cursor` as `:cursor`. Check current status before acting on a row.
  Other stores return `{:error, :discovery_not_supported}`.
  """
  @spec list_executions(atom(), keyword()) :: {:ok, Jido.Durable.Discovery.page()} | {:error, term()}
  def list_executions(jido, opts \\ []) do
    with {:ok, config} <- persistence(jido), do: Jido.Durable.Discovery.list(jido, config, opts)
  end

  @doc "Reads the normal `Jido.Exec` result from the last committed state."
  @spec result(atom(), Ref.t()) :: Jido.Exec.exec_result()
  def result(jido, %Ref{} = ref) do
    with {:ok, workflow} <- read_checkpoint(jido, ref) do
      Jido.Exec.Result.project(workflow)
    end
  end

  def result(_jido, _ref), do: invalid_ref()

  @doc """
  Deletes a completed or failed standalone Flow and its stored result.

  Any process on the owning node can call `delete/2`. Save the result first.
  A successful call returns `:ok`. A missing execution returns
  `{:error, :not_found}`. A live operation returns `{:error, :execution_busy}`.
  Ready, waiting, and uncertain executions return `{:error, :not_finished}`.

  If storage fails during deletion, retry with the same reference. A pending
  deletion blocks new work until cleanup finishes. After deletion, `start/4`
  can run the Flow again. Use a fresh ID to prevent a late delete retry from
  deleting a new result. Serialize operations for each ID on one node.
  """
  @spec delete(atom(), Ref.t()) :: :ok | {:error, term()}
  def delete(jido, %Ref{} = ref) do
    with :ok <- validate_ref_instance(jido, ref),
         {:ok, config} <- persistence(jido) do
      Operation.exclusive(ref, fn ->
        delete_owned(jido, config, ref)
      end)
    end
  end

  def delete(_jido, _ref), do: invalid_ref()

  defp delete_finished(jido, id, config, ref) do
    with {:ok, profile} <- execution_profile(config, ref, :read) do
      ContinuationStore.delete_durable(jido, id, profile, fn -> check_finished(profile, ref) end)
    end
  end

  defp delete_owned(jido, config, ref) do
    id = Ref.execution_id(ref)

    if Runic.Runner.lookup(Jido.Instance.Names.exec_runner(jido), id) do
      {:error, :execution_busy}
    else
      delete_finished(jido, id, config, ref)
    end
  end

  defp check_finished(config, ref) do
    with {:ok, _execution} <- load_execution(config, ref),
         {:ok, workflow} <- ContinuationStore.read_workflow(config, Ref.execution_id(ref)) do
      if Status.new(ref, workflow).state in [:completed, :failed], do: :ok, else: {:error, :not_finished}
    end
  end

  defp read_checkpoint(jido, ref) do
    with :ok <- validate_ref_instance(jido, ref),
         {:ok, config} <- persistence(jido),
         {:ok, config} <- execution_profile(config, ref, :read),
         {:ok, _execution} <- load_execution(config, ref),
         do: ContinuationStore.read_workflow(config, Ref.execution_id(ref))
  end

  defp execution_profile(config, ref, access),
    do: ContinuationStore.direct_profile(config, Ref.execution_id(ref), @metadata_fact, access)

  defp prepare_execution(jido, config, %Execution{ref: ref} = execution) do
    id = Ref.execution_id(ref)

    case ContinuationStore.claim(jido, id, config, @metadata_fact, execution) do
      {:new, packed, entry} ->
        {:ok, packed, entry}

      :lookup ->
        with {:ok, profile} <- execution_profile(config, ref, :write),
             :ok <- Runtime.register(jido, id, profile),
             :ok <- save_execution(jido, id, execution, 1) do
          {:ok, profile, nil}
        end

      error ->
        error
    end
  end

  defp save_execution(jido, id, execution, retries) do
    case ContinuationStore.load_fact(id, @metadata_fact, jido) do
      {:ok, %Execution{} = stored} ->
        compare_execution(stored, execution)

      {:error, :not_found} ->
        case ContinuationStore.save_fact(id, @metadata_fact, execution, jido) do
          {:error, :fact_value_conflict} when retries > 0 ->
            save_execution(jido, id, execution, retries - 1)

          result ->
            result
        end

      {:ok, _other} ->
        {:error, :invalid_execution_checkpoint}

      error ->
        error
    end
  end

  defp compare_execution(execution, execution), do: :ok

  defp compare_execution(%Execution{fingerprint: stored}, %Execution{fingerprint: requested})
       when stored != requested,
       do: {:error, :execution_definition_changed}

  defp compare_execution(_stored, _requested), do: {:error, :execution_input_changed}

  defp load_execution(config, %Ref{} = ref) do
    with {:ok, execution} <- stored_execution(config, ref),
         :ok <- Execution.validate(execution),
         do: {:ok, execution}
  end

  defp stored_execution(config, ref) do
    id = Ref.execution_id(ref)

    with {:ok, %Execution{} = execution} <- ContinuationStore.read_fact(config, id, @metadata_fact),
         true <- execution.ref == ref do
      {:ok, execution}
    else
      false -> {:error, :invalid_execution_checkpoint}
      {:ok, _other} -> {:error, :invalid_execution_checkpoint}
      error -> error
    end
  end

  defp durable_instruction(target, params, context) do
    with {:ok, instruction} <- Jido.Instruction.resolve(target, params, context),
         %Jido.Instruction{kind: :flow} = instruction <- instruction,
         :ok <- ExecRuntime.portable(instruction) do
      {:ok, instruction}
    else
      %Jido.Instruction{} ->
        invalid("durable execution requires a Flow", %{target: target})

      error ->
        error
    end
  end

  defp signal_params(%Signal{data: nil}), do: {:ok, %{}}
  defp signal_params(%Signal{data: data}) when is_map(data) and not is_struct(data), do: {:ok, data}

  defp signal_params(%Signal{data: data}) when is_list(data) do
    if Keyword.keyword?(data),
      do: {:ok, Map.new(data)},
      else: invalid("durable Signal data must be a map, keyword list, or nil", %{data: data})
  end

  defp signal_params(%Signal{data: data}),
    do: invalid("durable Signal data must be a map, keyword list, or nil", %{data: data})

  defp durable_context(signal, context) when is_map(context) and not is_struct(context) do
    context = context |> ExecRuntime.caller_context() |> Map.put(:signal, signal)

    with :ok <- ExecRuntime.validate_local(context, :context), do: {:ok, context}
  end

  defp durable_context(_signal, context),
    do: invalid("durable context must be a plain map", %{context: context})

  defp exec_options(opts) do
    with :ok <- Runtime.validate_execution_options(opts), do: {:ok, opts}
  end

  defp persistence(jido) do
    case Jido.Persistence.resolve_config(:inherit, jido) do
      {:ok, nil} ->
        invalid("durable execution requires a persistence adapter", %{instance: jido})

      {:ok, config} ->
        {:ok, config}

      {:error, _reason} = error ->
        error
    end
  end

  defp validate_ref_instance(jido, %Ref{namespace: namespace}) do
    if Jido.Instance.RuntimeStore.instance_namespace(jido) == namespace,
      do: :ok,
      else: invalid("durable reference does not belong to this Jido instance", %{namespace: namespace})
  end

  defp validate_options(opts, allowed) do
    cond do
      not Keyword.keyword?(opts) ->
        invalid("durable options must be a keyword list", %{options: opts})

      Keyword.keys(opts) != Enum.uniq(Keyword.keys(opts)) ->
        invalid("durable option keys must be unique", %{options: opts})

      Keyword.keys(opts) -- allowed != [] ->
        invalid("durable options contain unsupported keys", %{
          unsupported: Keyword.keys(opts) -- allowed
        })

      not Operation.valid_timeout?(Keyword.get(opts, :operation_timeout, :infinity)) ->
        invalid("durable operation_timeout is invalid", %{timeout: opts[:operation_timeout]})

      not Operation.valid_limit?(Keyword.get(opts, :max_components, :infinity)) ->
        invalid("durable max_components must be a positive integer or :infinity", %{
          max_components: opts[:max_components]
        })

      not valid_now?(Keyword.get(opts, :now, 0)) ->
        invalid("durable now is invalid", %{now: opts[:now]})

      true ->
        :ok
    end
  end

  defp valid_now?(now), do: is_integer(now) and now >= 0

  defp now_option(opts), do: if(Keyword.has_key?(opts, :now), do: [now: opts[:now]], else: [])

  defp active?(jido, ref) do
    runner = Jido.Instance.Names.exec_runner(jido)
    id = Ref.execution_id(ref)

    case Runic.Runner.admission_status(runner, id) do
      {:ok, %{active_units: count}} when count > 0 -> true
      _other -> false
    end
  catch
    :exit, _reason -> false
  end

  defp invalid(message, details),
    do:
      {:error,
       Jido.Error.validation_error(message,
         kind: :config,
         subject: __MODULE__,
         details: details
       )}

  defp invalid_ref, do: invalid("durable execution reference is invalid", %{})
end
