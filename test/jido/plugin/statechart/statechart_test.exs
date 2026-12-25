defmodule Jido.StatechartTest do
  use Covenant.Case, component: "jido.plugin.statechart", async: true

  alias Jido.{Agent, AgentServer, Signal}
  alias Jido.Statechart

  defmodule Chart do
    use Jido.Statechart,
      chart: ~SCXML"""
      <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0">
        <state id="ready">
          <transition event="touch"/>
          <transition event="finish stop.*" target="completed"/>
        </state>
        <final id="completed"/>
      </scxml>
      """
  end

  defmodule FixtureAgent do
    use Jido.Agent,
      name: "statechart_test",
      plugins: [{Jido.Plugin.Statechart, %{chart: Chart}}]

    routes do
      route("**", Jido.Plugin.Statechart.Route)
    end
  end

  defmodule ApprovalChart do
    use Jido.Statechart,
      chart: ~SCXML"""
      <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" initial="pending">
        <state id="pending">
          <transition event="order.approved" target="approved"/>
        </state>
        <final id="approved"/>
      </scxml>
      """
  end

  @tag obligation: "jido.plugin.statechart.I2"
  test "spawn starts an initialized order approval Agent" do
    instance = __MODULE__.ApprovalInstance
    start_supervised!({Jido, name: instance, namespace: "statechart-approval"})

    assert {:ok, order} = Statechart.spawn(instance, ApprovalChart, id: "order-42")
    assert is_pid(order)
    assert %{state: "pending", status: :active} = Statechart.session(order)
    assert {:error, _reason} = Statechart.spawn(instance, ApprovalChart, id: "order-42")
    assert Jido.whereis_agent(instance, "order-42") == order

    signal = Signal.new!("order.approved", %{}, source: "/orders")
    assert {:ok, %{status: :committed}} = AgentServer.call(order, signal)
    assert %{state: "approved", status: :completed} = Statechart.session(order)
  end

  @tag obligation: "jido.plugin.statechart.I2"
  test "spawn stops the Agent when a compiled chart fails to initialize" do
    instance = __MODULE__.FailedSpawnInstance
    start_supervised!({Jido, name: instance, namespace: "statechart-failed-spawn"})

    assert {:ok, chart} =
             Statechart.compile(document(~s(<state id="loop"><transition target="loop"/></state>)))

    assert {:error, {:statechart_initialization, {:ok, %{status: :failed}}}} =
             Statechart.spawn(instance, chart, id: "failed")

    assert Jido.whereis_agent(instance, "failed") == nil
  end

  @tag obligation: "jido.plugin.statechart.I3"
  test "a chart must initialize before use and stops processing events when complete" do
    agent = FixtureAgent.instantiate!(id: "chart")
    init = Statechart.initialization_signal(%{})
    malformed_init = Signal.new!("statechart.initialize", %{}, source: "/test")
    touch = Signal.new!("touch", %{}, source: "/test")
    finish = Signal.new!("stop.review", %{}, source: "/test")

    assert {:error, _reason} = Agent.cmd(agent, malformed_init)
    assert {:error, _reason} = Agent.cmd(agent, finish)
    assert {:ok, ready, _directives} = Agent.cmd(agent, init)
    assert {:error, _reason} = Agent.cmd(ready, init)
    assert {:ok, touched, _directives} = Agent.cmd(ready, touch)
    assert touched.state.statechart.session.state == "ready"
    assert touched.state.statechart.session.event.name == "touch"
    assert {:ok, completed, _directives} = Agent.cmd(touched, finish)
    assert completed.state.statechart.session.status == :completed
    assert {:ok, ^completed, []} = Agent.cmd(completed, finish)
  end

  @tag obligation: "jido.plugin.statechart.I1"
  test "runtime compilation returns a typed error for invalid input and unsupported charts" do
    xml = document(~s(<state id="ready"/>))
    assert {:ok, %{initial: ["ready"]}} = Statechart.compile(xml)

    for input <- [:not_xml, "<broken", String.replace(xml, ~s(version="1.0"), ~s(version="2.0"))] do
      assert {:error, %Statechart.Error.InvalidChart{} = error} = Statechart.compile(input)
      assert Exception.message(error) =~ "Invalid SCXML chart:"
    end

    missing_condition = document(~s(<state id="ready"><onentry><if/></onentry></state>))

    assert {:error, %Statechart.Error.InvalidChart{reason: "missing SCXML cond"}} =
             Statechart.compile(missing_condition)
  end

  @tag obligation: "jido.plugin.statechart.I1"
  test "the compiler rejects unknown transition targets and duplicate IDs" do
    assert_raise ArgumentError, ~r/unknown SCXML transition target/, fn ->
      Statechart.compile!(document(~s(<state id="s"><transition target="missing"/></state>)))
    end

    assert_raise ArgumentError, ~r/duplicate SCXML state id/, fn ->
      Statechart.compile!(document(~s(<state id="s"/><final id="s"/>)))
    end

    assert_raise ArgumentError, ~r/initial state does not exist/, fn ->
      Statechart.compile!(document(""))
    end
  end

  @tag obligation: "jido.plugin.statechart.I1"
  test "the compiler rejects initial targets outside their compound state" do
    for target <- ["", "parent", "outside"] do
      assert_raise ArgumentError, ~r/invalid SCXML initial target/, fn ->
        Statechart.compile!(
          document(~s(<state id="parent" initial="#{target}"><state id="child"/></state><state id="outside"/>))
        )
      end
    end
  end

  @tag obligation: "jido.plugin.statechart.I1"
  test "multiple targets require distinct parallel regions" do
    for markup <- [
          ~s(<state id="parent" initial="a b"><state id="a"/><state id="b"/></state>),
          ~s(<state id="parent"><transition target="a b"/><state id="a"/><state id="b"/></state>),
          """
          <state id="start"><transition target="previous a2"/></state>
          <parallel id="p">
            <history id="previous" type="deep"><transition target="a1 b1"/></history>
            <state id="a"><state id="a1"/><state id="a2"/></state>
            <state id="b"><state id="b1"/></state>
          </parallel>
          """
        ] do
      assert_raise ArgumentError, ~r/separate parallel regions/, fn ->
        Statechart.compile!(document(markup))
      end
    end
  end

  @tag obligation: "jido.plugin.statechart.I3"
  test "initialization keeps caller values literal and applies overrides only at the root" do
    chart =
      Statechart.compile!("""
      <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="jido">
        <datamodel><data id="input" expr="0"/></datamodel>
        <state id="ready"><datamodel><data id="nested" expr="42"/></datamodel></state>
      </scxml>
      """)

    agent =
      Jido.Plugin.Statechart.agent_definition("literal_input", chart, %{})
      |> Agent.instantiate!(id: "literal")

    input = {:invalid_expression, "literal tuple"}
    signal = Statechart.initialization_signal(%{"input" => input, "nested" => 7})

    assert {:ok, agent, _} = Agent.cmd(agent, signal)

    assert %{data: %{"input" => ^input, "nested" => 42}, event: nil} =
             agent.state.statechart.session
  end

  @tag obligation: "jido.plugin.statechart.I3"
  test "a guard that cannot evaluate queues an error and permits the next transition" do
    chart =
      Statechart.compile!(
        document("""
        <state id="ready">
          <transition cond="missing_guard" target="fail"/>
          <transition target="recover"/>
        </state>
        <state id="recover"><transition event="error.execution" target="pass"/></state>
        <final id="fail"/>
        <final id="pass"/>
        """)
      )

    agent =
      Jido.Plugin.Statechart.agent_definition("guard_error", chart, %{})
      |> Agent.instantiate!(id: "guard")

    assert {:ok, agent, _} = Agent.cmd(agent, Statechart.initialization_signal(%{}))

    assert %{status: :completed, state: "pass", event: %{name: "error.execution"}} =
             agent.state.statechart.session
  end

  @tag obligation: "jido.plugin.statechart.I3"
  test "a top-level final runs its exit handler before it returns data" do
    chart =
      Statechart.compile!("""
      <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="jido">
        <datamodel><data id="count" expr="1"/></datamodel>
        <final id="finished">
          <onexit><assign location="count" expr="2"/></onexit>
          <donedata><param name="count" location="count"/></donedata>
        </final>
      </scxml>
      """)

    agent =
      Jido.Plugin.Statechart.agent_definition("terminal_exit", chart, %{})
      |> Agent.instantiate!(id: "terminal")

    assert {:ok, completed, _} = Agent.cmd(agent, Statechart.initialization_signal(%{}))

    assert %{
             state: "finished",
             status: :completed,
             configuration: [],
             completion: %{"count" => 2}
           } =
             completed.state.statechart.session
  end

  @tag obligation: "jido.plugin.statechart.I3"
  test "a failed if condition queues an error and evaluates the next branch" do
    chart =
      Statechart.compile!("""
      <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="jido">
        <datamodel><data id="choice"/><data id="followed"/></datamodel>
        <state id="ready">
          <onentry>
            <if cond="missing">
              <assign location="choice" expr="1"/>
              <else/>
              <assign location="choice" expr="2"/>
            </if>
            <assign location="followed" expr="true"/>
          </onentry>
          <transition event="error.execution" target="pass"/>
        </state>
        <final id="pass"/>
      </scxml>
      """)

    agent = Jido.Plugin.Statechart.agent_definition("if_error", chart, %{})
    agent = Agent.instantiate!(agent, id: "if")
    assert {:ok, agent, _} = Agent.cmd(agent, Statechart.initialization_signal(%{}))

    assert %{state: "pass", data: %{"choice" => 2, "followed" => true}} =
             agent.state.statechart.session
  end

  @tag obligation: "jido.plugin.statechart.I3"
  test "an empty foreach declares missing variables and keeps existing values" do
    chart =
      Statechart.compile!("""
      <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="jido">
        <datamodel><data id="items" expr="[]"/><data id="index" expr="8"/></datamodel>
        <state id="ready">
          <onentry>
            <foreach array="items" item="item" index="index">
              <assign location="index" expr="0"/>
            </foreach>
          </onentry>
        </state>
      </scxml>
      """)

    agent = Jido.Plugin.Statechart.agent_definition("empty_foreach", chart, %{})
    agent = Agent.instantiate!(agent, id: "foreach")
    assert {:ok, agent, _} = Agent.cmd(agent, Statechart.initialization_signal(%{}))
    assert %{"item" => nil, "index" => 8} = agent.state.statechart.session.data
  end

  @tag obligation: "jido.plugin.statechart.I3"
  test "selected transition actions run in XML document order" do
    chart =
      Statechart.compile!("""
      <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="jido">
        <datamodel><data id="count"/></datamodel>
        <parallel id="parent">
          <transition event="write"><assign location="count" expr="1"/></transition>
          <state id="first">
            <transition event="write"><assign location="count" expr="2"/></transition>
          </state>
          <state id="second"/>
        </parallel>
      </scxml>
      """)

    agent =
      Jido.Plugin.Statechart.agent_definition("transition_order", chart, %{})
      |> Agent.instantiate!(id: "parallel")

    assert {:ok, agent, _} = Agent.cmd(agent, Statechart.initialization_signal(%{}))
    assert {:ok, agent, _} = Agent.cmd(agent, Signal.new!("write", %{}, source: "/test"))
    assert agent.state.statechart.session.data["count"] == 2
  end

  @tag obligation: "jido.plugin.statechart.I1"
  test "the compiler rejects XML outside the supported subset" do
    unsupported = Jido.Statechart.SCXML.Unsupported

    error = unsupported.exception("unsupported feature")
    assert error.__struct__ == unsupported
    assert error.__exception__
    assert Exception.message(error) == "unsupported feature"
    assert error == unsupported.exception(message: "unsupported feature")
    assert_raise KeyError, fn -> unsupported.exception(unknown: :option) end

    assert_raise unsupported, ~r/document types/, fn ->
      Statechart.compile!("<!DOCTYPE scxml>" <> document(~s(<state id="s"/>)))
    end

    assert_raise unsupported, ~r/state element/, fn ->
      Statechart.compile!(document(~s(<state id="s"><script/></state>)))
    end

    assert_raise ArgumentError, ~r/invalid SCXML initial declaration/, fn ->
      Statechart.compile!(document(~s(<state id="s" initial="child"/>)))
    end

    assert_raise unsupported, ~r/unexpected text/, fn ->
      Statechart.compile!(document(~s(<state id="s">invalid</state>)))
    end

    assert_raise ArgumentError, ~r/expected an SCXML root/, fn ->
      Statechart.compile!("<state/>")
    end

    assert_raise ArgumentError, fn ->
      Statechart.compile!("<scxml")
    end

    assert_raise ArgumentError, ~r/missing SCXML id/, fn ->
      Statechart.compile!(document(~s(<state id=""/>)))
    end
  end

  @tag obligation: "jido.plugin.statechart.I1"
  test "the sigil rejects modifiers and non-literal input" do
    assert_raise ArgumentError, ~r/no modifiers/, fn ->
      Code.eval_string(~S(import Jido.Statechart; ~SCXML"<state/>"x))
    end

    assert_raise ArgumentError, ~r/literal XML/, fn ->
      Code.eval_quoted(
        quote do
          require Jido.Statechart
          Jido.Statechart.sigil_SCXML(System.get_env("SCXML"), [])
        end
      )
    end
  end

  @tag obligation: "jido.plugin.statechart.I1"
  test "the XML reader resolves prefixes and preserves ordered text" do
    chart =
      Statechart.compile!("""
      <s:scxml xmlns:s="http://www.w3.org/2005/07/scxml" version="1.0">
        <s:final id="finished">
          <s:donedata><s:content>α<![CDATA[β]]>&amp;γ</s:content></s:donedata>
        </s:final>
      </s:scxml>
      <!-- trailing comment -->
      """)

    assert chart.states["finished"].completion == "αβ&γ"
  end

  @tag obligation: "jido.plugin.statechart.I1"
  test "the XML reader rejects undeclared prefixes and content after the root" do
    for xml <- [document(~s(<p:state id="s"/>)), document(~s(<state p:id="s"/>))] do
      assert_raise ArgumentError, ~r/undeclared namespace prefix p/, fn ->
        Statechart.compile!(xml)
      end
    end

    assert_raise ArgumentError, ~r/expected one XML document/, fn ->
      Statechart.compile!(document(~s(<state id="s"/>)) <> "<other/>")
    end
  end

  @tag obligation: "jido.plugin.statechart.I1"
  test "the XML reader rejects a DOCTYPE in UTF-16" do
    xml = "<!DOCTYPE scxml [<!ELEMENT scxml ANY>]>" <> document(~s(<state id="s"/>))
    utf16 = <<0xFF, 0xFE>> <> :unicode.characters_to_binary(xml, :utf8, {:utf16, :little})

    assert_raise Jido.Statechart.SCXML.Unsupported, ~r/document types/, fn ->
      Statechart.compile!(utf16)
    end
  end

  @tag obligation: "jido.plugin.statechart.I1"
  test "the compiler rejects unsupported literal invoke types" do
    unsupported = Jido.Statechart.SCXML.Unsupported

    assert_raise unsupported, ~r/invoke type/, fn ->
      Statechart.compile!(document(~s(<state id="s"><invoke id="one" src="urn:child" type="other"/></state>)))
    end
  end

  @tag obligation: "jido.plugin.statechart.I3"
  test "an eventless loop fails its turn without changing the session" do
    chart =
      Statechart.compile!(document(~s(<state id="loop"><transition target="loop"/></state>)))

    plugin = Jido.Plugin.Statechart

    agent =
      Agent.define!(%{
        name: "statechart_loop",
        plugins: [%{id: plugin.id(), provider: plugin, vsn: plugin.vsn(), data: %{chart: chart}}]
      })
      |> Agent.instantiate!(id: "loop")

    assert {:error, _reason} = Agent.cmd(agent, Statechart.initialization_signal(%{}))
    assert agent.state.statechart.session == nil
  end

  @tag obligation: "jido.plugin.statechart.I1"
  test "compile/1 reports the exact reason for each invalid chart structure" do
    jido = ~s(datamodel="jido")
    invoke_state = &~s(<state id="s">#{&1}</state>)

    for {attributes, content, reason} <- [
          {"",
           ~s(<state id="p"><history id="h"><transition target="q"/></history><state id="c"/></state><state id="q"/>),
           ~s(invalid SCXML history target "q")},
          {"",
           ~s(<state id="p"><history id="h" type="deep"><transition target="q"/></history><state id="c"/></state><state id="q"/>),
           ~s(invalid SCXML history target "q")},
          {"", ~s(<state id="p"><history id="h" type="wide"><transition target="c"/></history><state id="c"/></state>),
           "history type wide"},
          {~s(binding="sometimes"), ~s(<state id="s"/>), "binding sometimes"},
          {~s(datamodel="ecmascript"), ~s(<state id="s"/>), "data model ecmascript"},
          {"", ~s(<parallel id="p"/>), "SCXML parallel must have children"},
          {"", ~s(<final id="f"><donedata/><donedata/></final>), "final state content"},
          {"", ~s(<transition target="s"/><state id="s"/>),
           ~s(top-level element {"http://www.w3.org/2005/07/scxml", "transition"})},
          {"", ~s(<state id="p"><initial><transition event="x" target="c"/></initial><state id="c"/></state>),
           "invalid SCXML initial transition"},
          {"", ~s(<state id="p"><initial/><state id="c"/></state>), "SCXML initial requires one transition"},
          {"", ~s(<state id="p"><initial><log/></initial><state id="c"/></state>),
           ~s(state element {"http://www.w3.org/2005/07/scxml", "log"})},
          {jido, ~s(<datamodel><data id="d" expr="1">2</data></datamodel><state id="s"/>),
           "SCXML data requires at most one src, expr, or inline value"},
          {jido, ~s(<datamodel><value/></datamodel><state id="s"/>),
           ~s(data model element {"http://www.w3.org/2005/07/scxml", "value"})},
          {jido, ~s(<datamodel><data id="d"/><data id="d"/></datamodel><state id="s"/>), "duplicate SCXML data id d"},
          {"", ~s(<datamodel><data id="d"/></datamodel><state id="s"/>), "data model declaration"},
          {"", invoke_state.(~s(<invoke id="i" idlocation="l" src="child"/>)),
           "SCXML invoke requires at most one id or idlocation"},
          {"", invoke_state.(~s(<invoke src="child" namelist="a"><param name="b" expr="1"/></invoke>)),
           "SCXML invoke requires either namelist or param elements"},
          {"", invoke_state.(~s(<invoke autoforward="maybe" src="child"/>)), "invoke autoforward"},
          {"", invoke_state.(~s(<invoke/>)), "invoke source"},
          {"", invoke_state.(~s(<invoke><content><state/></content></invoke>)), "expected one inline SCXML chart"},
          {"", invoke_state.(~s(<invoke src="child"><finalize/><finalize/></invoke>)),
           "SCXML invoke allows one finalize element"},
          {"", invoke_state.(~s(<invoke src="child"><finalize><raise event="x"/></finalize></invoke>)),
           "SCXML finalize cannot execute raise"},
          {"",
           invoke_state.(
             ~s|<invoke src="child"><finalize><if cond="In(s)"><foreach array="a" item="i"><send event="x"/></foreach></if></finalize></invoke>|
           ), "SCXML finalize cannot execute send"},
          {"", ~s|<state id="s"><transition cond="In(a b)"/></state>|, ~s|SCXML condition "In(a b)"|},
          {"", ~s(<state id="s"><onentry><script/></onentry></state>),
           ~s(executable element {"http://www.w3.org/2005/07/scxml", "script"})},
          {"", ~s(<state id="s"><onentry><if/></onentry></state>), "missing SCXML cond"},
          {"", ~s(<state id="s"><onentry><send id="a" idlocation="b" event="x"/></onentry></state>),
           "SCXML send requires at most one id or idlocation"},
          {"", ~s(<state id="s"><onentry><send event="x" eventexpr="y"/></onentry></state>),
           "SCXML element requires at most one event or eventexpr"},
          {"", ~s(<state id="s"><onentry><cancel/></onentry></state>), "missing SCXML sendid"},
          {"", ~s(<state id="s"><onentry><raise event="x">body</raise></onentry></state>), "unexpected text"},
          {"", ~s(<state id="s"><onentry><raise event="x"><log/></raise></onentry></state>),
           ~s(content inside {"http://www.w3.org/2005/07/scxml", "raise"})},
          {"", ~s(<state id="s"><onentry><send event="x"><param name="p"/></send></onentry></state>),
           "SCXML param requires one expr or location"},
          {"", ~s(<final id="f"><donedata><value/></donedata></final>),
           ~s(data content {"http://www.w3.org/2005/07/scxml", "value"})},
          {"", ~s(<state xmlns:x="urn:x" x:id="s"/>),
           ~s(attribute {"urn:x", "id"} on {"http://www.w3.org/2005/07/scxml", "state"})},
          {"", ~s(<state id="s" color="red"/>), "attribute color on {\"http://www.w3.org/2005/07/scxml\", \"state\"}"}
        ] do
      xml = ~s(<scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" #{attributes}>#{content}</scxml>)

      assert {:error, %Statechart.Error.InvalidChart{reason: ^reason}} = Statechart.compile(xml),
             "expected #{inspect(reason)} for #{content}"
    end
  end

  @tag obligation: "jido.plugin.statechart.I1"
  test "the compiler names anonymous states and reads inline data values" do
    chart =
      Statechart.compile!("""
      <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="jido" binding="early">
        <datamodel><data id="list">[1, 2]</data><data id="ref">list</data></datamodel>
        <state><state/><parallel><state/></parallel></state>
      </scxml>
      """)

    assert chart.initial == ["@state.0"]
    assert chart.binding == :early
    assert chart.states["@state.0"].children == ["@state.0.0", "@state.0.1"]
    assert chart.states["@state.0.1"].kind == :parallel
    assert chart.states["@state.0.1.0"].parent == "@state.0.1"

    assert chart.data == [
             {"list", [1, 2]},
             {"ref", %Jido.Statechart.SCXML.Reference{scope: :data, key: "list"}}
           ]
  end

  @tag obligation: "jido.plugin.statechart.I1"
  test "SCXML helpers parse durations, literals, and system references" do
    alias Jido.Statechart.SCXML
    alias Jido.Statechart.SCXML.Reference

    assert SCXML.event_processor() == "http://www.w3.org/TR/scxml/#SCXMLEventProcessor"
    assert SCXML.event_fields()["sendid"] == :sendid
    assert map_size(SCXML.event_fields()) == 7
    assert "scxml" in SCXML.invoke_types() and nil in SCXML.invoke_types()
    assert SCXML.location("owner") == "#_scxml_owner"

    for {input, expected} <- [
          {nil, {:ok, 0}},
          {"0", {:ok, 0}},
          {25, {:ok, 25}},
          {4_294_967_295, {:ok, 4_294_967_295}},
          {4_294_967_296, :error},
          {-1, :error},
          {"1.5s", {:ok, 1_500}},
          {".5s", {:ok, 500}},
          {"20ms", {:ok, 20}},
          {"2.4ms", {:ok, 2}},
          {"4294968s", :error},
          {"-1ms", :error},
          {"10", :error},
          {"1m", :error},
          {"soon", :error},
          {1.5, :error}
        ] do
      assert SCXML.duration(input) == expected, "duration(#{inspect(input)})"
    end

    assert SCXML.literal!(nil) == nil
    assert SCXML.literal!(~s({"a": [1, true]})) == %{"a" => [1, true]}

    assert_raise Jido.Statechart.SCXML.Unsupported, ~s(data expression "a +"), fn ->
      SCXML.literal!("a +")
    end

    assert SCXML.system_reference("_sessionid") == %Reference{scope: :session, key: :owner}
    assert SCXML.system_reference("_name") == %Reference{scope: :session, key: :name}
    assert SCXML.system_reference("_event") == %Reference{scope: :event, key: []}
    assert SCXML.system_reference("_ioprocessors") == %Reference{scope: :ioprocessors, key: []}
    assert SCXML.param_data([]) == nil
    assert SCXML.param_data([{"a", 1}, {"b", 2}, {"a", 3}]) == %{"a" => [1, 3], "b" => 2}
  end

  describe "session transitions" do
    @describetag obligation: "jido.plugin.statechart.I3"

    test "if, elseif, and else choose the first matching branch" do
      agent =
        start_chart("""
        <state id="ready">
          <onentry>
            <if cond="In(elsewhere)">
              <log label="branch" expr="&quot;if&quot;"/>
              <elseif cond="In(ready)"/>
              <log label="branch" expr="&quot;elseif&quot;"/>
              <else/>
              <log label="branch" expr="&quot;else&quot;"/>
            </if>
            <if cond="In(elsewhere)">
              <log label="branch" expr="&quot;skipped&quot;"/>
            </if>
            <assign location="_event" expr="1"/>
          </onentry>
          <transition event="error.execution" target="elsewhere"/>
        </state>
        <state id="elsewhere"/>
        """)

      assert effects(agent) == [{:log, "branch", "elseif"}]
      assert session(agent).state == "elsewhere"
    end

    test "shallow and deep history restore the remembered configuration" do
      agent =
        start_chart("""
        <datamodel><data id="via"/></datamodel>
        <state id="idle"><transition event="enter" target="shallow"/></state>
        <state id="work">
          <history id="shallow">
            <transition target="b"><assign location="via" expr="&quot;default&quot;"/></transition>
          </history>
          <history id="deep" type="deep"><transition target="a"/></history>
          <state id="a"/>
          <state id="b">
            <state id="b1"><transition event="next" target="b2"/></state>
            <state id="b2"/>
          </state>
          <transition event="pause" target="paused"/>
        </state>
        <state id="paused">
          <onentry><assign location="via" expr="&quot;paused&quot;"/></onentry>
          <transition event="resume.shallow" target="shallow"/>
          <transition event="resume.deep" target="deep"/>
        </state>
        """)

      {agent, _effects} = step(agent, "enter")
      assert %{configuration: ["work", "b", "b1"], data: %{"via" => "default"}, history: %{}} = session(agent)

      {agent, _effects} = step(agent, "next")
      {agent, _effects} = step(agent, "pause")

      assert %{state: "paused", history: %{"shallow" => ["b"], "deep" => ["b2"]}} = session(agent)

      {agent, _effects} = step(agent, "resume.deep")
      assert %{configuration: ["work", "b", "b2"], state: "b2", data: %{"via" => "paused"}} = session(agent)

      {agent, _effects} = step(agent, "pause")
      {agent, _effects} = step(agent, "resume.shallow")
      assert %{configuration: ["work", "b", "b1"], state: "b1", data: %{"via" => "paused"}} = session(agent)
    end

    test "a parallel state completes after every region reaches a final state" do
      agent =
        start_chart("""
        <parallel id="jobs">
          <state id="left">
            <state id="l1"><transition event="left.done" target="l2"/></state>
            <final id="l2"/>
          </state>
          <state id="right">
            <state id="r1"><transition event="right.done" cond="In(l2)" target="r2"/></state>
            <final id="r2"/>
          </state>
          <transition event="done.state.jobs" target="finished"/>
        </parallel>
        <final id="finished"/>
        """)

      assert session(agent).configuration == ["jobs", "left", "l1", "right", "r1"]

      {agent, _effects} = step(agent, "right.done")
      assert %{configuration: ["jobs", "left", "l1", "right", "r1"], status: :active} = session(agent)

      {agent, _effects} = step(agent, "left.done")

      assert %{configuration: ["jobs", "left", "l2", "right", "r1"], event: %{name: "done.state.left"}} =
               session(agent)

      {agent, _effects} = step(agent, "right.done")
      assert %{state: "finished", status: :completed, event: %{name: "done.state.jobs"}} = session(agent)
    end

    test "an internal transition keeps its compound source active" do
      agent =
        start_chart("""
        <state id="parent">
          <onentry><log label="enter" expr="&quot;parent&quot;"/></onentry>
          <onexit><log label="exit" expr="&quot;parent&quot;"/></onexit>
          <transition event="inner" type="internal" target="c2"/>
          <transition event="outer" target="c1"/>
          <state id="c1"/>
          <state id="c2"/>
        </state>
        """)

      assert {agent, []} = step(agent, "inner")
      assert session(agent).configuration == ["parent", "c2"]

      assert {agent, [{:log, "exit", "parent"}, {:log, "enter", "parent"}]} = step(agent, "outer")
      assert session(agent).configuration == ["parent", "c1"]
    end

    test "the first selected transition preempts a conflicting parallel transition" do
      agent =
        start_chart("""
        <datamodel><data id="winner"/></datamodel>
        <parallel id="p">
          <state id="a">
            <transition event="go" target="out"><assign location="winner" expr="&quot;a&quot;"/></transition>
          </state>
          <state id="b">
            <transition event="go" target="b"><assign location="winner" expr="&quot;b&quot;"/></transition>
          </state>
        </parallel>
        <state id="out"/>
        """)

      {agent, _effects} = step(agent, "go")
      assert %{configuration: ["out"], data: %{"winner" => "a"}} = session(agent)
    end

    test "late binding assigns state data once on first entry" do
      agent =
        start_chart(
          """
          <datamodel><data id="root" expr="1"/></datamodel>
          <state id="first"><transition event="go" target="second"/></state>
          <state id="second">
            <datamodel><data id="nested" expr="2"/></datamodel>
            <transition event="again" target="second"><assign location="nested" expr="5"/></transition>
          </state>
          """,
          binding: "late"
        )

      assert session(agent).data == %{"root" => 1, "nested" => nil}

      {agent, _effects} = step(agent, "go")
      assert %{data: %{"root" => 1, "nested" => 2}, bound_states: ["second"]} = session(agent)

      {agent, _effects} = step(agent, "again")
      assert %{data: %{"root" => 1, "nested" => 5}, bound_states: ["second"]} = session(agent)
    end

    test "foreach binds each item and index before it runs the body" do
      agent =
        start_chart("""
        <datamodel>
          <data id="items" expr="[&quot;x&quot;, &quot;y&quot;]"/>
          <data id="count" expr="false"/>
        </datamodel>
        <state id="ready">
          <onentry>
            <foreach array="items" item="item" index="position">
              <log label="item" expr="item"/>
              <log label="position" expr="position"/>
            </foreach>
          </onentry>
          <onentry><foreach array="count" item="item"><log label="never" expr="item"/></foreach></onentry>
          <onentry><foreach array="items" item="_reserved"><log label="never" expr="item"/></foreach></onentry>
          <transition event="error.execution"><log label="error" expr="_event.name"/></transition>
        </state>
        """)

      assert %{data: %{"item" => "y", "position" => 1}} = session(agent)

      assert effects(agent) == [
               {:log, "item", "x"},
               {:log, "position", 0},
               {:log, "item", "y"},
               {:log, "position", 1},
               {:log, "error", "error.execution"},
               {:log, "error", "error.execution"}
             ]
    end

    test "send, raise, and cancel produce effects and internal events" do
      agent =
        start_chart(
          """
          <datamodel><data id="sid"/><data id="payload" expr="{&quot;k&quot;: 1}"/></datamodel>
          <state id="ready">
            <onentry>
              <send event="later" delay="1.5s" idlocation="sid"/>
              <send event="soon" delay=".25s" id="fixed"><param name="value" location="payload"/></send>
              <send event="self" target="#_scxml_owner"><content>text</content></send>
              <cancel sendid="fixed"/>
              <raise event="raised"/>
              <send event="ping" target="#_internal"/>
            </onentry>
            <transition event="raised"><log label="event" expr="_event.type"/></transition>
            <transition event="ping" target="done"><log label="event" expr="_event.type"/></transition>
          </state>
          <state id="done"/>
          """,
          id: "owner"
        )

      %{data: %{"sid" => sid}, state: "done"} = session(agent)
      assert is_binary(sid) and sid != ""

      assert effects(agent) == [
               {:send_event, "owner", %{name: "later", data: nil, sendid: sid}, 1_500},
               {:send_event, "owner", %{name: "soon", data: %{"value" => %{"k" => 1}}, sendid: "fixed"}, 250},
               {:send_event, "owner", %{name: "self", data: "text"}, 0},
               {:cancel_send, "fixed"},
               {:log, "event", "internal"},
               {:log, "event", "internal"}
             ]
    end

    test "undeliverable sends queue error events in document order" do
      agent =
        start_chart(
          """
          <datamodel><data id="number" expr="7"/></datamodel>
          <state id="ready">
            <onentry><send event="a" target="#_parent" id="to-parent"/></onentry>
            <onentry><send event="b" target="#_missing-invoke"/></onentry>
            <onentry><send event="c" target="#_scxml_stranger"/></onentry>
            <onentry><send event="d" target="mailto:someone"/></onentry>
            <onentry><send event="e" delay="soon"/></onentry>
            <onentry><send eventexpr="number"/></onentry>
            <onentry><send event="f" type="http://www.w3.org/TR/scxml/#BasicHTTPEventProcessor"/></onentry>
            <onentry><cancel sendidexpr="number"/></onentry>
            <onentry><log label="bad" expr="missing.path"/></onentry>
            <onentry><assign location="undeclared" expr="1"/></onentry>
            <transition event="error.*"><log label="error" expr="_event"/></transition>
          </state>
          """,
          id: "owner"
        )

      errors = for {:log, "error", event} <- effects(agent), do: {event.name, event.sendid}

      assert errors == [
               {"error.communication", "to-parent"},
               {"error.communication", nil},
               {"error.communication", nil},
               {"error.execution", nil},
               {"error.execution", nil},
               {"error.execution", nil},
               {"error.execution", nil},
               {"error.execution", nil},
               {"error.execution", nil},
               {"error.execution", nil}
             ]

      assert session(agent).data == %{"number" => 7}
    end

    test "Basic HTTP sends require an HTTP access URI and an HTTP target" do
      xml = """
      <state id="ready">
        <onentry>
          <send event="posted" target="http://example.test/hook"
                type="http://www.w3.org/TR/scxml/#BasicHTTPEventProcessor"/>
        </onentry>
        <onentry>
          <send event="missing-target" type="http://www.w3.org/TR/scxml/#BasicHTTPEventProcessor"/>
        </onentry>
        <onentry>
          <send event="bad-target" target="ftp://example.test/"
                type="http://www.w3.org/TR/scxml/#BasicHTTPEventProcessor"/>
        </onentry>
        <transition event="error.*"><log label="error" expr="_event.name"/></transition>
      </state>
      """

      agent = start_chart(xml, http_location: "http://127.0.0.1:1/")

      assert effects(agent) == [
               {:http_post, "http://example.test/hook", %{name: "posted", data: nil}, 0},
               {:log, "error", "error.communication"},
               {:log, "error", "error.execution"}
             ]

      agent = start_chart(xml)

      assert effects(agent) == [
               {:log, "error", "error.execution"},
               {:log, "error", "error.execution"},
               {:log, "error", "error.execution"}
             ]
    end

    test "system variables resolve session, name, I/O processor, and event values" do
      agent =
        start_chart(
          """
          <state id="ready">
            <onentry>
              <log label="session" expr="_sessionid"/>
              <log label="name" expr="_name"/>
              <log label="io" expr="_ioprocessors"/>
            </onentry>
            <onentry><log label="unbound" expr="_event.name"/></onentry>
            <transition event="error.execution" target="waiting"/>
          </state>
          <state id="waiting">
            <transition event="inspect">
              <log label="nested" expr="_event.data.order.id"/>
              <log label="missing" expr="_event.data.order.missing"/>
              <log label="field" expr="_event.data.status"/>
            </transition>
          </state>
          """,
          id: "owner",
          name: "orders",
          http_location: "http://127.0.0.1:1/"
        )

      assert effects(agent) == [
               {:log, "session", "owner"},
               {:log, "name", "orders"},
               {:log, "io",
                %{
                  "http://www.w3.org/TR/scxml/#SCXMLEventProcessor" => %{location: "#_scxml_owner"},
                  "http://www.w3.org/TR/scxml/#BasicHTTPEventProcessor" => %{location: "http://127.0.0.1:1/"}
                }}
             ]

      assert session(agent).state == "waiting"

      assert {_agent, effects} =
               step(agent, "inspect", %{"order" => %{"id" => 9}, "status" => "open"})

      assert effects == [
               {:log, "nested", 9},
               {:log, "missing", nil},
               {:log, "field", "open"}
             ]
    end

    @tag :tmp_dir
    test "data sources load JSON from the registry and fail for unknown sources", %{tmp_dir: dir} do
      path = Path.join(dir, "settings.json")
      File.write!(path, ~s({"retries": 3}))

      agent =
        start_chart(
          """
          <datamodel>
            <data id="settings" src="settings"/>
            <data id="missing" src="unknown"/>
          </datamodel>
          <state id="ready"><transition event="error.execution" target="failed"/></state>
          <state id="failed"/>
          """,
          registry: %{data_sources: %{"settings" => path}}
        )

      assert %{data: %{"settings" => %{"retries" => 3}, "missing" => nil}, state: "failed"} =
               session(agent)
    end

    test "nested final states deliver done data to their parent" do
      agent =
        start_chart("""
        <datamodel><data id="total" expr="10"/></datamodel>
        <state id="task">
          <state id="working"><transition event="finish" target="complete"/></state>
          <final id="complete">
            <donedata><param name="total" location="total"/><param name="bad" expr="missing.path"/></donedata>
          </final>
          <transition event="done.state.task" target="summary"><log label="done" expr="_event.data"/></transition>
        </state>
        <final id="summary"><donedata><content expr="total"/></donedata></final>
        """)

      {agent, effects} = step(agent, "finish")
      assert effects == [{:log, "done", %{"total" => 10}}]
      assert %{status: :completed, state: "summary", completion: 10} = session(agent)
    end

    test "a guard binding that raises is treated as an execution error" do
      agent =
        start_chart(
          """
          <state id="ready">
            <transition event="check" cond="raises" target="wrong"/>
            <transition event="check" cond="accepts" target="accepted"/>
          </state>
          <state id="accepted"><transition event="error.execution" target="reported"/></state>
          <state id="wrong"/>
          <state id="reported"/>
          """,
          registry: %{guards: %{"raises" => {Map, :fetch!}, "accepts" => {Kernel, :is_map}}}
        )

      {agent, _effects} = step(agent, "check")
      assert session(agent).state == "reported"
    end
  end

  defp start_chart(states, opts \\ []) do
    attributes =
      [
        ~s(datamodel="jido"),
        opts[:binding] && ~s(binding="#{opts[:binding]}"),
        opts[:name] && ~s(name="#{opts[:name]}")
      ]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" ")

    chart =
      Statechart.compile!(
        ~s(<scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" #{attributes}>#{states}</scxml>)
      )

    agent =
      Jido.Plugin.Statechart.agent_definition("session_transitions", chart, Keyword.get(opts, :registry, %{}))
      |> Agent.instantiate!(id: Keyword.get(opts, :id, "chart"))

    signal = Statechart.initialization_signal(%{}, nil, opts[:http_location])
    assert {:ok, agent, directives} = Agent.cmd(agent, signal)
    Process.put(:statechart_effects, commit_effects(directives))
    agent
  end

  defp step(agent, event, data \\ %{}) do
    assert {:ok, agent, directives} = Agent.cmd(agent, Signal.new!(event, data, source: "/test"))
    {agent, commit_effects(directives)}
  end

  defp effects(_agent), do: Process.get(:statechart_effects)

  defp commit_effects(directives),
    do: Enum.flat_map(directives, fn %Jido.Plugin.Statechart.Commit{effects: effects} -> effects end)

  defp session(agent), do: agent.state.statechart.session

  defp document(content),
    do: ~s(<scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0">#{content}</scxml>)
end
