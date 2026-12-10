defmodule Mix.Tasks.Jido.Persistence.Inspect do
  use Mix.Task

  @moduledoc """
  Prints one stored Jido record as JSON.

  Pass `--instance MyApp.Jido` to read the configured Store and codec. The
  task loads the configuration without starting the instance. To open a
  File Store directly, pass `--adapter Jido.Persistence.File` and `--path`.
  Pass `--codec json` if it uses the JSON codec. The default is `term`.

  Select a record with `--key`, or select an Agent record with `--namespace`
  and `--id`. Add `--partition` when the Agent has a named partition.

  The output includes metadata and value shapes. `--full` prints the
  complete stored value and sends a warning to standard error.

  See [Inspect and export records](persistence-storage-model.html#inspect-and-export-records).
  """

  @shortdoc "Inspects one Jido persistence record"
  @requirements ["app.config"]

  @impl true
  def run(argv) do
    opts =
      Jido.Persistence.CLI.parse!(argv,
        key: :string,
        namespace: :string,
        id: :string,
        partition: :string,
        full: :boolean
      )

    config = Jido.Persistence.CLI.config!(opts)
    key = record_key!(opts)
    Jido.Persistence.CLI.warn_sensitive!(opts)

    case Jido.Persistence.Inspector.read(config, key, Jido.Persistence.CLI.read_options(opts)) do
      {:ok, value} ->
        {:ok, line} = Jido.Persistence.Inspector.json_line(key, value)
        Mix.shell().info(String.trim_trailing(line))

      {:error, reason} ->
        Mix.raise("inspection failed: #{inspect(reason)}")
    end
  end

  defp record_key!(opts) do
    case {Keyword.get(opts, :key), Keyword.get(opts, :namespace), Keyword.get(opts, :id)} do
      {key, nil, nil} when is_binary(key) ->
        key

      {nil, namespace, id} when is_binary(namespace) and is_binary(id) ->
        agent_key!(namespace, id, Keyword.get(opts, :partition))

      _other ->
        Mix.raise("pass --key, or pass --namespace and --id with optional --partition")
    end
  end

  defp agent_key!(namespace, id, partition) do
    address = Jido.Agent.Address.new!(namespace: namespace, id: id, partition: partition)
    Jido.Persistence.agent_key(address)
  rescue
    error -> Mix.raise("invalid Agent Address: #{Exception.message(error)}")
  end
end
