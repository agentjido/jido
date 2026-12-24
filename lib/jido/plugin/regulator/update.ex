defmodule Jido.Plugin.Regulator.Update do
  @moduledoc false
  use Jido.Agent.Directive

  @typedoc "Control results completed after the previous tick, or `nil`."
  @type t() :: %__MODULE__{completed: map() | nil}

  defstruct [:completed]
end

defmodule Jido.Plugin.Regulator.Command do
  @moduledoc false
  alias Jido.Plugin.Regulator
  use Jido.Action, name: "regulator_command", schema: Jido.Joi.object(%{}, unrecognized_keys: :error)

  @impl true
  def run(_params, %{plugin_inputs: inputs}) do
    case get_in(inputs, [Regulator, Access.key(:runtime)]) do
      :skip -> {:ok, %{}}
      completed -> {:ok, %{}, [%Regulator.Update{completed: completed}]}
    end
  end
end
