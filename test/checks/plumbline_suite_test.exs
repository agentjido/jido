Code.require_file("../../checks/plumbline_suite.exs", __DIR__)

defmodule Jido.Plumbline.SuiteTest do
  use ExUnit.Case, async: true

  alias Jido.Plumbline.Suite

  test "combines complete partitions of one run" do
    records = [record(2, [row("b_test.exs", "test b", "failed")], 2), record(1, [row("a_test.exs", "test a")])]

    assert %{cases: [a, b], exit_code: 2} = Suite.combine!(records, 2)
    assert {a["file"], b["file"], b["outcome"]} == {"a_test.exs", "b_test.exs", "failed"}

    assert "PLUMBLINE_EXUNIT " <> json = Suite.events([a, b])
    assert %{"total" => 2, "cases" => [^a, ^b]} = JSON.decode!(json)
  end

  test "a missing, extra or foreign partition prevents a result" do
    one = record(1, [row("a_test.exs", "test a")])
    two = record(2, [row("b_test.exs", "test b")])

    for records <- [[one], [one, one], [one, %{two | "partitions" => 3}], [one, record(3, [])]] do
      assert_raise RuntimeError, ~r/Expected partitions 1..2 of 2/, fn -> Suite.combine!(records, 2) end
    end

    for key <- ~w(revision otp elixir command beams) do
      assert_raise RuntimeError, ~r/differ in #{key}/, fn ->
        Suite.combine!([one, Map.put(two, key, "other")], 2)
      end
    end
  end

  test "a test that ran twice or an incomplete record prevents a result" do
    a = row("a_test.exs", "test a")

    assert_raise RuntimeError, ~r/more than one partition: a_test.exs/, fn ->
      Suite.combine!([record(1, [a]), record(2, [a])], 2)
    end

    # A partition that crashed before ExUnit finished prints no record, or a short one.
    partial = put_in(record(2, [a])["output"], "PLUMBLINE_EXUNIT " <> JSON.encode!(%{total: 2, cases: [a]}))

    for broken <- [%{record(2, []) | "output" => "** (CompileError)"}, partial, Map.delete(record(2, []), "exit_code")] do
      assert_raise RuntimeError, ~r/Partition 2 has no/, fn -> Suite.combine!([record(1, []), broken], 2) end
    end
  end

  defp record(index, cases, code \\ 0) do
    %{
      "partition" => index,
      "partitions" => 2,
      "revision" => "abc",
      "otp" => "29.2.1",
      "elixir" => "1.20.5",
      "command" => ["run"],
      "beams" => "digest",
      "exit_code" => code,
      "output" => "tests\nPLUMBLINE_EXUNIT " <> JSON.encode!(%{total: length(cases), cases: cases}) <> "\n"
    }
  end

  defp row(file, name, outcome \\ "passed"),
    do: %{"module" => "M", "name" => name, "file" => file, "line" => 1, "tags" => %{}, "outcome" => outcome}
end
