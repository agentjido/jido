defmodule Mix.Tasks.Test.Select do
  @moduledoc """
  Selects the tests and examples affected by changed paths or a named failure.

      mix test.select lib/jido/id.ex test/jido/expr_test.exs
      mix test.select test/jido/id_test.exs:42
      mix test.select --base origin/main
      mix test.select --run lib/jido/id.ex

  Without paths, the task reads the files changed since the merge base with
  `BASE` and untracked files. `BASE` defaults to `origin/main`.

  The task prints each selected command, the reason for each path and the
  command for full verification. By default it runs nothing and says so.
  `--run` runs the selection in order with `--max-failures 1`, stops at the
  first failure and fails when a selected command reports no tests.
  CI uses `--ci` for a reviewed narrow selection. It refuses to start a
  benchmark or a full run from that selection. The workflow handles expansion.

  Paths without a clear mapping select the full relevant suite. Shared test
  support selects `mix test test`, shared example support selects
  `mix test.examples.all`, and unknown, deleted or configuration paths select
  `mix test.ci`.
  """

  use Mix.Task

  @shortdoc "Select affected tests and examples for changed paths"

  @switches [base: :string, run: :boolean, ci: :boolean]
  @full_verification "mix test.ci"
  @broad_limit 30

  # Moduletag to the alias CI uses for it. The default `mix test` excludes
  # these tags, so a plain `mix test path` would run nothing.
  @tag_aliases %{
    "authoring" => "test.authoring",
    "property" => "test.property",
    "fuzz" => "test.fuzz",
    "load" => "test.load",
    "bench" => "test.bench",
    "peer" => "test.peer"
  }
  @external_tags ["live", "service"]

  @impl Mix.Task
  @spec run([String.t()]) :: :ok
  def run(argv) do
    {opts, args, invalid} = OptionParser.parse(argv, strict: @switches)

    if invalid != [] do
      Mix.raise("invalid options for mix test.select: #{inspect(invalid)}")
    end

    inputs = if args == [], do: changed_paths(opts[:base] || "origin/main"), else: args

    if inputs == [] do
      Mix.raise("No changed paths found, so nothing was selected or run. Run #{@full_verification}.")
    end

    selection = select(inputs)

    if opts[:ci] && !focused?(selection) do
      Mix.raise("The selected checks changed. Run the correctness matrix.")
    end

    Mix.shell().info(format(selection))

    if opts[:run] do
      run_selection!(selection)
    else
      Mix.shell().info("DRY RUN: no tests ran. Add --run to run the selection.")
    end
  end

  @doc false
  def focused?(%{commands: commands}) do
    commands != [] and
      Enum.all?(commands, fn {task, paths} ->
        paths not in [[], ["test"]] and task not in ["test.ci", "test.bench"] and
          Enum.all?(paths, &Regex.match?(~r{\A(?:test|examples)/[a-zA-Z0-9_./-]+\z}, &1))
      end)
  end

  @doc """
  Returns the selection for changed paths or `path:line` failures.

  The result has `:commands`, an ordered list of `{task, args}`, and
  `:reasons`, one `{input, reason}` per input. `:root` sets the project root.
  """
  @spec select([String.t()], keyword()) :: %{
          commands: [{String.t(), [String.t()]}],
          reasons: [{String.t(), String.t()}]
        }
  def select(inputs, opts \\ []) do
    root = Keyword.get(opts, :root, File.cwd!())
    ctx = %{root: root, tests: test_index(root), cases: case_tags(root)}

    {picks, reasons} =
      inputs
      |> Enum.uniq()
      |> Enum.map(fn input ->
        {picks, reason} = classify(Path.relative_to(input, root), ctx)
        {picks, {input, reason}}
      end)
      |> Enum.unzip()

    %{commands: picks |> List.flatten() |> merge(), reasons: reasons}
  end

  defp classify(input, %{root: root} = ctx) do
    {path, line} = split_line(input)
    exists? = File.regular?(Path.join(root, path))

    cond do
      line != nil and exists? and String.ends_with?(path, "_test.exs") ->
        {pick(ctx, path <> ":" <> line, path), "named failure"}

      not exists? and not File.dir?(Path.join(root, path)) ->
        deleted_or_missing(path, root)

      true ->
        classify_existing(path, ctx)
    end
  end

  defp split_line(input) do
    case Regex.run(~r/\A(.+):(\d+)\z/, input) do
      [_all, path, line] -> {path, line}
      nil -> {input, nil}
    end
  end

  defp classify_existing("examples/" <> rest, %{root: root}) do
    case Path.split(rest) do
      ["support" | _] ->
        {[{"test.examples.all", []}], "shared example support; full example suite"}

      [section, "support" | _] ->
        {[{"test.examples", ["examples/" <> section]}], "section support; section examples"}

      [section, lesson | _] ->
        if File.dir?(Path.join([root, "examples", section, lesson])) do
          {[{"test.examples", ["examples/#{section}/#{lesson}"]}], "example; colocated example test"}
        else
          {[{"test.examples", ["examples/" <> section]}, lesson_links()],
           "section file; section examples and lesson links"}
        end

      _index_file ->
        {[lesson_links()], "example index; lesson links"}
    end
  end

  defp classify_existing("test/support/" <> _rest, _ctx),
    do: {[{"test", ["test"]}], "shared test support; full unit suite"}

  defp classify_existing("test/test_helper.exs", _ctx),
    do: {[{"test", ["test"]}], "test helper; full unit suite"}

  defp classify_existing("test/" <> _rest = path, ctx) do
    case String.ends_with?(path, "_test.exs") and pick(ctx, path, path) do
      false -> unmapped()
      [] -> {[{"test.ci", []}], "external service test; full CI test suite, then its opt-in suite"}
      picks -> {picks, "test edit"}
    end
  end

  defp classify_existing("lib/" <> _rest = path, %{root: root} = ctx) do
    source = File.read!(Path.join(root, path))
    modules = defined_modules(source)
    hits = Enum.filter(ctx.tests, fn {_file, source} -> Enum.any?(modules, &names_module?(source, &1)) end)
    mirror = mirror_test(path)

    files =
      Enum.uniq(if(File.regular?(Path.join(root, mirror)), do: [mirror], else: []) ++ Enum.map(hits, &elem(&1, 0)))

    picks = Enum.flat_map(files, &pick(ctx, &1, &1))

    cond do
      modules == [] ->
        {[{"test", ["test"]}], "implementation without a named module; full unit suite"}

      picks == [] ->
        {[{"test", ["test"]}], "no test names #{hd(modules)}; full unit suite"}

      length(files) > @broad_limit ->
        {[{"test", ["test"]}, {"test.examples.all", []}],
         "#{length(files)} tests name #{hd(modules)}; full unit and example suites"}

      # Macros and quoted code expand into callers that never name the module.
      Regex.match?(~r/^\s*(?:defmacro|quote\b)/m, source) ->
        {picks ++ [{"test", ["test"]}, {"test.examples.all", []}],
         "compile-time code; #{length(files)} test file(s) name #{hd(modules)}, then full unit and example suites"}

      true ->
        {picks, "implementation; #{length(files)} test file(s) name #{Enum.join(modules, ", ")}"}
    end
  end

  defp classify_existing(_path, _ctx), do: unmapped()

  defp deleted_or_missing("examples/" <> rest, root) do
    section = rest |> Path.split() |> hd()

    if section != "support" and File.dir?(Path.join([root, "examples", section])) do
      {[{"test.examples", ["examples/" <> section]}, lesson_links()],
       "deleted example file; section examples and lesson links"}
    else
      {[{"test.examples.all", []}], "deleted example path; full example suite"}
    end
  end

  defp deleted_or_missing(_path, _root), do: {[{"test.ci", []}], "deleted or unknown path; full CI test suite"}

  defp unmapped, do: {[{"test.ci", []}], "no test mapping; full CI test suite"}

  defp lesson_links, do: {"test.examples", ["examples/support/lesson_links_test.exs"]}

  defp mirror_test("lib/" <> rest), do: "test/" <> Path.rootname(rest) <> "_test.exs"

  # Maps one test file, or `file:line`, to the aliases that include its tags.
  # A per-test tag adds that alias, since `mix test` alone skips the test.
  # Returns [] for an external service test, which only an opt-in suite runs.
  defp pick(ctx, arg, file) do
    source = File.read!(Path.join(ctx.root, file))
    used = captures(~r/^\s*use\s+([A-Z][\w.]*)/m, source)
    module_tags = captures(~r/^\s*@moduletag\s+:(\w+)/m, source) ++ Enum.flat_map(used, &Map.get(ctx.cases, &1, []))
    test_tags = captures(~r/^\s*@(?:tag|describetag)\s+:(\w+)/m, source)

    cond do
      Enum.any?(module_tags, &(&1 in @external_tags)) or String.starts_with?(file, "test/external/") ->
        []

      String.starts_with?(file, "examples/") ->
        [{"test.examples", [arg]}]

      "integration" in module_tags ->
        [{"test.integration", [arg]}]

      tag = Enum.find(module_tags, &Map.has_key?(@tag_aliases, &1)) ->
        [{Map.fetch!(@tag_aliases, tag), [arg]}]

      true ->
        extra = for tag <- Enum.uniq(test_tags), alias = per_test_alias(tag), do: {alias, [arg]}
        [{"test", [arg]} | extra]
    end
  end

  defp per_test_alias("integration"), do: "test.integration"
  defp per_test_alias(tag), do: Map.get(@tag_aliases, tag)

  defp captures(regex, source) do
    regex |> Regex.scan(source, capture: :all_but_first) |> List.flatten()
  end

  defp test_index(root) do
    ["test/**/*_test.exs", "examples/**/*_test.exs"]
    |> Enum.flat_map(&Path.wildcard(Path.join(root, &1)))
    |> Enum.reject(&String.contains?(&1, "/test/external/"))
    |> Enum.map(fn file -> {Path.relative_to(file, root), example_source(file)} end)
  end

  # An example test covers the reader-facing source beside it.
  defp example_source(file) do
    if String.contains?(file, "/examples/") do
      file |> Path.dirname() |> Path.join("**/*.{ex,exs}") |> Path.wildcard() |> Enum.map_join("\n", &File.read!/1)
    else
      File.read!(file)
    end
  end

  # Case templates such as PeerCase add their tags to every test that uses them.
  defp case_tags(root) do
    for file <- Path.wildcard(Path.join(root, "test/support/**/*.ex")),
        source = File.read!(file),
        [module | _] <- [defined_modules(source)],
        tags = captures(~r/^\s*@moduletag\s+:(\w+)/m, source),
        tags != [],
        into: %{},
        do: {module, tags}
  end

  defp defined_modules(source), do: captures(~r/^defmodule\s+([A-Z][\w.]*)/m, source)

  defp names_module?(source, module) do
    {parent, last} = split_module(module)

    Regex.match?(~r/(?<![\w.])#{Regex.escape(module)}(?!\w|\.[A-Z])/, source) or
      (parent != nil and
         Regex.match?(~r/alias\s+#{Regex.escape(parent)}\.\{[^}]*\b#{Regex.escape(last)}\b/, source))
  end

  defp split_module(module) do
    case String.split(module, ".") do
      [_only] -> {nil, module}
      parts -> {parts |> Enum.drop(-1) |> Enum.join("."), List.last(parts)}
    end
  end

  # Merges paths per alias in first-seen order. Narrow runs come first so a
  # relevant failure appears before any full suite starts. Full suites stay,
  # because they are the answer for ambiguous paths.
  defp merge(picks) do
    {full, narrow} =
      Enum.split_with(picks, fn
        {"test", ["test"]} -> true
        {_task, args} -> args == []
      end)

    narrow =
      Enum.reduce(narrow, [], fn {task, args}, acc ->
        case List.keyfind(acc, task, 0) do
          nil -> acc ++ [{task, args}]
          {^task, old} -> List.keyreplace(acc, task, 0, {task, Enum.uniq(old ++ args)})
        end
      end)

    narrow ++ Enum.uniq(full)
  end

  @doc false
  @spec format(%{commands: list(), reasons: list()}) :: String.t()
  def format(%{commands: commands, reasons: reasons}) do
    command_lines = commands |> Enum.with_index(1) |> Enum.map(fn {cmd, i} -> "  #{i}. #{command(cmd)}" end)
    reason_lines = Enum.map(reasons, fn {input, reason} -> "  #{input}: #{reason}" end)

    Enum.join(
      ["Selected checks:" | command_lines] ++
        ["Reasons:" | reason_lines] ++ ["Full verification before merge: #{@full_verification}"],
      "\n"
    )
  end

  defp command({task, args}), do: Enum.join(["mix", task | args], " ")

  defp run_selection!(%{commands: commands}) do
    started = System.monotonic_time(:millisecond)

    total =
      Enum.reduce(commands, 0, fn cmd, acc ->
        {task, args} = cmd = stop_at_first_failure(cmd)
        Mix.shell().info("test.select: #{command(cmd)}")
        {output, status} = run_mix([task | args])
        elapsed = Float.round((System.monotonic_time(:millisecond) - started) / 1000, 1)

        if status != 0 do
          Mix.raise(
            "Selected check failed after #{elapsed}s: #{command(cmd)}. Full verification: #{@full_verification}"
          )
        end

        case count_tests(output) do
          0 -> Mix.raise("#{command(cmd)} ran no tests, so the selection proves nothing. Run #{@full_verification}.")
          count -> acc + count
        end
      end)

    Mix.shell().info(
      "Selected checks passed (#{total} tests). This is not full verification. Run #{@full_verification} before merge."
    )
  end

  # The selection exists to show the first relevant failure, so each test run
  # stops there. `test.ci` accepts no options.
  defp stop_at_first_failure({"test.ci", args}), do: {"test.ci", args}
  defp stop_at_first_failure({task, args}), do: {task, args ++ ["--max-failures", "1"]}

  @doc false
  @spec count_tests(String.t()) :: non_neg_integer()
  def count_tests(output) do
    output
    |> String.split("\n")
    |> Enum.filter(&(String.starts_with?(&1, "Result: ") or Regex.match?(~r/\d+ failures?\b/, &1)))
    |> Enum.map(&summary_count/1)
    |> Enum.sum()
  end

  # Elixir 1.20 prints "Result: 2 failed, 9 passed (1 property, 10 tests)".
  # Earlier versions print "1 property, 10 tests, 2 failures".
  defp summary_count(line) do
    case Regex.scan(~r/(\d+) (?:passed|failed)\b/, line, capture: :all_but_first) do
      [] -> sum(Regex.scan(~r/(\d+) (?:doctests?|tests?|propert(?:y|ies))\b/, line, capture: :all_but_first))
      counts -> sum(counts)
    end
  end

  defp sum(matches), do: matches |> List.flatten() |> Enum.map(&String.to_integer/1) |> Enum.sum()

  defp run_mix(args) do
    mix = System.find_executable("mix") || Mix.raise("mix executable is not available")

    port =
      Port.open({:spawn_executable, mix}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: args,
        env: [{~c"MIX_ENV", ~c"test"}]
      ])

    collect(port, [])
  end

  defp collect(port, acc) do
    receive do
      {^port, {:data, data}} ->
        IO.write(data)
        collect(port, [acc, data])

      {^port, {:exit_status, status}} ->
        {IO.iodata_to_binary(acc), status}
    end
  end

  defp changed_paths(base) do
    {diff, 0} = System.cmd("git", ["diff", "--name-only", "--merge-base", base])
    {untracked, 0} = System.cmd("git", ["ls-files", "--others", "--exclude-standard"])
    String.split(diff <> untracked, "\n", trim: true)
  end
end
