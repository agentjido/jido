defmodule Mix.Tasks.Jido.Persistence.Export do
  use Mix.Task

  @moduledoc """
  Scans a Jido Store and writes supported records as JSON Lines.

  Pass `--instance MyApp.Jido` to use its configured profile. To open a File
  Store directly, pass `--adapter Jido.Persistence.File`, `--path`, and, for
  JSON records, `--codec json`. The Store must support scans.

  Use `--prefix` to select records. The default prefix is `jido:`. `--limit`
  sets the scan page size and defaults to 100. The task reads every page for
  the prefix. It writes to standard output by default. Pass `--output PATH`
  to write to a file and `--force` to replace an existing file.

  Agent state is redacted by default. `--include-state` includes it and sends
  a warning to standard error. Execution records still use shape summaries.

  See [Inspect and export records](persistence-storage-model.html#inspect-and-export-records).
  """

  @shortdoc "Exports Jido persistence records as JSONL"
  @requirements ["app.config"]

  @impl true
  def run(argv) do
    opts =
      Jido.Persistence.CLI.parse!(argv,
        prefix: :string,
        output: :string,
        limit: :integer,
        force: :boolean,
        include_state: :boolean
      )

    config = Jido.Persistence.CLI.config!(opts)
    prefix = Keyword.get(opts, :prefix, "jido:")
    output = Keyword.get(opts, :output, "-")
    export_opts = [limit: Keyword.get(opts, :limit, 100)] ++ Jido.Persistence.CLI.export_options(opts)
    Jido.Persistence.CLI.warn_sensitive!(opts)

    result =
      if output == "-" do
        Jido.Persistence.Inspector.export_jsonl(config, prefix, :stdio, export_opts)
      else
        export_file(config, prefix, output, export_opts, Keyword.get(opts, :force, false))
      end

    case result do
      {:ok, _count} when output == "-" -> :ok
      {:ok, count} -> Mix.shell().info("exported #{count} records")
      {:error, reason} -> Mix.raise("export failed: #{inspect(reason)}")
    end
  end

  defp export_file(config, prefix, output, export_opts, force?) do
    modes = if force?, do: [:write, :binary], else: [:write, :exclusive, :binary]

    case File.open(output, modes) do
      {:ok, io} ->
        try do
          Jido.Persistence.Inspector.export_jsonl(config, prefix, io, export_opts)
        after
          File.close(io)
        end

      {:error, :eexist} ->
        Mix.raise("output exists; pass --force to replace it: #{output}")

      {:error, reason} ->
        Mix.raise("cannot open output: #{inspect(reason)}")
    end
  end
end
