defmodule Jido.AI.ModelExecution.ContextIdentityTest do
  use ExUnit.Case, async: true

  alias Jido.AI.Context
  alias Jido.Exec.Fact
  alias Runic.Identity.Canonical

  # A model-call Context is recomputed from the Session every round, so a round's
  # fact identity must not carry its content: a content-bearing document makes the
  # items of one turn grow with the square of its round count.
  @item_budget 64

  test "a round fact stays a bounded reference as the model context grows" do
    small = model_context(1)
    large = model_context(200)

    small_document = payload_document(small)
    large_document = payload_document(large)

    assert byte_size(Canonical.encode!(small_document, max_items: @item_budget)) ==
             byte_size(Canonical.encode!(large_document, max_items: @item_budget))
  end

  defp payload_document(context) do
    %{codec: :runic_canonical, schema_version: 1, value: Fact.localize(%{context: context})}
  end

  defp model_context(messages) do
    req_llm_context =
      ReqLLM.Context.new([
        ReqLLM.Context.system("Answer briefly.")
        | Enum.map(1..messages, fn index ->
            ReqLLM.Context.user("observation #{index}",
              metadata: %{tool_output: String.duplicate("output line\n", 40)}
            )
          end)
      ])

    assert {:ok, context} = Context.new(req_llm_context)
    assert {:ok, prepared} = Context.prepare(context, model: "test:model", options: [])
    prepared
  end
end
