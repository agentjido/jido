defmodule Jido.AI.StructuredOutputTest do
  use Covenant.Case, component: "jido.ai.structured_calls", async: true
  @moduletag obligation: "jido.ai.structured_calls.I1"

  alias Jido.{AI, Joi}

  @vote Joi.object(%{
          verdict: Joi.enum(["yes", "no", "undecided"]),
          evidence: Joi.list(Joi.object(%{id: Joi.integer()})) |> Joi.default([])
        })

  test "one operation receives a closed schema and returns typed values and reported usage" do
    generate = fn model, messages, schema, opts ->
      assert model == "fixture:review"
      assert %ReqLLM.Context{} = messages
      assert opts == [output_validation: :strict, temperature: 0]
      assert schema["required"] == ["verdict"]
      assert schema["additionalProperties"] == false
      assert schema["properties"]["evidence"]["items"]["additionalProperties"] == false
      object = %{"verdict" => "undecided", "evidence" => [%{"id" => 3}]}
      {:ok, %{object: object, usage: %{input_tokens: 10, output_tokens: 3}}}
    end

    assert {:ok, %{object: %{verdict: "undecided", evidence: [%{id: 3}]}, usage: %{input_tokens: 10, output_tokens: 3}}} =
             AI.generate_object("fixture:review", "Vote", @vote, generate_object: generate, temperature: 0)
  end

  test "model errors, invalid replies and indecision have separate results" do
    assert {:ok, %{object: %{verdict: "undecided", evidence: []}}} = answer(%{"verdict" => "undecided"})
    assert {:error, {:invalid_object, :required}} = answer(%{})
    assert {:error, {:invalid_object, :invalid_enum_value}} = answer(%{verdict: "maybe"})
    assert {:error, :invalid_object_response} = answer("not JSON")

    assert {:error, :timeout} =
             AI.generate_object("fixture:vote", "Vote", @vote, generate_object: fn _, _, _, _ -> {:error, :timeout} end)
  end

  test "rejects extra keys, ambiguous names and wrong wire types at any depth" do
    for invalid <- [
          %{"verdict" => "yes", verdict: "no"},
          %{verdict: "no", ignored: true},
          %{verdict: "no", evidence: [%{id: 1, extra: true}]},
          %{verdict: "no", evidence: [%{id: "42"}]}
        ] do
      assert {:error, _} = answer(invalid)
    end
  end

  test "only accepts typed object schemas before inference" do
    for schema <- [nil, Joi.list(Joi.string()), Joi.map(), Joi.object(%{a: Joi.atom()})] do
      assert {:error, :invalid_object_schema} =
               AI.generate_object("fixture:review", "Vote", schema,
                 generate_object: fn _, _, _, _ -> flunk("invalid schema reached inference") end
               )
    end
  end

  test "an inference binding cannot fall through to an unbound operation" do
    assert {:error, :bound_object_call_unsupported} =
             AI.generate_object("fixture:review", "Vote", @vote,
               context: %{jido_ai_inference_binding: {"tenant", 1}},
               generate_object: fn _, _, _, _ -> flunk("unbound operation") end
             )
  end

  test "the configured ReqLLM client sends the schema to the Ollama endpoint" do
    Req.Test.expect(__MODULE__, fn conn ->
      {:ok, body, _} = Plug.Conn.read_body(conn)
      request = Jason.decode!(body)
      assert conn.request_path == "/v1/chat/completions"
      assert request["model"] == "local-test"
      assert get_in(request, ["response_format", "json_schema", "schema", "required"]) == ["verdict"]

      Req.Test.json(conn, %{
        id: "local",
        model: "local-test",
        object: "chat.completion",
        created: 1,
        choices: [
          %{index: 0, finish_reason: "stop", message: %{role: "assistant", content: Jason.encode!(%{verdict: "yes"})}}
        ],
        usage: %{prompt_tokens: 7, completion_tokens: 3, total_tokens: 10}
      })
    end)

    assert {:ok, %{object: %{verdict: "yes", evidence: []}, usage: %{total_tokens: 10}}} =
             AI.generate_object(%{provider: :ollama, id: "local-test"}, "Vote", @vote,
               context: %{jido_ai_inference_client: AI.InferenceClient.ReqLLM},
               max_retries: 0,
               req_http_options: [plug: {Req.Test, __MODULE__}]
             )

    Req.Test.verify!(__MODULE__)
  end

  defp answer(value) do
    AI.generate_object("fixture:review", "Vote", @vote, generate_object: fn _, _, _, _ -> {:ok, %{object: value}} end)
  end
end
