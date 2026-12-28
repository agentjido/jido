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

[group] = System.argv()
selected = %{standard | checks: Map.fetch!(groups, group)}

# Use the same reporting and exit decision as mix plumbline.
Jido.MixProject.with_plumbline_results(fn ->
  unless Mix.Tasks.Plumbline.report(&System.cmd/3, standard: selected, mode: :assess) do
    exit({:shutdown, 1})
  end
end)
