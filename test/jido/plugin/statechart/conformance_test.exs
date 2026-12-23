defmodule Jido.Statechart.ConformanceTest do
  use ExUnit.Case

  alias Jido.{AgentServer, Signal, Statechart}
  alias Jido.Plugin.Statechart, as: Plugin
  alias Jido.Statechart.Conformance
  alias Jido.Statechart.Conformance.HTTPListener

  describe "executable content" do
    test "routes each action outcome to its success or platform error event" do
      basic_http = "http://www.w3.org/TR/scxml/#BasicHTTPEventProcessor"

      for {action, expected} <- [
            {~s(<foreach array="count" item="item"/>), "failed"},
            {~s(<cancel sendidexpr="count"/>), "failed"},
            {~s(<cancel sendid="pending"/>), "start"},
            {~s(<send event="ping" target="#_internal"/>), "pinged"},
            {~s(<send event="ping" target="#_parent"/>), "unreachable"},
            {~s(<send event="ping" target="#_missing"/>), "unreachable"},
            {~s(<send event="ping" target="#_scxml_other"/>), "unreachable"},
            {~s(<send event="ping" target="elsewhere"/>), "failed"},
            {~s(<send event="ping" delay="-1s"/>), "failed"},
            {~s(<send event="ping" delay="5m"/>), "failed"},
            {~s(<send event="ping" delay=".5s"/>), "start"},
            {~s(<send event="ping" type="#{basic_http}" target="http://example.test"/>), "failed"},
            {~s(<send eventexpr="count"/>), "failed"},
            {~s(<log label="value" expr="missing"/>), "failed"},
            {~s(<assign location="undeclared" expr="1"/>), "failed"},
            {~s[<if cond="In(start)"><raise event="ping"/></if>], "pinged"},
            {~s(<send event="ping"><param name="p" expr="missing"/></send>), "failed"},
            {~s(<send event="ping"><param name="p" expr="count"/></send>), "start"},
            {~s[<if cond="In(other)"><raise event="other"/><elseif cond="In(start)"/><raise event="ping"/></if>],
             "pinged"}
          ] do
        session = run_actions(action)

        assert session.configuration == [expected],
               "expected #{expected} after #{action}, got #{inspect(session.configuration)}"
      end
    end

    test "foreach binds every item and index in order" do
      session =
        run_actions(~s(<foreach array="[4,5,6]" item="item" index="i"><assign location="last" expr="i"/></foreach>))

      assert session.configuration == ["start"]
      assert %{"item" => 6, "i" => 2, "last" => 2} = session.data
    end

    test "a delayed send schedules its event after the parsed delay" do
      for {delay, milliseconds} <- [{".5s", 500}, {"1.5s", 1_500}, {"250ms", 250}, {"2s", 2_000}] do
        {session, directives} = start_actions(~s(<send event="ping" delay="#{delay}"/>))

        assert session.configuration == ["start"]

        assert [%Plugin.Commit{effects: [{:send_event, "actions", %{name: "ping"}, ^milliseconds}]}] = directives,
               "expected #{delay} to schedule ping after #{milliseconds} ms, got #{inspect(directives)}"
      end
    end

    test "send stores a generated ID at its idlocation" do
      session = run_actions(~s(<send event="ping" delay="10ms" idlocation="sent"/>))

      assert session.configuration == ["start"]
      assert Jido.Id.uuid7?(session.data["sent"])
    end

    test "late binding initializes nested data only when its state is entered" do
      chart =
        Statechart.compile!("""
        <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="jido" binding="late">
          <datamodel><data id="root" expr="1"/></datamodel>
          <state id="first">
            <datamodel><data id="early" expr="2"/></datamodel>
            <transition event="next" target="second"/>
          </state>
          <state id="second">
            <datamodel><data id="late" expr="3"/></datamodel>
          </state>
        </scxml>
        """)

      agent = Plugin.agent_definition("late_binding", chart, %{}) |> Jido.Agent.instantiate!(id: "late")

      assert {:ok, agent, _} = Jido.Agent.cmd(agent, Statechart.initialization_signal(%{}))
      assert agent.state.statechart.session.data == %{"root" => 1, "early" => 2, "late" => nil}

      assert {:ok, agent, _} = Jido.Agent.cmd(agent, Signal.new!("next", %{}, source: "/test"))
      assert agent.state.statechart.session.data == %{"root" => 1, "early" => 2, "late" => 3}
    end
  end

  describe "configuration" do
    test "history restores the default, shallow, and deep configurations" do
      chart =
        Statechart.compile!("""
        <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" initial="paused">
          <state id="work">
            <history id="shallow"><transition target="a"/></history>
            <history id="deep" type="deep"><transition target="a"/></history>
            <state id="a"><transition event="advance" target="b"/></state>
            <state id="b">
              <state id="b1"><transition event="deeper" target="b2"/></state>
              <state id="b2"/>
            </state>
            <transition event="pause" target="paused"/>
          </state>
          <state id="paused">
            <transition event="resume" target="shallow"/>
            <transition event="restore" target="deep"/>
          </state>
        </scxml>
        """)

      agent = Plugin.agent_definition("history", chart, %{}) |> Jido.Agent.instantiate!(id: "history")
      {:ok, agent, _} = Jido.Agent.cmd(agent, Statechart.initialization_signal(%{}))

      steps = [
        {"resume", "a"},
        {"advance", "b1"},
        {"deeper", "b2"},
        {"pause", "paused"},
        {"resume", "b1"},
        {"deeper", "b2"},
        {"pause", "paused"},
        {"restore", "b2"}
      ]

      Enum.reduce(steps, agent, fn {event, atomic}, agent ->
        assert {:ok, agent, _} = Jido.Agent.cmd(agent, Signal.new!(event, %{}, source: "/test"))
        configuration = agent.state.statechart.session.configuration
        assert atomic in configuration, "expected #{atomic} after #{event}, got #{inspect(configuration)}"
        agent
      end)
    end

    test "a parallel state completes only after every region reaches a final state" do
      chart =
        Statechart.compile!("""
        <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0">
          <parallel id="both">
            <state id="left">
              <state id="left_busy"><transition event="left.done" target="left_done"/></state>
              <final id="left_done"/>
            </state>
            <state id="right">
              <state id="right_busy"><transition event="right.done" target="right_done"/></state>
              <final id="right_done"/>
            </state>
            <transition event="done.state.both" target="finished"/>
          </parallel>
          <final id="finished"/>
        </scxml>
        """)

      agent = Plugin.agent_definition("parallel", chart, %{}) |> Jido.Agent.instantiate!(id: "parallel")
      {:ok, agent, _} = Jido.Agent.cmd(agent, Statechart.initialization_signal(%{}))

      assert {:ok, agent, _} = Jido.Agent.cmd(agent, Signal.new!("left.done", %{}, source: "/test"))
      assert "left_done" in agent.state.statechart.session.configuration
      assert agent.state.statechart.session.status == :active

      assert {:ok, agent, _} = Jido.Agent.cmd(agent, Signal.new!("right.done", %{}, source: "/test"))
      assert agent.state.statechart.session.status == :completed
    end
  end

  defp run_actions(actions) do
    {session, _directives} = start_actions(actions)
    session
  end

  defp start_actions(actions) do
    chart =
      Statechart.compile!("""
      <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="jido">
        <datamodel>
          <data id="count" expr="1"/>
          <data id="item"/>
          <data id="i"/>
          <data id="last"/>
          <data id="sent"/>
        </datamodel>
        <state id="start">
          <onentry>#{actions}</onentry>
          <transition event="error.execution" target="failed"/>
          <transition event="error.communication" target="unreachable"/>
          <transition event="ping" target="pinged"/>
        </state>
        <state id="failed"/>
        <state id="unreachable"/>
        <state id="pinged"/>
      </scxml>
      """)

    agent = Plugin.agent_definition("actions", chart, %{}) |> Jido.Agent.instantiate!(id: "actions")
    assert {:ok, agent, directives} = Jido.Agent.cmd(agent, Statechart.initialization_signal(%{}))
    {agent.state.statechart.session, directives}
  end

  test "external events report scxml as their origin type" do
    chart =
      Statechart.compile!("""
      <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0">
        <state id="waiting">
          <onentry>
            <send event="received" type="http://www.w3.org/TR/scxml/#SCXMLEventProcessor"/>
          </onentry>
          <transition event="received" target="done"/>
        </state>
        <final id="done"/>
      </scxml>
      """)

    agent = Plugin.agent_definition("origin_type", chart, %{})

    assert :ok =
             Conformance.run(%{
               agent: agent,
               expect: %{
                 status: :completed,
                 event: %{
                   name: "received",
                   type: "external",
                   origin: "#_scxml_fixture",
                   origintype: "scxml"
                 }
               }
             })
  end

  test "a foreach loop cannot declare a system variable" do
    chart =
      Statechart.compile!("""
      <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="jido">
        <state id="waiting">
          <onentry><foreach array="[7]" item="_sessionid"/></onentry>
          <transition event="error.execution" cond="full_event" target="done"/>
        </state>
        <final id="done"/>
      </scxml>
      """)

    agent =
      Plugin.agent_definition("read_only_system_variables", chart, %{
        guards: %{"full_event" => {__MODULE__, :full_event?}}
      })

    assert :ok =
             Conformance.run(%{
               agent: agent,
               expect: %{status: :completed, data: %{}}
             })
  end

  def full_event?(%{event: event}) do
    Enum.sort(Map.keys(event)) == ~w(data invokeid name origin origintype sendid type)a
  end

  test "child finalize writes returned data to the specified locations" do
    for {attributes, params, finalize, expected} <- [
          {~s(namelist="count"), "", "<finalize/>", 7},
          {"", ~s(<param name="count" location="count"/>), "<finalize/>", 7},
          {"", ~s(<param name="count" expr="count"/>), "<finalize/>", 1},
          {~s(namelist="count"), "", "", 1},
          {"", "", ~s(<finalize><assign location="count" expr="_event.data.count"/></finalize>), 7}
        ] do
      chart =
        Statechart.compile!("""
        <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="jido">
          <datamodel><data id="count" expr="1"/></datamodel>
          <state id="waiting">
            <invoke id="child" #{attributes}>
              #{params}
              <content>
                <scxml version="1.0" datamodel="jido">
                  <datamodel><data id="count"/></datamodel>
                  <final id="done"><donedata><param name="count" expr="7"/></donedata></final>
                </scxml>
              </content>
              #{finalize}
            </invoke>
            <transition event="done.invoke.child" target="finished"/>
          </state>
          <final id="finished"/>
        </scxml>
        """)

      agent = Plugin.agent_definition("finalize", chart, %{})

      assert :ok =
               Conformance.run(%{
                 agent: agent,
                 expect: %{status: :completed, data: %{"count" => expected}}
               })
    end
  end

  test "finalize rejects a nested event raise" do
    assert_raise ArgumentError, "SCXML finalize cannot execute raise", fn ->
      Statechart.compile!("""
      <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0">
        <state id="waiting">
          <invoke src="urn:child">
            <finalize><if cond="In(waiting)"><raise event="bad"/></if></finalize>
          </invoke>
        </state>
      </scxml>
      """)
    end
  end

  test "an invoked Agent stops when its owner stops" do
    chart =
      Jido.Statechart.compile!("""
      <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0">
        <state id="waiting">
          <invoke id="child">
            <content><scxml version="1.0"><state id="running"/></scxml></content>
          </invoke>
        </state>
      </scxml>
      """)

    instance = __MODULE__.OwnedInstance
    {:ok, root} = Jido.start_link(name: instance, namespace: "statechart-owned-invoke")

    try do
      parent = Jido.Plugin.Statechart.agent_definition("ownership_test", chart, %{})
      assert {:ok, server} = Jido.start_agent(instance, parent, id: "parent")
      assert {:ok, %{status: :committed}} = Jido.Statechart.initialize(server)
      assert {:ok, _status} = Jido.AgentServer.quiesce(server)

      child = Jido.Statechart.session(server).invocations["waiting"].child
      pid = Jido.whereis_agent(instance, child)
      monitor = Process.monitor(pid)
      assert :ok = Jido.stop_agent(instance, server)
      assert_receive {:DOWN, ^monitor, :process, ^pid, {:shutdown, :parent_down}}, 1_000
    after
      Supervisor.stop(root)
    end
  end

  test "child completion retries after the parent queue fills" do
    instance = __MODULE__.CompletionInstance

    {:ok, root} =
      Jido.start_link(name: instance, namespace: "statechart-completion", max_tasks: 1)

    handler = make_ref()

    assert :ok =
             :telemetry.attach_many(
               handler,
               [[:jido, :statechart, :log], [:jido, :statechart, :completion_retry]],
               &__MODULE__.observe_completion/4,
               {self(), instance}
             )

    try do
      child_start = ~s(<state id="running"><transition event="finish" target="finished"/></state>)
      agent = completion_parent(child_start)

      assert {:ok, parent} =
               Jido.start_agent(instance, agent, id: "gated_parent", max_postponed_signals: 0)

      assert {:ok, %{status: :committed}} = Statechart.initialize(parent)
      assert {:ok, _status} = AgentServer.quiesce(parent)
      assert {:ok, _status} = AgentServer.resume(parent)

      child_id = Statechart.session(parent).invocations["waiting"].child
      child = Jido.whereis_agent(instance, child_id)
      assert is_pid(child)
      monitor = Process.monitor(child)

      assert {:ok, %{status: :committed}} =
               AgentServer.call(parent, Signal.new!("hold", %{}, source: "/test"))

      assert_receive {:parent_held, gate}, 1_000

      try do
        assert {:ok, %{status: :committed}} =
                 AgentServer.call(child, Signal.new!("finish", %{}, source: "/test"))

        assert_receive {:completion_retry, ^parent, ^child_id, 0}, 1_000

        assert {:ok, %{status: :committed}} =
                 AgentServer.call(child, Signal.new!("probe", %{}, source: "/test"), timeout: 1_000)

        assert %{state: "waiting", data: %{"count" => 0}} = Statechart.session(parent)
      after
        send(gate, :release_parent)
      end

      assert_receive {:DOWN, ^monitor, :process, ^child, _reason}, 2_000
      assert_completed_invocation(parent)

      assert {:ok, fast_parent} =
               Jido.start_agent(instance, completion_parent(""), id: "fast_parent")

      assert {:ok, %{status: :committed}} = Statechart.initialize(fast_parent)
      assert_receive {:parent_finished, "fast_parent"}, 2_000
      assert {:ok, _status} = AgentServer.quiesce(fast_parent)
      assert_completed_invocation(fast_parent)

      assert Enum.sort(Jido.list_agents(instance)) == [
               {"fast_parent", fast_parent},
               {"gated_parent", parent}
             ]
    after
      :telemetry.detach(handler)
      Supervisor.stop(root)
    end
  end

  defp completion_parent(child_start) do
    chart =
      Statechart.compile!("""
      <scxml xmlns="http://www.w3.org/2005/07/scxml" xmlns:j="urn:jido:statechart:1"
             version="1.0" datamodel="jido">
        <datamodel><data id="count" expr="0"/></datamodel>
        <state id="waiting">
          <invoke id="child">
            <content>
              <scxml version="1.0">
                #{child_start}
                <final id="finished"><onexit><send target="#_parent" event="reply"/></onexit></final>
              </scxml>
            </content>
          </invoke>
          <transition event="hold"><log label="hold parent"/></transition>
          <transition event="reply"><j:action id="count"/></transition>
          <transition event="done.invoke.child" target="finished"/>
        </state>
        <final id="finished"><onentry><log label="parent finished"/></onentry></final>
      </scxml>
      """)

    Plugin.agent_definition("completion_test", chart, %{
      actions: %{"count" => __MODULE__.CountReply}
    })
  end

  defp assert_completed_invocation(parent) do
    assert %{
             status: :completed,
             state: "finished",
             data: %{"count" => 1},
             invocations: invocations,
             event: %{name: "done.invoke.child"}
           } = Statechart.session(parent)

    assert invocations == %{}
  end

  def observe_completion(
        [:jido, :statechart, :log],
        _measurements,
        %{label: "hold parent", instance: instance, agent: "gated_parent"},
        {test, instance}
      ) do
    send(test, {:parent_held, self()})

    receive do
      :release_parent -> :ok
    after
      3_000 -> :ok
    end
  end

  def observe_completion(
        [:jido, :statechart, :log],
        _measurements,
        %{label: "parent finished", instance: instance, agent: "fast_parent"},
        {test, instance}
      ),
      do: send(test, {:parent_finished, "fast_parent"})

  def observe_completion(
        [:jido, :statechart, :completion_retry],
        _measurements,
        %{parent: parent, child: child, limit: limit},
        {test, _instance}
      ),
      do: send(test, {:completion_retry, parent, child, limit})

  def observe_completion(_event, _measurements, _metadata, _config), do: :ok

  defmodule CountReply do
    use Jido.Action, name: "count_child_reply"

    @impl true
    def run(params, _context), do: {:ok, %{"count" => params["count"] + 1}}
  end

  test "leaving an invoking state runs the child's exit handler before it stops" do
    Process.register(self(), __MODULE__.NotifyExit)

    chart =
      Statechart.compile!("""
      <scxml xmlns="http://www.w3.org/2005/07/scxml" xmlns:j="urn:jido:statechart:1"
             version="1.0">
        <state id="waiting">
          <invoke id="child">
            <content>
              <scxml version="1.0">
                <state id="running"><onexit><j:action id="notify"/></onexit></state>
              </scxml>
            </content>
          </invoke>
          <transition event="leave" target="done"/>
        </state>
        <final id="done"/>
      </scxml>
      """)

    agent =
      Plugin.agent_definition("exit_handler", chart, %{
        actions: %{"notify" => __MODULE__.NotifyExit}
      })

    assert :ok =
             Conformance.run(%{
               agent: agent,
               events: ["leave"],
               expect: %{status: :completed, invocations: %{}},
               agent_count: 1
             })

    assert_receive :child_exited
  end

  defmodule NotifyExit do
    use Jido.Action, name: "notify_child_exit"

    @impl true
    def run(_params, _context) do
      send(Process.whereis(__MODULE__), :child_exited)
      {:ok, %{}}
    end
  end

  test "a failed child initialization clears its invocation and raises a chart error" do
    chart =
      Statechart.compile!("""
      <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0">
        <state id="waiting">
          <invoke id="child" src="urn:test:child"/>
          <transition event="error.execution" target="recovered"/>
        </state>
        <final id="recovered"/>
      </scxml>
      """)

    child = Jido.Agent.define!(%{name: "no_chart"})

    agent =
      Plugin.agent_definition("failed_child", chart, %{invokes: %{"urn:test:child" => child}})

    assert :ok =
             Conformance.run(%{
               agent: agent,
               expect: %{state: "recovered", status: :completed, invocations: %{}},
               agent_count: 1
             })
  end

  test "send preserves raw text and empty data across a Signal" do
    for {content, expected} <- [{"", nil}, {"<content>  padded  </content>", "  padded  "}] do
      chart =
        Statechart.compile!("""
        <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="jido">
          <datamodel><data id="event_name" expr="&quot;message&quot;"/></datamodel>
          <state id="waiting">
            <onentry><send eventexpr="event_name">#{content}</send></onentry>
            <transition event="message" target="finished"/>
          </state>
          <final id="finished"/>
        </scxml>
        """)

      agent = Plugin.agent_definition("send_contents", chart, %{})

      event = %{
        name: "message",
        type: "external",
        data: expected,
        origin: "#_scxml_fixture",
        origintype: "scxml"
      }

      assert :ok = Conformance.run(%{agent: agent, expect: %{status: :completed, event: event}})
    end
  end

  test "Basic HTTP posts become chart events with decoded form values" do
    instance = __MODULE__.BasicHTTPInstance
    start_supervised!({Jido, name: instance, namespace: "statechart-basic-http"})

    chart =
      Statechart.compile!("""
      <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0">
        <state id="waiting"><transition event="order.placed" target="placed"/></state>
        <state id="placed"><transition event="POST" target="raw"/></state>
        <state id="raw"/>
      </scxml>
      """)

    assert {:ok, server} = Statechart.spawn(instance, chart, id: "http")

    form = "_scxmleventname=order.placed&qty=3&note=hi&tag=a&tag=b&doc=%7B%22id%22%3A1%7D"
    assert :ok = Jido.Statechart.BasicHTTP.receive_post(server, form)
    placed = Jido.Test.Eventually.eventually(fn -> session_in(server, "placed") end, timeout: 2_000)
    assert placed.event.data == %{"qty" => 3, "note" => "hi", "tag" => ["a", "b"], "doc" => %{"id" => 1}}

    assert :ok = Jido.Statechart.BasicHTTP.receive_post(server, "plain body", "text/plain; charset=utf-8")
    raw = Jido.Test.Eventually.eventually(fn -> session_in(server, "raw") end, timeout: 2_000)
    assert raw.event.name == "POST"
    assert raw.event.data == %{body: "plain body"}

    assert {:error, reason} = Jido.Statechart.BasicHTTP.receive_post(server, "_scxmleventname=")
    assert reason =~ "at least 1 character"
  end

  defp session_in(server, state) do
    session = Statechart.session(server)
    if state in session.configuration, do: session
  end

  test "failed HTTP delivery raises error.communication for immediate and delayed sends" do
    assert {:ok, listener} = HTTPListener.start(self())

    try do
      port = :httpd.info(listener, [:port])[:port]

      for delay <- ["0", "1ms"] do
        chart =
          Statechart.compile!("""
          <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0">
            <state id="waiting">
              <onentry>
                <send event="test" delay="#{delay}" target="http://127.0.0.1:#{port}/missing"
                      type="http://www.w3.org/TR/scxml/#BasicHTTPEventProcessor"/>
              </onentry>
              <transition event="error.communication" target="recovered"/>
            </state>
            <final id="recovered"/>
          </scxml>
          """)

        agent = Plugin.agent_definition("failed_http", chart, %{})
        assert :ok = Conformance.run(%{agent: agent, expect: %{state: "recovered"}, http: true})
      end
    after
      :inets.stop(:httpd, listener)
    end
  end

  @tag :tmp_dir
  test "a template that reaches fail produces a failed verdict", %{tmp_dir: tmp} do
    path = Path.join(tmp, "fails.txml")

    File.write!(path, """
    <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0"
           xmlns:test="http://www.w3.org/2005/scxml-conformance" initial="test">
      <state id="test"><transition test:targetfail=""/></state>
      <test:pass/>
      <test:fail/>
    </scxml>
    """)

    assert {:fail, :fixture_reached_fail} = Conformance.w3c(path)
  end

  @tag :tmp_dir
  test "unsupported template markup produces a skip", %{tmp_dir: tmp} do
    path = Path.join(tmp, "unsupported.txml")

    File.write!(path, """
    <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0"
           xmlns:test="http://www.w3.org/2005/scxml-conformance">
      <test:script/>
      <state id="test"><transition test:targetpass=""/></state>
      <test:pass/>
      <test:fail/>
    </scxml>
    """)

    assert {:skip, reason} = Conformance.w3c(path)
    assert reason =~ "script"
  end

  @tag :tmp_dir
  test "missing template produces a file error", %{tmp_dir: tmp} do
    assert {:error, reason} = Conformance.w3c(Path.join(tmp, "missing.txml"))
    assert reason =~ "no such file or directory"
  end

  @tag :tmp_dir
  test "a template must reach a verdict to pass", %{tmp_dir: tmp} do
    path = Path.join(tmp, "no-verdict.txml")

    File.write!(path, """
    <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0"
           xmlns:conf="http://www.w3.org/2005/scxml-conformance">
      <final id="finished"/>
      <conf:pass/>
      <conf:fail/>
    </scxml>
    """)

    assert {:fail, {:missing_fixture_verdict, "finished"}} = Conformance.w3c(path)
  end

  @tag :tmp_dir
  test "a raw SCXML file cannot act as a W3C template without its verdict markers", %{
    tmp_dir: tmp
  } do
    path = Path.join(tmp, "plain.txml")

    File.write!(path, """
    <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0">
      <final id="finished"/>
    </scxml>
    """)

    assert {:skip, reason} = Conformance.w3c(path)
    assert reason =~ "pass and fail marker"
  end
end
