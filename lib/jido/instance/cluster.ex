defmodule Jido.Instance.Cluster do
  @moduledoc false

  alias Jido.AgentServer.Status
  alias Jido.Instance.{Names, RuntimeStore}
  alias Jido.Persistence.{Config, Store}

  @max_timeout 4_294_967_295
  @default_timeout 5_000

  @spec configured?(term()) :: boolean()
  def configured?(opts) when is_list(opts) do
    Keyword.keyword?(opts) and Keyword.get(opts, :cluster, false) != false
  end

  def configured?(_opts), do: false

  @spec validate(term(), term(), term()) :: {:ok, false | map()} | {:error, Jido.Error.ValidationError.t()}
  def validate(false, _namespace, _persistence), do: {:ok, false}

  def validate([mesh: pid, on_authority_loss: :stop], namespace, persistence) when is_pid(pid) do
    with {:ok, cluster} <- validate([mesh: pid], namespace, persistence),
         do: {:ok, Map.put(cluster, :on_authority_loss, :stop)}
  end

  def validate([mesh: pid] = mesh, namespace,
        store: {Jido.Instance.Mesh.Gateway, [authority: pid]} = store,
        execution_layout: :native,
        execution_compression: compression
      )
      when is_boolean(compression),
      do: validate(mesh, namespace, store)

  def validate([mesh: pid], namespace, {Jido.Instance.Mesh.Gateway, [authority: pid]})
      when is_pid(pid) and is_binary(namespace) do
    {:ok, %{mesh: pid, home: node(), namespace: namespace, generation: pid, rpc_timeout: @default_timeout}}
  end

  def validate(opts, namespace, persistence) do
    with true <- Keyword.keyword?(opts),
         keys = Keyword.keys(opts),
         true <- keys == Enum.uniq(keys) and keys -- [:home, :generation, :rpc_timeout] == [],
         true <- is_binary(namespace),
         true <- Node.alive?(),
         home when is_atom(home) and home not in [nil, false, true, :nonode@nohost] <- opts[:home],
         true <- valid_home?(home),
         generation = opts[:generation],
         true <- valid_generation?(generation, persistence),
         timeout when is_integer(timeout) and timeout in 1..@max_timeout <-
           Keyword.get(opts, :rpc_timeout, @default_timeout) do
      {:ok, %{home: home, namespace: namespace, generation: generation, rpc_timeout: timeout}}
    else
      _ ->
        {:error, Jido.Error.validation_error("Invalid Jido cluster configuration", kind: :config)}
    end
  end

  @spec ingress?(term()) :: boolean()
  def ingress?(%{home: home}), do: home != node()
  def ingress?({_owner, cluster}), do: ingress?(cluster)
  def ingress?(_), do: false

  @spec ready?(atom(), pid()) :: boolean()
  def ready?(instance, owner) do
    match?({^owner, %{home: home}} when home == node(), RuntimeStore.instance_cluster(instance)) and
      RuntimeStore.wake_ready?(instance) and
      Enum.all?(
        [
          Names.agent_supervisor(instance),
          Names.registry(instance),
          Names.registration_guard(instance),
          Names.exec_runner(instance),
          Names.task_supervisor(instance),
          Names.runtime_store(instance)
        ],
        &is_pid(Process.whereis(&1))
      )
  end

  @spec local_address?(atom(), Jido.Agent.Address.t()) :: boolean()
  def local_address?(instance, address) do
    case RuntimeStore.instance_cluster(instance) do
      {_, %{mesh: pid}} -> match?({:ok, host, _} when host == node(), Jido.Instance.Mesh.owner(pid, address))
      :unavailable -> false
      _ -> true
    end
  end

  @spec require_start(atom(), String.t(), term()) :: :ok | {:error, :cluster_not_home}
  def require_start(instance, id, partition) do
    case RuntimeStore.instance_cluster(instance) do
      {_, %{mesh: _, namespace: namespace}} ->
        require_local_address(instance, %Jido.Agent.Address{namespace: namespace, id: id, partition: partition})

      _ ->
        :ok
    end
  end

  @spec require_local_address(atom(), Jido.Agent.Address.t()) :: :ok | {:error, :cluster_not_home}
  def require_local_address(instance, address) do
    if local_address?(instance, address), do: :ok, else: {:error, :cluster_not_home}
  end

  @spec require_home(term()) :: :ok | {:error, :cluster_not_home | :cluster_unavailable}
  def require_home(instance), do: require_home(instance, false)
  @spec require_ready_home(term()) :: :ok | {:error, :cluster_not_home | :cluster_unavailable}
  def require_ready_home(instance), do: require_home(instance, true)

  defp require_home(instance, ready?) when is_atom(instance) do
    case RuntimeStore.instance_cluster(instance) do
      false -> :ok
      {owner, %{home: home}} when home == node() -> check_ready(instance, owner, ready?)
      {_owner, _cluster} -> {:error, :cluster_not_home}
      :unavailable -> {:error, :cluster_unavailable}
    end
  end

  defp require_home(_instance, _ready?), do: :ok

  defp check_ready(_instance, _owner, false), do: :ok

  defp check_ready(instance, owner, true) do
    if ready?(instance, owner), do: :ok, else: {:error, :cluster_unavailable}
  end

  @spec require_managed_activation(term()) ::
          :ok | {:error, :cluster_not_home | :cluster_unavailable | :cluster_requires_managed_activation}
  def require_managed_activation(nil), do: :ok

  def require_managed_activation(instance) when is_atom(instance) do
    case RuntimeStore.instance_cluster(instance) do
      false ->
        :ok

      {owner, %{home: home}} when home == node() ->
        supervisor = Process.whereis(Names.agent_supervisor(instance))

        cond do
          not ready?(instance, owner) ->
            {:error, :cluster_unavailable}

          not is_pid(supervisor) or
              not supervised_by?(self(), supervisor, Process.get(:"$ancestors", [])) ->
            {:error, :cluster_requires_managed_activation}

          true ->
            :ok
        end

      {_owner, _cluster} ->
        {:error, :cluster_not_home}

      :unavailable ->
        {:error, :cluster_unavailable}
    end
  end

  def require_managed_activation(_invalid_instance), do: :ok

  defp supervised_by?(supervisor, supervisor, _ancestors), do: true

  defp supervised_by?(child, supervisor, [ancestor | rest]) do
    parent = if is_atom(ancestor), do: Process.whereis(ancestor), else: ancestor

    with true <- is_pid(parent),
         {:links, links} <- Process.info(child, :links),
         true <- parent in links do
      supervised_by?(parent, supervisor, rest)
    else
      _ -> false
    end
  end

  defp supervised_by?(_child, _supervisor, []), do: false

  @spec require_instance(term(), atom()) :: :ok | {:error, :cluster_unavailable}
  def require_instance(%{mesh: mesh, namespace: namespace}, name) do
    case Jido.Instance.Mesh.options(mesh) do
      [name: ^name, namespace: ^namespace, cluster: _, persistence: _] -> :ok
      _ -> {:error, :cluster_unavailable}
    end
  end

  def require_instance(_, _), do: :ok

  @spec require_record(term(), Config.t() | nil, String.t()) ::
          :ok
          | {:error, :cluster_home_mismatch | :cluster_home_not_provisioned | {:cluster_home_unavailable, term()}}
  def require_record(%{mesh: _}, _config, _namespace), do: :ok
  def require_record(false, _config, _namespace), do: :ok
  def require_record(_cluster, nil, _namespace), do: :ok

  def require_record(%{home: home, generation: generation}, config, namespace) do
    expected = record({home, generation})

    case Store.read(config.store, key(namespace)) do
      {:ok, ^expected, _condition} -> :ok
      {:ok, _actual, _condition} -> {:error, :cluster_home_mismatch}
      {:error, :not_found} -> {:error, :cluster_home_not_provisioned}
      {:error, reason} -> {:error, {:cluster_home_unavailable, reason}}
    end
  end

  @spec change_home(term(), term(), :not_found | {node(), String.t()}, term()) :: :ok | {:error, term()}
  def change_home(profile, namespace, expected, {home, generation} = next)
      when is_binary(namespace) and byte_size(namespace) > 0 do
    with true <- valid_home?(home) and valid_generation?(generation, :required),
         {:ok, %Config{store: store}} <- Config.open(profile),
         {:ok, condition} <- home_condition(store, namespace, expected, next),
         :ok <- require_fresh_generation(store, namespace, generation),
         :ok <- retire_generation(store, namespace, expected) do
      Store.compare_and_swap(store, key(namespace), condition, record(next))
    else
      {:error, _reason} = error -> error
      _ -> {:error, :invalid_cluster_home}
    end
  end

  def change_home(_profile, _namespace, _expected, _next), do: {:error, :invalid_cluster_home}

  @spec check_home(term(), term(), term()) :: :ok | {:error, term()}
  def check_home(profile, namespace, {home, generation})
      when is_binary(namespace) and byte_size(namespace) > 0 do
    with true <- valid_home?(home) and valid_generation?(generation, :required),
         {:ok, %Config{} = config} <- Config.open(profile) do
      require_record(%{home: home, generation: generation}, config, namespace)
    else
      {:error, _reason} = error -> error
      _ -> {:error, :invalid_cluster_home}
    end
  end

  def check_home(_profile, _namespace, _expected), do: {:error, :invalid_cluster_home}

  defp home_condition(_store, _namespace, :not_found, _next), do: {:ok, :not_found}

  defp home_condition(store, namespace, {old_home, old_generation} = expected, {_new_home, new_generation})
       when is_binary(old_generation) and byte_size(old_generation) > 0 and old_generation != new_generation do
    if valid_home?(old_home) do
      bytes = record(expected)

      case Store.read(store, key(namespace)) do
        {:ok, ^bytes, condition} -> {:ok, condition}
        {:ok, _actual, _condition} -> {:error, :conflict}
        {:error, _reason} = error -> error
      end
    else
      {:error, :invalid_cluster_home}
    end
  end

  defp home_condition(_store, _namespace, _expected, _next), do: {:error, :invalid_cluster_home}

  # Keep the v1 home record readable. Mark the outgoing generation before
  # changing it, so a crash cannot leave a reusable old deployment. A marker
  # only prevents future selection. The home CAS still decides who can start.
  defp retire_generation(_store, _namespace, :not_found), do: :ok

  defp retire_generation(store, namespace, {_home, generation}) do
    case Store.compare_and_swap(store, retired_key(namespace, generation), :not_found, "retired") do
      {:error, :conflict} -> :ok
      result -> result
    end
  end

  defp require_fresh_generation(store, namespace, generation) do
    case Store.read(store, retired_key(namespace, generation)) do
      {:error, :not_found} -> :ok
      {:ok, _, _} -> {:error, :invalid_cluster_home}
      {:error, _} = error -> error
    end
  end

  defp retired_key(namespace, generation) do
    digest = :crypto.hash(:sha256, :erlang.term_to_binary({namespace, generation}))
    "jido:retired-home:v1:" <> Base.url_encode64(digest, padding: false)
  end

  defp record({home, generation}), do: :erlang.term_to_binary({:fixed_home_v1, Atom.to_string(home), generation})
  defp key(namespace), do: "jido:fixed-home:v1:" <> Base.url_encode64(namespace, padding: false)

  defp valid_home?(home) when is_atom(home) and home != :nonode@nohost,
    do: match?([name, host] when name != "" and host != "", String.split(Atom.to_string(home), "@"))

  defp valid_home?(_), do: false

  defp valid_generation?(nil, persistence) when persistence in [nil, false], do: true
  defp valid_generation?(value, _persistence), do: is_binary(value) and byte_size(value) > 0

  @spec rpc_timeout(atom()) :: pos_integer()
  def rpc_timeout(instance) do
    case RuntimeStore.instance_cluster(instance) do
      {_owner, %{rpc_timeout: timeout}} -> timeout
      _ -> @default_timeout
    end
  end

  @spec remote_whereis(atom(), node(), String.t(), term()) :: pid() | nil | {:error, :timeout | :unavailable}
  def remote_whereis(instance, target, id, partition) do
    case :erpc.call(target, Jido, :whereis_agent, [instance, id, [partition: partition]], rpc_timeout(instance)) do
      pid when is_pid(pid) or is_nil(pid) -> pid
      _unexpected -> {:error, :unavailable}
    end
  catch
    :error, {:erpc, :timeout} -> {:error, :timeout}
    _kind, _reason -> {:error, :unavailable}
  end

  @spec remote(node(), module(), [term()], atom(), timeout()) :: term()
  def remote(home, module, args, operation, timeout) do
    case :erpc.call(home, module, :__cluster_dispatch__, args, timeout) do
      {:jido_cluster_v1, result} -> result
      _unexpected -> transport_failure(operation, :invalid_reply)
    end
  catch
    :error, {:erpc, reason} ->
      transport_failure(operation, reason)

    :error, {:exception, :undef, [{^module, :__cluster_dispatch__, _, _} | _]} ->
      {:error, :cluster_unavailable}

    _kind, _reason ->
      transport_failure(operation, :remote_dispatch_failed)
  end

  # This work can open persistence or wait for an activation. It must never
  # send a Signal. A timeout here proves that the Signal was not dispatched.
  @spec before_dispatch(timeout(), (-> result), term()) :: result | {:error, term()} when result: term()
  def before_dispatch(timeout, fun, timeout_error \\ :cluster_unavailable) do
    :erpc.call(node(), fun, timeout)
  catch
    :error, {:erpc, :timeout} -> {:error, timeout_error}
    :error, {:erpc, _reason} -> {:error, :cluster_unavailable}
    :exit, {:exception, _reason} -> {:error, :cluster_unavailable}
    :exit, {:signal, _reason} -> {:error, :cluster_unavailable}
  end

  @spec transport_failure(term(), term()) ::
          {:error, {:cluster_outcome_unknown, term()} | :cluster_unavailable}
  def transport_failure(operation, reason) when operation in [:call, :cast, :acknowledge_turn_result],
    do: {:error, {:cluster_outcome_unknown, reason}}

  def transport_failure(_operation, _reason), do: {:error, :cluster_unavailable}

  @spec portable(term(), term()) :: :ok | {:error, term()}
  def portable(value, error) do
    if Status.process_neutral?(value), do: :ok, else: {:error, error}
  end
end
