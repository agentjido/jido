defmodule Jido.Exec.Node.Targets do
  @moduledoc false

  @doc false
  @spec versions(map()) :: map()
  def versions(definition) do
    definition
    |> Jido.Flow.Component.calls()
    |> Enum.reduce(%{}, fn {_role, call, _params}, versions ->
      if is_atom(call.target),
        do: Map.put(versions, {call.kind, call.target}, version(call.target)),
        else: versions
    end)
  end

  @doc false
  @spec compatible(map()) :: :ok | {:error, Exception.t()}
  def compatible(versions) when is_map(versions) do
    Enum.reduce_while(versions, :ok, fn {{kind, target}, expected}, :ok ->
      case compatible(kind, target, expected) do
        :ok -> {:cont, :ok}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  @doc false
  @spec compatible(:action | :flow, module(), term()) :: :ok | {:error, Exception.t()}
  def compatible(kind, target, expected) do
    case fetch_version(target) do
      {:ok, ^expected} ->
        :ok

      {:ok, actual} ->
        {:error,
         Jido.Error.config_error("#{target_label(kind)} target code changed after the graph was built", %{
           target: target,
           expected: expected,
           actual: actual,
           reason: :incompatible_target
         })}

      :error ->
        {:error,
         Jido.Error.config_error("#{target_label(kind)} target module is not available", %{
           target: target,
           expected: expected,
           reason: :target_unavailable
         })}
    end
  end

  @doc false
  @spec version(module()) :: term()
  def version(target) do
    case fetch_version(target) do
      {:ok, md5} ->
        md5

      :error ->
        raise Jido.Error.config_error("target module is not available", %{
                target: target,
                reason: :target_unavailable
              })
    end
  end

  defp fetch_version(target) when is_atom(target) and not is_nil(target) do
    if Code.ensure_loaded?(target) and function_exported?(target, :module_info, 1) do
      {:ok, target.module_info(:md5)}
    else
      :error
    end
  end

  defp fetch_version(_target), do: :error

  defp target_label(:action), do: "Action"
  defp target_label(:flow), do: "Flow"
end
