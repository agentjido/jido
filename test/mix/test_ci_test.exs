defmodule Jido.TestCiTest do
  use ExUnit.Case, async: true

  @tag :tmp_dir
  test "test.ci checks only the current unit run and removes its results", %{tmp_dir: dir} do
    File.cp!("mix.exs", Path.join(dir, "mix.exs"))
    child = Path.join(dir, "mix")

    File.write!(child, """
    #!/bin/sh
    set -e
    case "$1" in
      test)
        if test "$2" != test; then exit 0; fi
        test -d "$COVENANT_RESULTS_DIR"
        test ! -e "$COVENANT_RESULTS_DIR/jido.json"
        echo "$COVENANT_RESULTS_DIR" > unit-dir
        if test "$EMIT_RESULTS" = yes; then echo fresh > "$COVENANT_RESULTS_DIR/jido.json"; fi ;;
      covenant.check)
        test "$2" = --no-run && test "$3" = --results-dir || exit 41
        test "$4" = "$(cat unit-dir)"
        test "$(cat "$4/jido.json")" = fresh
        echo verified ;;
      test.contracts) exit 42 ;;
    esac
    """)

    File.chmod!(child, 0o755)
    mix = System.find_executable("mix")

    run = fn emit ->
      System.cmd(mix, ["test.ci"],
        cd: dir,
        env: [{"PATH", dir <> ":" <> System.fetch_env!("PATH")}, {"EMIT_RESULTS", emit}],
        stderr_to_stdout: true
      )
    end

    assert {output, 0} = run.("yes")
    assert output =~ "[covenant.check] verified"
    first = File.read!(Path.join(dir, "unit-dir")) |> String.trim()
    refute File.exists?(first)
    assert {missing, 1} = run.("no")
    assert missing =~ "Missing Covenant results"
    refute missing =~ "[covenant.check] verified"
    second = File.read!(Path.join(dir, "unit-dir")) |> String.trim()
    refute File.exists?(second)
    refute first == second
  end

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

    assert output =~
             ~r/mix test test --seed 0 --formatter ExUnit.CLIFormatter --formatter Covenant.Formatter passed in \d+ ms/

    assert output =~ "[test.authoring] diagnostic without newline\n"
    assert output =~ ~r/mix test.authoring failed with status 37 after \d+ ms/
    refute output =~ "covenant.check"
  end
end
