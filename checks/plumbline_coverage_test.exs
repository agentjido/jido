# Run separately from the suite whose evidence this verifies.
Code.require_file("plumbline_coverage.exs", __DIR__)
ExUnit.start()

defmodule Jido.CI.CoverageTest do
  use ExUnit.Case

  alias Plumbline.Plugins.Mix.Test.{Coverage, Events}

  @moduletag :tmp_dir

  test "overlapping hits count once and a missed line stays in the denominator", %{tmp_dir: dir} do
    File.cd!(dir, fn ->
      write_part(1, [1, 0, 0, 1])
      write_part(2, [0, 1, 0, 1])
      output = combine()
      assert {75.0, %{covered: 3, total: 4}} = Coverage.reading(output)
      assert {:ok, [_, _]} = Events.read(output)
    end)
  end

  test "missing, mismatched and duplicate evidence cannot pass", %{tmp_dir: dir} do
    File.cd!(dir, fn ->
      write_part(1, [1, 0])
      assert_raise File.Error, &combine/0
      write_part(2, [1])
      assert_raise Mix.Error, &combine/0
      write_part(2, [1, 1], 1)
      assert {:error, _} = Events.read(combine())
      File.cp!("tmp/evidence/plumbline-1/events.json", "tmp/evidence/plumbline-2/events.json")
      assert_raise MatchError, &combine/0
    end)
  end

  defp write_part(index, hits, identity \\ nil) do
    dir = "tmp/evidence/plumbline-#{index}"
    File.mkdir_p!(dir)
    row = %{module: "Sample", name: "case", line: identity || index, file: "test.exs", tags: %{}, outcome: "passed"}
    File.write!("#{dir}/events.json", JSON.encode!([to_string(index), "2", ["test"], [row]]))
    lines = Enum.with_index(hits, fn hit, index -> ["Elixir.Jido", index + 1, hit] end)
    File.write!("#{dir}/lines.json", JSON.encode!(lines))
  end

  defp combine do
    args = ["run", "--no-start", "-e", "Plumbline.Plugins.Mix.Test.Coverage.run()", "--", "test"]
    {output, 0} = Jido.CI.Coverage.combined("mix", args, [], "2")
    output
  end
end
