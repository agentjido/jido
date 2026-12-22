defmodule Jido.Examples.Queue.CheckLimit do
  alias Jido.Joi

  use Jido.Action,
    name: "check_queue_limit",
    schema: Joi.object(%{maximum: Joi.integer() |> Joi.min(1)}),
    output_schema: Jido.Regulator.check_schema()

  @impl true
  def run(%{maximum: maximum}, %{queue: queue}) do
    case Agent.get(queue, & &1) do
      n when is_integer(n) and n > 0 ->
        {:ok, %{compliant: n <= maximum, evidence: %{actual: n}}}

      _ ->
        {:error, :unavailable}
    end
  end
end

defmodule Jido.Examples.Queue.SetLimit do
  alias Jido.Joi

  use Jido.Action,
    name: "set_queue_limit",
    schema: Joi.object(%{maximum: Joi.integer() |> Joi.min(1)})

  @impl true
  def run(%{maximum: maximum}, %{queue: queue, regulator: %{evidence: %{actual: observed}}}) do
    Agent.get_and_update(queue, fn
      ^observed -> {{:ok, %{}}, maximum}
      current -> {{:error, :conflict}, current}
    end)
  end
end

defmodule Jido.Examples.Queue.Controls do
  use Jido.Regulator
  alias Jido.Examples.Queue

  every 100
  mode :enforce

  control :concurrency do
    check Queue.CheckLimit
    fix Queue.SetLimit
    params maximum: 8
  end
end

defmodule Jido.Examples.Queue.Watcher do
  use Jido.Agent, name: "queue_watcher", plugins: [Jido.Plugin.Regulator]
  regulate Jido.Examples.Queue.Controls
end
