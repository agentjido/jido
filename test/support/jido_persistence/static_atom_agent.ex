defmodule Jido.Test.Persistence.StaticAtomAgent do
  @moduledoc false

  use Jido.Agent, name: "persistence_static_atom_probe"

  state do
    schema Zoi.object(%{jido_static_persistence_probe: Zoi.integer() |> Zoi.default(0)}, unrecognized_keys: :preserve)
  end
end
