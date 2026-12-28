defmodule Jido.PlumblineTest do
  # The assessment lends a temporary results directory to its child VM.
  use ExUnit.Case, async: false

  if Code.ensure_loaded?(Plumbline.Plugin) do
    test "a combined assessment can write coverage without overwriting the unit report" do
      Code.require_file("checks/covenant.exs")
      source = Covenant.contracts_dir()
      original = File.read!(Path.join(source, "coverage.json"))

      Jido.MixProject.with_plumbline_results(fn ->
        dir = System.fetch_env!("JIDO_PLUMBLINE_RESULTS")
        copy = Path.join(dir, "contracts")
        command = apply(Jido.Plumbline.CovenantContracts, :command, [])
        assert command.args == ["covenant.check", "--no-run", "--results-dir", dir, "--contracts", copy]
        assert File.read!(Path.join(copy, "README.md")) == File.read!(Path.join(source, "README.md"))
        File.write!(Path.join(copy, "coverage.json"), "combined report")
        assert File.read!(Path.join(source, "coverage.json")) == original
      end)
    end
  end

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
