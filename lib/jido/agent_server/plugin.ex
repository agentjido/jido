defmodule Jido.AgentServer.Plugin do
  @moduledoc "Live Plugin state access and lifecycle policy for one AgentServer."

  alias Jido.AgentServer.Command
  alias Jido.AgentServer.Plugin.Callbacks
  alias Jido.Plugin.Context.Commit
  alias Jido.Plugin.Init

  @doc "Reads the current state owned by one live Plugin runtime."
  @spec state(Init.t(), timeout()) :: {:ok, term()} | {:error, term()}
  def state(%Init{agent_server: agent_server, module: package}, timeout \\ 5_000) do
    Jido.AgentServer.Worker.plugin_state(agent_server, package, timeout)
  catch
    :exit, reason -> {:error, {:agent_server_unavailable, reason}}
  end

  @doc false
  @spec directive_owner([Jido.Plugin.Spec.t()], Jido.Agent.Directive.t()) :: Jido.Plugin.Spec.t() | :reduced | nil
  def directive_owner(specs, directive) do
    case Jido.Plugin.directive_owner(specs, directive) do
      %{agent_server: %{dispatch?: true}} = owner -> owner
      %{agent: %{module: module}} -> if function_exported?(module, :reduce, 2), do: :reduced
      nil -> nil
    end
  end

  @doc false
  @spec bootstrap(map(), term()) :: {:ok, %{optional(module()) => pid() | nil}} | {:error, term()}
  def bootstrap(data, owner) do
    Enum.reduce_while(data.plugin_specs, {:ok, %{}}, fn spec, {:ok, refs} ->
      case Callbacks.child_spec(init(data, spec, owner), spec) do
        :none ->
          {:cont, {:ok, Map.put(refs, spec.module, nil)}}

        {:ok, child_spec} ->
          start_plugin(data, spec, child_spec, refs)

        _ ->
          {:halt, {:error, :invalid_plugin_child_spec}}
      end
    end)
    |> case do
      {:ok, refs} -> await_ready(data.plugin_specs, refs)
      error -> error
    end
  catch
    _, _ -> {:error, :plugin_start_failed}
  end

  defp start_plugin(data, spec, child_spec, refs) do
    case start(data.activation, spec, child_spec, data.activation_state) do
      {:ok, pid} -> {:cont, {:ok, Map.put(refs, spec.module, pid)}}
      _ -> {:halt, {:error, :plugin_start_failed}}
    end
  end

  @doc false
  @spec init(map(), Jido.Plugin.Spec.t(), term()) :: Init.t()
  def init(data, spec, owner) do
    %Init{
      agent_server:
        if(data.activation,
          do: Jido.AgentServer.ActivationHandle.via(data.activation_state),
          else: owner
        ),
      agent_id: data.agent.id,
      module: spec.module,
      plugin_state: owned_state(data.agent, spec),
      state_version: data.state_version,
      jido: data.jido,
      partition: data.partition
    }
  end

  @doc false
  @spec owned_state(Jido.Agent.t(), Jido.Plugin.Spec.t()) :: term()
  def owned_state(agent, %{agent: %{state_key: key}}),
    do: Map.get(agent.state, key)

  def owned_state(_agent, _spec), do: nil

  @doc false
  @spec admit(Command.t(), map()) :: {:ok, Command.t()} | {:error, term()}
  def admit(%Command{} = command, data) do
    Callbacks.admit(
      command,
      data.plugin_specs,
      data.plugin_refs,
      data.state_version,
      data.persistence not in [nil, false]
    )
  end

  @doc false
  @spec revalidate(Jido.Agent.t(), map(), map(), map()) :: {:ok, map()} | {:error, term()}
  def revalidate(agent, receipt, context, data) do
    case versions(receipt.plugin_inputs) do
      empty when map_size(empty) == 0 ->
        {:ok, receipt}

      versions ->
        specs = Enum.filter(data.plugin_specs, &Map.has_key?(versions, &1.module))
        inputs = Map.new(receipt.plugin_inputs, fn {mod, input} -> {mod, Map.put(input, :revalidate, nil)} end)

        with {:ok, command} <- Command.new_trusted_agent(agent, receipt.admitted_signal, context),
             {:ok, live} <- admit(%{command | plugin_inputs: inputs}, %{data | plugin_specs: specs}),
             ^versions <- versions(live.plugin_inputs) do
          {:ok, %{receipt | plugin_inputs: live.plugin_inputs}}
        else
          {:error, _} = error -> error
          _ -> {:error, :stale_plugin_input}
        end
    end
  end

  defp versions(inputs) do
    for {mod, %{revalidate: token}} <- inputs, not is_nil(token), into: %{}, do: {mod, token}
  end

  @doc false
  @spec before_commit(map(), Jido.Agent.t(), Jido.Plugin.Spec.t()) ::
          :ok | {:with_checkpoint, {module(), term()}} | {:error, term()}
  def before_commit(data, candidate, plugin) do
    active = data.active
    commit = commit_context(data, active, plugin, candidate, data.state_version + 1)
    input = Map.get(active.prepared.instruction.context.plugin_inputs, plugin.module, %Jido.Plugin.Input{})
    commit = %{commit | runtime_input: input.runtime, candidate_state: candidate.state}
    Callbacks.before_commit(plugin, Map.get(data.plugin_refs, plugin.module), commit)
  end

  @doc false
  @spec after_commit(map(), map(), Jido.Plugin.Spec.t()) :: :ok | {:error, term()}
  def after_commit(data, active, plugin) do
    commit = commit_context(data, active, plugin, data.agent, data.state_version)
    Callbacks.after_commit(plugin, Map.get(data.plugin_refs, plugin.module), commit)
  end

  defp commit_context(data, active, plugin, agent, version) do
    %Commit{
      plugin: plugin.module,
      turn_id: active.turn_id,
      agent_id: agent.id,
      agent_module: agent.module,
      plugin_state: owned_state(agent, plugin),
      state_version: version,
      jido: data.jido,
      partition: data.partition,
      jido_persistence?: data.persistence not in [nil, false]
    }
  end

  @doc false
  @spec dispatch(map(), map(), Jido.Agent.Directive.t()) :: :unowned | :ok | {:error, term()}
  def dispatch(data, active, directive) do
    case directive_owner(data.plugin_specs, directive) do
      nil ->
        :unowned

      :reduced ->
        :ok

      owner ->
        context = %Jido.Plugin.Context{
          phase: :directive,
          effect_deadline: Map.get(active, :effect_deadline),
          turn_id: active.turn_id,
          agent_id: data.agent.id,
          source_signal: active.source_signal,
          effective_signal: active.prepared.signal,
          state_version: data.state_version,
          plugin_state: owned_state(data.agent, owner),
          turn_context: active.turn_context,
          jido: data.jido,
          partition: data.partition
        }

        Callbacks.dispatch(
          owner,
          Map.get(data.plugin_refs, owner.module),
          directive,
          context
        )
    end
  end

  @doc false
  @spec start_root(Jido.Plugin.Spec.t(), :ets.tid()) :: term()
  def start_root(spec, state) do
    [{:worker, owner}] = :ets.lookup(state, :worker)

    case :gen_statem.call(owner, {:plugin_start, spec.module}) do
      {:ok, init, current_spec} ->
        {:ok, %{start: {module, function, args}}} = Callbacks.child_spec(init, current_spec)
        apply(module, function, args)

      {:error, :plugin_not_found} ->
        :ignore
    end
  end

  @doc false
  @spec start(pid(), Jido.Plugin.Spec.t(), Supervisor.child_spec(), :ets.tid()) ::
          {:ok, pid()} | {:ok, :undefined, term()} | {:error, term()}
  def start(activation, spec, child_spec, state) do
    child_spec = %{
      child_spec
      | id: {:plugin, spec.module},
        start: {__MODULE__, :start_root, [spec, state]}
    }

    supervisor = Jido.AgentServer.Supervisor.plugin_supervisor(activation)

    case Supervisor.start_child(supervisor, child_spec) do
      {:ok, pid} when is_pid(pid) ->
        {:ok, pid}

      {:ok, pid, _info} when is_pid(pid) ->
        {:ok, pid}

      {:error, {:already_started, pid}} = error ->
        case List.keyfind(Supervisor.which_children(supervisor), child_spec.id, 0) do
          {_, ^pid, _, _} when is_pid(pid) -> {:ok, pid}
          _ -> error
        end

      {:ok, _} ->
        {:error, :plugin_root_required}

      error ->
        error
    end
  end

  defp await_ready(specs, refs) do
    Enum.reduce_while(specs, {:ok, refs}, fn spec, result ->
      case Callbacks.await_ready(spec, Map.get(refs, spec.module)) do
        :ok -> {:cont, result}
        _ -> {:halt, {:error, :plugin_not_ready}}
      end
    end)
  end
end
