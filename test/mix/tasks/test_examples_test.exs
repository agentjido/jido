defmodule Jido.TestExamplesTest do
  use ExUnit.Case, async: true

  test "fast and slow examples partition the full inventory without duplication" do
    fast = Jido.MixProject.example_paths(:fast)
    slow = Jido.MixProject.example_paths(:slow)
    assert Enum.sort(fast ++ slow) == Enum.sort(Path.wildcard("examples/**/*_test.exs"))
    assert "examples/support/lesson_links_test.exs" in fast
    assert Enum.any?(fast, &String.starts_with?(&1, "examples/20_context_and_memory_flows/20_04_"))
    assert "examples/20_context_and_memory_flows/20_05_long_running_agent/long_running_test.exs" in slow
    assert "examples/26_distributed_agents/26_09_distributed_waterpark/example_test.exs" in slow
    assert Path.wildcard("examples/26_distributed_agents/**/*_test.exs") -- slow == []
  end
end
