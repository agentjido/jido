defmodule Jido.Agent.DSLAuthoringContractTest do
  use Covenant.Case, component: "jido.agent", async: true
  alias Jido.Agent
  alias Jido.Test.Agent.Contract, as: F

  defmodule Leaf do
    use Jido.Agent, name: "contract_leaf"

    state do
      schema Zoi.object(%{count: Zoi.integer() |> Zoi.default(0)}, unrecognized_keys: :preserve)
    end

    routes do
      signal_source "/contract"

      route "work.request", Jido.Test.Agent.Contract.Return, as: :work
    end
  end

  defmodule TypedLeaf do
    use Jido.Agent, name: "contract_typed_leaf"

    state do
      schema Zoi.object(%{count: Zoi.integer() |> Zoi.default(0)}, unrecognized_keys: :preserve)
    end

    routes do
      signal_source "/contract"

      route "work.add", Jido.Test.Agent.Contract.Add, as: :add
    end
  end

  defmodule InlineLeaf do
    use Jido.Agent, name: "contract_inline_leaf"

    routes do
      signal_source "/contract"

      route "work.inline", as: :work do
        action _input, context: context do
          {:ok, context.agent_state}
        end
      end
    end
  end

  defmodule Child do
    use Jido.Agent, name: "contract_child"

    routes do
      route "work.request", Jido.Test.Agent.Contract.Return
    end
  end

  defmodule CompleteDsl do
    use Jido.Agent,
      name: "contract_complete_dsl",
      description: "Complete core DSL shape",
      id: "tests/agents/complete-dsl",
      vsn: 2,
      metadata: %{domain: "contracts"},
      plugins: [{Jido.Test.Agent.Contract.First, %{initial: 3}}]

    state do
      schema Zoi.object(%{count: Zoi.integer() |> Zoi.default(0)}, unrecognized_keys: :preserve)
      initial_state %{count: 2}
    end

    routes do
      signal_source "/contract/complete"

      route "work.request", Jido.Test.Agent.Contract.Return,
        as: :work,
        defaults: %{mode: :ok}
    end

    topology do
      agent :workers, Child, count: 2

      connections do
        connect "work.request", from: :root, to: :workers, delivery: :broadcast
      end
    end
  end

  defmodule RouteForms do
    use Jido.Agent, name: "contract_route_forms"

    state do
      schema Zoi.object(%{count: Zoi.integer() |> Zoi.default(0)}, unrecognized_keys: :preserve)
    end

    routes do
      signal_source "/contract/routes"

      route "route.action", Jido.Test.Agent.Contract.Return do
        state(:unchanged)
        reply("route.action.reply", from: output())
      end

      route "route.flow", Jido.Test.Agent.Contract.Flow

      route "route.project", Jido.Test.Agent.Contract.Project do
        state(from: output(:state))
        reply("route.project.reply", from: output([:reply, :value]))
      end

      route "route.inline_action" do
        action input do
          {:ok, input}
        end
      end

      route "route.inline_flow" do
        flow schema: Zoi.object(%{amount: Zoi.integer()}, unrecognized_keys: :preserve) do
          step "add",
            action: Jido.Test.Agent.Contract.Add,
            params: %{amount: input(:amount)}

          output result("add")
        end
      end

      route "route.forward" do
        forward(to: parent())
      end

      route "route.transform" do
        transform signal do
          {:ok, %{signal | type: "route.action"}}
        end
      end
    end
  end

  defp docs(module) do
    {:docs_v1, _annotation, :elixir, _format, _module_doc, _metadata, entries} =
      Code.fetch_docs(module)

    Map.new(entries, fn {{kind, name, arity}, _annotation, _signatures, doc, _metadata} ->
      {{kind, name, arity}, doc}
    end)
  end

  @tag obligation: "jido.agent.I1"
  test "independent Map and DSL declarations produce the same canonical Agent" do
    from_map =
      Agent.define!(%{
        name: "contract_leaf",
        module: Leaf,
        schema: Zoi.object(%{count: Zoi.integer() |> Zoi.default(0)}, unrecognized_keys: :preserve),
        signal_source: "/contract",
        routes: [
          %{
            path: "work.request",
            as: :work,
            handler: %{kind: :action, target: F.Return}
          }
        ]
      })

    assert from_map === Leaf.definition()
    assert {:ok, ^from_map} = Zoi.parse(Jido.Agent.Schema.agent_schema(), from_map)

    assert {:error, _issues} =
             Zoi.parse(Jido.Agent.Schema.agent_schema(), %{from_map | name: "", vsn: 0})

    defaults = Jido.Agent.Schema.defaults()
    assert defaults.name == nil
    assert defaults.vsn == 1
    assert defaults.schema == Zoi.object(%{}, unrecognized_keys: :preserve)
    assert defaults.topology == %{}

    complete =
      Agent.define!(%{
        module: CompleteDsl,
        name: "contract_complete_dsl",
        description: "Complete core DSL shape",
        vsn: 2,
        schema: Zoi.object(%{count: Zoi.integer() |> Zoi.default(0)}, unrecognized_keys: :preserve),
        initial_state: %{count: 2},
        metadata: %{domain: "contracts"},
        signal_source: "/contract/complete",
        routes: [
          %{
            path: "work.request",
            handler: %{kind: :action, target: F.Return},
            as: :work,
            defaults: %{mode: :ok}
          }
        ],
        topology: %{
          agents: [%{name: :workers, definition: Child, count: 2}],
          connections: [
            %{
              path: "work.request",
              from: %{kind: :agent, name: :root},
              to: %{kind: :agent, name: :workers},
              delivery: :broadcast
            }
          ]
        },
        plugins: [F.contribution(F.First, %{initial: 3})]
      })

    assert complete === CompleteDsl.definition()
    assert hd(CompleteDsl.__jido_catalog_manifest__()).id == "tests/agents/complete-dsl"
  end

  @tag obligation: ["jido.agent.I2", "jido.agent.I3", "jido.agent.I7", "jido.agent.I9"]
  test "definitions are neutral and instances need explicit identity and complete stored state" do
    definition = Leaf.definition()
    assert definition.id == nil and definition.state == nil

    for attrs <- [%{id: "bad"}, %{state: %{}}, %{unknown: true}, %{vsn: 0}] do
      assert {:error, _} = Agent.define(Map.merge(Map.from_struct(definition), attrs))
    end

    for opts <- [[], [id: nil], [id: ""], [id: "leaf", name: "changed"]] do
      assert {:error, _} = Leaf.instantiate(opts)
    end

    assert {:ok, instance} = Leaf.instantiate(id: "leaf")
    assert instance.state == %{count: 0}
    assert {:error, _} = Agent.validate(%{instance | state: %{}})
    assert Agent.definition(instance) === definition
  end

  @tag obligation: ["jido.agent.I4", "jido.agent.I5"]
  test "duplicate declarations fail and instance reuse preserves order and exact values" do
    definition = Leaf.definition()
    route = hd(definition.routes)
    assert {:error, _} = Agent.define(%{definition | routes: [route, route]})

    assert {:error, %Jido.Error.ValidationError{code: :duplicate, path: [:routes]}} =
             Agent.define(%{
               definition
               | routes: [route, %{route | path: "work.other", as: route.as}]
             })

    for name <- [:Bad, :_private, :"bad name", :"bad-name", :bad!] do
      assert {:error,
              %Jido.Error.ValidationError{
                code: :invalid_helper_name,
                path: [:routes, 0, :as]
              }} = Agent.define(%{definition | routes: [%{route | as: name}]})
    end

    assert {:error, _} = Agent.define(name: "keywords_are_not_maps")
    left = Leaf.instantiate!(id: "left", state: %{count: 1})
    right = Leaf.instantiate!(id: "right", state: %{count: 2})
    assert Agent.definition(left) === Agent.definition(right)
    assert Leaf.definition() === definition
  end

  @tag obligation: ["jido.agent.I5", "jido.agent.I6", "jido.agent.I8"]
  test "a Map definition can provide reusable initial state" do
    definition =
      Agent.define!(%{
        name: "map_initial_state",
        schema:
          Zoi.object(
            %{
              count: Zoi.integer() |> Zoi.default(1),
              label: Zoi.string() |> Zoi.default("schema"),
              settings: Zoi.map(unrecognized_keys: :preserve) |> Zoi.default(%{source: :schema})
            },
            unrecognized_keys: :preserve
          ),
        initial_state: %{count: 2, settings: %{source: :definition}}
      })

    assert Agent.instantiate!(definition, id: "first").state === %{
             count: 2,
             label: "schema",
             settings: %{source: :definition}
           }

    assert Agent.instantiate!(definition,
             id: "second",
             state: %{count: 0, settings: %{source: :caller}}
           ).state === %{
             count: 0,
             label: "schema",
             settings: %{source: :caller}
           }

    assert definition.initial_state === %{count: 2, settings: %{source: :definition}}
    assert definition.id == nil and definition.state == nil
  end

  @tag obligation: ["jido.agent.I3", "jido.agent.I4"]
  test "the DSL rejects invalid identity, repeated core declarations, and unsafe helpers" do
    assert_raise Jido.Catalog.Error, ~r/Catalog identifier/, fn ->
      F.with_agent("", fn _module -> :ok end, ~s(, id: "bad id"))
    end

    for body <- [
          "state do initial %{} end",
          "state do end\nstate do end",
          "plugins do end\nplugins do end",
          "routes do end\nroutes do end",
          "topology do end\ntopology do end",
          "state do schema Zoi.object(%{}); schema Zoi.object(%{}) end",
          "state do initial_state %{}; initial_state %{} end"
        ] do
      assert_raise CompileError, fn -> F.with_agent(body, fn _module -> :ok end) end
    end

    assert_raise Spark.Error.DslError, ~r/helper name/, fn ->
      F.with_agent(
        """
        routes do
          route "work.request", Jido.Test.Agent.Contract.Return, as: :"bad name"
        end
        """,
        fn _module -> :ok end
      )
    end

    assert_raise ArgumentError, ~r/unique keyword options/, fn ->
      F.with_agent("", fn _module -> :ok end, ~s(, name: "duplicate"))
    end
  end

  @tag obligation: "jido.agent.I3"
  test "ecto state accepts one schema module and rejects another state declaration" do
    for declaration <- [
          "ecto CounterState; schema Zoi.object(%{})",
          "schema Zoi.object(%{}); ecto CounterState",
          "if true do schema Zoi.object(%{}) end; ecto CounterState",
          "ecto CounterState; initial_state %{}"
        ] do
      assert_raise Spark.Error.DslError, ~r/cannot combine ecto/, fn ->
        F.with_agent("state do #{declaration} end", fn _module -> :ok end)
      end
    end

    assert_raise CompileError, ~r/only ecto SchemaModule/, fn ->
      F.with_agent("state do ecto CounterState, repo: OtherRepo end", fn _module -> :ok end)
    end

    assert_raise CompileError, ~r/can be declared only once/, fn ->
      F.with_agent("state do ecto CounterState; ecto OtherState end", fn _module -> :ok end)
    end

    assert_raise Spark.Error.DslError, ~r/invalid_ecto_state_schema/, fn ->
      F.with_agent("state do ecto String end", fn _module -> :ok end)
    end
  end

  @tag obligation: "jido.agent.I8"
  test "initialization uses Zoi defaults and preserves supplied values" do
    definition =
      Agent.define!(%{
        name: "defaults",
        schema:
          Zoi.object(
            %{
              count: Zoi.integer() |> Zoi.default(1),
              enabled: Zoi.boolean() |> Zoi.default(true),
              note: Zoi.string() |> Zoi.nullable() |> Zoi.default("default"),
              settings: Zoi.map(unrecognized_keys: :preserve) |> Zoi.default(%{a: 1})
            },
            unrecognized_keys: :preserve
          )
      })

    assert {:ok, instance} =
             Agent.instantiate(definition,
               id: "defaults",
               state: %{count: 0, enabled: false, note: nil, settings: %{}}
             )

    assert instance.state === %{count: 0, enabled: false, note: nil, settings: %{}}
    assert {:error, _} = Agent.instantiate(definition, id: "defaults", state: %{count: "0"})
  end

  @tag obligation: ["jido.agent.I10", "jido.agent.I11"]
  test "Plugin state has one owner and domain updates use shallow replacement" do
    definition = F.definition(plugins: [F.contribution(F.First)])
    agent = Agent.instantiate!(definition, id: "plugin")
    assert agent.state.first == 0
    assert {:ok, state} = Zoi.parse(Agent.schema(agent), agent.state)
    assert state === agent.state
    assert {:error, _} = Agent.set(agent, first: 2)
    assert {:ok, next} = Agent.set(agent, settings: %{})
    assert next.state.settings == %{}
    assert agent.state.settings == %{a: 1, b: 2}

    assert {:error, _} =
             Agent.define(%{
               name: "collision",
               schema: Zoi.object(%{first: Zoi.integer()}, unrecognized_keys: :preserve),
               plugins: [F.contribution(F.First)]
             })

    assert {:error, _} =
             Agent.define(%{
               definition
               | plugins: definition.plugins ++ definition.plugins
             })
  end

  @tag obligation: "jido.agent.I20"
  test "the trusted JSON codec returns the portable definition" do
    assert Jido.Agent.Codec.type() == "jido.agent.definition"
    assert Jido.Agent.Codec.version() == 1
    assert Jido.Agent.Codec.target() == Jido.Agent

    for value <- [Leaf.definition(), Leaf.instantiate!(id: "json")] do
      registry = Jido.Test.AgentServer.Registry.for(value)
      assert {:ok, _document} = Jido.Test.AgentServer.Registry.encode(value, registry)
      assert {:ok, json} = Jido.Test.AgentServer.Registry.encode_json(value, registry)
      expected = Agent.definition(value)
      assert {:ok, ^expected} = Jido.Test.AgentServer.Registry.decode_json(json, registry)
    end

    assert {:error, _} = Jido.Test.AgentServer.Registry.decode_json("{}", %{})
  end

  @tag obligation: ["jido.agent.I3", "jido.agent.I20", "jido.agent.I22"]
  test "Map and Codec authoring reject an invalid explicit Signal source" do
    assert {:ok, %{signal_source: nil}} = Agent.define(%{name: "no_source"})

    for source <- ["/contract", "urn:jido:contract"] do
      assert {:ok, %{signal_source: ^source}} = Agent.define(%{name: "source", signal_source: source})
      assert {:ok, %{source: ^source}} = Leaf.work_signal(%{}, source: source)
    end

    assert {:error, %Jido.Error.ValidationError{path: [:signal_source]}} =
             Agent.define(%{name: "bad_source", signal_source: "not a URI"})

    registry = Jido.Test.AgentServer.Registry.for(Leaf.definition())
    assert {:ok, document} = Jido.Test.AgentServer.Registry.encode(Leaf.definition(), registry)
    invalid = put_in(document, ["definition", "signal_source"], "not a URI")
    assert {:error, [issue]} = Jido.Test.AgentServer.Registry.decode(invalid, registry)
    assert issue.path == ["definition", "signal_source"]
  end

  @tag obligation: "jido.agent.I21"
  test "Signal helpers preserve input and give tuple and raising forms" do
    assert {:ok, first} = Leaf.work_signal(%{})
    assert {:ok, second} = Leaf.work_signal(%{count: 2})
    assert bang = TypedLeaf.add_signal!(%{amount: "target validation is deferred"})
    assert first.type == "work.request" and first.source == "/contract"
    assert first.data == %{} and second.data == %{count: 2}
    assert bang.data == %{amount: "target validation is deferred"}
    assert {:error, _} = Jido.Test.Agent.Contract.Add.validate_params(bang.data)
    assert first.id != second.id
    assert {:error, _} = Leaf.work_signal([])
    assert {:error, _} = Leaf.work_signal(%{}, type: "forged")
    assert {:error, _} = Leaf.work_signal(%{}, data: %{forged: true})
    assert_raise Jido.Error.ValidationError, fn -> Leaf.work_signal!([]) end
    assert_raise Jido.Error.ValidationError, fn -> Leaf.work_signal!(%{}, type: "forged") end
  end

  @tag obligation: ["jido.agent.I22", "jido.agent.I23"]
  test "invalid definitions return structured paths and bang forms raise the same error" do
    attrs = %{name: "invalid", routes: [%{path: "x", handler: %{kind: :missing}}]}
    assert {:error, %Jido.Error.ValidationError{path: [:routes, 0, :handler]} = error} = Agent.define(attrs)
    assert is_binary(error.message) and error.message != ""
    assert_raise Jido.Error.ValidationError, error.message, fn -> Agent.define!(attrs) end
    assert {:error, %Jido.Error.ValidationError{} = error} = Leaf.instantiate(id: "")
    assert_raise Jido.Error.ValidationError, error.message, fn -> Leaf.instantiate!(id: "") end
  end

  @tag obligation: "jido.agent.I24"
  test "the documented Agent facade has one constructor and validation path" do
    for {name, arity} <- [
          schema: 1,
          define: 1,
          define!: 1,
          validate: 1,
          definition?: 1,
          instance?: 1,
          definition: 1,
          instantiate: 1,
          instantiate: 2,
          instantiate!: 1,
          instantiate!: 2,
          set: 2,
          cmd: 2,
          cmd: 3
        ] do
      assert function_exported?(Agent, name, arity)
    end

    api_docs = docs(Agent)
    assert {:ok, specs} = Code.Typespec.fetch_specs(Agent)

    for key <- [
          {:macro, :__using__, 1},
          {:function, :schema, 1},
          {:function, :define, 1},
          {:function, :define!, 1},
          {:function, :validate, 1},
          {:function, :definition?, 1},
          {:function, :instance?, 1},
          {:function, :definition, 1},
          {:function, :instantiate, 2},
          {:function, :instantiate!, 2},
          {:function, :set, 2},
          {:function, :cmd, 3}
        ] do
      assert is_map(Map.fetch!(api_docs, key))
    end

    for key <- [
          schema: 1,
          define: 1,
          define!: 1,
          validate: 1,
          definition?: 1,
          instance?: 1,
          definition: 1,
          instantiate: 2,
          instantiate!: 2,
          set: 2,
          cmd: 3
        ] do
      assert List.keymember?(specs, key, 0)
    end

    for {name, arity} <- [
          __schema__: 0,
          __defaults__: 0,
          options!: 2,
          input_signal: 4,
          input_signal!: 4,
          transition: 2,
          runtime_plugins: 1,
          transition_validated: 3
        ] do
      refute function_exported?(Agent, name, arity)
    end

    for {name, arity} <- [
          new: 1,
          new!: 1,
          validate_instance: 1,
          complete_schema: 1,
          handle_signal: 2,
          checkpoint: 1,
          restore: 2
        ] do
      refute function_exported?(Agent, name, arity)
    end
  end

  @tag obligation: "jido.agent.I32"
  test "generated commands share the public result type" do
    assert {:ok, specs} = Code.Typespec.fetch_specs(Jido.Test.Agent.AuthoringDocsAgent)
    specs = Map.new(specs)

    for arity <- [2, 3] do
      assert [
               {:type, _, :fun, [_, {:remote_type, _, [{:atom, _, Agent}, {:atom, _, :command_result}, []]}]}
             ] = specs[{:cmd, arity}]
    end
  end

  @tag obligation: "jido.agent.I32"
  test "generated Agent modules expose one documented facade" do
    for {name, arity} <- [
          vsn: 0,
          schema: 0,
          definition: 0,
          instantiate: 0,
          instantiate: 1,
          instantiate!: 0,
          instantiate!: 1,
          cmd: 2,
          cmd: 3,
          route_executable!: 1
        ] do
      assert function_exported?(InlineLeaf, name, arity)
    end

    assert InlineLeaf.vsn() == InlineLeaf.definition().vsn
    assert InlineLeaf.schema() == Agent.schema(InlineLeaf.definition())
    assert {:ok, %Agent{module: InlineLeaf}} = InlineLeaf.instantiate(id: "generated-api")
    assert InlineLeaf.instantiate!(id: "generated-api-bang").module == InlineLeaf

    target = InlineLeaf.route_executable!("work.inline")

    assert {:ok, %Jido.Instruction{kind: :action, target: ^target}} =
             Jido.Instruction.resolve(target)

    assert_raise ArgumentError, fn -> InlineLeaf.route_executable!("missing") end
  end

  @tag obligation: "jido.agent.I32"
  test "all route body forms lower to the canonical Map contract" do
    routes = Map.new(RouteForms.definition().routes, &{&1.path, &1})
    root = %{source: :output, path: []}

    assert routes["route.action"] == %{
             path: "route.action",
             as: nil,
             defaults: %{},
             handler: %{kind: :action, target: F.Return},
             state: :unchanged,
             reply: %{type: "route.action.reply", from: root}
           }

    assert routes["route.flow"].handler == %{kind: :flow, target: F.Flow}
    assert routes["route.flow"].state == root

    assert routes["route.project"].state == %{source: :output, path: [:state]}

    assert routes["route.project"].reply == %{
             type: "route.project.reply",
             from: %{source: :output, path: [:reply, :value]}
           }

    assert routes["route.inline_action"].handler.kind == :action
    assert routes["route.inline_action"].state == root
    assert routes["route.inline_flow"].handler.kind == :flow
    assert routes["route.inline_flow"].state == root

    assert routes["route.forward"] == %{
             path: "route.forward",
             as: nil,
             defaults: %{},
             handler: %{kind: :forward, target: %{kind: :parent}},
             state: :unchanged,
             reply: nil
           }

    assert routes["route.transform"].handler.kind == :transform
    assert routes["route.transform"].state == :unchanged
    assert routes["route.transform"].reply == nil
    assert Agent.define!(Map.from_struct(RouteForms.definition())) == RouteForms.definition()
  end

  @tag obligation: "jido.agent.I32"
  test "route_executable returns referenced and inline Action and Flow targets" do
    for path <- [
          "route.action",
          "route.flow",
          "route.project",
          "route.inline_action",
          "route.inline_flow"
        ] do
      route = Enum.find(RouteForms.definition().routes, &(&1.path == path))
      assert RouteForms.route_executable!(path) == route.handler.target
    end

    assert RouteForms.route_executable!("route.inline_action") ==
             Jido.Action.Inline.target!(RouteForms,
               host: Jido.Agent,
               route: "route.inline_action",
               role: :action
             )

    assert RouteForms.route_executable!("route.inline_flow") ==
             Jido.Flow.Inline.target!(RouteForms,
               host: Jido.Agent,
               route: "route.inline_flow",
               role: :flow
             )

    refute function_exported?(RouteForms, :route_action!, 1)
  end

  @tag obligation: "jido.agent.I32"
  test "an inline Flow route returns its exact projected state and directives" do
    before = RouteForms.instantiate!(id: "inline-flow")
    signal = Jido.Signal.new!("route.inline_flow", %{amount: 4}, source: "/test")

    assert {:ok, after_agent, directives} = Agent.cmd(before, signal)
    assert after_agent.state === %{count: 4}
    assert directives === []
  end

  @tag obligation: "jido.agent.I32"
  test "route_executable rejects terminal handlers and unknown paths" do
    for path <- ["route.forward", "route.transform", "missing"] do
      assert_raise ArgumentError, fn -> RouteForms.route_executable!(path) end
    end
  end

  @tag obligation: "jido.agent.I32"
  test "route bodies reject invalid role combinations" do
    invalid = [
      "routes do route \"bad\" do state :unchanged end end",
      "routes do route \"bad\" do action input do {:ok, input} end; transform signal do {:ok, signal} end; state from: output() end end",
      "routes do route \"bad\", F.Return do state from: output(); action _ do {:ok, %{}} end end end",
      "routes do route \"bad\", F.Return do state :unchanged; state from: output() end end",
      "routes do route \"bad\", F.Return do state :unchanged; reply \"one\", from: output(); reply \"two\", from: output() end end",
      "routes do route \"bad\" do forward to: parent(); state :unchanged end end",
      "routes do route \"bad\" do transform signal do {:ok, signal} end; reply \"reply\", from: output() end end",
      "routes do route \"bad\" do flow  do output result(\"missing\") end; state from: output() end end",
      "routes do forward \"bad\", to: parent() end"
    ]

    for body <- invalid do
      assert_raise CompileError, fn -> F.with_agent(body, fn _module -> :ok end) end
    end
  end

  @tag obligation: "jido.agent.I25"
  test "one Agent owns immediate named members and logical output connections" do
    assert Leaf.definition().topology === %{agents: [], connections: []}

    team =
      Agent.define!(%{
        name: "team",
        routes: Leaf.definition().routes,
        topology: %{
          agents: [%{name: :workers, definition: Leaf, count: 2}],
          connections: [
            %{
              path: "work.request",
              from: %{kind: :agent, name: :root},
              to: %{kind: :agent, name: :workers},
              delivery: :broadcast
            }
          ]
        }
      })

    assert {:ok, [%{status: :unchecked, reason: :unknown_outputs}]} =
             Agent.Topology.checks(team, [], &Agent.Validation.resolve/2)

    assert {:error, _} =
             Agent.define(%{
               name: "reserved_root",
               topology: %{agents: [%{name: :root, definition: Leaf}]}
             })

    for key <- [:groups, :resources, :relationships, :includes, :imports, :exports] do
      assert {:error, _} = Agent.define(%{name: "removed", topology: %{key => []}})
    end

    refute Code.ensure_loaded?(Module.concat(Jido, "Topology"))
  end
end
