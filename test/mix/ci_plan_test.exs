Code.require_file("../../.github/ci/plan.exs", __DIR__)

defmodule Jido.CI.PlanTest do
  use ExUnit.Case, async: false

  alias Jido.CI.Plan
  alias Mix.Tasks.Test.Select

  @moduletag :tmp_dir

  setup %{tmp_dir: root} do
    File.cd!(root, fn ->
      git(~w(init --quiet -b main))
      write("lib/widget.ex", "defmodule Widget do\nend\n")
      write("lib/user.ex", "defmodule User do\n  def call, do: Widget.call()\nend\n")
      write("test/user_test.exs", "User.call()\n")
      write("test/widget_test.exs", "Widget.call()\n")
      write("test/a_test.exs", "# test\n")
      write("test/b_test.exs", "@moduletag :property\n")
      write("examples/01_demo/01_one/one.ex", "User.call()\n")
      write("examples/01_demo/01_one/one_test.exs", "@moduletag :integration\n")
      write("docs/a.md", "A")
      commit()
    end)

    :ok
  end

  test "the complete push includes the first commit and tagged tests", %{tmp_dir: root} do
    File.cd!(root, fn ->
      before = head()
      write("test/a_test.exs", "# first")
      commit()
      write("test/b_test.exs", "@moduletag :property\n# second")
      plan = push(before, commit())
      assert plan.mode == "selected"
      assert plan.note =~ "mix test test/a_test.exs"
      assert plan.note =~ "mix test.property test/b_test.exs"
      assert plan.command =~ "mix test.select --ci --run"
      refute plan.command =~ "test.ci"
    end)
  end

  test "a PR uses its merge base and excludes unrelated new main changes", %{tmp_dir: root} do
    File.cd!(root, fn ->
      base = head()
      git(~w(checkout -q -b topic))
      write("test/a_test.exs", "topic")
      topic = commit()
      git(~w(checkout -q main))
      write("mix.exs", "new main")
      main = commit()
      git(~w(merge --quiet --no-ff --no-edit topic))
      payload = %{"pull_request" => %{"base" => %{"sha" => main}, "head" => %{"sha" => topic}}}
      result = Plan.plan("pull_request", payload, head())
      assert result.mode == "selected"
      assert result.note =~ "#{base}..#{topic} testing #{head()}"
      refute result.note =~ "mix.exs"
      assert Plan.plan("pull_request", payload, topic).mode == "correctness"
    end)
  end

  test "transitive consumers and examples run for an implementation change", %{tmp_dir: root} do
    File.cd!(root, fn ->
      base = head()
      write("lib/widget.ex", "defmodule Widget do\n def call, do: :ok\nend\n")
      plan = push(base, commit())
      assert plan.mode == "selected"
      assert plan.note =~ "test/user_test.exs"
      assert plan.note =~ "examples/01_demo/01_one/one_test.exs"
      assert plan.command =~ "mix compile --warnings-as-errors"
    end)
  end

  test "macros, helpers, missing history and dependency changes expand", %{tmp_dir: root} do
    File.cd!(root, fn ->
      assert push(String.duplicate("0", 40), head()).mode == "correctness"
      assert push(String.duplicate("f", 40), head()).mode == "correctness"

      for {file, value} <- [
            {"lib/widget.ex", "defmodule Widget do\n defmacro demo, do: :ok\nend\n"},
            {"test/support/fixture.ex", "# helper"},
            {"mix.lock", "%{}"},
            {"docs/contracts/rule.md", "text"},
            {".github/workflows/ci.yml", "change"},
            {"test/a;false_test.exs", "# no"}
          ] do
        base = head()
        write(file, value)
        assert push(base, commit()).mode == "correctness"
      end

      refute Select.focused?(%{commands: [{"test.ci", []}]})
      refute Select.focused?(%{commands: [{"test.bench", ["test/perf/a_test.exs"]}]})
    end)
  end

  test "a rename includes both paths", %{tmp_dir: root} do
    File.cd!(root, fn ->
      before = head()
      File.rename!("test/a_test.exs", "test/other_test.exs")
      plan = push(before, commit())
      assert plan.mode == "correctness"
      assert plan.note =~ "test/a_test.exs"
      assert plan.note =~ "test/other_test.exs"
    end)
  end

  test "docs check links and reject a missing target", %{tmp_dir: root} do
    File.cd!(root, fn ->
      base = head()
      write("docs/b.md", "[A](a.md)")
      assert push(base, commit()).mode == "docs"
      write("docs/b.md", "[A](missing.md)")
      assert catch_throw(push(base, commit())) == {:broken_link, "docs/b.md", "missing.md"}
    end)
  end

  defp push(before, after_sha),
    do: Plan.plan("push", %{"before" => before, "after" => after_sha, "ref" => "refs/heads/main"}, after_sha)

  defp git(args) do
    {data, 0} =
      System.cmd("git", ~w(-c user.name=Test -c user.email=test@example.invalid -c commit.gpgsign=false) ++ args,
        stderr_to_stdout: true
      )

    String.trim(data)
  end

  defp head, do: git(~w(rev-parse HEAD))

  defp commit do
    git(~w(add .))
    git(~w(commit --quiet -m fixture))
    head()
  end

  defp write(file, body) do
    File.mkdir_p!(Path.dirname(file))
    File.write!(file, body)
  end
end
