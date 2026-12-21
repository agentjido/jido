Code.require_file("example.ex", __DIR__)

defmodule Jido.Examples.ReleaseReview.LocalVoteTest do
  use ExUnit.Case, async: true
  @moduletag :integration

  alias Jido.Examples.ReleaseReview.LocalVote

  test "a valid undecided vote and token usage survive the Flow" do
    offline = fn "offline:review", messages, schema, opts ->
      assert schema["additionalProperties"] == false
      assert schema["required"] == ["vote"]
      assert opts[:max_retries] == 0
      assert [%{role: :user, content: [%{text: "Review the release"}]}] = messages.messages
      {:ok, %{object: %{"vote" => "undecided"}, usage: %{input_tokens: 4, output_tokens: 2}}}
    end

    assert {:ok, %{vote: "undecided", usage: %{total_tokens: 6}}} =
             LocalVote.review("Review the release", LocalVote.offline(offline))
  end

  test "a timeout, a missing field, an invalid enum and a malformed reply do not cast votes" do
    for {response, reason} <- [
          {{:error, :timeout}, :timeout},
          {{:ok, %{object: %{}}}, :invalid_answer},
          {{:ok, %{object: %{"vote" => "maybe"}}}, :invalid_answer},
          {{:ok, %{text: "approve"}}, :invalid_answer}
        ] do
      config = LocalVote.offline(fn _, _, _, _ -> response end)
      assert {:error, %{details: %{reason: ^reason, node_path: ["vote"]}}} = LocalVote.review("Review", config)
    end
  end

  test "the local configuration selects Ollama and bounds inference without starting a server" do
    config = LocalVote.ollama("lfm3:latest")
    assert config.model == %{provider: :ollama, id: "lfm3:latest"}
    assert config.options[:base_url] == "http://127.0.0.1:11434/v1"
    assert config.options[:receive_timeout] == 90_000
    refute config.options[:generate_object]
  end
end
