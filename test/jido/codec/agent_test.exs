defmodule Jido.Agent.CodecTest do
  use Covenant.Case, component: "jido.agent", async: true
  alias Jido.Agent
  alias Jido.Catalog
  alias Jido.Test.Agent.Contract, as: F
  alias Jido.Test.AgentServer.Fixtures.Add

  defmodule Work do
    use Jido.Action, name: "codec_work", schema: Jido.Joi.object(%{})
    def run(_, context), do: {:ok, context.agent_state}
  end

  defmodule WorkFlow do
    use Jido.Flow, name: "codec_flow", schema: Jido.Joi.object(%{})

    flow do
      step "work", action: Work, params: %{}
      output result("work")
    end
  end

  defmodule Child do
    use Jido.Agent, name: "codec_child"

    state do
      schema Jido.Joi.object(%{value: Jido.Joi.string() |> Jido.Joi.default("default")})
    end

    routes do
      route "child.single", Jido.Agent.CodecTest.Work

      route "child.broadcast", Jido.Agent.CodecTest.Work
    end
  end

  def transform(signal), do: {:ok, signal}

  defmodule ChangingTarget do
    @behaviour Jido.Action
    def __jido_codec_kind__, do: Process.get({__MODULE__, :kind}, :action)
    @impl true
    def validate_params(value), do: {:ok, value}
    @impl true
    def validate_output(value), do: {:ok, value}
    def output_schema, do: Jido.Joi.map()
    @impl true
    def run(_, _), do: raise("encoding must not run Actions")
  end

  defmodule AmbiguousOutput do
    use Jido.Action,
      name: "codec_ambiguous_output",
      output_schema: Jido.Joi.object(%{:id => Jido.Joi.integer(), "id" => Jido.Joi.integer()})

    def run(_, _), do: {:ok, %{"id" => 2, id: 1}}
  end

  @tag obligation: "jido.agent.I20"
  test "Codec retains route defaults and writes definitions only" do
    for defaults <- [%{}, %{by: 2}] do
      definition =
        Agent.define!(%{
          name: "defaults",
          routes: [
            %{
              path: "counter.add",
              handler: %{kind: :action, target: Add},
              defaults: defaults,
              state: %{source: :output, path: []}
            }
          ]
        })

      registry = registry(definition, Add)

      for value <- [definition, Agent.instantiate!(definition, id: "encoded")] do
        assert {:ok, document} = Jido.Test.AgentServer.Registry.encode(value, registry)
        assert document["type"] == "jido.agent.definition"
        refute Map.has_key?(document["definition"], "id")
        refute Map.has_key?(document["definition"], "state")

        expected = Agent.definition(value)

        assert {:ok, ^expected} =
                 Jido.Test.AgentServer.Registry.decode(JSON.decode!(JSON.encode!(document)), registry)
      end

      [route] = definition.routes

      for invalid <- [false, 1, "invalid", [], {1, 2}, %URI{}] do
        assert {:error,
                %Jido.Codec.Error.InvalidError{
                  details: %{path: [:routes, 0, :defaults]}
                }} =
                 Jido.Test.AgentServer.Registry.encode(
                   %{definition | routes: [%{route | defaults: invalid}]},
                   registry
                 )
      end
    end
  end

  @tag obligation: "jido.agent.I20"
  test "Codec validates the current executable kind" do
    definition =
      Agent.define!(%{
        name: "changing_target",
        routes: [
          %{
            path: "counter.route",
            handler: %{kind: :action, target: ChangingTarget},
            state: %{source: :output, path: []}
          }
        ]
      })

    registry = registry(definition, ChangingTarget)
    Process.put({ChangingTarget, :kind}, :flow)

    for result <- [Jido.Test.AgentServer.Registry.encode(definition, registry)] do
      assert {:error,
              %Jido.Codec.Error.InvalidError{
                code: :invalid_executable,
                details: %{path: [:routes, 0, :handler]}
              }} = result
    end
  end

  @tag obligation: "jido.agent.I20"
  test "Codec rejects the old Agent envelope" do
    definition = Agent.define!(%{name: "new_document"})
    registry = registry(definition, nil)

    assert {:error, _error} =
             Jido.Test.AgentServer.Registry.decode(
               %{"type" => "jido.agent", "version" => 1, "agent" => %{}},
               registry
             )
  end

  @tag obligation: "jido.agent.I20"
  test "Codec version 1 encodes selectors and rejects other versions" do
    definition =
      Agent.define!(%{
        name: "route_mappings",
        signal_source: "/codec",
        routes: [
          %{
            path: "work",
            handler: %{kind: :action, target: F.Project},
            state: %{source: :output, path: [:state]},
            reply: %{
              type: "work.completed",
              from: %{source: :output, path: [:reply, :value]}
            }
          }
        ]
      })

    registry = Jido.Test.AgentServer.Registry.for(definition)
    assert {:ok, document} = Jido.Test.AgentServer.Registry.encode(definition, registry)
    assert document["vsn"] == 1
    [route] = document["definition"]["routes"]
    assert route["state"] == %{"source" => "output", "path" => ["state"]}

    assert route["reply"] == %{
             "type" => "work.completed",
             "from" => %{"source" => "output", "path" => ["reply", "value"]}
           }

    assert {:ok, ^definition} = Jido.Test.AgentServer.Registry.decode(document, registry)

    for {field, value, code} <- [
          {["reply", "type"], 7, :invalid_document},
          {["reply", "from", "source"], "input", :invalid_document},
          {["reply", "from", "path"], "reply.value", :invalid_document},
          {["state", "path"], ["state", 1], :invalid_document},
          {["handler"], %{"kind" => "forward", "target" => %{"kind" => "agent", "name" => %{"bad" => 1}}}, :tag}
        ] do
      invalid = update_in(document, ["definition", "routes"], fn [route] -> [put_in(route, field, value)] end)
      expected_path = ["definition", "routes", 0 | field] ++ if(field == ["handler"], do: ["target", "name"], else: [])

      assert {:error, [%Jido.Codec.Issue{code: ^code, path: ^expected_path}]} =
               Jido.Test.AgentServer.Registry.decode(invalid, registry)
    end

    old_shape =
      update_in(document, ["definition", "routes"], fn [route] ->
        [Map.drop(route, ["state", "reply"])]
      end)

    assert {:error, [%Jido.Codec.Issue{code: :invalid_document}]} =
             Jido.Test.AgentServer.Registry.decode(old_shape, registry)

    unsupported = %{document | "vsn" => 2}

    assert {:error, [%Jido.Codec.Issue{code: :unsupported_document}]} =
             Jido.Test.AgentServer.Registry.decode(unsupported, registry)

    assert {:error,
            [
              %Jido.Codec.Issue{
                code: :unsupported_document,
                path: ["vsn"],
                details: %{vsn: 2}
              }
            ]} = Jido.Agent.Codec.decode(unsupported, registry)
  end

  @tag obligation: "jido.agent.I20"
  test "Codec resolves selector strings through the output schema without creating atoms" do
    definition =
      Agent.define!(%{
        name: "safe_route_keys",
        routes: [
          %{
            path: "work",
            handler: %{kind: :action, target: AmbiguousOutput},
            state: :unchanged
          }
        ]
      })

    registry = Jido.Test.AgentServer.Registry.for(definition)
    assert {:ok, document} = Jido.Test.AgentServer.Registry.encode(definition, registry)
    [route] = document["definition"]["routes"]

    ambiguous =
      put_in(document, ["definition", "routes"], [
        %{route | "state" => %{"source" => "output", "path" => ["id"]}}
      ])

    assert {:error, [%Jido.Codec.Issue{code: :ambiguous_output_field}]} =
             Jido.Test.AgentServer.Registry.decode(ambiguous, registry)

    key = "codec_missing_#{System.unique_integer([:positive])}"
    assert_raise ArgumentError, fn -> String.to_existing_atom(key) end

    unknown =
      put_in(document, ["definition", "routes"], [
        %{route | "state" => %{"source" => "output", "path" => [key]}}
      ])

    assert {:error, _issues} = Jido.Test.AgentServer.Registry.decode(unknown, registry)
    assert_raise ArgumentError, fn -> String.to_existing_atom(key) end

    unsafe =
      put_in(document, ["definition", "routes"], [
        %{route | "state" => %{"source" => "output", "path" => [1]}}
      ])

    assert {:error, [%Jido.Codec.Issue{code: :invalid_document}]} =
             Jido.Test.AgentServer.Registry.decode(unsafe, registry)
  end

  @tag obligation: "jido.agent.I20"
  test "Codec preserves every portable Agent field and nested variant" do
    nested =
      Agent.define!(%{
        name: "nested",
        routes: [
          %{
            path: "child.single",
            handler: %{kind: :action, target: Work},
            state: %{source: :output, path: []}
          }
        ]
      })

    definition =
      Agent.define!(%{
        name: "complete_codec",
        description: "all portable fields",
        vsn: 3,
        schema: Jido.Joi.object(%{count: Jido.Joi.integer() |> Jido.Joi.default(0)}),
        initial_state: %{count: 4},
        metadata: %{owner: :codec},
        signal_source: "/codec",
        routes: [
          %{
            path: "child.single",
            handler: %{kind: :action, target: Work},
            state: %{source: :output, path: []},
            reply: %{
              type: "child.completed",
              from: %{source: :output, path: []}
            }
          },
          %{
            path: "flow.run",
            handler: %{kind: :flow, target: WorkFlow},
            state: :unchanged
          },
          %{
            path: "transform.run",
            handler: %{kind: :transform, target: {__MODULE__, :transform, 1}}
          },
          %{path: "child.broadcast", handler: %{kind: :forward, target: %{kind: :parent}}}
        ],
        topology: %{
          agents: [
            %{
              name: :literal,
              definition: nested,
              count: 1,
              initial_state: %{},
              identities: %{1 => "literal-1"}
            },
            %{
              name: :module,
              definition: Child,
              count: 2,
              initial_state: %{value: "seed"},
              identities: %{1 => "module-1", 2 => "module-2"}
            }
          ],
          connections: [
            %{
              path: "child.single",
              from: %{kind: :agent, name: :root},
              to: %{kind: :agent, name: :literal},
              delivery: :single
            },
            %{
              path: "child.broadcast",
              from: %{kind: :agent, name: :root},
              to: %{kind: :agent, name: :module},
              delivery: :broadcast
            }
          ]
        },
        plugins: [F.contribution(F.First, %{initial: 2})]
      })

    registry = Jido.Test.AgentServer.Registry.for(definition)
    assert {:ok, document} = Jido.Test.AgentServer.Registry.encode(definition, registry)
    assert Map.keys(document["definition"]["schema"]) |> Enum.sort() == ["id", "vsn"]

    assert [provider] =
             Enum.map(document["definition"]["plugins"], & &1["provider"])

    assert Map.keys(provider) |> Enum.sort() == ["id", "vsn"]

    assert {:ok, ^definition} =
             Jido.Test.AgentServer.Registry.decode(JSON.decode!(JSON.encode!(document)), registry)

    assert {:ok, ^document} = Jido.Test.AgentServer.Registry.encode(Map.from_struct(definition), registry)

    assert {:ok, child_document} =
             Jido.Test.AgentServer.Registry.encode(Child, Jido.Test.AgentServer.Registry.for(Child))

    assert child_document["definition"]["module"] != nil

    plugin_registry = registry

    assert {:ok, plugin_document} = Jido.Test.AgentServer.Registry.encode(definition, plugin_registry)
    assert {:ok, ^definition} = Jido.Test.AgentServer.Registry.decode(plugin_document, plugin_registry)
    empty_catalog = Catalog.from_targets!(__MODULE__, :jido, %{})

    assert {:error, %{code: :unknown_reference}} =
             Jido.Test.AgentServer.Registry.encode(definition, empty_catalog)
  end

  @tag obligation: "jido.agent.I20"
  test "Codec reads a version 1 definition without initial state" do
    definition = Agent.define!(%{name: "optional_initial_state"})
    registry = Jido.Test.AgentServer.Registry.for(definition)
    assert {:ok, document} = Jido.Test.AgentServer.Registry.encode(definition, registry)
    document = update_in(document["definition"], &Map.delete(&1, "initial_state"))

    assert {:ok, ^definition} = Jido.Test.AgentServer.Registry.decode(document, registry)
  end

  @tag obligation: "jido.agent.I20"
  test "Codec reports Agent validation paths as JSON paths" do
    definition =
      Agent.define!(%{
        name: "path_check",
        routes: [
          %{
            path: "work",
            handler: %{kind: :action, target: Work},
            state: %{source: :output, path: []}
          }
        ]
      })

    registry = registry(definition, Work)
    {:ok, document} = Jido.Test.AgentServer.Registry.encode(definition, registry)

    assert {:error,
            [
              %Jido.Codec.Issue{
                code: :invalid_string,
                path: ["definition", "name"]
              }
            ]} =
             Jido.Test.AgentServer.Registry.decode(put_in(document, ["definition", "name"], 42), registry)

    schema = Map.delete(document["definition"]["schema"], "id")

    assert {:error,
            [
              %Jido.Codec.Issue{
                code: :reference,
                path: ["definition", "schema", "id"]
              }
            ]} =
             Jido.Test.AgentServer.Registry.decode(
               put_in(document, ["definition", "schema"], schema),
               registry
             )

    [route] = document["definition"]["routes"]
    target = Map.delete(route["handler"]["target"], "id")

    assert {:error,
            [
              %Jido.Codec.Issue{
                code: :reference,
                path: ["definition", "routes", 0, "handler", "target", "id"]
              }
            ]} =
             Jido.Test.AgentServer.Registry.decode(
               put_in(document, ["definition", "routes"], [
                 put_in(route, ["handler", "target"], target)
               ]),
               registry
             )

    assert {:error,
            [
              %Jido.Codec.Issue{
                code: :tag,
                path: ["definition", "metadata", "entries", 0, "value"]
              }
            ]} =
             Jido.Test.AgentServer.Registry.decode(
               put_in(document, ["definition", "metadata"], %{
                 "$type" => "map",
                 "entries" => [
                   %{"key" => "nested", "value" => %{"$type" => "unknown"}}
                 ]
               }),
               registry
             )

    assert {:error,
            [
              %Jido.Codec.Issue{
                code: :reference,
                path: ["definition", "metadata", "id"]
              }
            ]} =
             Jido.Test.AgentServer.Registry.decode(
               put_in(document, ["definition", "metadata"], %{
                 "$type" => "atom",
                 "id" => "missing",
                 "vsn" => 1
               }),
               registry
             )
  end

  @tag obligation: "jido.agent.I20"
  test "Codec rejects malformed values at each document boundary" do
    child =
      Agent.define!(%{
        name: "nested_shape",
        schema: Jido.Joi.object(%{value: Jido.Joi.string() |> Jido.Joi.default("default")}),
        routes: [
          %{
            path: "child.single",
            handler: %{kind: :action, target: Work},
            state: %{source: :output, path: []}
          }
        ]
      })

    definition =
      Agent.define!(%{
        name: "codec_shape",
        routes: [
          %{
            path: "child.single",
            handler: %{kind: :action, target: Work},
            state: %{source: :output, path: []}
          }
        ],
        topology: %{
          agents: [%{name: :child, definition: child, initial_state: %{value: "seed"}}],
          connections: [
            %{
              path: "child.single",
              from: %{kind: :agent, name: :root},
              to: %{kind: :agent, name: :child}
            }
          ]
        },
        plugins: [F.contribution(F.First)]
      })

    registry = Jido.Test.AgentServer.Registry.for(definition)
    {:ok, document} = Jido.Test.AgentServer.Registry.encode(definition, registry)

    [route] = document["definition"]["routes"]
    [member] = document["definition"]["topology"]["agents"]
    [connection] = document["definition"]["topology"]["connections"]
    [plugin] = document["definition"]["plugins"]
    schema = document["definition"]["schema"]

    invalid = [
      Map.put(document, "type", "unknown"),
      Map.put(document, "vsn", 2),
      Map.delete(document, "vsn"),
      put_in(document, ["definition", "schema"], Map.put(schema, "$type", "unknown")),
      put_in(document, ["definition", "schema"], Map.put(schema, "extra", true)),
      put_in(document, ["definition", "initial_state"], false),
      put_in(document, ["definition", "routes"], false),
      put_in(document, ["definition", "routes"], [%{"path" => "child.single"}]),
      put_in(document, ["definition", "routes"], [Map.put(route, "unknown", true)]),
      put_in(document, ["definition", "routes"], [%{route | "handler" => %{"kind" => "bad"}}]),
      put_in(document, ["definition", "routes"], [
        %{route | "handler" => Map.put(route["handler"], "extra", true)}
      ]),
      put_in(document, ["definition", "routes"], [
        %{route | "handler" => %{"kind" => "forward", "extra" => true}}
      ]),
      put_in(document, ["definition", "topology"], false),
      put_in(document, ["definition", "topology", "agents"], false),
      put_in(document, ["definition", "topology", "agents"], [false]),
      put_in(
        document,
        ["definition", "topology", "agents"],
        [Map.delete(member, "name")]
      ),
      put_in(document, ["definition", "topology", "agents"], [Map.put(member, "extra", true)]),
      put_in(document, ["definition", "topology", "agents"], [
        %{member | "definition" => 1}
      ]),
      put_in(document, ["definition", "topology", "agents"], [
        %{member | "definition" => Map.put(member["definition"], "$type", "unknown")}
      ]),
      put_in(document, ["definition", "topology", "agents"], [
        %{member | "definition" => Map.put(member["definition"], "extra", true)}
      ]),
      put_in(
        document,
        ["definition", "topology", "connections"],
        [%{connection | "delivery" => "multicast"}]
      ),
      update_in(document, ["definition"], fn fields ->
        fields |> Map.delete("plugins") |> Map.put("extensions", fields["plugins"])
      end),
      put_in(document, ["definition", "plugins"], [Map.put(plugin, "extra", true)]),
      put_in(document, ["definition", "plugins"], [false]),
      put_in(document, ["definition", "plugins"], [
        %{plugin | "provider" => %{"id" => "missing"}}
      ])
    ]

    for value <- invalid, do: assert({:error, _} = Jido.Test.AgentServer.Registry.decode(value, registry))

    for source <- [nil, [], %URI{}],
        do: assert({:error, _} = Jido.Test.AgentServer.Registry.encode(source, registry))

    at_limit = Jason.encode!(String.duplicate("x", 8_388_606))
    over_limit = Jason.encode!(String.duplicate("x", 8_388_607))
    assert byte_size(at_limit) == 8_388_608
    assert byte_size(over_limit) == 8_388_609

    assert {:error, [%Jido.Codec.Issue{code: :invalid_document}]} =
             Jido.Test.AgentServer.Registry.decode_json(at_limit, registry)

    assert {:error,
            [
              %Jido.Codec.Issue{
                code: :invalid_json,
                details: %{maximum_bytes: 8_388_608}
              }
            ]} = Jido.Test.AgentServer.Registry.decode_json(over_limit, registry)

    for json <- [nil, "{"] do
      assert {:error, _} = Jido.Test.AgentServer.Registry.decode_json(json, registry)
    end
  end

  @tag obligation: "jido.agent.I20"
  test "hydration fails when a registered Agent provenance module is absent" do
    definition = Jido.Agent.define!(%{name: "missing_module", module: __MODULE__.AbsentModule})

    catalog =
      Catalog.from_targets!(__MODULE__, :jido, %{
        {"agent/missing", 1} => __MODULE__.AbsentModule,
        {"agent/schema", 1} => definition.schema
      })

    assert {:ok, document} = Jido.Agent.Codec.encode(definition, catalog)

    assert {:error, [%Jido.Codec.Issue{code: :module_not_available, path: ["definition", "module"]}]} =
             Jido.Agent.Codec.decode(document, catalog)
  end

  defp registry(definition, target) do
    entries = %{
      {"schemas/agent", 1} => definition.schema,
      {"atoms/by", 1} => :by
    }

    entries =
      if target, do: Map.put(entries, {"actions/target", 1}, target), else: entries

    Catalog.from_targets!(__MODULE__, :jido, entries)
  end
end
