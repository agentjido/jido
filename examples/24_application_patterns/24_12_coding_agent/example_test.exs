Code.require_file("support/script.ex", __DIR__)
Code.require_file("example.ex", __DIR__)

defmodule Jido.Examples.CodingAgentTest do
  use ExUnit.Case, async: false

  alias Jido.AgentServer, as: Server
  alias Jido.Examples.CodingAgent, as: App
  alias Jido.Examples.CodingAgent.{Edit, Editor, Read, Script}

  @moduletag :integration
  @moduletag :example
  @original File.read!(Path.join(__DIR__, "fixtures/answer.ex.txt"))
  @readme File.read!(Path.join(__DIR__, "fixtures/README.md"))
  @updated String.replace(@original, "do: 41", "do: 42")
  @late_limit 8_000

  setup do
    id = Jido.Id.uuid7()
    root = Path.join(System.tmp_dir!(), "jido-coding-#{id}")
    source = Path.join(root, "lib/answer.ex")
    readme = Path.join(root, "README.md")
    File.mkdir_p!(Path.dirname(source))

    on_exit(fn ->
      File.rm_rf!(root)
      refute File.exists?(root)
    end)

    File.write!(source, @original)
    File.write!(readme, @readme)

    Process.register(self(), Script)
    key = make_ref()
    :ok = :telemetry.attach(key, [:jido, :action, :start], &__MODULE__.observe/4, self())
    on_exit(fn -> :telemetry.detach(key) end)

    instance = __MODULE__.Instance
    namespace = "examples/coding/#{id}"

    opts = [
      name: instance,
      namespace: namespace,
      persistence: {Jido.Persistence.File, path: Path.join(root, ".store")},
      agent_server: [turn_timeout: 60_000]
    ]

    start_supervised!({Jido, opts}, id: instance)
    address = Jido.Agent.Address.new!(namespace: namespace, id: "editor")
    assert {:ok, ^address} = Jido.create_agent(instance, address, Editor)
    server = activate(instance, address)
    %{root: root, source: source, readme: readme, instance: instance, address: address, opts: opts, server: server}
  end

  def observe(_, _, %{action: module}, owner) when module in [Read, Edit], do: send(owner, {:started, module})
  def observe(_, _, _, _), do: :ok

  for restart <- [false, true] do
    @tag restart: restart
    test "an approved proposal changes the reviewed revision once, restart=#{restart}", c do
      {review, wait} = propose(c)
      server = resume(c)
      approval = App.decision(review, :approved, "maintainer")
      wrong = %{approval | data: Map.put(approval.data, :tool_call_id, "another-call")}
      assert {:error, :wait_not_matched} = App.deliver(c.instance, c.address, review, wrong)
      assert [pending] = Server.status(server).waits
      assert pending.id == wait.id
      refute_received {:started, Edit}

      result = finish(c, review, approval)
      assert result.status == :completed
      assert result.request_id == review.match.request_id
      assert result.run_id == review.match.run_id
      assert_received {:started, Edit}
      assert_received {:started, Read}
      assert_received {:model, final}
      assert %{"status" => "written"} = output(final, "change")
      assert %{"omitted" => "replaced"} = output(final, "source")
      verify_context(final, server)
      # A later model step has closed this wait. The same Signal cannot start a new edit.
      assert {:error, :stale_wait} = App.deliver(c.instance, c.address, review, approval)
      # Even an ordinary duplicate Signal has no pending edit to approve.
      _reply = Jido.call(c.instance, c.address, approval, timeout: 15_000)
      assert Server.status(server).waits == []
      assert_files(c, @updated)
      stop(server)
    end

    @tag restart: restart
    test "an approval after the original Turn deadline starts no more work, restart=#{restart}", c do
      {review, _wait} = propose(c, @late_limit)
      timer = Process.send_after(self(), :deadline_passed, @late_limit + 25)
      assert_receive :deadline_passed, @late_limit + 2_000
      assert Process.read_timer(timer) == false
      server = resume(c)
      assert System.system_time(:millisecond) < review.expires_at_ms
      result = finish(c, review, App.decision(review, :approved, "maintainer"))

      assert %{
               status: :blocked,
               reason_code: :limits,
               reason: "maximum elapsed time reached",
               model_calls: 2,
               tool_calls: 2
             } = result

      assert_files(c, @original)
      stop(server)
    end
  end

  test "a concurrent change survives stale approval and the failed edit preserves the previous read", c do
    {review, _} = propose(c)
    newer = String.replace(@original, "do: 41", "do: 83")
    File.write!(c.source, newer)
    result = finish(c, review, App.decision(review, :approved, "maintainer"))
    assert result.status == :completed
    assert_received {:started, Edit}
    assert_received {:started, Read}
    assert_received {:model, final}
    assert %{"status" => "conflict"} = output(final, "change")
    assert output(final, "source")["content"] == @original
    verify_context(final, c.server)
    assert_files(c, newer)
    stop(c.server)
  end

  test "denial skips this edit and allows the following read", c do
    {review, _} = propose(c)
    result = finish(c, review, App.decision(review, :denied, "maintainer"))
    assert %{status: :completed, tool_errors: 1} = result
    assert_received {:started, Read}
    assert_received {:model, final}
    assert %{"error" => %{"type" => "tool_review_denied"}} = output(final, "change")
    assert output(final, "source")["content"] == @original
    verify_context(final, c.server)
    assert_files(c, @original)
    stop(c.server)
  end

  defp propose(c, limit \\ 45_000) do
    dispatch = {:named, target: {:name, Script}, delivery_mode: :async}
    services = %{project: c.root, jido_ai_dispatch: dispatch, jido_ai_inference_client: Script}
    pending = App.submit(c.server, services, limit)
    assert {:ok, %{status: :waiting, waits: [wait]} = waiting} = Server.await(pending, 15_000)
    assert_receive {:signal, %{type: "jido.ai.review.requested", data: request}}, 2_000
    assert {:ok, review} = App.proposal(c.root, waiting, request)
    assert review.path == "lib/answer.ex"
    assert review.diff =~ "-  def value, do: 41\n+  def value, do: 42"
    assert review.match.tool_call_id == "change"
    assert_received {:model, _}
    assert_received {:model, reads}
    assert output(reads, "source")["content"] == @original
    assert output(reads, "source")["revision"] == review.revision
    assert output(reads, "instructions")["content"] == @readme
    assert_received {:started, Read}
    assert_received {:started, Read}
    assert_files(c, @original)
    {review, wait}
  end

  defp resume(%{restart: false} = c), do: c.server

  defp resume(c) do
    stop(c.server)
    start_supervised!({Jido, c.opts}, id: c.instance)
    activate(c.instance, c.address)
  end

  defp activate(instance, address) do
    assert {:ok, server} = Jido.activate_agent(instance, address)
    assert :ok = Server.await_ready(server, 10_000)
    server
  end

  defp stop(server) do
    monitor = Process.monitor(server)
    stop_supervised!(__MODULE__.Instance)
    assert_receive {:DOWN, ^monitor, :process, ^server, _}, 2_000
  end

  defp finish(c, review, decision) do
    assert {:ok, %{status: :committed, reply: %{data: reply}}} = App.deliver(c.instance, c.address, review, decision)
    reply
  end

  defp verify_context(messages, server) do
    calls = for %{role: :assistant, tool_calls: calls} <- messages, call <- calls || [], do: call.id
    results = for %{role: :tool} = msg <- messages, do: msg.tool_call_id
    assert calls == ["source", "instructions", "change", "check"]
    assert results == calls
    assert %{"omitted" => "older read"} = output(messages, "instructions")
    assert output(messages, "check")["content"] == @readme
    refute messages |> Enum.find(&(&1.tool_call_id == "instructions")) |> :erlang.term_to_binary() =~ @readme

    session = Server.snapshot(server).agent.state.session
    assert {:ok, history} = Jido.AI.Thread.Projection.messages(session)
    files = for %{role: :tool, name: "read_file", output: result} <- history, do: result["content"]
    assert files == [@original, @readme, @readme]
  end

  defp output(messages, id) do
    message = Enum.find(messages, &(&1.role == :tool and &1.tool_call_id == id))
    message.metadata.tool_output
  end

  defp assert_files(c, expected) do
    assert File.read!(c.source) == expected
    assert File.read!(c.readme) == @readme
    refute_received {:started, _}
    refute_received {:model, _}
  end
end
