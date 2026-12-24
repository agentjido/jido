Code.require_file("../../support/scripted_object.ex", __DIR__)
Code.require_file("example.ex", __DIR__)

defmodule Jido.Examples.ReleaseReview.LocalVoteTest do
  use ExUnit.Case, async: true
  @moduletag :integration
  @moduletag :example

  alias Jido.Examples.ReleaseReview.LocalVote
  alias Jido.Examples.Support.ScriptedObject

  setup do
    # The only permitted operation is the supplied object function.
    Mimic.stub(ReqLLM)
    :ok
  end

  test "a valid undecided vote and token usage survive the Flow" do
    response = {:ok, %{object: %{"vote" => "undecided"}, usage: %{input_tokens: 4, output_tokens: 2}}}
    assert {:ok, %{vote: "undecided", usage: %{total_tokens: 6}}} = review_once(response)
  end

  test "a timeout, a missing field, an invalid enum and a malformed reply do not cast votes" do
    for {response, reason} <- [
          {{:error, :timeout}, :timeout},
          {{:ok, %{object: %{}}}, :invalid_answer},
          {{:ok, %{object: %{"vote" => "maybe"}}}, :invalid_answer},
          {{:ok, %{text: "approve"}}, :invalid_answer}
        ] do
      assert {:error, %{details: %{reason: ^reason, node_path: ["vote"]}}} = review_once(response)
    end
  end

  defp review_once(response) do
    {result, [call]} =
      ScriptedObject.run([response], fn generate ->
        LocalVote.review("Review the release", LocalVote.offline(generate))
      end)

    assert call.model == "offline:review"
    assert call.schema["additionalProperties"] == false
    assert call.schema["required"] == ["vote"]
    assert call.schema["properties"]["vote"]["enum"] == ["approve", "defer", "undecided"]
    assert call.options[:max_retries] == 0
    assert [%{role: :user, content: [%{text: "Review the release"}]}] = call.messages
    result
  end

  test "the local configuration selects Ollama and bounds inference without starting a server" do
    config = LocalVote.ollama("lfm3:latest")
    assert config.model == %{provider: :ollama, id: "lfm3:latest"}
    assert config.options[:base_url] == "http://127.0.0.1:11434/v1"
    assert config.options[:receive_timeout] == 90_000
    refute config.options[:generate_object]
  end
end
