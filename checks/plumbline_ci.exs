# Keep the configured checks, thresholds and declaration order in each job.
# A new prerequisite across jobs must fail validation before assessment.
#
#   GROUP             assess one group: suite, dialyzer, covenant or static
#   suite I/N         run partition I of N of the suite tests and save evidence
#   suite-merge N     combine N saved partitions and assess the suite group
Code.require_file("plumbline_suite.exs", __DIR__)

alias Jido.Plumbline.Suite
alias Plumbline.Plugins.Mix.Test, as: TestPlugin
alias Plumbline.Plugins.Mix.Test.{Coverage, Events}

dir = "tmp/plumbline-suite"
coverage_run = "#{inspect(Coverage)}.run()"

assess = fn standard, command ->
  # Use the same reporting and exit decision as mix plumbline.
  unless Mix.Tasks.Plumbline.report(command, standard: standard, mode: :assess) do
    exit({:shutdown, 1})
  end
end

# Partitions are comparable only when built from the same source and toolchain.
identity = fn ->
  {revision, 0} = System.cmd("git", ["rev-parse", "HEAD"])
  ebin = Path.join(Path.dirname(Mix.Project.build_path()), "test/lib/jido/ebin")
  otp = Path.join([:code.root_dir(), "releases", :erlang.system_info(:otp_release), "OTP_VERSION"])

  beams =
    for file <- Path.wildcard(Path.join(ebin, "*.beam")) |> Enum.sort() do
      {:ok, {module, md5}} = :beam_lib.md5(String.to_charlist(file))
      {module, md5}
    end

  if beams == [], do: raise("No compiled test modules in #{ebin}.")

  %{
    "revision" => String.trim(revision),
    "otp" => String.trim(File.read!(otp)),
    "elixir" => System.version(),
    "beams" => Base.encode16(:crypto.hash(:sha256, :erlang.term_to_binary(beams)))
  }
end

case System.argv() do
  # Runs in the test environment: cover compile the modules as mix test does,
  # import every partition and print the line counts the same way.
  ["suite-coverage" | files] ->
    report = Coverage.start(Mix.Project.compile_path(), original: Mix.Project.config()[:test_coverage])
    for file <- files, do: :ok = :cover.import(String.to_charlist(file))
    report.()

  argv ->
    standard = Plumbline.Config.load!()

    groups =
      Enum.group_by(standard.checks, fn
        %{fact: "test"} -> "suite"
        %{requires: requires} when requires == ["project.test"] -> "suite"
        %{fact: "dialyzer"} -> "dialyzer"
        %{fact: "covenant." <> _} -> "covenant"
        _ -> "static"
      end)

    for {name, checks} <- groups do
      Plumbline.Standard.validate!(%{standard | checks: checks})
      IO.puts("#{name}: #{length(checks)} checks")
    end

    suite = %{standard | checks: Map.fetch!(groups, "suite")}

    case argv do
      ["suite", spec] ->
        [index, total] = spec |> String.split("/") |> Enum.map(&String.to_integer/1)
        true = total > 1 and index in 1..total
        File.mkdir_p!(dir)
        base = Path.expand("partition-#{index}", dir)
        File.rm(base <> ".coverdata")

        # Run the command Plumbline builds for the suite on one partition of
        # the test files, then export the raw line counts.
        run = fn "mix", ["run", "--no-start", "-e", ^coverage_run, "--" | args] = command, opts ->
          export = "#{coverage_run}\n:ok = :cover.export(#{inspect(String.to_charlist(base <> ".coverdata"))})"
          opts = Keyword.update!(opts, :env, &[{"MIX_TEST_PARTITION", "#{index}"} | &1])
          argv = ["run", "--no-start", "-e", export, "--", "--partitions", "#{total}" | args]
          {output, code} = System.cmd("mix", argv, opts)
          record = %{"partition" => index, "partitions" => total, "command" => command, "exit_code" => code}
          File.write!(base <> ".out", output)
          File.write!(base <> ".json", JSON.encode!(Map.merge(record, identity.())))
          {output, code}
        end

        TestPlugin.observe(["test", "coverage"], standard: suite, command: run)
        output = File.read!(base <> ".out")
        IO.puts(Events.clean(output))
        %{"exit_code" => code} = JSON.decode!(File.read!(base <> ".json"))

        unless code == 0 and File.regular?(base <> ".coverdata") do
          IO.puts("Partition #{index}/#{total} failed with exit code #{code}.")
          exit({:shutdown, 1})
        end

      ["suite-merge", total] ->
        total = String.to_integer(total)

        records =
          for index <- 1..total do
            base = Path.expand("partition-#{index}", dir)

            unless Enum.all?(~w(.json .out .coverdata), &File.regular?(base <> &1)),
              do: raise("Partition #{index} of #{total} is missing from #{dir}.")

            (base <> ".json")
            |> File.read!()
            |> JSON.decode!()
            |> Map.put("output", File.read!(base <> ".out"))
          end

        combined = Suite.combine!(records, total)
        [shared | _] = records

        files = for index <- 1..total, do: Path.expand("partition-#{index}.coverdata", dir)
        argv = ["run", "--no-start", __ENV__.file, "suite-coverage" | files]
        {coverage, code} = System.cmd("mix", argv, env: [{"MIX_ENV", "test"}], stderr_to_stdout: true)

        lines =
          for prefix <- ~w(PLUMBLINE_LINES PLUMBLINE_FILES) do
            case Regex.scan(~r/^#{prefix} .*$/m, coverage) do
              [[line]] when code == 0 -> line
              _ -> raise "Could not combine partition coverage (exit #{code}):\n#{coverage}"
            end
          end

        current = identity.()

        for key <- ~w(revision otp elixir beams), current[key] != shared[key] do
          raise "This job differs from the partitions in #{key}. Rerun all partitions."
        end

        output =
          Enum.map_join(records, "\n", &Events.clean(&1["output"])) <>
            "\n" <> Enum.join(lines, "\n") <> "\n" <> Suite.events(combined.cases)

        # Plumbline assesses the combined evidence in place of one serial run.
        merged = fn "mix", ["run", "--no-start", "-e", ^coverage_run, "--" | _] = command, _opts ->
          unless command == shared["command"],
            do: raise("The suite command differs from the one the partitions ran.")

          {output, combined.exit_code}
        end

        assess.(suite, merged)

      [group] ->
        assess.(%{standard | checks: Map.fetch!(groups, group)}, &System.cmd/3)
    end
end
