# Run in a fresh VM. The tutorial starts ExUnit and the migration guide owns its ETS supervisor.
Code.require_file("offline_inference_client.ex", __DIR__)
Application.put_env(:jido, :ai_inference_client, Jido.Examples.Support.OfflineInferenceClient)

defmodule MigrationGuides do
  @moduledoc false

  def run(path, expected) do
    source = File.read!(path)

    # Use the local build in place of Livebook installation. Skip configuration fragments.
    blocks =
      Regex.scan(~r/^(?:<!-- partial -->\n)?```elixir\n(.*?)^```/ms, source, return: :index)
      |> Enum.reject(fn [whole, body] ->
        String.starts_with?(:binary.part(source, whole), "<!-- partial -->") or
          String.starts_with?(:binary.part(source, body), "Mix.install(")
      end)

    if length(blocks) != expected do
      raise "#{path}: expected #{expected} runnable blocks, found #{length(blocks)}"
    end

    Enum.reduce(blocks, [], fn [_, {offset, _} = body], bindings ->
      line = length(:binary.matches(binary_part(source, 0, offset), "\n")) + 1
      IO.puts("Running #{path}:#{line}")
      {_, next} = Code.eval_string(:binary.part(source, body), bindings, file: path, line: line)
      next
    end)
  end
end

bindings = MigrationGuides.run("guides/reference/v2-to-v3-migration.md", 11)
"Offline response" = Keyword.fetch!(bindings, :answer)
MigrationGuides.run("guides/ai/testing-ai-agents.livemd", 7)
