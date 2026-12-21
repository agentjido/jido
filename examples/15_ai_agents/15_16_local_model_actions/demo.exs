Code.require_file("example.ex", __DIR__)
alias Jido.Examples.ReleaseReview.LocalVote

config =
  case System.argv() do
    [] ->
      LocalVote.offline(fn _, _, _, _ ->
        {:ok, %{object: %{"vote" => "undecided"}, usage: %{input_tokens: 12, output_tokens: 2}}}
      end)

    ["--ollama", model] when model != "" ->
      LocalVote.ollama(model)

    _ ->
      IO.puts(:stderr, "Run without arguments for offline use or pass --ollama MODEL.")
      System.halt(2)
  end

task =
  "The build passed. The rollback check is pending. Return a JSON object with one vote field: approve, defer or undecided."

case LocalVote.review(task, config) do
  {:ok, result} ->
    IO.inspect(Map.take(result, [:vote, :usage]), label: "Release decision")

  {:error, error} ->
    details = Map.get(error, :details, %{})
    IO.inspect(Map.take(details, [:node_path, :reason]), label: "No decision")
    System.halt(1)
end
