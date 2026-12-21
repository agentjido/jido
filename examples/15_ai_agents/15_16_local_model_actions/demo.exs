Code.require_file("example.ex", __DIR__)
Code.require_file("decision_trace.ex", __DIR__)
alias Jido.Examples.ReleaseReview.{DecisionTrace, LocalVote}

offline =
  LocalVote.offline(fn _, _, _, _ ->
    {:ok, %{object: %{"vote" => "undecided"}, usage: %{input_tokens: 12, output_tokens: 2}}}
  end)

task =
  "The build passed. The rollback check is pending. Return a JSON object with one vote field: approve, defer or undecided."

trace = fn config ->
  result = DecisionTrace.review(task, config)
  IO.inspect(result.attempts, label: result.signal)
  result.decision
end

decision =
  case System.argv() do
    [] ->
      LocalVote.review(task, offline)

    ["--trace"] ->
      trace.(offline)

    ["--trace-timeout"] ->
      trace.(LocalVote.offline(fn _, _, _, _ -> {:error, :timeout} end))

    ["--ollama", model] when model != "" ->
      LocalVote.review(task, LocalVote.ollama(model))

    _ ->
      IO.puts(:stderr, "Use no arguments, --trace, --trace-timeout or --ollama MODEL.")
      System.halt(2)
  end

case decision do
  {:ok, result} ->
    IO.inspect(%{vote: result.vote, total_tokens: result.usage[:total_tokens]}, label: "Release decision")

  {:error, error} ->
    reason = if is_atom(error), do: error, else: Map.take(error.details, [:node_path, :reason])
    IO.inspect(reason, label: "No decision")
    System.halt(1)
end
