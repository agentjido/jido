defmodule Jido.Instance.Options do
  @moduledoc false

  alias Jido.Error

  @allowed_keys [
    :activation,
    :cluster,
    :agent_server,
    :debug,
    :max_tasks,
    :name,
    :namespace,
    :otp_app,
    :persistence
  ]
  @definition_keys [:namespace, :otp_app, :persistence]
  @default_max_tasks 1_000
  @default_activation [idle_residency_timeout: :timer.minutes(5)]

  @doc false
  @spec merge_definition(term(), term()) :: term()
  def merge_definition(config, overrides) do
    cond do
      not (is_list(config) and Keyword.keyword?(config)) -> config
      not (is_list(overrides) and Keyword.keyword?(overrides)) -> overrides
      true -> Keyword.merge(config, overrides)
    end
  end

  @doc false
  @spec materialize(term(), atom(), atom(), String.t() | nil, term()) :: term()
  def materialize(config, name, otp_app, namespace, persistence) when is_list(config) do
    if Keyword.keyword?(config) do
      config = materialize_persistence(config, persistence)

      config
      |> Keyword.put(:name, name)
      |> Keyword.put_new(:otp_app, otp_app)
      |> Keyword.put_new(:namespace, namespace)
    else
      config
    end
  end

  def materialize(config, _name, _otp_app, _namespace, _persistence), do: config

  defp materialize_persistence(config, persistence) do
    if Jido.Instance.Cluster.configured?(config),
      do: config,
      else: Keyword.put_new(config, :persistence, persistence)
  end

  @doc false
  @spec compiled_store?(term()) :: boolean()
  def compiled_store?(declaration), do: declaration not in [nil, false]

  @doc false
  @spec validate_definition!(term()) :: keyword() | no_return()
  def validate_definition!(opts) do
    with true <- Keyword.keyword?(opts),
         :ok <- validate_known_keys(opts, @definition_keys),
         :ok <- validate_unique_keys(opts),
         :ok <- require_otp_app(opts) do
      opts
    else
      false ->
        raise_invalid("use Jido options must be a keyword list", %{value: opts})

      {:error, error} ->
        raise error
    end
  end

  @doc false
  @spec validate(term()) :: {:ok, keyword()} | {:error, Error.ValidationError.t()}
  @spec validate(term(), :start | :child_spec) :: {:ok, keyword(), false | map()} | {:error, Error.ValidationError.t()}
  def validate(opts) do
    with {:ok, validated, _cluster} <- validate(opts, :start), do: {:ok, validated}
  end

  def validate(opts, phase) do
    agent_server = if Keyword.keyword?(opts), do: Keyword.get(opts, :agent_server, []), else: []

    with true <- Keyword.keyword?(opts),
         :ok <- validate_known_keys(opts),
         :ok <- validate_unique_keys(opts),
         :ok <- validate_name(Keyword.get(opts, :name)),
         :ok <- validate_otp_app(opts),
         :ok <- validate_namespace(Keyword.get(opts, :namespace)),
         :ok <- validate_debug(Keyword.get(opts, :debug)),
         {:ok, activation} <- validate_activation(Keyword.get(opts, :activation, @default_activation), opts[:namespace]),
         :ok <- Jido.AgentServer.Worker.validate_defaults(agent_server),
         :ok <- validate_max_tasks(Keyword.get(opts, :max_tasks, @default_max_tasks)),
         {:ok, cluster} <-
           Jido.Instance.Cluster.validate(Keyword.get(opts, :cluster, false), opts[:namespace], opts[:persistence]),
         :ok <- validate_cluster_store(opts[:name], cluster),
         {:ok, persistence} <- validate_persistence(opts[:persistence], cluster, phase),
         :ok <- validate_persistence_namespace(persistence, Keyword.get(opts, :namespace)),
         :ok <- validate_inherited_persistence(agent_server, persistence) do
      validated =
        opts
        |> Keyword.put_new(:max_tasks, @default_max_tasks)
        |> Keyword.put(:activation, activation)
        |> Keyword.put(:persistence, persistence)

      {:ok, validated, cluster}
    else
      false -> invalid("Jido instance options must be a keyword list", %{value: opts})
      {:error, _error} = error -> error
    end
  end

  @doc false
  @spec validate!(term()) :: keyword() | no_return()
  def validate!(opts) do
    case validate(opts, :child_spec) do
      {:ok, validated, _cluster} -> validated
      {:error, error} -> raise error
    end
  end

  defp validate_known_keys(opts, allowed_keys \\ @allowed_keys) do
    unknown_keys =
      opts
      |> Keyword.keys()
      |> Enum.reject(&(&1 in allowed_keys))
      |> Enum.uniq()

    case unknown_keys do
      [] -> :ok
      keys -> invalid("Jido instance options contain unknown keys", %{keys: keys})
    end
  end

  defp validate_unique_keys(opts) do
    keys = Keyword.keys(opts)

    case keys -- Enum.uniq(keys) do
      [] ->
        :ok

      duplicates ->
        invalid("Jido instance options must contain unique keys", %{
          keys: Enum.uniq(duplicates)
        })
    end
  end

  defp validate_name(name) when is_atom(name) and not is_nil(name), do: :ok

  defp validate_name(name),
    do: invalid("Jido instance name must be a non-nil atom", %{name: name})

  defp require_otp_app(opts) do
    if Keyword.has_key?(opts, :otp_app),
      do: :ok,
      else: invalid("use Jido requires otp_app", %{otp_app: nil})
  end

  defp validate_otp_app(opts) do
    case Keyword.fetch(opts, :otp_app) do
      :error -> :ok
      {:ok, otp_app} when is_atom(otp_app) and not is_nil(otp_app) -> :ok
      {:ok, otp_app} -> invalid("otp_app must be a non-nil atom", %{otp_app: otp_app})
    end
  end

  defp validate_namespace(nil), do: :ok

  defp validate_namespace(namespace) when is_binary(namespace) and byte_size(namespace) > 0,
    do: :ok

  defp validate_namespace(namespace),
    do: invalid("Jido instance namespace must be a nonempty binary", %{namespace: namespace})

  defp validate_debug(debug) when debug in [nil, false, true, :verbose], do: :ok

  defp validate_debug(debug),
    do: invalid("debug must be false, true, or :verbose", %{debug: debug})

  defp validate_max_tasks(:infinity), do: :ok
  defp validate_max_tasks(max_tasks) when is_integer(max_tasks) and max_tasks >= 0, do: :ok

  defp validate_max_tasks(max_tasks),
    do: invalid("max_tasks must be :infinity or a nonnegative integer", %{max_tasks: max_tasks})

  defp validate_activation(activation, namespace) do
    if Keyword.keyword?(activation) and
         Keyword.keys(activation) == Enum.uniq(Keyword.keys(activation)) and
         Keyword.keys(activation) -- [:idle_residency_timeout, :turn_timeouts] == [] do
      timeout = Keyword.get(activation, :idle_residency_timeout, :timer.minutes(5))
      limits = Keyword.get(activation, :turn_timeouts, %{})

      cond do
        not (is_integer(timeout) and timeout >= 0) ->
          invalid("activation idle_residency_timeout must be a nonnegative integer", %{idle_residency_timeout: timeout})

        not valid_turn_timeouts?(limits, namespace) ->
          invalid("turn_timeouts must map instance Addresses to nonnegative milliseconds or :infinity", %{
            turn_timeouts: limits
          })

        true ->
          {:ok, Keyword.put(activation, :idle_residency_timeout, timeout)}
      end
    else
      invalid("activation must be a unique keyword list", %{activation: activation})
    end
  end

  defp valid_turn_timeouts?(limits, namespace) when is_map(limits) and not is_struct(limits) do
    Enum.all?(limits, fn {address, timeout} ->
      match?({:ok, ^address}, Jido.Agent.Address.validate_namespace(address, namespace)) and
        (timeout == :infinity or (is_integer(timeout) and timeout >= 0))
    end)
  end

  defp valid_turn_timeouts?(_limits, _namespace), do: false

  defp validate_cluster_store(_name, false), do: :ok

  defp validate_cluster_store(name, _cluster) do
    if Code.ensure_loaded?(name) and function_exported?(name, :__jido_compiled_store__, 0) and
         name.__jido_compiled_store__() do
      invalid("Clustered instances require runtime persistence configuration", %{})
    else
      :ok
    end
  end

  defp validate_persistence(:inherit, cluster, _phase) when is_map(cluster),
    do: invalid("Clustered instances require an explicit persistence profile", %{})

  defp validate_persistence(persistence, cluster, :child_spec) when is_map(cluster),
    do: {:ok, persistence}

  defp validate_persistence(persistence, %{home: home}, :start) when home != node(),
    do: {:ok, persistence}

  defp validate_persistence(persistence, _cluster, _phase) do
    case Jido.Persistence.resolve_config(persistence, nil) do
      {:ok, config} -> {:ok, config}
      {:error, reason} -> invalid("Jido instance persistence is invalid", %{reason: reason})
    end
  end

  defp validate_inherited_persistence(agent_server, nil) do
    if Keyword.get(agent_server, :persistence) == :inherit do
      invalid("AgentServer cannot inherit missing Jido instance persistence", %{
        persistence: nil
      })
    else
      :ok
    end
  end

  defp validate_inherited_persistence(_agent_server, _persistence), do: :ok

  defp validate_persistence_namespace(nil, _namespace), do: :ok
  defp validate_persistence_namespace(_persistence, namespace) when is_binary(namespace), do: :ok

  defp validate_persistence_namespace(%Jido.Persistence.Config{}, _namespace) do
    invalid("Persistent Jido instances require a stable namespace", %{
      namespace: nil,
      persistence: :configured
    })
  end

  defp invalid(message, details) do
    {:error,
     Error.validation_error(message,
       kind: :config,
       subject: __MODULE__,
       details: Map.put(details, :code, :jido_instance_invalid_config)
     )}
  end

  defp raise_invalid(message, details) do
    {:error, error} = invalid(message, details)
    raise error
  end

  @doc false
  @spec invalid_runtime_input(atom(), map()) :: {:error, Error.ValidationError.t()}
  def invalid_runtime_input(operation, details) do
    {:error,
     Jido.Error.validation_error("Jido runtime input is invalid",
       kind: :input,
       subject: Jido,
       details: Map.put(details, :operation, operation)
     )}
  end

  @doc false
  @spec startup_agent(term(), keyword(), keyword()) :: {:ok, Jido.Agent.t()} | {:error, term()}
  def startup_agent(%Jido.Agent{id: id} = agent, opts, _runtime_opts) when is_binary(id) do
    if Keyword.delete(opts, :id) == [] and Keyword.get(opts, :id, id) == id,
      do: {:ok, agent},
      else: invalid_runtime_input(:start_agent, %{opts: opts})
  end

  def startup_agent(source, opts, runtime_opts) do
    if runtime_opts[:persistence_mode] == :restore do
      with {:ok, definition} <- Jido.Agent.Validation.resolve(source),
           {:ok, opts} <- Jido.Agent.Schema.options(opts, [:id]),
           :ok <- Jido.Agent.Schema.nonempty(opts[:id]),
           do: {:ok, %{definition | id: opts.id}}
    else
      Jido.Agent.instantiate(source, opts)
    end
  end
end
