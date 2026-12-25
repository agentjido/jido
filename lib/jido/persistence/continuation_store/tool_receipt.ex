defmodule Jido.Persistence.ContinuationStore.ToolReceipt do
  @moduledoc false

  alias Jido.Persistence.{Config, Store}
  alias Jido.Persistence.ContinuationStore.{SharedToolPayload, ToolPayload}

  @type receipt ::
          {:jido_tool_result, 1, binary(), ToolPayload.payloads(), ToolPayload.packed()}
          | {:jido_tool_result, 2, binary(), [binary()], ToolPayload.packed()}

  @spec build(Config.t(), binary(), {map(), list()}) :: {:ok, receipt(), ToolPayload.payloads()} | {:error, term()}
  def build(profile, signature, {%{normalized: outcome}, _effects} = result) do
    with :ok <- validate_result(result),
         {:ok, encoded} <- Config.encode(profile, result) do
      payloads = ToolPayload.payloads(outcome)
      local = ToolPayload.add(ToolPayload.new(), :local, payloads)
      receipt = {:jido_tool_result, 1, signature, payloads, ToolPayload.pack(encoded, local)}
      {:ok, receipt, payloads}
    end
  end

  @spec read(Config.t(), binary(), keyword()) :: {:ok, receipt()} | {:error, term()}
  def read(profile, key, opts) do
    with {:ok, bytes, _condition} <- Store.read(profile.store, key) do
      with {:ok, receipt} <- Config.decode(profile, bytes, opts),
           true <- valid_record?(receipt) do
        {:ok, receipt}
      else
        _invalid -> {:error, :invalid_execution_checkpoint}
      end
    end
  end

  @spec payloads(Config.t(), Jido.Persistence.ContinuationStore.execution_id(), receipt()) ::
          {:ok, ToolPayload.payloads()} | {:error, term()}
  def payloads(_profile, _id, {:jido_tool_result, 1, _signature, payloads, _body}), do: {:ok, payloads}

  def payloads(profile, id, {:jido_tool_result, 2, _signature, digests, _body}),
    do: SharedToolPayload.fetch(profile, id, digests)

  @spec add_payloads(receipt(), ToolPayload.catalogue(), term(), ToolPayload.payloads()) :: ToolPayload.catalogue()
  def add_payloads({:jido_tool_result, 1, _, _, _}, catalogue, slot, payloads),
    do: ToolPayload.add(catalogue, slot, payloads)

  def add_payloads({:jido_tool_result, 2, _, _, _}, catalogue, _slot, payloads),
    do: ToolPayload.add_shared(catalogue, payloads)

  @spec result(Config.t(), Jido.Persistence.ContinuationStore.execution_id(), receipt(), binary()) ::
          {:ok, {map(), list()}, receipt(), ToolPayload.payloads()}
          | {:error, :invalid_execution_checkpoint | :tool_call_changed_on_replay}
  def result(profile, id, {:jido_tool_result, _version, signature, _refs, body} = receipt, signature) do
    with {:ok, payloads} <- payloads(profile, id, receipt),
         {:ok, bytes} <- ToolPayload.unpack(body, &load_payloads(&1, payloads)),
         {:ok, {%{normalized: normalized}, effects} = result} when is_map(normalized) and is_list(effects) <-
           Config.decode(profile, bytes, trusted: true),
         :ok <- validate_result(result) do
      {:ok, result, receipt, payloads}
    else
      _invalid -> {:error, :invalid_execution_checkpoint}
    end
  end

  def result(_profile, _id, _receipt, _signature), do: {:error, :tool_call_changed_on_replay}

  defp load_payloads(:local, payloads), do: {:ok, payloads}
  defp load_payloads({:shared, digest}, payloads), do: {:ok, Map.take(payloads, [digest])}
  defp load_payloads(_other, _payloads), do: {:error, :invalid_execution_checkpoint}

  defp validate_result(result) do
    if Jido.Codec.Term.valid?(result),
      do: :ok,
      else: {:error, :non_portable_flow_output}
  end

  @spec valid_record?(term()) :: boolean()
  def valid_record?({:jido_tool_result, 1, signature, payloads, _body}) when is_map(payloads),
    do: digest?(signature) and Enum.all?(payloads, &valid_payload?/1)

  def valid_record?({:jido_tool_result, 2, signature, digests, _body}) when is_list(digests),
    do: digest?(signature) and not List.improper?(digests) and Enum.all?(digests, &digest?/1)

  def valid_record?(_receipt), do: false

  defp digest?(digest), do: is_binary(digest) and byte_size(digest) == 32
  defp valid_payload?({digest, bytes}), do: is_binary(bytes) and ToolPayload.digest(bytes) == digest
end
