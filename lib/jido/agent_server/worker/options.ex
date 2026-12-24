defmodule Jido.AgentServer.Worker.Options do
  @moduledoc false

  alias Jido.Agent
  alias Jido.AgentServer.{Effects, Lifecycle}
  alias Runic.Runner

  @spec activation_options(term()) :: {:ok, keyword()} | {:error, term()}
  def activation_options(opts) when is_list(opts) do
    if Keyword.keyword?(opts) do
      with {:ok, opts} <- runtime_options(opts),
           :ok <- validate_options(opts),
           {:ok, agent} <- validate_start_agent(opts),
           {:ok, _specs} <-
             Jido.Plugin.Normalizer.normalize_runtime(
               Jido.Agent.Plugin.declarations(agent),
               opts[:plugin_runtime_options]
             ),
           do: {:ok, Keyword.put(opts, :agent, agent)}
    else
      Lifecycle.invalid_options("options must be a keyword list")
    end
  end

  def activation_options(_), do: Lifecycle.invalid_options("options must be a keyword list")

  @spec validate_defaults(term()) :: :ok | {:error, Jido.Error.ValidationError.t()}
  def validate_defaults(opts) do
    if Lifecycle.unique_keyword?(opts) and Keyword.keys(opts) -- Lifecycle.runtime_keys() == [] do
      validate_runtime(Keyword.merge(Lifecycle.runtime_defaults(), opts))
    else
      Lifecycle.invalid_options("invalid instance AgentServer defaults")
    end
  end

  @spec call_options(timeout() | keyword()) :: {:ok, keyword(), map()} | {:error, term()}
  def call_options(timeout_or_opts) do
    opts = if is_list(timeout_or_opts), do: timeout_or_opts, else: [timeout: timeout_or_opts]

    with {:ok, context} <-
           Lifecycle.turn_context(opts, [
             :timeout,
             :admission_timeout,
             :context,
             :turn_id,
             :result_handoff,
             :resume_wait
           ]),
         :ok <- validate_result_options(opts),
         timeout = Keyword.get(opts, :timeout, 5_000),
         :ok <- Lifecycle.validate_wait(timeout),
         {:ok, admission} <- Lifecycle.admission_timeout(opts),
         {:ok, opts} <- resume_options(opts, min(timeout, admission)) do
      {:ok, opts, context}
    end
  end

  defp resume_options(opts, limit) do
    case Keyword.fetch(opts, :resume_wait) do
      :error ->
        {:ok, opts}

      {:ok, {turn_id, wait_id}}
      when is_binary(turn_id) and byte_size(turn_id) > 0 and is_binary(wait_id) and byte_size(wait_id) > 0 ->
        if Keyword.keys(opts) -- [:resume_wait, :timeout, :admission_timeout] == [] do
          # A decision queued during recovery must expire with its caller.
          {:ok, Keyword.put(opts, :admission_timeout, limit)}
        else
          Lifecycle.invalid_options("resume_wait accepts only timeout and admission_timeout")
        end

      {:ok, _target} ->
        Lifecycle.invalid_options("resume_wait requires a pair of nonempty Turn and wait IDs")
    end
  end

  @spec validate_result_options(keyword()) :: :ok | {:error, Jido.Error.ValidationError.t()}
  def validate_result_options(opts) do
    with :ok <- validate_result_handoff(opts) do
      case Keyword.get(opts, :turn_id) do
        nil -> :ok
        turn_id when is_binary(turn_id) and byte_size(turn_id) > 0 -> :ok
        _turn_id -> Lifecycle.invalid_options("turn_id must be a nonempty string")
      end
    end
  end

  @spec valid_partition?(term()) :: boolean()
  def valid_partition?(nil), do: true
  def valid_partition?(value), do: is_binary(value) and byte_size(value) > 0

  @spec require_unclustered_worker(atom() | nil) ::
          :ok | {:error, :cluster_unavailable | :cluster_requires_managed_activation}
  def require_unclustered_worker(nil), do: :ok

  def require_unclustered_worker(instance) do
    case Jido.Instance.RuntimeStore.instance_cluster(instance) do
      false -> :ok
      :unavailable -> {:error, :cluster_unavailable}
      {_owner, _cluster} -> {:error, :cluster_requires_managed_activation}
    end
  end

  @spec cluster_owner(atom()) :: {:ok, term()} | {:error, :cluster_unavailable}
  def cluster_owner(instance) do
    case Jido.Instance.RuntimeStore.instance_cluster(instance) do
      false -> {:ok, nil}
      :unavailable -> {:error, :cluster_unavailable}
      {owner, _cluster} -> {:ok, owner}
    end
  end

  @spec cluster_admission_status(map()) :: :ok | {:error, :cluster_unavailable}
  def cluster_admission_status(%{cluster_owner: nil}), do: :ok

  def cluster_admission_status(%{jido: instance, cluster_owner: owner} = data) do
    if Jido.Instance.Cluster.ready?(instance, owner) and
         Jido.Instance.Cluster.local_address?(instance, data.agent_address) and
         Process.whereis(data.runner) == data.runner_pid and
         Enum.all?(data.instance_monitors, fn {_ref, {name, pid}} -> Process.whereis(name) == pid end),
       do: :ok,
       else: {:error, :cluster_unavailable}
  end

  @spec agent_address(Agent.t(), keyword()) :: Agent.Address.t()
  def agent_address(agent, opts) do
    namespace =
      case opts[:jido] do
        nil -> "jido.local"
        jido -> Jido.Instance.RuntimeStore.instance_namespace(jido) || "jido.local"
      end

    Agent.Address.new!(namespace: namespace, partition: opts[:partition], id: agent.id)
  end

  defp validate_start_agent(opts) do
    agent = Keyword.fetch!(opts, :agent)

    if opts[:persistence_mode] == :restore and match?(%Agent{state: nil}, agent) do
      with {:ok, _} <- Jido.Agent.Validation.validate_definition(Agent.definition(agent)),
           do: {:ok, agent}
    else
      Jido.Agent.Validation.validate_instance(agent)
    end
  end

  defp runtime_options(opts) do
    with true <- Lifecycle.unique_keyword?(opts),
         {:ok, opts} <- instance_options(opts),
         {:ok, opts} <- Lifecycle.with_turn_timeout(opts) do
      {:ok, Keyword.merge(Lifecycle.runtime_defaults(), opts)}
    else
      false -> Lifecycle.invalid_options("startup option keys must be unique")
      error -> error
    end
  end

  defp instance_options(opts) do
    case Keyword.get(opts, :jido) do
      nil ->
        if is_nil(opts[:partition]),
          do: {:ok, opts},
          else: Lifecycle.invalid_options("partition requires a Jido instance")

      jido when is_atom(jido) ->
        with :ok <- Jido.Instance.Cluster.require_home(jido),
             pid when is_pid(pid) <- Process.whereis(jido),
             {:supervisor, Jido, 1} <- :proc_lib.translate_initial_call(pid),
             true <- instance_children_live?(pid, jido),
             runner = Jido.Instance.Names.exec_runner(jido),
             true <- Keyword.get(opts, :runner, runner) == runner,
             true <- valid_partition?(opts[:partition]) do
          merge_instance_options(jido, opts, runner)
        else
          {:error, _reason} = error -> error
          _ -> Lifecycle.invalid_options("invalid Jido instance, partition, or Runner ownership")
        end

      _ ->
        Lifecycle.invalid_options("jido must name a running instance")
    end
  end

  defp merge_instance_options(jido, opts, runner) do
    key =
      case opts[:agent] do
        %Agent{id: id} -> {opts[:partition], id}
        _ -> nil
      end

    defaults = Jido.Instance.RuntimeStore.instance_agent_server_options(jido, key)
    idle_policy = if opts[:persistence] == false, do: :stop, else: Keyword.fetch!(defaults, :idle_policy)

    merged =
      defaults
      |> Keyword.merge(opts)
      |> Keyword.put(:idle_timeout, Keyword.fetch!(defaults, :idle_timeout))
      |> Keyword.put(:idle_policy, idle_policy)
      |> Keyword.put(:runner, runner)

    {:ok, merged}
  end

  defp instance_children_live?(pid, jido) do
    children = Supervisor.which_children(pid)

    Enum.all?(
      [
        Jido.Instance.Names.registry(jido),
        Jido.Instance.Names.agent_supervisor(jido),
        Jido.Instance.Names.registration_guard(jido)
      ],
      fn name ->
        child = Process.whereis(name)
        is_pid(child) and Enum.any?(children, fn {_, child_pid, _, _} -> child_pid == child end)
      end
    )
  end

  defp valid_name?(nil), do: true
  defp valid_name?(name) when is_atom(name), do: true
  defp valid_name?({:global, _}), do: true

  defp valid_name?({:via, module, _}) when is_atom(module) and not is_nil(module),
    do: Code.ensure_loaded?(module) and function_exported?(module, :register_name, 2)

  defp valid_name?(_), do: false

  defp validate_options(opts) do
    name = Keyword.get(opts, :name)

    cond do
      Keyword.keys(opts) -- Lifecycle.startup_keys() != [] ->
        Lifecycle.invalid_options("unknown startup options")

      not Keyword.has_key?(opts, :agent) ->
        Lifecycle.invalid_options("expected :agent option")

      not valid_name?(name) ->
        Lifecycle.invalid_options("invalid OTP name")

      not is_atom(Keyword.get(opts, :runner)) or is_nil(Keyword.get(opts, :runner)) ->
        Lifecycle.invalid_options("expected a named Runic Runner in :runner")

      is_nil(Process.whereis(Keyword.fetch!(opts, :runner))) ->
        Lifecycle.invalid_options("Runner is not running")

      true ->
        with :ok <- validate_activation_scope(opts),
             :ok <- validate_runner(Keyword.fetch!(opts, :runner)),
             do: validate_runtime(opts)
    end
  end

  defp validate_runtime(opts) do
    with :ok <- Lifecycle.validate_runtime(opts),
         :ok <- Lifecycle.validate_timeout(opts, :directive_timeout),
         :ok <- Lifecycle.validate_timeout(opts, :readiness_timeout),
         :ok <- Lifecycle.validate_timeout(opts, :commit_timeout),
         :ok <- Lifecycle.validate_timeout(opts, :idle_timeout, false),
         :ok <- Lifecycle.validate_setting(opts[:idle_policy] in [:stop, :hibernate], :idle_policy),
         :ok <- Lifecycle.validate_limit(opts, :max_directives_per_turn) do
      Lifecycle.validate_setting(
        Effects.validate_dispatch(opts[:default_dispatch]) == :ok,
        :default_dispatch
      )
    end
  end

  defp validate_activation_scope(opts) do
    if opts[:persistence] not in [nil, false] and is_nil(opts[:jido]),
      do: Lifecycle.invalid_options("persistence requires a Jido instance with a stable namespace"),
      else: :ok
  end

  defp validate_runner(runner) do
    with pid when is_pid(pid) <- Process.whereis(runner),
         {:supervisor, Runner, 1} <- :proc_lib.translate_initial_call(pid),
         true <- live_runner_children?(runner, pid),
         {store, _state} <- Runner.get_store(runner),
         true <- store == Jido.Persistence.ContinuationStore do
      :ok
    else
      _other ->
        Lifecycle.invalid_options("Runner must use Jido.Persistence.ContinuationStore")
    end
  rescue
    ArgumentError -> Lifecycle.invalid_options("Runner configuration is unavailable")
  catch
    :exit, _reason -> Lifecycle.invalid_options("Runner is not available")
  end

  defp live_runner_children?(runner, pid) do
    children = Supervisor.which_children(pid)

    Enum.all?(Jido.Instance.Names.exec_runner_children(runner), fn name ->
      Enum.any?(children, fn
        {^name, child, :supervisor, _modules} when is_pid(child) ->
          Process.whereis(name) == child

        _child ->
          false
      end)
    end)
  end

  defp validate_result_handoff(opts) do
    if Keyword.get(opts, :result_handoff, false) in [true, false],
      do: :ok,
      else: Lifecycle.invalid_options("result_handoff must be a boolean")
  end
end
