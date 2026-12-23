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
  test "the Plugin accepts a compiled chart module and rejects other chart sources" do
    assert {:ok, %{chart: %{states: states}, registry: registry}} = Jido.Plugin.Statechart.normalize(%{chart: Chart})
    assert is_map(states) and is_map(registry)

    for options <- [%{chart: String}, %{chart: __MODULE__.Missing}, %{chart: "chart"}, %{}] do
      assert {:error, :statechart_module_required} = Jido.Plugin.Statechart.normalize(options), inspect(options)
    end

    assert {:ok, %{chart: chart}} = Jido.Plugin.Statechart.normalize(%{chart: Chart})

    assert {:error, :statechart_registry_required} =
             Jido.Plugin.Statechart.normalize(%{chart: chart, registry: [:not_a_map]})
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
  test "runtime compilation names the rejected SCXML construct" do
    jido = ~s(datamodel="jido")

    cases = [
      {"",
       ~s(<state id="p"><history id="h"><transition target="d"/></history><state id="c"><state id="d"/></state></state>),
       ~s(invalid SCXML history target "d")},
      {"",
       ~s(<state id="p"><history id="h" type="deep"><transition target="o"/></history><state id="c"/></state><state id="o"/>),
       ~s(invalid SCXML history target "o")},
      {"", ~s(<state id="p"><history id="h" type="flat"><transition target="c"/></history><state id="c"/></state>),
       "history type flat"},
      {~s(binding="eager"), ~s(<state id="s"/>), "binding eager"},
      {"", ~s(<parallel id="p"/>), "SCXML parallel must have children"},
      {"", ~s(<final id="f"><transition/></final>), "final state content"},
      {"", ~s(<state id="s"/><transition/>), "top-level element"},
      {"", ~s(<state id="p"><initial><transition event="go" target="c"/></initial><state id="c"/></state>),
       "invalid SCXML initial transition"},
      {"", ~s(<state id="p"><initial/><state id="c"/></state>), "SCXML initial requires one transition"},
      {"", ~s(<state id="p"><initial><raise event="go"/></initial><state id="c"/></state>), "state element"},
      {jido, ~s(<datamodel><data id="d" expr="1">2</data></datamodel><state id="s"/>),
       "SCXML data requires at most one src, expr, or inline value"},
      {jido, ~s(<datamodel><value/></datamodel><state id="s"/>), "data model element"},
      {jido, ~s(<datamodel><data id="_d" expr="1"/></datamodel><state id="s"/>), ~s(reserved SCXML data ID "_d")},
      {jido,
       ~s(<datamodel><data id="d" expr="1"/></datamodel><state id="s"><datamodel><data id="d" expr="2"/></datamodel></state>),
       "duplicate SCXML data id d"},
      {"", ~s(<datamodel><data id="d" expr="1"/></datamodel><state id="s"/>), "data model declaration"},
      {"", ~s(<state id="s"><invoke id="i" idlocation="l" src="urn:c"/></state>),
       "SCXML invoke requires at most one id or idlocation"},
      {"", ~s(<state id="s"><invoke src="urn:c" namelist="a"><param name="b" expr="1"/></invoke></state>),
       "SCXML invoke requires either namelist or param elements"},
      {"", ~s(<state id="s"><invoke/></state>), "invoke source"},
      {"", ~s(<state id="s"><invoke autoforward="yes" src="urn:c"/></state>), "invoke autoforward"},
      {"", ~s(<state id="s"><invoke><content/></invoke></state>), "expected one inline SCXML chart"},
      {"", ~s(<state id="s"><invoke src="urn:c"><finalize/><finalize/></invoke></state>),
       "SCXML invoke allows one finalize element"},
      {"", ~s(<state id="s"><invoke src="urn:c"><finalize><raise event="e"/></finalize></invoke></state>),
       "SCXML finalize cannot execute raise"},
      {"",
       ~s(<state id="s"><invoke src="urn:c"><finalize><if cond="x"><send event="e"/></if></finalize></invoke></state>),
       "SCXML finalize cannot execute send"},
      {"", ~s(<state id="s"><transition type="sideways"/></state>), "transition type sideways"},
      {"", ~s[<state id="s"><transition cond="In(a b)"/></state>], ~s[SCXML condition "In(a b)"]},
      {"", ~s(<state id="s"><onentry><send id="a" idlocation="b" event="e"/></onentry></state>),
       "SCXML send requires at most one id or idlocation"},
      {"", ~s(<state id="s"><onentry><send event="e" eventexpr="name"/></onentry></state>),
       "SCXML element requires at most one event or eventexpr"},
      {"", ~s(<state id="s"><onentry><send event="e"><value/></send></onentry></state>), "data content"},
      {"", ~s(<state id="s"><onentry><send event="e"><param name="p"/></send></onentry></state>),
       "SCXML param requires one expr or location"},
      {"", ~s(<state id="s"><onentry><cancel/></onentry></state>), "missing SCXML sendid"},
      {"", ~s(<state id="s"><onentry><raise event="e"><raise event="f"/></raise></onentry></state>), "content inside"},
      {"", ~s(<state id="s"><onentry><script/></onentry></state>), "executable element"},
      {~s(xmlns:x="urn:x"), ~s(<state id="s" x:mode="fast"/>), ~s(attribute {"urn:x", "mode"})}
    ]

    for {attrs, markup, reason} <- cases do
      xml = ~s(<scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" #{attrs}>#{markup}</scxml>)

      assert {:error, %Statechart.Error.InvalidChart{reason: message}} = Statechart.compile(xml),
             "expected #{inspect(reason)} for #{markup}"

      assert message =~ reason, "expected #{inspect(reason)} for #{markup}, got #{inspect(message)}"
    end
  end

  @tag obligation: "jido.plugin.statechart.I1"
  test "runtime compilation accepts default IDs, initial elements, late binding, and data sources" do
    chart =
      Statechart.compile!("""
      <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="jido" binding="late">
        <datamodel>
          <data id="from_file" src="file:data.json"/>
          <data id="inline">{"count": 1}</data>
        </datamodel>
        <state>
          <initial><transition target="child"/></initial>
          <state id="child"/>
          <state id="sibling"/>
        </state>
      </scxml>
      """)

    assert chart.binding == :late
    assert chart.initial == ["@state.0"]
    assert chart.states["@state.0"].initial.targets == ["child"]
    assert chart.states["@state.0"].children == ["child", "sibling"]
    assert {"from_file", {:source, "file:data.json"}} in chart.data
    assert {"inline", %{"count" => 1}} in chart.data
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

  defp document(content),
    do: ~s(<scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0">#{content}</scxml>)
end
