defmodule Jido.TestUnitsTest do
  use ExUnit.Case, async: true

  alias Jido.MixProject

  test "every unit file belongs to exactly one local run" do
    fast = MixProject.unit_paths(:fast)
    slow = MixProject.unit_paths(:slow)
    assert Enum.sort(fast ++ slow) == Enum.sort(Path.wildcard("test/**/*_test.exs"))
    assert "test/jido/public_api_test.exs" in fast
    assert "test/jido/cluster/instance_manager_lease_test.exs" in slow
    assert "test/jido/action/inline_host_build_test.exs" in slow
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
