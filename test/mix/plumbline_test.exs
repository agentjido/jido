defmodule Jido.PlumblineTest do
  # The assessment lends a temporary results directory to its child VM.
  use ExUnit.Case, async: false

  test "a second assessment cannot read results from a failed run" do
    previous = System.get_env("JIDO_PLUMBLINE_RESULTS")

    assert_raise RuntimeError, "failed test", fn ->
      Jido.MixProject.with_plumbline_results(fn ->
        dir = System.fetch_env!("JIDO_PLUMBLINE_RESULTS")
        assert File.ls!(dir) == []
        File.write!(Path.join(dir, "jido.json"), "old")
        send(self(), {:failed, dir})
        raise "failed test"
      end)
    end

    assert_received {:failed, failed}
    refute File.exists?(failed)
    assert System.get_env("JIDO_PLUMBLINE_RESULTS") == previous

    dir =
      Jido.MixProject.with_plumbline_results(fn ->
        dir = System.fetch_env!("JIDO_PLUMBLINE_RESULTS")
        assert dir != failed
        assert File.ls!(dir) == []
        dir
      end)

    refute File.exists?(dir)
    assert System.get_env("JIDO_PLUMBLINE_RESULTS") == previous
  end
end
