defmodule Jido.Blackboard do
  @moduledoc """
  Reads and changes a named board owned by a Jido Agent.

  A board has a name scoped to a local Jido instance. Read a snapshot before
  submitting a patch. Each successful patch returns a new snapshot and
  revision. Revisions from a previous board process cause a conflict.

  To read or patch from a connected BEAM node, pass `{owner_node, instance}`
  as the target. The node must be part of the application's trusted Erlang
  distribution. The caller configures the owner node.
  """

  alias Jido.Agent.Address
  alias Jido.Blackboard.Record
  alias Jido.Codec.Term
  alias Jido.Instance.{Names, RuntimeStore}

  @default_timeout 500
  @max_timeout 4_294_967_295

  @type snapshot :: %{values: %{optional(String.t()) => term()}, revision: String.t()}
  @type error :: :invalid_request | :conflict | :unavailable | :timeout | :indeterminate
  @type timeout_ms :: 1..4_294_967_295
  @type target :: atom() | {node(), atom()}

  @doc "Reads the board's current values and revision from the specified target."
  @spec read(target(), String.t(), timeout_ms()) :: {:ok, snapshot()} | {:error, error()}
  def read(target, name, timeout \\ @default_timeout),
    do: request(target, name, :read, timeout)

  @doc """
  Sets and removes keys in one conditional update.

  A conflict leaves the board unchanged. A timeout or an indeterminate Store
  result can occur after the board applies the patch. Read the current
  snapshot before deciding whether to submit another patch. A remote call
  reports `:indeterminate` if the owner or the connection becomes unavailable.
  Jido sends one request.
  """
  @spec patch(target(), String.t(), String.t(), map(), [String.t()], timeout_ms()) ::
          {:ok, snapshot()} | {:error, error()}
  def patch(target, name, revision, put, delete \\ [], timeout \\ @default_timeout)

  def patch(target, name, revision, put, delete, timeout)
      when is_binary(revision) and byte_size(revision) > 0 do
    with :ok <- validate_changes(put, delete) do
      request(target, name, {:patch, revision, put, delete}, timeout)
    end
  end

  def patch(_target, _name, _revision, _put, _delete, _timeout), do: {:error, :invalid_request}

  @doc """
  Retires a saved board after its owner stops.

  Pass the owner's stable Address and board name. Deletion writes a tombstone.
  A second delete of the same record succeeds. Use a new owner ID to start a
  new board with the same name.
  """
  @spec delete(atom(), Address.t(), String.t()) :: :ok | {:error, error() | :running | :not_found}
  def delete(instance, %Address{} = address, name)
      when is_atom(instance) and not is_nil(instance) and is_binary(name) and byte_size(name) > 0 do
    with owner when is_pid(owner) <- Process.whereis(instance),
         :ok <- validate_owner_address(instance, address),
         {:ok, record} <- Record.configure(instance, address, name) do
      retire(instance, owner, name, record)
    else
      nil -> {:error, :invalid_request}
      {:error, :invalid_request} = error -> error
      {:error, _reason} -> {:error, :unavailable}
    end
  end

  def delete(_instance, _address, _name), do: {:error, :invalid_request}

  defp retire(instance, owner, name, record) do
    with registry when is_pid(registry) <- Process.whereis(Names.registry(instance)),
         :ok <- claim(instance, name, :retiring) do
      try do
        Record.delete(record, fn -> Process.whereis(instance) == owner end)
      after
        RuntimeStore.release(instance, {:blackboard, name})
      end
    else
      nil -> {:error, :unavailable}
      {:error, _reason} = error -> error
    end
  end

  defp validate_owner_address(instance, address) do
    case Jido.agent_address(instance, address.id, partition: address.partition) do
      {:ok, ^address} -> :ok
      _invalid -> {:error, :invalid_request}
    end
  end

  @doc false
  @spec validate_changes(term(), term()) :: :ok | {:error, :invalid_request}
  def validate_changes(put, delete) when is_non_struct_map(put) and is_list(delete) do
    if Enum.all?(Map.keys(put), &is_binary/1) and
         Term.valid?(put) and
         Term.valid?(delete) and
         Enum.all?(delete, &(is_binary(&1) and not Map.has_key?(put, &1))) do
      :ok
    else
      {:error, :invalid_request}
    end
  end

  def validate_changes(_put, _delete), do: {:error, :invalid_request}

  @doc false
  @spec via(atom(), String.t()) :: GenServer.name()
  def via(instance, name), do: {:via, Registry, {Names.registry(instance), {:blackboard, :owner, name}}}

  @doc false
  @spec claim(atom(), String.t(), term()) :: :ok | {:error, :running | :unavailable}
  def claim(instance, name, role) do
    case RuntimeStore.claim(instance, {:blackboard, name}, role) do
      :ok -> :ok
      {:error, :owner} -> {:error, :running}
      {:error, _reason} -> {:error, :unavailable}
    end
  end

  defp request({owner_node, instance}, name, message, timeout)
       when is_atom(owner_node) and not is_nil(owner_node) and is_atom(instance) and not is_nil(instance) and
              is_binary(name) and byte_size(name) > 0 and timeout in 1..@max_timeout do
    if owner_node == node() do
      request(instance, name, message, timeout)
    else
      remote_request(owner_node, instance, name, message, timeout)
    end
  end

  defp request(instance, name, message, timeout)
       when is_atom(instance) and not is_nil(instance) and is_binary(name) and byte_size(name) > 0 and
              timeout in 1..@max_timeout do
    GenServer.call(via(instance, name), message, timeout)
  rescue
    ArgumentError -> {:error, :unavailable}
  catch
    :exit, {:timeout, _call} -> {:error, :timeout}
    :exit, _reason -> {:error, :unavailable}
  end

  defp request(_instance, _name, _message, _timeout), do: {:error, :invalid_request}

  defp remote_request(owner_node, instance, name, message, timeout) do
    case message do
      :read ->
        remote_call(owner_node, :read, [instance, name, timeout], timeout, :unavailable)

      {:patch, revision, put, delete} ->
        remote_call(owner_node, :patch, [instance, name, revision, put, delete, timeout], timeout, :indeterminate)
    end
  end

  defp remote_call(owner_node, function, args, timeout, failure) do
    case :erpc.call(owner_node, __MODULE__, function, args, timeout) do
      # The board can stop after it applies a patch and before it replies.
      {:error, :unavailable} -> {:error, failure}
      reply -> reply
    end
  catch
    :error, _reason -> {:error, failure}
    :exit, _reason -> {:error, failure}
    :throw, _reason -> {:error, failure}
  end
end
