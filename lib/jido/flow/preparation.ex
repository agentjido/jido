defmodule Jido.Flow.Preparation do
  @moduledoc false

  alias Jido.Error
  alias Jido.Flow.{Definition, Graph, Validation}
  alias Jido.Instruction

  @flow_module Module.concat(["Jido", "Flow"])

  @doc false
  @spec prepare(map(), list(), map()) ::
          {:ok, map(), Graph.analysis(), map()} | {:error, Exception.t()}
  def prepare(flow, module_stack, children) when is_map(flow) do
    with {:ok, attrs, analysis} <- Definition.prepare_canonical(flow_attrs(flow)),
         :ok <- validate_output(attrs, module_stack != []),
         {:ok, children} <-
           Validation.validate_component_targets(
             analysis.ordered,
             module_stack,
             children,
             &prepare_child/3
           ) do
      {:ok, attrs, analysis, children}
    end
  end

  defp validate_output(%{output: value, output_schema: schema}, module?)
       when is_number(value) or is_binary(value) or is_atom(value) or is_list(value) do
    if module? or not can_transform_non_map_to_map?(schema) do
      {:error,
       Error.validation_error("Flow output must be a map", %{
         path: [:output],
         phase: :flow_output
       })}
    else
      :ok
    end
  end

  defp validate_output(_attrs, _module?), do: :ok

  defp can_transform_non_map_to_map?(schema) do
    case Jido.Joi.Schema.kind(schema) do
      kind when kind in [:codec, :lazy] ->
        true

      :any ->
        has_transform_effect?(schema)

      kind when kind in [:union, :intersection] ->
        has_transform_effect?(schema) or branch_can_transform_non_map?(schema)

      _ ->
        false
    end
  end

  defp branch_can_transform_non_map?(schema) do
    case Jido.Joi.Schema.branches(schema) do
      {:ok, branches} when is_list(branches) ->
        Enum.any?(branches, &can_transform_non_map_to_map?/1)

      _ ->
        false
    end
  end

  defp has_transform_effect?(schema) do
    effects = Jido.Joi.Schema.effects(schema)

    is_list(effects) and not List.improper?(effects) and
      Enum.any?(effects, &Jido.Joi.Schema.transform_effect?/1)
  end

  @doc false
  @spec from_instruction(Instruction.t()) :: {:ok, map()} | {:error, Exception.t()}
  def from_instruction(%Instruction{target: target}) when is_map(target) do
    if flow?(target),
      do: {:ok, target},
      else: {:error, Error.config_error("Flow instruction contains invalid data", %{value: target})}
  end

  def from_instruction(%Instruction{target: module}) when is_atom(module) do
    try do
      case module.flow() do
        flow when is_map(flow) ->
          if flow?(flow),
            do: {:ok, flow},
            else: {:error, Error.config_error("Flow module returned invalid data", %{value: flow})}

        value ->
          {:error, Error.config_error("Flow module returned invalid data", %{value: value})}
      end
    rescue
      error -> {:error, error}
    catch
      kind, reason ->
        {:error,
         Error.config_error("Flow module failed while returning its definition", %{
           module: module,
           kind: kind,
           reason: reason
         })}
    end
  end

  defp prepare_child(module, module_stack, children) when is_atom(module) do
    case Map.fetch(children, module) do
      {:ok, _child} ->
        {:ok, children}

      :error ->
        with {:ok, child} <- from_instruction(%Instruction{target: module, kind: :flow}),
             {:ok, attrs, analysis, children} <-
               prepare(child, [module | module_stack], children) do
          {:ok, Map.put(children, module, {attrs, analysis})}
        end
    end
  end

  defp flow?(value), do: Map.get(value, :__struct__) == @flow_module

  defp flow_attrs(%{__struct__: module} = flow) when module == @flow_module,
    do: Map.from_struct(flow)

  defp flow_attrs(attrs), do: attrs
end
