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

  test "malformed replies stay private during inference and recording" do
    alias Jido.Plugin.InferenceRecording

    for object <- [
          %{verdict: "yes", evidence: [%{id: 1} | :invalid]},
          %{verdict: <<255>>},
          %{"verdict" => "yes", verdict: "no"},
          %{verdict: self()}
        ] do
      error = {:error, :invalid_object_response}
      assert AI.StructuredOutput.encode_object(object) == error
      assert answer(object) == error
      assert {:ok, ^error, tape} = InferenceRecording.record(&answer(object, @vote, recording: {&1, "review"}))
      refute Jason.encode!(tape) =~ "verdict"
      assert {:ok, ^error} = InferenceRecording.replay(tape, &answer(object, @vote, recording: {&1, "review"}))
    end
  end

  test "ambiguous local bindings and provider options fail before dispatch" do
    for opts <- [[context: %{}, context: %{jido_ai_inference_binding: {"tenant", 1}}], [temperature: 1, temperature: 0]] do
      opts = Keyword.put(opts, :generate_object, fn _, _, _, _ -> flunk("ambiguous request") end)
      assert {:error, :invalid_req_llm_options} = AI.generate_object("fixture:review", "Vote", @vote, opts)
    end
  end

  test "rejects extra keys, ambiguous names and wrong wire types at any depth" do
    for invalid <- [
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

  test "invalid bindings and operations cannot fall through to an unbound client" do
    never = fn _, _, _, _ -> flunk("unbound operation") end

    for {context, operation, reason} <- [
          {%{jido_ai_inference_binding: {"tenant", 1}}, never, :bound_object_call_unsupported},
          {nil, never, :invalid_action_context},
          {%{jido_ai_inference_client: nil}, nil, :invalid_object_operation}
        ] do
      assert {:error, ^reason} =
               AI.generate_object("fixture:review", "Vote", @vote, context: context, generate_object: operation)
    end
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

  test "union answers keep the wire type regardless of branch order" do
    for {first, second, value} <- [
          {Joi.string(), Joi.integer(), 5},
          {Joi.boolean(), Joi.string(), "true"},
          {Joi.integer(), Joi.string(), "5"}
        ] do
      schema = Joi.object(%{answer: Joi.union([first, second])})
      assert {:ok, %{object: %{answer: ^value}}} = answer(%{"answer" => value}, schema)
    end
  end

  test "tagged alternatives and intersections accept only declared keys" do
    typed = Joi.object(%{type: Joi.literal("a"), data: Joi.object(%{id: Joi.integer()})})
    open = Joi.object(%{type: Joi.literal("b"), data: Joi.map()})
    schema = Joi.object(%{answer: Joi.union([typed, open])})
    data = %{"type" => "b", "data" => %{"id" => 4}}
    assert {:ok, %{object: %{answer: %{data: %{"id" => 4}}}}} = answer(%{"answer" => data}, schema)

    named = Joi.object(%{kind: Joi.literal("x"), id: Joi.integer()})
    dynamic = Joi.map(Joi.string(), Joi.string())
    schema = Joi.object(%{answer: Joi.union([named, dynamic])})
    assert {:ok, %{object: %{answer: %{"id" => "text"}}}} = answer(%{"answer" => %{"id" => "text"}}, schema)

    schema = Joi.object(%{answer: Joi.lazy(fn -> Joi.object(%{name: Joi.string()}) end)})
    assert {:ok, wire} = AI.StructuredOutput.json_schema(schema)
    assert wire["properties"]["answer"]["additionalProperties"] == false
    assert {:ok, %{object: %{answer: %{name: "A"}}}} = answer(%{"answer" => %{"name" => "A"}}, schema)
    assert {:error, _} = answer(%{"answer" => %{"name" => "A", "extra" => true}}, schema)

    schema = Joi.object(%{answer: Joi.map_set(Joi.object(%{name: Joi.string()}), coerce: true)})
    assert {:ok, %{object: %{answer: names}}} = answer(%{"answer" => [%{"name" => "A"}]}, schema)
    assert names == MapSet.new([%{name: "A"}])

    tag =
      Joi.discriminated_union(:kind, [
        Joi.object(%{kind: Joi.literal("x"), v: Joi.integer()}),
        Joi.object(%{kind: Joi.literal("y"), name: Joi.string()})
      ])

    pair = Joi.intersection([Joi.object(%{left: Joi.integer()}), Joi.object(%{right: Joi.integer()})])
    schema = Joi.object(%{items: Joi.list(tag), pair: pair})
    data = %{"items" => [%{"kind" => "x", "v" => 1}], "pair" => %{"left" => 1, "right" => 2}}
    assert {:ok, %{object: %{items: [%{kind: "x", v: 1}], pair: %{left: 1, right: 2}}}} = answer(data, schema)
    assert {:error, _} = answer(put_in(data, ["pair", "extra"], 3), schema)
  end

  defp answer(value, schema \\ @vote, opts \\ []) do
    generate = fn _, _, _, _ -> {:ok, %{object: value}} end
    AI.generate_object("fixture:review", "Vote", schema, [generate_object: generate] ++ opts)
  end
end
