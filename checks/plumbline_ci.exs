# Keep the configured checks, thresholds and declaration order in each job.
# A new prerequisite across jobs must fail validation before assessment.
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

Code.require_file("plumbline_coverage.exs", __DIR__)
[group | args] = System.argv()
selected = %{standard | checks: Map.fetch!(groups, group)}

case args do
  ["partition", index, count] when group == "suite" ->
    Jido.CI.Coverage.partition(selected, index, count)

  _ ->
    command =
      case args do
        ["combine", count] when group == "suite" -> &Jido.CI.Coverage.combined(&1, &2, &3, count)
        [] -> &System.cmd/3
      end

    unless Mix.Tasks.Plumbline.report(command, standard: selected, mode: :assess) do
      exit({:shutdown, 1})
    end
end
