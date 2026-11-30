defmodule Jido.Agent.ValidationAuthoringContractTest do
  use Covenant.Case, component: "jido.agent", async: true
  alias Jido.Agent
  alias Jido.Agent.Schema
  alias Jido.Test.AgentServer.Fixtures.Add

  defmodule Factory do
    def new, do: Agent.define!(%{name: "factory"})
  end

  defmodule NoRuntime do
    use Jido.Plugin, id: "test.agent.no_runtime"
  end

  defmodule ValidRuntime do
    use Jido.Plugin, id: "test.agent.valid_runtime"
    def state_spec(_opts), do: :none
  end

  @tag obligation: ["jido.agent.I4", "jido.agent.I7", "jido.agent.I11"]
  test "Map authoring and instance options reject ambiguous duplicates" do
    assert {:error, %{code: :invalid_map}} = Agent.define(name: "first", name: "last")

    definition =
      Agent.define!(%{name: "state", schema: Zoi.object(%{count: Zoi.integer()}, unrecognized_keys: :preserve)})

    assert {:error, %{code: :invalid_options, message: message}} =
             Agent.instantiate(definition, id: "a", id: "b")

    assert {:error, %{code: :unknown_fields}} =
             Agent.instantiate(definition, id: "state", input: %{})

    assert message != ""
    instance = Agent.instantiate!(definition, id: "state", state: %{count: 0})
    assert {:ok, %{state: %{count: 2}}} = Agent.set(instance, count: 1, count: 2)

    for value <- [~D[2026-09-07], [:invalid], [key: 1] ++ [:invalid], [1 | :tail]] do
      assert {:error, _} = Agent.set(instance, value)
      assert {:error, _} = Agent.instantiate(definition, value)
    end
  end

  @tag obligation: ["jido.agent.I3", "jido.agent.I4", "jido.agent.I22"]
  test "authoring containers normalize keys and reject ambiguous input" do
    assert {:ok, %{name: "agent"}} = Schema.attrs(%{name: "agent"})
    assert {:ok, %{name: "agent"}} = Schema.attrs(name: "agent")
    assert {:ok, %{name: "last"}} = Schema.to_attrs(name: "first", name: "last")
    assert :error = Schema.to_attrs([name: "first", name: "last"], :reject)

    for value <- [[name: "first", name: "last"], [:invalid], [1 | :tail]] do
      assert {:error, error} = Schema.attrs(value)
      assert error.message != ""
      assert error.details.value === value
    end

    assert {:error, error} = Schema.attrs(:invalid)
    assert error.message != ""
    assert error.details.value === :invalid
  end

  @tag obligation: ["jido.agent.I3", "jido.agent.I22"]
  test "authoring traversal preserves order and stops at one structured error" do
    assert :ok = Schema.keys(%{name: "agent"}, [:name])

    assert {:error, error} = Schema.keys(%{name: "agent", extra: true}, [:name])
    assert error.message != ""
    assert error.details.keys === [:extra]

    assert {:ok, [2, 4, 6]} = Schema.traverse([1, 2, 3], &{:ok, &1 * 2})
    expected = Schema.authoring_error("Stopped", %{at: 2})

    assert ^expected =
             Schema.traverse([1, 2, 3], fn
               2 -> expected
               value -> {:ok, value}
             end)

    assert {:error, improper} = Schema.traverse([1 | :tail], &{:ok, &1})
    assert improper.message != ""
  end

  @tag obligation: ["jido.agent.I1", "jido.agent.I4"]
  test "routes accept one module with separate plain Map defaults" do
    for defaults <- [%{}, %{by: 2}] do
      assert {:ok, definition} = Agent.define(%{name: "routes", routes: [route(Add, defaults)]})
      assert [%{handler: %{target: Add, kind: :action}, defaults: ^defaults}] = definition.routes
    end

    for target <- [[], [Add], {Add, %{}}] do
      assert {:error, _} = Agent.define(%{name: "routes", routes: [route(target, %{})]})
    end

    for defaults <- [nil, [], [by: 1], %URI{}] do
      assert {:error, %{path: [:routes, 0, :defaults]}} =
               Agent.define(%{name: "routes", routes: [route(Add, defaults)]})
    end
  end

  @tag obligation: ["jido.agent.I2", "jido.agent.I22"]
  test "module provenance does not make a factory an Agent definition source" do
    assert {:error, %{code: :unresolved_definition}} = Agent.instantiate(Factory, id: "factory")
    assert {:ok, definition} = Agent.define(%{name: "origin", module: Factory})
    assert definition.module == Factory
  end

  @tag obligation: "jido.agent.I20"
  test "portable definitions reject arbitrary values and obsolete Registry kinds" do
    definition =
      Agent.define!(%{
        name: "registry",
        metadata: %{a: [:repeat, %URI{port: 1}, :repeat, %URI{port: 1.0}], b: {:last, <<255>>}},
        routes: [route(Add, %{by: 1})]
      })

    assert {:error, %Jido.Codec.Error.InvalidError{code: :value}} =
             Jido.Test.AgentServer.Registry.encode(definition, Jido.Test.AgentServer.Registry.for(definition))

    for entry <- [{:value, %URI{}}, {:route_match, &is_map/1}] do
      assert {:error, _error} =
               Jido.Catalog.from_targets(__MODULE__, :jido, %{"obsolete" => entry})
    end
  end

  @tag obligation: ["jido.agent.I2", "jido.agent.I7", "jido.agent.I24"]
  test "definition and instance predicates accept only their exact value shapes" do
    definition = Agent.define!(%{name: "predicate"})
    instance = Agent.instantiate!(definition, id: "x")

    assert definition.vsn === 1
    assert Agent.definition?(definition) === true
    assert Agent.instance?(definition) === false
    assert Agent.definition?(instance) === false
    assert Agent.instance?(instance) === true
    assert Agent.definition(definition) === definition

    for value <- [
          %{instance | id: ""},
          %{instance | id: 1},
          %{instance | state: nil},
          %{instance | state: []},
          %{instance | state: %URI{}},
          %{},
          nil
        ] do
      assert Agent.instance?(value) === false
    end

    for value <- [%{definition | id: "one"}, %{definition | state: %{}}, %{}, nil] do
      assert Agent.definition?(value) === false
    end

    assert {:error,
            %Jido.Error.ValidationError{
              message: "Agent.set/2 requires an instance",
              details: %{id: nil, state: nil}
            }} = Agent.set(definition, %{})
  end

  @tag obligation: "jido.agent.I10"
  test "runtime Plugin projection skips authoring-only Plugins" do
    passive = %{
      id: NoRuntime.id(),
      provider: NoRuntime,
      vsn: NoRuntime.vsn(),
      data: %{}
    }

    definition = Agent.define!(%{name: "passive", plugins: [passive]})
    assert Agent.Plugin.declarations(definition) === []

    valid = %{
      id: ValidRuntime.id(),
      provider: ValidRuntime,
      vsn: ValidRuntime.vsn(),
      data: %{}
    }

    supported = Agent.define!(%{name: "supported", plugins: [valid]})

    assert Agent.Plugin.declarations(supported) === [{ValidRuntime, []}]
  end

  @tag obligation: "jido.agent.I21"
  test "Signal construction preserves every supported envelope option" do
    definition = Agent.define!(%{name: "signal", signal_source: "/default"})
    time = ~U[2026-10-20 12:00:00Z]

    assert {:ok, signal} =
             Jido.Agent.DSL.input_signal(definition, "work", %{},
               source: "/explicit",
               id: "signal-id",
               time: time,
               subject: "worker",
               datacontenttype: "application/json"
             )

    assert signal.source == "/explicit"
    assert signal.id == "signal-id"
    assert signal.time == DateTime.to_iso8601(time)
    assert signal.subject == "worker"
    assert signal.datacontenttype == "application/json"
  end

  defp route(target, defaults),
    do: %{
      path: "counter.add",
      handler: %{kind: :action, target: target},
      defaults: defaults,
      state: %{source: :output, path: []}
    }
end
