defmodule Jido.TestCiTest do
  use ExUnit.Case, async: true

  @tag :tmp_dir
  test "test.ci names and times each step and stops at the first failure", %{tmp_dir: dir} do
    File.cp!("mix.exs", Path.join(dir, "mix.exs"))
    mix = System.find_executable("mix")
    child = Path.join(dir, "mix")

    File.write!(child, """
    #!/bin/sh
    case "$1" in
      test) printf 'progress\\nResult: 1 passed\\n' ;;
      test.authoring) printf 'diagnostic without newline' >&2; exit 37 ;;
    esac
    """)

    File.chmod!(child, 0o755)

    assert {output, 1} =
             System.cmd(mix, ["test.ci"],
               cd: dir,
               env: [{"PATH", dir <> ":" <> System.fetch_env!("PATH")}],
               stderr_to_stdout: true
             )

    assert output =~ "[test] progress\nResult: 1 passed\n"
    assert output =~ ~r/mix test --seed 0 passed in \d+ ms/
    assert output =~ "[test.authoring] diagnostic without newline\n"
    assert output =~ ~r/mix test.authoring failed with status 37 after \d+ ms/
    refute output =~ "test.contracts"
  end
end
