defmodule Jido.Exec.Fact.LocalValue do
  @moduledoc false

  @enforce_keys [:value, :digest]
  defstruct [:value, :digest]

  @type t :: %__MODULE__{value: term(), digest: binary()}
end

defmodule Jido.Exec.Fact.Pending do
  @moduledoc false

  # A value that becomes a local value unless its parent is compacted first.
  @enforce_keys [:value]
  defstruct [:value]

  @type t() :: %__MODULE__{value: term()}
end

defimpl Runic.Identity.Projectable, for: Jido.Exec.Fact.LocalValue do
  def identity_document(local_value) do
    %{codec: :jido_local_term, digest: local_value.digest}
  end
end

defmodule Jido.Exec.Fact do
  @moduledoc false

  alias Jido.Exec.Fact.{LocalValue, Pending}
  alias Runic.Identity
  alias Runic.Workflow.Fact
  alias Runic.Workflow.SingleOutput.{Context, Result}

  @local_identity %{jido: %{identity_mode: :local}}
  @max_local_depth 32

  @doc false
  @spec child(Fact.t(), keyword()) :: Fact.t()
  def child(%Fact{} = parent, opts) do
    parent.value
    |> child_options(parent.meta, opts)
    |> Fact.new()
  end

  defp child_options(input, metadata, opts) do
    if local?(input, metadata) do
      local_options(opts)
    else
      opts
    end
  end

  @doc false
  @spec result(term(), Context.t(), term(), map()) :: Result.t()
  def result(input, context, value, metadata \\ %{}) do
    opts = child_options(input, context.input_metadata, value: value, meta: metadata)
    Result.value(Keyword.fetch!(opts, :value), metadata: Keyword.fetch!(opts, :meta))
  end

  defp local_options(opts) do
    opts
    |> Keyword.update!(:value, &wrap/1)
    |> Keyword.update(:meta, @local_identity, &put_local_identity/1)
  end

  @doc false
  @spec value(Fact.t()) :: term()
  def value(%Fact{value: value}), do: unwrap(value)

  defp local?(_input, %{jido: %{identity_mode: :local}}), do: true
  defp local?(input, _metadata), do: contains_local_value?(input)

  defp put_local_identity(meta) do
    Map.update(meta, :jido, %{identity_mode: :local}, &Map.put(&1, :identity_mode, :local))
  end

  # A container below the fact root with more identity items than this limit
  # is stored once as a digest-addressed local value. Its identity cost is then
  # constant, so joins and later facts do not encode it again.
  #
  # Values at or below the limit keep their canonical identity, so one join can
  # hold about `100_000 / @compact_items` of them before it reaches Runic's
  # item limit. Measured run time and memory do not change between 64 and 4_096.
  @compact_items 256

  # The same rule applies to binary content. A binary below the fact root, or a
  # container whose binaries together exceed this size, becomes one local value.
  # A join encodes each source value and then its own payload, so one inline
  # binary costs about three times its size against Runic's 16 MiB byte limit.
  @compact_bytes 65_536

  defp wrap(value) do
    case wrap(value, 0) do
      {wrapped, _items, _bytes, true} -> settle(wrapped)
      {wrapped, _items, _bytes, false} -> wrapped
    end
  end

  # Returns the wrapped value, its canonical identity item count, the byte size
  # of the binaries it keeps inline, and whether it holds a pending local value.
  # A compacted value stays pending until the root is complete. A parent that
  # is compacted too then hashes the content once.
  defp wrap(value, depth) when is_binary(value) do
    if depth > 0 and byte_size(value) > @compact_bytes,
      do: pending(value),
      else: {value, 1, byte_size(value), false}
  end

  defp wrap(value, _depth)
       when is_nil(value) or is_boolean(value) or is_integer(value) or is_float(value) or
              is_atom(value),
       do: {value, 1, 0, false}

  defp wrap(%Identity{} = value, _depth), do: {value, 1, 0, false}
  defp wrap(%LocalValue{} = value, _depth), do: {value, 4, 32, false}
  defp wrap(value, depth) when depth >= @max_local_depth, do: pending(unwrap(value))

  defp wrap(%_{} = value, _depth) do
    if portable_struct?(value), do: {value, 1, 0, false}, else: pending(value)
  end

  defp wrap(value, depth) when is_list(value) do
    if List.improper?(value) do
      pending(value)
    else
      {wrapped, cost} = Enum.map_reduce(value, {1, 0, false}, &wrap_item(&1, &2, depth))
      compact(wrapped, cost, value, depth)
    end
  end

  defp wrap(value, depth) when is_tuple(value) do
    {wrapped, cost} =
      value
      |> Tuple.to_list()
      |> Enum.map_reduce({1, 0, false}, &wrap_item(&1, &2, depth))

    compact(List.to_tuple(wrapped), cost, value, depth)
  end

  defp wrap(value, depth) when is_map(value) do
    {entries, cost} =
      Enum.map_reduce(value, {1, 0, false}, fn {key, item}, cost ->
        {wrapped_key, cost} = wrap_item(key, cost, depth)
        {wrapped_item, cost} = wrap_item(item, cost, depth)
        {{wrapped_key, wrapped_item}, cost}
      end)

    compact(Map.new(entries), cost, value, depth)
  end

  defp wrap(value, _depth), do: pending(value)

  defp wrap_item(item, {items, bytes, pending?}, depth) do
    {wrapped, count, size, item_pending?} = wrap(item, depth + 1)
    {wrapped, {items + count, bytes + size, pending? or item_pending?}}
  end

  # The fact root stays a plain container because Runic selects ports from it.
  defp compact(_wrapped, {items, bytes, _pending?}, original, depth)
       when depth > 0 and (items > @compact_items or bytes > @compact_bytes),
       do: pending(unwrap(original))

  defp compact(wrapped, {items, bytes, pending?}, _original, _depth),
    do: {wrapped, items, bytes, pending?}

  defp pending(value), do: {%Pending{value: value}, 4, 32, true}

  # Only kept containers are visited, and each holds a bounded number of items.
  defp settle(%Pending{value: value}), do: local_value(value)
  defp settle(%_{} = value), do: value
  defp settle(value) when is_list(value), do: Enum.map(value, &settle/1)

  defp settle(value) when is_tuple(value),
    do: value |> Tuple.to_list() |> Enum.map(&settle/1) |> List.to_tuple()

  defp settle(value) when is_map(value),
    do: Map.new(value, fn {key, item} -> {settle(key), settle(item)} end)

  defp settle(value), do: value

  @doc false
  @spec unwrap(term()) :: term()
  def unwrap(%LocalValue{value: value}), do: value
  def unwrap(%_{} = value), do: value
  def unwrap([]), do: []
  def unwrap([head | tail]), do: [unwrap(head) | unwrap(tail)]

  def unwrap(value) when is_tuple(value) do
    value
    |> Tuple.to_list()
    |> Enum.map(&unwrap/1)
    |> List.to_tuple()
  end

  def unwrap(value) when is_map(value) do
    Map.new(value, fn {key, item} -> {unwrap(key), unwrap(item)} end)
  end

  def unwrap(value), do: value

  defp contains_local_value?(%LocalValue{}), do: true
  defp contains_local_value?(%_{}), do: false

  defp contains_local_value?(value) when is_list(value),
    do: List.improper?(value) or Enum.any?(value, &contains_local_value?/1)

  defp contains_local_value?(value) when is_tuple(value) do
    value |> Tuple.to_list() |> Enum.any?(&contains_local_value?/1)
  end

  defp contains_local_value?(value) when is_map(value) do
    Enum.any?(value, fn {key, item} ->
      contains_local_value?(key) or contains_local_value?(item)
    end)
  end

  defp contains_local_value?(_value), do: false

  defp portable_struct?(value) do
    if Runic.Identity.Projectable.impl_for(value) != Runic.Identity.Projectable.Any do
      try do
        _ = Runic.Identity.project(:fact_content, value)
        true
      rescue
        _error -> false
      end
    else
      false
    end
  end

  @doc false
  @spec localize(term()) :: term()
  def localize(value), do: wrap(value)

  @doc false
  @spec local_value(term()) :: LocalValue.t()
  def local_value(value) when is_binary(value) do
    # These are the bytes `term_to_binary/2` returns for a binary. Hashing them
    # as iodata gives the same digest without a second copy of the binary.
    %LocalValue{
      value: value,
      digest: :crypto.hash(:sha256, [<<131, 109, byte_size(value)::32>>, value])
    }
  end

  def local_value(value) do
    %LocalValue{
      value: value,
      digest: :crypto.hash(:sha256, :erlang.term_to_binary(value, [:deterministic]))
    }
  end
end
