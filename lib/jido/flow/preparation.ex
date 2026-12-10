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
    prepare(flow, module_stack, children, module_stack != [])
  end

  defp prepare(flow, module_stack, children, module?) do
    with {:ok, attrs, analysis} <- Definition.prepare_canonical(flow_attrs(flow)),
         :ok <- validate_output(attrs, module?),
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
    plain_map? = Jido.Joi.Schema.kind(schema) == :map and Map.get(schema, :coerce) != true

    if module? or plain_map? do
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

  defp prepare_child(target, module_stack, children) do
    case Map.fetch(children, target) do
      {:ok, _child} ->
        {:ok, children}

      :error ->
        with {:ok, child} <- from_instruction(%Instruction{target: target, kind: :flow}),
             {:ok, attrs, analysis, children} <-
               prepare(child, child_stack(target, module_stack), children, is_atom(target)) do
          {:ok, Map.put(children, target, {attrs, analysis})}
        end
    end
  end

  defp child_stack(target, stack) when is_atom(target), do: [target | stack]
  defp child_stack(_target, stack), do: stack

  defp flow?(value), do: Map.get(value, :__struct__) == @flow_module

  defp flow_attrs(%{__struct__: module} = flow) when module == @flow_module,
    do: Map.from_struct(flow)

  defp flow_attrs(attrs), do: attrs
end
