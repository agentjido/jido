defmodule Jido.CI.Plan do
  @moduledoc """
  Read the Git graph and the checked out tree without loading mix.exs or project code.
  The caller verifies this file and the selector before loading either file.
  """

  alias Mix.Tasks.Test.Select

  @zero String.duplicate("0", 40)
  @safe ~r{\A[a-zA-Z0-9_.][a-zA-Z0-9_./-]*\z}
  @module ~r/^\s*defmodule\s+([A-Z][\w.]*)\s+do\b/m
  @limit 30

  def main do
    event = System.fetch_env!("GITHUB_EVENT_NAME")
    doc = System.fetch_env!("GITHUB_EVENT_PATH") |> File.read!() |> JSON.decode!()
    revision = System.fetch_env!("GITHUB_SHA")
    true = git!(["rev-parse", "HEAD"]) == revision
    plan = plan(event, doc, revision)
    note = String.slice(plan.note, 0, 12_000)

    File.write!(
      System.fetch_env!("GITHUB_OUTPUT"),
      [
        "mode=",
        plan.mode,
        "\n",
        "command=",
        JSON.encode!(plan.command),
        "\n",
        "note=",
        JSON.encode!(note),
        "\n"
      ],
      [:append]
    )
  end

  def plan(event, doc, revision) do
    {base, head} = range(event, doc, revision)
    # No rename detection. Both the old and new paths must be considered.
    paths =
      git!(["diff", "--no-renames", "--name-only", "-z", base, head, "--"], false)
      |> String.split(<<0>>, trim: true)

    range = "#{base}..#{head} testing #{revision}"
    changed = paths |> Enum.take(40) |> Enum.map_join("\n", &inspect/1)

    result =
      cond do
        length(paths) not in 1..@limit ->
          broad("Empty or large change")

        Regex.match?(~r/(?:^|\x00)(?:120000|160000) /, git!(["ls-files", "-s", "-z"], false)) ->
          broad("Link or submodule in the source tree")

        Enum.any?(paths, &(not safe?(&1))) ->
          broad("Deleted, renamed or unsupported path")

        true ->
          impact(paths, base)
      end

    %{result | note: "#{range}\n#{changed}\n#{result.note}"}
  rescue
    _ -> broad("Incomplete diff or uncertain selection for #{revision}")
  end

  defp range("pull_request", %{"pull_request" => pr}, revision) do
    base = sha!(pr["base"]["sha"])
    head = sha!(pr["head"]["sha"])
    true = git!(["show", "-s", "--format=%P", revision]) == "#{base} #{head}"
    {merge_base(base, head), head}
  end

  defp range("push", %{"before" => before, "after" => head, "ref" => "refs/heads/" <> branch}, revision) do
    true = sha!(head) == revision

    if before == @zero and branch != "main" do
      {merge_base("refs/remotes/origin/main", head), head}
    else
      {sha!(before), head}
    end
  end

  defp merge_base(a, b) do
    git!(["merge-base", "--all", a, b]) |> sha!()
  end

  defp sha!(s) do
    true = s != @zero and Regex.match?(~r/\A[0-9a-f]{40}\z/, s)
    s
  end

  defp git!(args, trim \\ true) do
    {data, 0} = System.cmd("git", args, stderr_to_stdout: true)
    if trim, do: String.trim(data), else: data
  end

  defp safe?(p), do: Regex.match?(@safe, p) and File.regular?(p) and ".." not in Path.split(p)

  defp impact(paths, base) do
    cond do
      Enum.all?(paths, &prose?/1) ->
        Enum.each(paths, &check_links!/1)

        %{
          mode: "docs",
          command: "",
          note: "Documentation only. Checked relative links. Build docs with warnings as errors."
        }

      Enum.any?(paths, &shared?/1) ->
        broad("Shared helper, contract, configuration, CI or unknown change")

      true ->
        libraries = Enum.filter(paths, &String.starts_with?(&1, "lib/"))
        callers = consumers(libraries, base)
        files = Enum.uniq(paths ++ callers)
        selected = Select.select(files)

        if Select.focused?(selected) and length(files) <= @limit do
          note = if callers == [], do: "", else: "Transitive library consumers included.\n"
          tests = Enum.map_join(selected.commands, "\n", fn {task, args} -> Enum.join(["mix", task | args], " ") end)
          reasons = Enum.map_join(selected.reasons, "\n", fn {file, reason} -> "#{file} - #{reason}" end)
          args = Enum.join(files, " ")
          command = "mix format --check-formatted\nmix compile --warnings-as-errors\nmix test.select --ci --run #{args}"
          %{mode: "selected", command: command, note: note <> tests <> "\n" <> reasons}
        else
          broad("Missing mapping, special suite or widely used module")
        end
    end
  end

  defp prose?(path) do
    (path == "README.md" or String.starts_with?(path, ["guides/", "docs/"])) and
      String.ends_with?(path, ".md") and
      not Regex.match?(~r{contract|covenant|example|decision|/adr/}i, path) and
      not Regex.match?(~r/iex>|\x60{3}(?:elixir|exs|erlang|livebook)|^---\s*$/m, File.read!(path))
  end

  defp check_links!(path) do
    for [_, target] <- Regex.scan(~r/\]\(([^)\s]+)(?:\s+"[^"]*")?\)/, File.read!(path)),
        not String.starts_with?(target, ["https://", "http://", "mailto:", "#"]) do
      relative = String.split(target, ["?", "#"], parts: 2) |> hd() |> URI.decode()
      resolved = Path.expand(relative, Path.dirname(path))

      if not (String.starts_with?(resolved, File.cwd!() <> "/") and File.exists?(resolved)) do
        throw({:broken_link, path, target})
      end
    end
  end

  defp shared?(path) do
    cond do
      String.starts_with?(path, ["test/support/", "test/external/", "test/perf/", "examples/support/"]) ->
        true

      String.contains?(path, ["/support/", "/fixtures/"]) ->
        true

      String.starts_with?(path, "lib/") ->
        not String.ends_with?(path, ".ex")

      String.starts_with?(path, "test/") and String.ends_with?(path, "_test.exs") ->
        Regex.match?(~r/:(?:offline_proof|scxml_conformance|bench|throughput)\b/, File.read!(path))

      String.starts_with?(path, "examples/") ->
        not String.ends_with?(path, [".ex", ".exs", ".md"])

      true ->
        true
    end
  end

  defp consumers([], _), do: []

  defp consumers(paths, base) do
    sources = Map.new(Path.wildcard("lib/**/*.ex"), fn path -> {path, File.read!(path)} end)

    for path <- paths do
      old = git!(["show", "#{base}:#{path}"])
      current = Map.fetch!(sources, path)
      true = modules(old) == modules(current)
      false = macro?(old)
    end

    closure(paths, paths, sources) -- paths
  end

  defp closure([], seen, _), do: seen

  defp closure(frontier, seen, sources) do
    true = length(seen) <= @limit

    names =
      Enum.flat_map(frontier, fn f ->
        true = safe?(f)
        source = Map.fetch!(sources, f)
        false = macro?(source)
        [_ | _] = modules(source)
      end)

    # Prefer excess coverage for aliases and grouped imports. Generic names
    # can exceed the limit. In that case the correctness matrix takes over.
    suffixes = names |> Enum.map(&(String.split(&1, ".") |> List.last())) |> Enum.map_join("|", &Regex.escape/1)
    mentions = Regex.compile!("\\b(?:#{suffixes})\\b")
    next = for {path, source} <- sources, path not in seen, Regex.match?(mentions, source), do: path
    closure(next, seen ++ Enum.sort(next), sources)
  end

  defp modules(source), do: Regex.scan(@module, source, capture: :all_but_first) |> List.flatten()

  defp macro?(source),
    do:
      Regex.match?(
        ~r/\b(?:defmacro|defmacrop|defprotocol|defimpl|quote|__using__|defdelegate|defcallback)\b|@callback/,
        source
      )

  defp broad(reason),
    do: %{mode: "correctness", command: "", note: reason <> ". Run all correctness checks without benchmarks."}
end
