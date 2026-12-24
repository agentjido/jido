defmodule Jido.Plugin.Bus.Manager.Server do
  @moduledoc false
  @behaviour Jido.Plugin

  alias Jido.Plugin.Init
  alias Jido.Signal.Bus

  @spec child_spec(Init.t()) :: Supervisor.child_spec()
  def child_spec(%Init{} = init) do
    init.options
    |> Keyword.put_new(:name, init.agent_id)
    |> Keyword.put_new(:jido, init.jido)
    |> Bus.child_spec()
    |> Map.put(:id, init.module)
  end
end
