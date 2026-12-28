defmodule Jido.AI.ModelExecution.InferenceClientTest do
  use ExUnit.Case, async: false

  alias Jido.AI.InferenceClient
  alias Jido.AI.InferenceClient.Selection
  alias Jido.Plugin.InferenceRecording
  alias Jido.Test.AI.{ChainOfThoughtAgent, SimpleAgent}

  defmodule CompleteClient do
    @behaviour InferenceClient

    @impl true
    def generate_text(model, context, opts, {"bound", 2}) do
      false = Keyword.has_key?(opts, :jido_ai_inference_binding)

      {:ok,
       %ReqLLM.Response{
         id: "bound-response",
         model: model,
         context: context,
         finish_reason: :stop,
         message: ReqLLM.Context.assistant("bound result"),
         usage: %{input_tokens: 0, output_tokens: 0}
       }}
    end

    @required InferenceClient.behaviour_info(:callbacks) -- InferenceClient.behaviour_info(:optional_callbacks)
    for {name, arity} <- @required do
      @impl true
      def unquote(name)(unquote_splicing(Macro.generate_arguments(arity, __MODULE__))),
        do: raise("unexpected unbound inference callback: #{unquote(name)}")
    end
  end

  defmodule IncompleteClient do
    def generate_text(_model, _messages, _opts), do: {:ok, :text}
  end

  setup do
    original = Application.get_env(:jido, :ai_inference_client)

    on_exit(fn ->
      if original,
        do: Application.put_env(:jido, :ai_inference_client, original),
        else: Application.delete_env(:jido, :ai_inference_client)
    end)
  end

  test "uses the default ReqLLM client" do
    Application.delete_env(:jido, :ai_inference_client)
    assert Selection.client!() == Jido.AI.InferenceClient.ReqLLM
  end

  test "a trusted context selects the bound callback and keeps its reference out of the reply" do
    agent = SimpleAgent.instantiate!(id: "bound-agent")
    signal = SimpleAgent.request_signal!(%{input: "Hello", stream: false})
    context = %{jido_ai_inference_client: CompleteClient, jido_ai_inference_binding: {"bound", 2}}
    assert {:ok, _, [%{signal: reply}]} = SimpleAgent.cmd(agent, signal, context: context)
    assert %{status: :completed, output: "bound result"} = reply.data
    refute Map.has_key?(reply.data, :inference_binding)
  end

  test "recorded text belongs to the saved account and binding version" do
    run = fn session, binding, client ->
      agent = SimpleAgent.instantiate!(id: "bound-agent")
      signal = SimpleAgent.request_signal!(%{input: "Hello", stream: false})
      context = InferenceRecording.bind(%{jido_ai_inference_client: client}, session, "review")
      context = if binding, do: Map.put(context, :jido_ai_inference_binding, binding), else: context
      assert {:ok, _, [%{signal: reply}]} = SimpleAgent.cmd(agent, signal, context: context)
      reply.data.output
    end

    assert {:ok, "bound result", tape} = InferenceRecording.record(&run.(&1, {"bound", 2}, CompleteClient))
    assert {:ok, "bound result"} = InferenceRecording.replay(tape, &run.(&1, {"bound", 2}, nil))

    for binding <- [nil, {"other", 2}, {"bound", 3}] do
      assert {:error, {:request_mismatch, [:options]}} = InferenceRecording.replay(tape, &run.(&1, binding, nil))
    end
  end

  test "uses configured and per-action clients" do
    Application.put_env(:jido, :ai_inference_client, CompleteClient)

    assert Selection.client!() == CompleteClient

    assert Selection.client!(%{jido_ai_inference_client: Jido.AI.InferenceClient.ReqLLM}) ==
             Jido.AI.InferenceClient.ReqLLM
  end

  test "rejects an incomplete client" do
    assert_raise ArgumentError, ~r/invalid Jido AI inference client/, fn ->
      Selection.client!(%{jido_ai_inference_client: IncompleteClient})
    end
  end

  describe "an invalid client inside an Agent turn" do
    defmodule FailingClient do
      @behaviour InferenceClient

      for {name, arity} <- InferenceClient.behaviour_info(:callbacks) do
        @impl true
        def unquote(name)(unquote_splicing(Macro.generate_arguments(arity, __MODULE__))),
          do: {:error, :provider_down}
      end
    end

    defp reply(agent_module, data, client) do
      agent = agent_module.instantiate!(id: "invalid-client-#{System.unique_integer([:positive])}")
      request = agent_module.request_signal!(data)

      assert {:ok, _agent, [%{signal: reply}]} =
               agent_module.cmd(agent, request, context: %{jido_ai_inference_client: client})

      reply.data
    end

    test "gives the same failed reply as a model error" do
      for {agent, data} <- [
            {SimpleAgent, %{input: "Hello"}},
            {SimpleAgent, %{input: "Hello", stream: true}},
            {ChainOfThoughtAgent, %{input: "Hello"}}
          ] do
        invalid = reply(agent, data, IncompleteClient)
        model_error = reply(agent, data, FailingClient)

        assert %{status: :failed, reason: reason} = invalid
        assert reason == "invalid Jido AI inference client: #{inspect(IncompleteClient)}"
        assert model_error.status == :failed
        assert Map.keys(invalid) == Map.keys(model_error)
      end
    end
  end

  test "keeps ReqLLM execution calls in the default client" do
    lib = Path.expand("../../../../lib", __DIR__)
    operations = InferenceClient.behaviour_info(:callbacks) |> Keyword.keys() |> Enum.uniq()
    call = Regex.compile!("\\bReqLLM\\.(?:#{Enum.join(operations, "|")})\\s*\\(")

    callers =
      lib
      |> Path.join("**/*.ex")
      |> Path.wildcard()
      |> Enum.filter(&(File.read!(&1) =~ call))

    assert callers == [Path.join(lib, "jido/ai/inference_client/req_llm.ex")]
  end
end
