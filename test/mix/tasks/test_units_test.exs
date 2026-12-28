defmodule Jido.TestUnitsTest do
  use ExUnit.Case, async: true

  alias Covenant.Contract
  alias Jido.MixProject

  test "the default run leaves slow and opt-in files to their own suites" do
    fast = MixProject.unit_paths(:fast)
    slow = MixProject.unit_paths(:slow)
    opt_in = MixProject.unit_paths(:opt_in)
    assert Enum.sort(fast ++ slow ++ opt_in) == Enum.sort(Path.wildcard("test/**/*_test.exs"))
    assert "test/jido/public_api_test.exs" in fast
    assert "test/plumbline/api_test.exs" in fast
    assert "test/jido/instance/cluster_peer_test.exs" in opt_in
    assert "test/property/report_test.exs" in opt_in
    assert "test/jido/cluster/instance_manager_lease_test.exs" in slow
    assert "test/jido/action/inline_host_build_test.exs" in slow
  end

  @tag :tmp_dir
  test "fast runs preserve every component and obligation, including retired IDs and source lines", %{tmp_dir: dir} do
    source = Contract.load!("test/contracts")
    MixProject.write_unit_contracts(source, dir)
    fast = Contract.load!(dir)

    obligations = fn contract ->
      for obligation <- Contract.obligations(contract), do: Map.delete(obligation, :file)
    end

    assert Contract.component_ids(fast) == Contract.component_ids(source)
    assert obligations.(fast) == obligations.(source)
  end

  test "only unfiltered local runs use the fast default" do
    assert MixProject.local_unit_run?([])
    assert MixProject.local_unit_run?(~w(--seed 0 --warnings-as-errors --formatter ExUnit.CLIFormatter))

    for args <- [
          ["test"],
          ["test/jido/cluster/instance_manager_lease_test.exs:141"],
          ["test/missing_test.exs"],
          ~w(--cover),
          ~w(--failed),
          ~w(--stale),
          ~w(--only contract),
          ~w(--include offline_proof),
          ~w(--exclude skip)
        ] do
      refute MixProject.local_unit_run?(args), inspect(args)
    end
  end
end
