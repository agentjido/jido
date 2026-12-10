defmodule Jido.OpenWorkflow.Extension do
  @moduledoc """
  Imports trusted Open Workflow YAML into the Jido Flow module DSL.

      use Jido.Flow, name: "triage", extensions: [Jido.OpenWorkflow.Extension]

      flow do
        open_workflow_file "workflow.yaml"
      end

  Both macros declare the complete Flow body and output. Write the source
  inline or load a file relative to the calling module. Options must be
  compile-time keyword data.
  """

  use Jido.Flow.Extension

  alias Jido.Expr.Operation
  alias Jido.Flow.Ref
  alias Jido.OpenWorkflow
  alias Jido.OpenWorkflow.Compiler

  @doc "Declares the Flow body from a trusted compile-time YAML or JSON string."
  defmacro open_workflow(source, opts \\ []) do
    expand_source(source, opts, __CALLER__)
  end

  @doc "Loads the Flow body from a file relative to this module's source."
  defmacro open_workflow_file(relative_path, opts \\ []) do
    caller = __CALLER__
    relative_path = literal!(relative_path, caller)
    file = Path.expand(relative_path, Path.dirname(caller.file))
    Module.put_attribute(caller.module, :external_resource, file)
    expand_source(File.read!(file), opts, caller)
  end

  defp expand_source(source, opts, caller) do
    source = literal!(source, caller)
    {opts, _} = Code.eval_quoted(opts, [], caller)

    with {:ok, document} <- OpenWorkflow.decode(source),
         {:ok, definition} <- Compiler.lower(document, opts) do
      output = value_ast(definition.output)
      declarations = Enum.map(definition.components, &component_ast/1)

      quote do
        unquote_splicing(declarations)
        output unquote(output)
      end
    else
      {:error, error} ->
        raise CompileError,
          file: caller.file,
          line: caller.line,
          description: "#{Exception.message(error)} at #{inspect(error.details.path)}"
    end
  end

  defp literal!(value, _caller) when is_binary(value), do: value

  defp literal!(_value, caller) do
    raise CompileError, file: caller.file, line: caller.line, description: "expected a literal Open Workflow string"
  end

  defp component_ast(%{kind: :step, name: name, action: action, params: params}) do
    quote do
      step unquote(name), action: unquote(action), params: unquote(value_ast(params))
    end
  end

  defp component_ast(%{kind: :choice, name: name, options: options, fallback: fallback} = component) do
    opts =
      Enum.map(options, fn option ->
        quote do
          option unquote(option.name),
            condition: unquote(value_ast(option.condition)),
            action: unquote(option.action),
            params: unquote(value_ast(option.params))
        end
      end)

    needs = Map.get(component, :needs, [])

    quote do
      choice unquote(name) do
        needs unquote(needs)
        unquote_splicing(opts)
        otherwise action: unquote(fallback.action), params: unquote(value_ast(fallback.params))
      end
    end
  end

  defp component_ast(%{kind: :reduce} = node) do
    quote do
      reduce unquote(node.name),
        action: unquote(node.action),
        params: unquote(value_ast(node.params)),
        collection: unquote(value_ast(node.collection)),
        initial: unquote(value_ast(node.initial))
    end
  end

  defp component_ast(%{kind: :scope} = node) do
    quote do
      scope(unquote(node.name),
        branches: unquote(Macro.escape(node.branches)),
        on_failure: unquote(Macro.escape(node.on_failure)),
        condition: unquote(value_ast(node.condition)),
        params: unquote(value_ast(node.params))
      )
    end
  end

  defp value_ast(%Ref{source: source, path: []}) when source in [:accumulator, :item, :item_index],
    do: {source, [], []}

  defp value_ast(%Ref{source: :input, path: path}), do: {:input, [], [path]}
  defp value_ast(%Ref{source: :result, component: name, path: path}), do: {:result, [], [name, path]}

  defp value_ast(%Operation{operator: operator, operands: operands}),
    do: {operator, [], Enum.map(operands, &value_ast/1)}

  defp value_ast(%{} = map),
    do: {:%{}, [], Enum.map(map, fn {key, value} -> {Macro.escape(key), value_ast(value)} end)}

  defp value_ast(list) when is_list(list), do: Enum.map(list, &value_ast/1)
  defp value_ast(value), do: Macro.escape(value)
end
