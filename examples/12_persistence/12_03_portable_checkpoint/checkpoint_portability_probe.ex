defmodule Jido.Examples.Persistence.PortableCheckpoint do
  @moduledoc "An Agent whose persisted payload must contain portable values only."

  use Jido.Agent, name: "examples_portable_checkpoint"

  state do
    schema Zoi.object(%{payload: Zoi.map(unrecognized_keys: :preserve) |> Zoi.default(%{})},
             unrecognized_keys: :preserve
           )
  end
end
