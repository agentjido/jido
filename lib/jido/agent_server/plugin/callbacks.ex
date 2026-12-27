defmodule Jido.AgentServer.Plugin.Callbacks do
  @moduledoc false

  alias Jido.AgentServer.Command
  alias Jido.Plugin, as: PluginBoundary
  alias Jido.Plugin.{Context, Init, Input}
  alias Jido.Plugin.Context.{Admission, Commit}
  alias Jido.Plugin.Spec.Runtime, as: Spec

  @doc false
  @spec commit_specs([Jido.Plugin.Spec.t()]) :: [Jido.Plugin.Spec.t()]
  def commit_specs(specs), do: callback_specs(specs, :after_commit, 3)

  @spec before_commit_specs([Jido.Plugin.Spec.t()]) :: [Jido.Plugin.Spec.t()]
  def before_commit_specs(specs), do: callback_specs(specs, :before_commit, 3)

  @spec before_commit(Jido.Plugin.Spec.t(), term(), Commit.t()) ::
          :ok | {:with_checkpoint, {module(), term()}} | {:error, term()}
  def before_commit(%{agent_server: %Spec{} = spec}, runtime_ref, %Commit{} = commit) do
    run_commit(spec, :before_commit, runtime_ref, commit, "Agent Server Plugin before_commit/3 failed")
  end

  @doc false
  @spec after_commit(Jido.Plugin.Spec.t(), term(), Commit.t()) :: :ok | {:error, term()}
  def after_commit(
        %{agent_server: %Spec{} = spec},
        runtime_ref,
        %Commit{} = commit
      ) do
    run_commit(spec, :after_commit, runtime_ref, commit, "Agent Server Plugin commit notification failed")
  end

  defp run_commit(spec, callback, runtime_ref, commit, message) do
    PluginBoundary.invoke(
      spec.package,
      spec.module,
      callback,
      [runtime_ref, commit, spec.options],
      message
    )
    |> case do
      {:with_checkpoint, change} when callback == :before_commit and commit.jido_persistence? ->
        {:with_checkpoint, {spec.package, change}}

      result ->
        validate_status_result(result, spec, "Agent Server Plugin #{callback}/3 returned an invalid result")
    end
  end

  @doc false
  @spec admit(
          Command.t(),
          [Jido.Plugin.Spec.t()],
          %{optional(module()) => term() | nil},
          non_neg_integer(),
          boolean()
        ) :: {:ok, Command.t()} | {:error, term()}
  def admit(%Command{} = command, specs, runtime_refs, state_version, durable? \\ false) do
    specs
    |> callback_specs(:admit, 3)
    |> Enum.reduce_while({:ok, command}, fn plugin_spec, {:ok, current} ->
      case admit_one(
             current,
             plugin_spec,
             Map.get(runtime_refs, plugin_spec.module),
             state_version,
             durable?
           ) do
        {:ok, admitted} -> {:cont, {:ok, admitted}}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  @doc false
  @spec prepare_outbound(
          Jido.Signal.t(),
          [Jido.Plugin.Spec.t()],
          %{optional(module()) => term() | nil},
          Context.signal_t(),
          map()
        ) :: {:ok, Jido.Signal.t()} | {:error, term()}
  def prepare_outbound(%Jido.Signal{} = signal, specs, runtime_refs, context, agent_state) do
    specs
    |> callback_specs(:prepare_outbound, 4)
    |> Enum.reverse()
    |> Enum.reduce_while({:ok, signal}, fn plugin_spec, {:ok, current} ->
      plugin_context = %{
        context
        | plugin_state: owned_state(agent_state, plugin_spec)
      }

      case prepare_outbound_one(
             current,
             plugin_spec,
             Map.get(runtime_refs, plugin_spec.module),
             plugin_context
           ) do
        {:ok, prepared} -> {:cont, {:ok, prepared}}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  @doc false
  @spec dispatch(Jido.Plugin.Spec.t(), term(), struct(), Context.directive_t()) ::
          :ok | {:error, term()}
  def dispatch(
        %Jido.Plugin.Spec{agent_server: %Spec{} = spec},
        runtime_ref,
        directive,
        %Context{phase: :directive} = context
      ) do
    PluginBoundary.invoke(
      spec.package,
      spec.module,
      :dispatch,
      [runtime_ref, directive, context, spec.options],
      "Agent Server Plugin Directive dispatch failed"
    )
    |> validate_status_result(spec, "Agent Server Plugin dispatch/4 returned an invalid result")
  end

  @doc false
  @spec await_ready(Jido.Plugin.Spec.t(), term()) :: :ok | {:error, term()}
  def await_ready(%{agent_server: nil}, _runtime_ref), do: :ok
  def await_ready(%{agent_server: %Spec{runtime?: false}}, _runtime_ref), do: :ok

  def await_ready(%{agent_server: %Spec{} = spec}, runtime_ref) do
    if function_exported?(spec.module, :await_ready, 2) do
      PluginBoundary.invoke(
        spec.package,
        spec.module,
        :await_ready,
        [runtime_ref, spec.options],
        "Agent Server Plugin readiness check failed"
      )
      |> validate_status_result(
        spec,
        "Agent Server Plugin await_ready/2 returned an invalid result"
      )
    else
      :ok
    end
  end

  defp admit_one(
         command,
         %{agent_server: %Spec{} = spec} = plugin_spec,
         runtime_ref,
         state_version,
         durable?
       ) do
    package_input = Map.get(command.plugin_inputs, spec.package, %Input{})

    admission = %Admission{
      plugin: spec.package,
      agent_id: command.agent.id,
      agent_module: command.agent.module,
      signal: command.signal,
      caller_context: command.context,
      plugin_state: owned_state(command.agent.state, plugin_spec),
      prepared_input: package_input.prepared,
      state_version: state_version,
      jido_persistence?: durable?
    }

    PluginBoundary.invoke(
      spec.package,
      spec.module,
      :admit,
      [runtime_ref, admission, spec.options],
      "Agent Server Plugin admission failed"
    )
    |> validate_runtime_input(command, spec)
  end

  defp prepare_outbound_one(signal, %{agent_server: %Spec{} = spec}, runtime_ref, context) do
    PluginBoundary.invoke(
      spec.package,
      spec.module,
      :prepare_outbound,
      [runtime_ref, signal, context, spec.options],
      "Agent Server Plugin outbound Signal preparation failed"
    )
    |> case do
      {:ok, %Jido.Signal{} = prepared} ->
        validate_signal(prepared, spec)

      {:error, _reason} = error ->
        error

      result ->
        PluginBoundary.invalid_callback(
          "Agent Server Plugin prepare_outbound/4 returned an invalid result",
          spec.package,
          spec.module,
          %{result: result}
        )
    end
  end

  defp validate_runtime_input({:ok, runtime, {:revalidate, token}}, command, spec) when not is_nil(token) do
    command = Command.put_plugin_runtime_input(command, spec.package, runtime)
    {:ok, put_in(command.plugin_inputs[spec.package].revalidate, token)}
  end

  defp validate_runtime_input({:ok, runtime_input}, command, spec) do
    {:ok, Command.put_plugin_runtime_input(command, spec.package, runtime_input)}
  end

  defp validate_runtime_input({:error, _reason} = error, _command, _spec), do: error

  defp validate_runtime_input(result, _command, spec) do
    PluginBoundary.invalid_callback(
      "Agent Server Plugin admit/3 returned an invalid result",
      spec.package,
      spec.module,
      %{result: result}
    )
  end

  defp validate_signal(signal, spec) do
    case Jido.Joi.parse(Jido.Signal.schema(), signal) do
      {:ok, validated} ->
        {:ok, validated}

      {:error, errors} ->
        PluginBoundary.invalid_callback(
          "Agent Server Plugin prepare_outbound/4 returned an invalid Signal",
          spec.package,
          spec.module,
          %{errors: errors}
        )
    end
  end

  @spec child_spec(Init.t(), Jido.Plugin.Spec.t()) ::
          :none | {:ok, Supervisor.child_spec()} | {:error, Exception.t()}
  def child_spec(_init, %{agent_server: nil}), do: :none
  def child_spec(_init, %{agent_server: %Spec{runtime?: false}}), do: :none

  def child_spec(%Init{} = init, %{agent_server: %Spec{} = spec}) do
    init = %{init | module: spec.package, options: spec.options}

    {spec.module, init}
    |> Supervisor.child_spec(id: spec.package)
    |> validate_child_spec(spec)
  rescue
    error ->
      PluginBoundary.validation_error(
        "Agent Server Plugin child_spec/1 raised",
        %{
          plugin: spec.package,
          facet: spec.module,
          error: error
        }
      )
  catch
    kind, reason ->
      PluginBoundary.validation_error(
        "Agent Server Plugin child_spec/1 failed",
        %{
          plugin: spec.package,
          facet: spec.module,
          kind: kind,
          reason: reason
        }
      )
  end

  defp validate_child_spec(%{} = child_spec, spec) do
    with :ok <- validate_otp_child_spec(child_spec, spec),
         :ok <- validate_child_start(child_spec, spec) do
      case Map.get(child_spec, :restart, :permanent) do
        :permanent ->
          {:ok, child_spec}

        restart ->
          PluginBoundary.validation_error(
            "Agent Server Plugin runtime root must use :permanent restart",
            %{
              plugin: spec.package,
              facet: spec.module,
              restart: restart
            }
          )
      end
    end
  end

  defp validate_otp_child_spec(child_spec, spec) do
    case :supervisor.check_childspecs([child_spec]) do
      :ok -> :ok
      {:error, reason} -> invalid_child_spec(child_spec, spec, reason)
    end
  end

  defp validate_child_start(%{start: {module, function, args}} = child_spec, spec) do
    with {:module, ^module} <- Code.ensure_loaded(module),
         true <- function_exported?(module, function, length(args)) do
      :ok
    else
      {:error, reason} ->
        invalid_child_spec(child_spec, spec, {:module_not_loaded, module, reason})

      false ->
        invalid_child_spec(
          child_spec,
          spec,
          {:function_not_exported, module, function, length(args)}
        )
    end
  end

  defp invalid_child_spec(child_spec, spec, reason) do
    PluginBoundary.validation_error(
      "Agent Server Plugin child_spec/1 returned an invalid child specification",
      %{plugin: spec.package, facet: spec.module, child_spec: child_spec, reason: reason}
    )
  end

  defp validate_status_result(:ok, _spec, _message), do: :ok
  defp validate_status_result({:error, _reason} = error, _spec, _message), do: error

  defp validate_status_result(result, spec, message) do
    PluginBoundary.invalid_callback(message, spec.package, spec.module, %{result: result})
  end

  defp callback_specs(specs, function, arity) do
    for %{agent_server: %Spec{} = spec} = plugin_spec <- specs,
        function_exported?(spec.module, function, arity),
        do: plugin_spec
  end

  defp owned_state(_agent_state, %{agent: %{state_key: nil}}), do: nil
  defp owned_state(agent_state, %{agent: %{state_key: key}}), do: Map.get(agent_state, key)
  defp owned_state(_agent_state, _plugin_spec), do: nil
end
