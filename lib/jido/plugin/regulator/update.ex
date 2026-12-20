defmodule Jido.Plugin.Regulator.Update do
  @moduledoc false
  use Jido.Agent.Directive
  defstruct [:completed]
end

defmodule Jido.Plugin.Regulator.Command do
  @moduledoc false
  alias Jido.Plugin.Regulator
  use Jido.Action, name: "regulator_command", schema: Jido.Joi.object(%{}, unrecognized_keys: :error)

  @impl true
  def run(_params, %{plugin_inputs: inputs}) do
    {:ok, %{}, [%Regulator.Update{completed: get_in(inputs, [Regulator, Access.key(:runtime)])}]}
  end
end
