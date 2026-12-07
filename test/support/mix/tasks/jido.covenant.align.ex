defmodule Mix.Tasks.Jido.Covenant.Align do
  @moduledoc """
  Checks Covenant component ownership against `.reach.exs` layer definitions.

  Run `mix jido.covenant.align` for strict mode (fails on any violation) or
  `mix jido.covenant.align --report` to print violations and exit 0.
  """

  use Mix.Task

  alias Jido.Test.CovenantReachAlignment

  @shortdoc "Check Covenant component ownership against Reach layers"

  @switches [report: :boolean, root: :string, reach: :string, contracts: :string]

  @impl Mix.Task
  @spec run([String.t()]) :: :ok
  def run(argv) do
    {opts, args, invalid} = OptionParser.parse(argv, strict: @switches)
    validate_cli_args!(args, invalid)

    Mix.Task.run("app.start")

    report =
      opts
      |> alignment_options()
      |> CovenantReachAlignment.report()

    emit_report!(report, Keyword.get(opts, :report, false))
  end

  defp alignment_options(opts) do
    []
    |> maybe_put(:root, opts[:root])
    |> maybe_put(:reach_path, opts[:reach])
    |> maybe_put(:contracts_dir, opts[:contracts])
  end

  defp maybe_put(keyword, _key, nil), do: keyword
  defp maybe_put(keyword, key, value), do: Keyword.put(keyword, key, value)

  defp validate_cli_args!([], []), do: :ok

  defp validate_cli_args!(args, invalid) do
    details =
      Enum.map(invalid, fn {opt, _val} -> "unknown option #{opt}" end) ++
        Enum.map(args, fn arg -> "unexpected argument #{arg}" end)

    Mix.raise("invalid arguments for mix jido.covenant.align: #{Enum.join(details, ", ")}")
  end

  defp emit_report!(%{violations: []} = report, _report_mode?) do
    summary =
      "Covenant <-> Reach alignment OK " <>
        "(#{report.checked_components} components, #{report.checked_modules} module claims)."

    Mix.shell().info(summary)
  end

  defp emit_report!(report, true) do
    Mix.shell().info(failure_message(report))
  end

  defp emit_report!(report, false) do
    Mix.raise(failure_message(report))
  end

  defp failure_message(report) do
    count = length(report.violations)
    formatted = CovenantReachAlignment.format_violations(report.violations)

    "Covenant <-> Reach alignment found #{count} violation(s) " <>
      "across #{report.checked_components} component(s):\n\n" <>
      formatted
  end
end
