defmodule Jido.Test.Host do
  @moduledoc false

  def start do
    {:ok, supervisor} =
      Supervisor.start_link([Jido.Persistence.ETS, Jido.Telemetry.AI], strategy: :one_for_one, name: __MODULE__)

    Process.unlink(supervisor)
    :ok
  end
end
