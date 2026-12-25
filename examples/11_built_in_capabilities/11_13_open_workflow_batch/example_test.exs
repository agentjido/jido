Code.require_file("example.ex", __DIR__)

defmodule Jido.Examples.OpenWorkflow.BatchTest do
  use ExUnit.Case, async: true

  alias Jido.Action.Output
  alias Jido.Examples.OpenWorkflow.Batch

  @moduletag :integration
  @moduletag :example

  test "a native Reduce folds the records in order and returns a list" do
    assert {:ok, %Jido.Flow{components: components}} = Batch.compile()
    assert %{kind: :reduce} = components["/do/0/review/$reduce"]

    assert {:ok, %Output{kind: :raw, value: reviewed}} =
             Batch.run([%{"id" => "one"}, %{"id" => "two"}])

    assert reviewed == [%{"id" => "one", "position" => 0}, %{"id" => "two", "position" => 1}]
    assert {:ok, %Output{kind: :raw, value: []}} = Batch.run([])
  end

  test "a collection beyond the supported bound faults before the first iteration" do
    assert {:error, %{details: %{ows_reason: :for_collection_limit}}} =
             Batch.run(List.duplicate(%{"id" => "one"}, 65))
  end
end
