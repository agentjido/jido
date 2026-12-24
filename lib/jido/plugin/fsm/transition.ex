defmodule Jido.Plugin.FSM.Transition do
  @moduledoc false

  @type t() :: %__MODULE__{
          name: atom() | nil,
          from: atom() | nil,
          route: atom() | nil,
          to: atom() | nil,
          __spark_metadata__: term()
        }

  defstruct [:name, :from, :route, :to, :__spark_metadata__]
end
