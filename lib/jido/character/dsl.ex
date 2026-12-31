defmodule Jido.Character.DSL do
  @moduledoc """
  Declares one persona after `use Jido.Agent` or `use Jido.AI.Agent`.
  Use `character MyApp.Template` to select the defaults from a module
  defined with `use Jido.Character`. Only the data enters the definition.

      character do
        name "Ada"
        identity do
          role "Scientist"
        end
        instruction "Cite the evidence."
      end
  """

  alias Jido.Character.{Definition, Plugin}
  alias Jido.Instruction.Config

  @sections [:identity, :personality, :voice]
  @lists %{
    trait: :traits,
    value: :values,
    quirk: :quirks,
    expression: :expressions,
    fact: :facts,
    instruction: :instructions
  }

  @doc "Imports the Character declaration into an Agent module."
  defmacro __using__(_opts) do
    quote do
      import Jido.Character.DSL, only: [character: 1]
    end
  end

  @doc "Registers one Character block or reusable template."
  defmacro character(declaration) do
    {data, lines} =
      case declaration do
        [do: body] -> block(body, __CALLER__, [])
        template -> {quote(do: Jido.Character.DSL.template!(unquote(template), __ENV__)), %{}}
      end

    quote line: __CALLER__.line do
      Jido.Character.DSL.register!(unquote(data), unquote(Macro.escape(lines)), __ENV__)
    end
  end

  @doc false
  def template!(module, caller) do
    with true <- is_atom(module),
         {:module, _} <- Code.ensure_compiled(module),
         true <- function_exported?(module, :definition, 0),
         %Definition{defaults: data} <- module.definition() do
      data
    else
      _ -> Config.compile_error!(caller, "expected a template defined with use Jido.Character")
    end
  end

  @doc false
  def register!(data, lines, caller) do
    if Module.get_attribute(caller.module, :__jido_character_declared__) do
      Config.compile_error!(caller, "duplicate character declaration")
    end

    case Plugin.normalize(data) do
      {:ok, config} ->
        Jido.Agent.DSL.register_plugin!({Plugin, config}, caller)
        Module.put_attribute(caller.module, :__jido_character_declared__, true)

      {:error, error} ->
        path =
          case error.details do
            %{keys: [key | _]} -> [key]
            _ -> error.path
          end

        line = source_line(lines, path, caller.line)
        Config.compile_error!(%{caller | line: line}, "Invalid Character #{inspect(path)}. #{error.message}")
    end
  end

  defp source_line(_lines, [], default), do: default

  defp source_line(lines, path, default) do
    Map.get_lazy(lines, path, fn -> source_line(lines, Enum.drop(path, -1), default) end)
  end

  defp block(body, caller, path) do
    statements =
      case body do
        {:__block__, _, expressions} -> expressions
        nil -> []
        statement -> [statement]
      end

    {fields, lines} = Enum.reduce(statements, {%{}, %{}}, &field(&1, &2, caller, path))
    {{:%{}, [], Map.to_list(fields)}, lines}
  end

  defp field({key, meta, args}, {fields, lines}, caller, parent) when is_atom(key) and is_list(args) do
    caller = %{caller | line: Keyword.get(meta, :line, caller.line)}
    target = Map.get(@lists, key, key)
    repeated = Map.has_key?(@lists, key)
    previous = Map.get(fields, target, [])

    if key in Map.values(@lists) or (not repeated and Map.has_key?(fields, target)) do
      Config.compile_error!(caller, "duplicate character field or invalid plural #{key}")
    end

    path = if repeated, do: parent ++ [target, length(previous)], else: parent ++ [target]
    {value, nested} = value(key, args, caller, path)
    fields = Map.put(fields, target, if(repeated, do: previous ++ [value], else: value))
    {fields, lines |> Map.merge(nested) |> Map.put(path, caller.line)}
  end

  defp field(_, _, caller, _), do: Config.compile_error!(caller, "expected a character field")

  defp value(section, [[do: body]], caller, path) when section in @sections, do: block(body, caller, path)

  defp value(:trait, [name, [intensity: intensity]], _, _),
    do: {{:%{}, [], [name: name, intensity: intensity]}, %{}}

  defp value(key, [item], _, _) when key not in @sections, do: {item, %{}}
  defp value(key, _, caller, _), do: Config.compile_error!(caller, "invalid character field #{key}")
end
