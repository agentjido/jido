Code.require_file("../../support/scripted_object.ex", __DIR__)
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

    ["--trace-budget"] ->
      for {label, reply} <- [
            {"Missing usage", %{object: %{"vote" => "undecided"}}},
            {"Measured zero",
             %{object: %{"vote" => "undecided"}, usage: %{input_tokens: 0, output_tokens: 0, total_cost: 0}}}
          ] do
        {summary, _} =
          Jido.Examples.Support.ScriptedObject.run([{:ok, reply}, {:ok, reply}], &DecisionTrace.budget(task, &1))

        IO.inspect(summary, label: label)
      end

      :traced

    ["--trace-timeout"] ->
      trace.(LocalVote.offline(fn _, _, _, _ -> {:error, :timeout} end))

    ["--ollama", model] when model != "" ->
      LocalVote.review(task, LocalVote.ollama(model))

    _ ->
      IO.puts(:stderr, "Use no arguments, --trace, --trace-budget, --trace-timeout or --ollama MODEL.")
      System.halt(2)
  end

case decision do
  :traced ->
    :ok

  {:ok, result} ->
    IO.inspect(%{vote: result.vote, total_tokens: DecisionTrace.token_count(result.usage)}, label: "Release decision")

  {:error, error} ->
    reason = if is_atom(error), do: error, else: Map.take(error.details, [:node_path, :reason])
    IO.inspect(reason, label: "No decision")
    System.halt(1)
end
