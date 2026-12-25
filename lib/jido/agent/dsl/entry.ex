defmodule Jido.Agent.DSL.Entry do
  @moduledoc false

  # Spark fills one entry per route, member, or connection. `:any` options
  # stay unvalidated until the Agent definition is normalized.
  @type t() :: %__MODULE__{
          path: String.t() | nil,
          handler: term(),
          state: term(),
          reply: term(),
          as: atom() | nil,
          name: atom() | nil,
          provider: module() | nil,
          config: term(),
          definition: term(),
          from: term(),
          to: term(),
          __spark_metadata__: term(),
          defaults: term(),
          count: term(),
          initial_state: term(),
          delivery: atom()
        }

  defstruct [
    :path,
    :handler,
    :state,
    :reply,
    :as,
    :name,
    :provider,
    :config,
    :definition,
    :from,
    :to,
    :__spark_metadata__,
    defaults: %{},
    count: 1,
    initial_state: %{},
    delivery: :single
  ]
end
