defmodule Jido.CI.Coverage do
  @moduledoc false
  alias Plumbline.Plugins.Mix.Test
  alias Test.{Coverage, Events}

  # Ask the pinned provider for its exact test paths and include flags. Fail
  # closed if Plumbline changes the invocation or requests another command.
  def arguments(standard) do
    capture = fn "mix", args, _ -> throw({:coverage_args, args}) end
    Test.observe(["coverage"], standard: standard, command: capture)
    Mix.raise("Missing Plumbline coverage command")
  catch
    {:coverage_args, ["run", "--no-start", "-e", "Plumbline.Plugins.Mix.Test.Coverage.run()", "--" | args]} -> args
  end

  def partition(standard, index, count) do
    args = arguments(standard)
    dir = "tmp/plumbline-#{index}"
    File.mkdir_p!(dir)
    env = [{"MIX_TEST_PARTITION", index}, {"JIDO_COVER_DIR", dir}, {"MIX_ENV", "test"}]
    command = ["run", "--no-start", "checks/partition.exs", "--partitions", count | args]
    {output, status} = System.cmd("mix", command, env: env, stderr_to_stdout: true)
    IO.puts(Events.clean(output))
    if status != 0, do: exit({:shutdown, status})
    {:ok, [_ | _] = cases} = Events.read(output)
    File.write!("#{dir}/events.json", JSON.encode!([index, count, args, cases]))
  end

  # Keep raw line hits in JSON. No executable BEAMs or serialized Erlang
  # terms cross jobs. Plumbline applies its usual exclusions after the union.
  def start(path, opts) do
    Mix.Tasks.Test.Coverage.start(path, opts)

    fn ->
      {:result, rows, []} = :cover.analyse(:coverage, :line)
      data = for {{mod, line}, {hits, _}} <- rows, do: [Atom.to_string(mod), line, hits]
      File.write!(Path.join(System.fetch_env!("JIDO_COVER_DIR"), "lines.json"), JSON.encode!(data))
    end
  end

  def combined("mix", ["run", "--no-start", "-e", "Plumbline.Plugins.Mix.Test.Coverage.run()", "--" | args], _, count) do
    {:ok, modules} = :application.get_key(:jido, :modules)
    names = Map.new(modules, &{Atom.to_string(&1), &1})

    true = String.to_integer(count) > 1

    parts =
      for i <- 1..String.to_integer(count) do
        index = to_string(i)
        dir = "tmp/evidence/plumbline-#{index}"
        [^index, ^count, ^args, [_ | _] = cases] = read(dir, "events")
        [_ | _] = lines = read(dir, "lines")

        rows =
          Enum.map(lines, fn [name, line, hits] when is_integer(line) and is_integer(hits) and hits >= 0 ->
            {{Map.fetch!(names, name), line}, {hits, 0}}
          end)

        {cases, rows}
      end

    # A missing module or a different build must not shrink the denominator.
    [first | rest] = Enum.map(parts, fn {_, rows} -> MapSet.new(rows, &elem(&1, 0)) end)
    unless Enum.all?(rest, &(&1 == first)), do: Mix.raise("Coverage line sets differ across partitions")

    cases = Enum.flat_map(parts, &elem(&1, 0))
    rows = Enum.flat_map(parts, &elem(&1, 1))
    ignored = Mix.Project.config()[:test_coverage][:ignore_modules]
    # Coverage.summarize takes the maximum hit count per {module, line}.
    {hits, total, files} = Coverage.summarize(rows, modules, ignored)
    IO.puts("Combined #{length(cases)} cases, #{hits}/#{total} lines")
    events = JSON.encode!(%{total: length(cases), cases: cases})
    {"PLUMBLINE_EXUNIT #{events}\nPLUMBLINE_LINES #{hits} #{total}\nPLUMBLINE_FILES #{JSON.encode!(files)}\n", 0}
  end

  defp read(dir, name), do: Path.join(dir, name <> ".json") |> File.read!() |> JSON.decode!()
end
