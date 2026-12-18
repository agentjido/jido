defmodule Jido.Test.Flow.AuthoringCompiler do
  @moduledoc false

  # Each attempt reserves a unique module namespace. The caller stops any live
  # resources before its callback returns. Compiler exit is the verify barrier.
  def with_compiled(source, callback, options \\ []) when is_binary(source) do
    with_result(
      source,
      fn
        {{:ok, compiled}, []} ->
          callback.(Enum.map(compiled, &elem(&1, 0)))

        {{:ok, _compiled}, diagnostics} ->
          raise "fixture compilation diagnostics: #{inspect(diagnostics)}"

        {{:error, error, stacktrace}, _diagnostics} ->
          reraise error, stacktrace
      end,
      options
    )
  end

  def with_diagnostics(source, callback, options \\ []) when is_binary(source) do
    with_result(
      source,
      fn
        {{:ok, compiled}, diagnostics} ->
          callback.({:ok, Enum.map(compiled, &elem(&1, 0)), diagnostics})

        {{:error, error, _stacktrace}, diagnostics} ->
          callback.({:error, error, diagnostics})
      end,
      options
    )
  end

  defp with_result(source, callback, options) do
    modules = Keyword.fetch!(options, :modules)
    timeout = Keyword.get(options, :timeout, 10_000)

    validate_fixture!(modules, timeout)

    owner = self()

    try do
      {pid, ref} =
        spawn_monitor(fn ->
          result = compile_fixture(source)

          send(owner, {self(), :compiled, result})
        end)

      result = await_compile(pid, ref, timeout)

      callback.(result)
    after
      # Include generated nested inline Action modules and partially compiled
      # modules after an after_verify failure, without touching other tests.
      for {module, _file} <- :code.all_loaded(), reserved?(module, modules) do
        :code.purge(module)
        :code.delete(module)
        :code.purge(module)
      end
    end
  end

  defp compile_fixture(source) do
    Code.with_diagnostics([log: false], fn ->
      try do
        {:ok, Code.compile_string(source, "authoring_fixture.ex")}
      rescue
        error -> {:error, error, __STACKTRACE__}
      end
    end)
  end

  defp await_compile(pid, ref, timeout) do
    receive do
      {:DOWN, ^ref, :process, ^pid, :normal} ->
        receive do
          {^pid, :compiled, result} -> result
        after
          0 -> raise "compiler exited without a fixture result"
        end

      {:DOWN, ^ref, :process, ^pid, {error, stack}} when is_exception(error) ->
        reraise error, stack

      {:DOWN, ^ref, :process, ^pid, reason} ->
        raise "fixture compiler exited: #{inspect(reason)}"
    after
      timeout ->
        Process.exit(pid, :kill)

        receive do
          {:DOWN, ^ref, :process, ^pid, _reason} -> :ok
        end

        raise "fixture compilation exceeded its budget"
    end
  end

  defp validate_fixture!(modules, timeout) do
    unless is_list(modules) and not List.improper?(modules) and modules != [] and
             Enum.all?(modules, &(is_atom(&1) and not is_nil(&1))),
           do: raise(ArgumentError, "fixture modules must name unique reserved namespaces")

    unless is_integer(timeout) and timeout > 0,
      do: raise(ArgumentError, "fixture compilation requires a positive timeout")

    if Enum.any?(:code.all_loaded(), fn {module, _} -> reserved?(module, modules) end),
      do: raise(ArgumentError, "fixture namespace already contains loaded code")
  end

  defp reserved?(module, namespaces) do
    name = Atom.to_string(module)

    owned_name? =
      Enum.any?(namespaces, fn namespace ->
        prefix = Atom.to_string(namespace)
        name == prefix or String.starts_with?(name, prefix <> ".")
      end)

    owned_name? or
      (String.starts_with?(name, "Elixir.Jido.Action.Generated.Inline.") and
         function_exported?(module, :__jido_inline_action__, 0) and
         case module.__jido_inline_action__() do
           {owner, _identity} -> reserved?(owner, namespaces)
           _ -> false
         end)
  end
end
