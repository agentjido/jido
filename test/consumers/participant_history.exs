defmodule ReleaseReview.ParticipantHistory do
  @moduledoc false

  alias Jido.AI.Thread.Projection
  alias Jido.{Session, Thread}

  # The panel owns visibility. A completed private exchange remains private.
  def open do
    {Session.new(id: "audit"), Session.new(id: "live")}
    |> turn("build", :public, "Build status?", "The build passed")
  end

  def continue(pair) do
    pair
    |> turn("failure", :public, "Private draft", "Partial answer", %{status: :failed, reason: :timeout})
    |> turn("vote", :private, "My ballot", "Reject")
    |> turn("tests", :public, "Test status?", "Tests passed")
  end

  defp turn({audit, live}, id, audience, question, answer, outcome \\ %{status: :completed}) do
    first = Thread.entry_count(audit.thread)
    refs = %{run_id: id, audience: audience}
    {:ok, audit} = Projection.append(audit, %{role: :user, content: question}, refs)
    {:ok, audit} = Projection.append(audit, %{role: :assistant, content: answer}, refs)
    audit = Projection.observe(audit, :ai_request_outcome, outcome, refs)

    if audience == :public and outcome.status == :completed do
      {audit, Session.append(live, Thread.slice(audit.thread, first, Thread.entry_count(audit.thread) - 1))}
    else
      {audit, live}
    end
  end

  def replace(audit) do
    # Only index completed public runs. The window checks each archived exchange.
    seed =
      audit.thread
      |> Thread.to_list()
      |> Enum.chunk_by(& &1.refs.run_id)
      |> Enum.filter(fn batch ->
        match?(
          %{kind: :ai_request_outcome, refs: %{audience: :public}, payload: %{"status" => "completed"}},
          List.last(batch)
        )
      end)
      |> Enum.reverse()

    {:ok, fresh} =
      Projection.window(seed, %{session_id: "fresh", max_messages: 8, max_bytes: 4096, max_session_bytes: 8192})

    {seed, fresh}
  end

  def messages(session) do
    {:ok, %{context: context}} = Projection.context(session)
    context.messages
  end
end
