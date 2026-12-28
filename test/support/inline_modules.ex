defmodule Jido.Test.InlineModules do
  @moduledoc false

  # These suites compile hundreds of unique owners. Scan once per suite.
  # An unrelated compiler may also have loaded an inline target in that time.
  def cleanup_on_exit(suite, kind) do
    before = MapSet.new(:code.all_loaded(), &elem(&1, 0))
    prefix = Atom.to_string(suite) <> "."

    ExUnit.Callbacks.on_exit(fn ->
      for {module, _} <- :code.all_loaded(),
          not MapSet.member?(before, module),
          owned?(module, prefix, kind) do
        unload(module)
      end
    end)
  end

  defp owned?(module, prefix, kind) do
    name = Atom.to_string(module)

    cond do
      String.starts_with?(name, prefix) ->
        true

      kind == :action and String.starts_with?(name, "Elixir.Jido.Action.Generated.Inline.") ->
        match_owner?(module, :__jido_inline_action__, prefix)

      kind == :flow and String.starts_with?(name, "Elixir.Jido.Flow.Generated.Inline.") ->
        match_owner?(module, :__jido_inline_flow__, prefix)

      true ->
        false
    end
  end

  defp match_owner?(module, marker, prefix) do
    with true <- function_exported?(module, marker, 0),
         {owner, _} <- apply(module, marker, []) do
      String.starts_with?(Atom.to_string(owner), prefix)
    else
      _ -> false
    end
  end

  def unload(module) do
    :code.purge(module)
    :code.delete(module)
  end
end
