defmodule Jido.Flow.Identity do
  @moduledoc false

  alias Jido.Flow.{Component, Graph}

  @identity_version 1

  @doc false
  @spec semantic_digest(map()) :: String.t()
  def semantic_digest(%{components: components} = flow) do
    semantic_digest(flow, Graph.canonical_components(components))
  end

  @doc false
  @spec semantic_digest(map(), [Graph.named_component()]) :: String.t()
  def semantic_digest(flow, ordered_components) when is_map(flow) do
    flow
    |> identity_data(ordered_components)
    |> identity_hash()
    |> Base.encode16(case: :lower)
  end

  @doc false
  @spec for_flow(map(), [Graph.named_component()]) :: map()
  def for_flow(flow, ordered) do
    flow
    |> identity_data(ordered)
    |> identity()
  end

  @doc false
  @spec executable_digest(module() | Jido.Flow.t()) :: String.t()
  def executable_digest(target) do
    {flow, versions} =
      if is_atom(target),
        do: {module_flow(target), %{target => module_version(target)}},
        else: {target, %{}}

    versions = executable_versions({:flow, flow}, versions) |> Enum.sort()

    {flow, versions} |> hash_term() |> Base.encode16(case: :lower)
  end

  defp identity_data(flow, ordered_components) do
    %{
      version: @identity_version,
      name: flow.name,
      schema: flow.schema,
      output_schema: flow.output_schema,
      components: Enum.map(ordered_components, &component_identity/1),
      output: flow.output
    }
  end

  # Needs keep their authored order as data, but they form a set of control
  # dependencies, so their order does not change semantic identity.
  defp component_identity(named_component) do
    named_component
    |> then(fn {name, node} -> Map.put(node, :name, name) end)
    |> Map.delete(:meta)
    |> sort_needs()
    |> scoped_identity()
  end

  defp scoped_identity(%{kind: :scope} = definition) do
    %{
      definition
      | branches: Enum.map(definition.branches, &semantic_digest/1),
        on_failure: definition.on_failure && semantic_digest(definition.on_failure)
    }
  end

  defp scoped_identity(%{call: %{kind: :flow, target: flow}} = definition) when is_struct(flow, Jido.Flow),
    do: put_in(definition, [:call, :target], semantic_digest(flow))

  defp scoped_identity(definition), do: definition

  defp sort_needs(%{needs: needs} = definition) when is_list(needs),
    do: %{definition | needs: Enum.sort(needs)}

  defp sort_needs(definition), do: definition

  defp identity(canonical_identity_map) do
    raw_digest = identity_hash(canonical_identity_map)

    %{
      version: @identity_version,
      algorithm: :sha256,
      digest: Base.encode16(raw_digest, case: :lower),
      uuid: Jido.Id.uuid8(raw_digest)
    }
  end

  defp identity_hash(data), do: hash_term({:jido_flow_identity, @identity_version, data})

  defp executable_versions({kind, module}, acc)
       when kind in [:action, :flow] and is_atom(module) do
    cond do
      is_nil(module) or Map.has_key?(acc, module) ->
        acc

      kind == :flow ->
        acc = Map.put(acc, module, module_version(module))
        executable_versions({:flow, module_flow(module)}, acc)

      true ->
        Map.put(acc, module, module_version(module))
    end
  end

  defp executable_versions({:flow, %Jido.Flow{} = flow}, acc) do
    Enum.reduce(flow.components, acc, fn {_name, node}, acc ->
      acc =
        Enum.reduce(Component.calls(node), acc, fn {_, call, _}, acc ->
          executable_versions({call.kind, call.target}, acc)
        end)

      Enum.reduce(Component.inline_flows(node), acc, &executable_versions({:flow, &1}, &2))
    end)
  end

  defp executable_versions({:flow, _unavailable}, acc), do: acc

  # A target that is gone, or is no longer a Flow, changes the digest. A
  # caller that compares digests then reports a changed definition.
  defp module_version(module) do
    if Code.ensure_loaded?(module), do: module.module_info(:md5), else: :unavailable
  end

  defp module_flow(module) do
    if Code.ensure_loaded?(module) and function_exported?(module, :flow, 0), do: module.flow()
  end

  defp hash_term(term) do
    case :erlang.term_to_iovec(term, [:deterministic]) do
      [bytes] ->
        :crypto.hash(:sha256, bytes)

      segments ->
        segments
        |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
        |> :crypto.hash_final()
    end
  end
end
