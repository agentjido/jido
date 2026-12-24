Code.require_file("human_review.ex", __DIR__)

defmodule Jido.Examples.Guardrails.HumanReviewTest do
  use ExUnit.Case, async: false
  @moduletag :integration
  @moduletag :example

  alias Jido.Durable
  alias Jido.Durable.Status
  alias Jido.Examples.Guardrails.HumanReview

  @request %{request_id: "review-1", content_digest: "sha256:abc"}

  test "a durable approval resumes the Flow once" do
    jido = start_durable_jido()

    assert {:ok, %Status{state: :waiting, waits: [%{id: wait_id}], ref: ref}} =
             Durable.start(jido, HumanReview, signal("requested", @request), now: 1_000)

    approval = signal("approved", Map.put(@request, :reviewer, "operator-7"))

    assert {:ok, %Status{state: :completed}} =
             Durable.signal(jido, ref, wait_id, approval, now: 2_000)

    assert {:ok,
            %{
              request_id: "review-1",
              content_digest: "sha256:abc",
              status: :approved,
              evidence: %{request_id: "review-1", content_digest: "sha256:abc", reviewer: "operator-7"}
            } = approved} = Durable.result(jido, ref)

    assert {:ok, %Status{state: :completed, waits: []}} =
             Durable.signal(jido, ref, wait_id, approval, now: 3_000)

    # The Wait is gone, so a later denial of the same content is refused.
    denial = signal("denied", Map.put(@request, :reviewer, "operator-9"))
    assert {:error, error} = Durable.signal(jido, ref, wait_id, denial, now: 4_000)
    assert error.details.reason == :stale_target

    assert {:ok, ^approved} = Durable.result(jido, ref)
  end

  for {decision, status} <- [{"approved", :approved}, {"denied", :denied}] do
    test "a decision of #{decision} for other content leaves the review open" do
      jido = start_durable_jido()

      assert {:ok, %Status{state: :waiting, waits: [%{id: wait_id}], ref: ref}} =
               Durable.start(jido, HumanReview, signal("requested", @request), now: 1_000)

      # The reviewer saw other content, or the reply does not say what was reviewed.
      for reviewed <- [%{request_id: "review-1", content_digest: "sha256:other"}, %{request_id: "review-1"}] do
        assert {:error, error} =
                 Durable.signal(jido, ref, wait_id, signal(unquote(decision), reviewed), now: 2_000)

        assert error.details.reason == :unmatched_input
        assert {:ok, %Status{state: :waiting, waits: [%{id: ^wait_id}]}} = Durable.status(jido, ref)
      end

      assert {:ok, %Status{state: :completed, waits: []}} =
               Durable.signal(jido, ref, wait_id, signal(unquote(decision), @request), now: 3_000)

      assert {:ok, %{status: unquote(status), content_digest: "sha256:abc", evidence: @request}} =
               Durable.result(jido, ref)
    end
  end

  defp signal(decision, data) do
    Jido.Signal.new!("examples.guardrails.review.#{decision}", data, source: "/examples/guardrails")
  end

  defp start_durable_jido do
    suffix = System.unique_integer([:positive])
    jido = :"guardrail_human_review_#{suffix}"
    persistence = {Jido.Persistence.ETS, table: Module.concat(__MODULE__, "Store#{suffix}")}

    start_supervised!(
      {Jido, name: jido, namespace: "examples/guardrails/human-review/#{suffix}", persistence: persistence},
      id: jido
    )

    jido
  end
end
