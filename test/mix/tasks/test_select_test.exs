defmodule Mix.Tasks.Test.SelectTest do
  # The empty-selection test changes the working directory.
  use ExUnit.Case, async: false

  alias Mix.Tasks.Test.Select

  @moduletag :tmp_dir

  setup %{tmp_dir: root} do
    write(root, "lib/jido/widget.ex", "defmodule Jido.Widget do\nend\n")
    write(root, "lib/jido/orphan.ex", "defmodule Jido.Orphan do\nend\n")
    write(root, "lib/jido/widget/dsl.ex", "defmodule Jido.Widget.DSL do\n  defmacro __using__(_), do: nil\nend\n")
    write(root, "test/jido/widget/dsl_test.exs", "Jido.Widget.DSL.check()\n")
    write(root, "test/jido/widget_test.exs", "defmodule WidgetTest do\nend\n")
    write(root, "test/jido/caller_test.exs", "Jido.Widget.build()\n@tag :peer\n")
    write(root, "test/jido/grouped_test.exs", "alias Jido.{Signal, Widget}\n")
    write(root, "test/jido/prefix_test.exs", "Jido.WidgetFactory.build()\nJido.Widget.Part.build()\n")
    write(root, "test/authoring/widget_test.exs", "@moduletag :authoring\nJido.Widget.build()\n")
    write(root, "test/external/widget_test.exs", "@moduletag :service\nJido.Widget.build()\n")
    write(root, "test/support/fixture.ex", "defmodule Fixture do\nend\n")
    write(root, "test/support/peer_case.ex", "defmodule PeerCase do\n  using do\n    @moduletag :peer\n  end\nend\n")
    write(root, "test/jido/widget_peer_test.exs", "use PeerCase\nJido.Widget.build()\n")
    write(root, "examples/01_a/01_01_uses/uses.ex", "Jido.Widget.build()\n")
    write(root, "examples/01_a/01_01_uses/uses_test.exs", "@moduletag :integration\n")
    write(root, "examples/01_a/01_02_other/other_test.exs", "@moduletag :integration\n")
    write(root, "examples/support/lesson_links_test.exs", "@moduletag :integration\n")
    write(root, "examples/support/shared.ex", "defmodule Shared do\nend\n")
    :ok
  end

  test "an implementation change selects its mirror, callers and examples, but not prefixes", %{tmp_dir: root} do
    assert %{commands: commands, reasons: [{_, reason}]} = Select.select(["lib/jido/widget.ex"], root: root)

    assert commands == [
             {"test", ["test/jido/widget_test.exs", "test/jido/caller_test.exs", "test/jido/grouped_test.exs"]},
             {"test.authoring", ["test/authoring/widget_test.exs"]},
             {"test.peer", ["test/jido/caller_test.exs", "test/jido/widget_peer_test.exs"]},
             {"test.examples", ["examples/01_a/01_01_uses/uses_test.exs"]}
           ]

    assert reason =~ "implementation"
  end

  test "compile-time code adds the full suites after the tests that name it", %{tmp_dir: root} do
    assert Select.select(["lib/jido/widget/dsl.ex"], root: root).commands ==
             [{"test", ["test/jido/widget/dsl_test.exs"]}, {"test", ["test"]}, {"test.examples.all", []}]
  end

  test "test edits and named failures use the alias that includes their tags", %{tmp_dir: root} do
    assert Select.select(["test/authoring/widget_test.exs", "test/jido/caller_test.exs:3"], root: root).commands ==
             [
               {"test.authoring", ["test/authoring/widget_test.exs"]},
               {"test", ["test/jido/caller_test.exs:3"]},
               {"test.peer", ["test/jido/caller_test.exs:3"]}
             ]
  end

  test "a tag in fixture text does not exclude the edited test", %{tmp_dir: root} do
    path = "test/jido/fixture_text_test.exs"
    write(root, path, ~S|write("example_test.exs", "@moduletag :integration")|)

    selection = Select.select([path], root: root)
    assert selection.commands == [{"test", [path]}]
    assert Select.focused?(selection)
  end

  test "an example change selects its colocated test", %{tmp_dir: root} do
    assert Select.select(["examples/01_a/01_01_uses/uses.ex"], root: root).commands ==
             [{"test.examples", ["examples/01_a/01_01_uses"]}]
  end

  test "shared support selects the whole suite it supports after narrower runs", %{tmp_dir: root} do
    assert Select.select(["test/support/fixture.ex", "test/jido/caller_test.exs"], root: root).commands ==
             [{"test", ["test/jido/caller_test.exs"]}, {"test.peer", ["test/jido/caller_test.exs"]}, {"test", ["test"]}]

    assert Select.select(["examples/support/shared.ex", "examples/01_a/01_01_uses/uses.ex"], root: root).commands ==
             [{"test.examples", ["examples/01_a/01_01_uses"]}, {"test.examples.all", []}]
  end

  test "unknown, deleted and unreferenced paths fall back to full suites", %{tmp_dir: root} do
    for path <- ["README.md", "lib/jido/deleted.ex", "test/jido/deleted_test.exs", "test/external/widget_test.exs"] do
      assert Select.select([path], root: root).commands == [{"test.ci", []}], path
    end

    assert Select.select(["lib/jido/orphan.ex"], root: root).commands == [{"test", ["test"]}]

    assert Select.select(["examples/01_a/01_09_deleted/gone.ex"], root: root).commands ==
             [{"test.examples", ["examples/01_a", "examples/support/lesson_links_test.exs"]}]
  end

  test "narrow selections run before full suites", %{tmp_dir: root} do
    assert Select.select(["README.md", "test/jido/caller_test.exs"], root: root).commands ==
             [{"test", ["test/jido/caller_test.exs"]}, {"test.peer", ["test/jido/caller_test.exs"]}, {"test.ci", []}]
  end

  test "count_tests counts only tests that ran" do
    assert Select.count_tests("Result: 0 tests, 1 excluded\n") == 0
    assert Select.count_tests("Result: 10 passed\n") == 10
    assert Select.count_tests("Result: 6/8 passed\nFailed: 2 tests\n") == 8
    assert Select.count_tests("Result: 38 passed (3 properties, 35 tests), 1 skipped, 15 excluded\n") == 38
    assert Select.count_tests("1 property, 10 tests, 2 failures\n") == 11
    assert Select.count_tests("0 tests, 0 failures, 4 excluded\n") == 0
    assert Select.count_tests("compiled 3 files\n") == 0
  end

  test "a dry run says that nothing ran, and an empty selection fails", %{tmp_dir: root} do
    Mix.shell(Mix.Shell.Process)
    on_exit(fn -> Mix.shell(Mix.Shell.IO) end)

    Select.run(["test/jido/id_test.exs"])
    assert_received {:mix_shell, :info, [selection]}
    assert selection =~ "1. mix test test/jido/id_test.exs"
    assert selection =~ "Full verification before merge: mix test.ci"
    assert_received {:mix_shell, :info, ["DRY RUN: no tests ran." <> _]}

    git = &System.cmd("git", &1, cd: root, stderr_to_stdout: true)
    {_, 0} = git.(["init", "--quiet"])
    {_, 0} = git.(["add", "."])

    {_, 0} =
      git.([
        "-c",
        "user.name=t",
        "-c",
        "user.email=t@example.com",
        "-c",
        "commit.gpgsign=false",
        "commit",
        "--quiet",
        "-m",
        "fixture"
      ])

    File.cd!(root, fn ->
      assert_raise Mix.Error, ~r/nothing was selected or run/, fn -> Select.run(["--base", "HEAD"]) end
    end)
  end

  defp write(root, path, content) do
    path = Path.join(root, path)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, content)
  end
end
