Code.require_file("example.ex", __DIR__)

defmodule Jido.Examples.FieldGuideTest do
  use ExUnit.Case, async: true

  @moduletag :integration
  @moduletag :example

  alias Jido.Examples.FieldGuide
  alias Jido.Persistence

  test "a checkpoint carries the rest of the year into the next assignment" do
    guide = FieldGuide.instantiate!(id: "guide-#{System.unique_integer([:positive])}")
    assert {:ok, first, []} = FieldGuide.finish_assignment(guide, 200)
    assert {:ok, snapshot} = Persistence.snapshot(first)
    assert {:ok, restored} = Persistence.restore(snapshot)
    assert {:error, :invalid_character_change} = FieldGuide.finish_assignment(restored, -1)
    assert {:ok, second, []} = FieldGuide.finish_assignment(restored, 200)
    assert %{version: 3, identity: %{age: 29, age_days: 35}} = second.state.character
    assert guide.state.character.identity.age == 28
  end
end
