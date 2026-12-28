defmodule Jido.Persistence.SnapshotTest do
  use Covenant.Case, component: "jido.persistence", async: true
  alias Jido.Agent
  alias Jido.Persistence
  alias Jido.Persistence.{Record, Store}
  alias Jido.Test.Agent.EvolutionFixtures, as: F

  defmodule ContextUpgrade do
    use Jido.Action,
      name: "persistence_context_upgrade"

    def run(%{snapshot: snapshot}, %{observer: observer, mode: :ok}) do
      send(observer, :upgrade_context)
      {:ok, %{snapshot: snapshot}, []}
    end

    def run(%{snapshot: _snapshot}, %{mode: :error}), do: {:error, :upgrade_rejected}
  end

  defmodule RenameRoutingAction do
    use Jido.Action, name: "persistence_rename_routing_action"

    def run(%{snapshot: snapshot}, %{legacy: legacy}) do
      routes =
        Enum.map(snapshot.agent.routes, fn
          %{handler: %{target: ^legacy}} = route -> put_in(route.handler.target, F.Work)
          route -> route
        end)

      agent = %{snapshot.agent | routes: routes, vsn: snapshot.agent.vsn + 1}
      with {:ok, next} <- Persistence.snapshot(agent), do: {:ok, %{snapshot: next}}
    end
  end

  defmodule RuntimePlugin do
    use Jido.Plugin

    def state_spec(_opts), do: {:runtime_owned, Jido.Joi.integer() |> Jido.Joi.default(0)}
  end

  defmodule StaticExtension do
    use Jido.Plugin, id: "persistence.static_extension"
  end

  defmodule InputCheck do
    def valid(_value, _opts), do: :ok
  end

  defmodule OutputCheck do
    def valid(_value, _opts), do: :ok
  end

  defmodule SchemaAction do
    use Jido.Action,
      name: "persistence_schema_action",
      schema:
        Jido.Joi.object(%{
          input: Jido.Joi.any() |> Jido.Joi.refine({Jido.Persistence.SnapshotTest.InputCheck, :valid, []})
        }),
      output_schema:
        Jido.Joi.object(%{
          output: Jido.Joi.any() |> Jido.Joi.refine({Jido.Persistence.SnapshotTest.OutputCheck, :valid, []})
        })

    def run(input, _context), do: {:ok, %{output: input.input}}
  end

  defmodule ActionWithFlowFunction do
    use Jido.Action,
      name: "persistence_action_with_flow_function"

    def run(input, _context), do: {:ok, input}
    def flow, do: Jido.Test.Agent.EvolutionFixtures.Flow.flow()
  end

  defmodule NestedFlow do
    use Jido.Flow, name: "snapshot_nested"
    alias Jido.Flow.Builder

    @round Builder.new("round") |> Builder.reduce(:speak, F.Flow.flow(), over: :items) |> Builder.build!()
    @trial Builder.new("trial") |> Builder.iterate(:repeat, flow: @round, repeat: 2) |> Builder.build!()

    flow do
      scope "discussion", branches: [@trial], params: input()
      output result("discussion")
    end
  end

  defmodule InlineAgent do
    use Jido.Agent, name: "snapshot_inline_agent"

    state do
      schema Jido.Joi.object(%{count: Jido.Joi.integer() |> Jido.Joi.default(0)})
    end

    routes do
      route "inline.action" do
        action _params, context: context do
          {:ok, context.agent_state}
        end
      end

      route "inline.flow" do
        flow do
          step "work", action: Jido.Test.Agent.EvolutionFixtures.Work, params: %{}
          output result("work")
        end
      end
    end
  end

  defp route(path, kind, target) when kind in [:action, :flow],
    do: %{
      path: path,
      handler: %{kind: kind, target: target},
      state: %{source: :output, path: []}
    }

  defp route(path, kind, target),
    do: %{path: path, handler: %{kind: kind, target: target}}

  defp replace_definition(agent, attrs) do
    definition =
      agent
      |> Agent.definition()
      |> struct!(attrs)
      |> Agent.define!()

    Agent.instantiate!(definition, id: agent.id, state: agent.state)
  end

  @tag obligation: "jido.persistence.I12"
  test "offline re-checkpoint retains settled Turn metadata and rejects a stale revision" do
    store = {Persistence.ETS, table: __MODULE__}
    opts = [namespace: "offline-recheckpoint"]
    agent = %{F.agent() | id: "recheckpoint-#{System.unique_integer([:positive])}"}
    signal = F.signal([])

    assert {:ok, running} =
             Jido.Durable.Continuation.running(%{
               id: "settled-turn",
               signal: signal,
               admitted_signal: signal,
               context: %{},
               plugin_inputs: %{},
               target: F.Flow,
               expires_at: :infinity
             })

    turn = Jido.Durable.Continuation.put_status!(running, :completed)
    assert :ok = Persistence.save_agent(store, agent, opts ++ [revision: 8, agent_revision: 4, server_turn: turn])

    assert {:ok, ^agent, 8, 4, ^turn} =
             Persistence.load_agent_with_server_turn(store, agent.module, agent.id, opts)

    assert :ok =
             Persistence.save_agent(
               store,
               agent,
               opts ++ [revision: 9, expected_revision: 8, agent_revision: 4, server_turn: turn]
             )

    assert {:error, :conflict} =
             Persistence.save_agent(
               store,
               agent,
               opts ++ [revision: 10, expected_revision: 8, agent_revision: 4, server_turn: turn]
             )

    assert {:ok, ^agent, 9, 4, ^turn} =
             Persistence.load_agent_with_server_turn(store, agent.module, agent.id, opts)
  end

  @tag obligation: "jido.persistence.I6"
  test "complete definition and state round trip without a source module" do
    source = F.agent()

    agent =
      replace_definition(source, %{
        routes: source.routes ++ [route("extra", :action, F.Work)],
        topology: %{agents: [%{name: :worker, definition: F.Worker}], connections: []},
        plugins: [
          %{id: F.Counter.id(), provider: F.Counter, vsn: F.Counter.vsn(), data: %{}}
        ]
      })

    assert {:ok, snapshot} = Persistence.snapshot(agent)
    assert snapshot.format == 1
    assert snapshot.state_format == :default
    assert snapshot.agent.state.counter == %{saved: 3}

    assert snapshot.agent.topology.agents |> hd() |> Map.fetch!(:definition) ==
             F.Worker.definition()

    assert {:ok, restored} = Persistence.restore(snapshot)
    assert restored.routes === agent.routes
    assert restored.state === agent.state
    assert restored.plugins === agent.plugins
    assert restored.topology.agents |> hd() |> Map.fetch!(:definition) == F.Worker.definition()
    assert agent.topology.agents |> hd() |> Map.fetch!(:definition) == F.Worker
  end

  @tag obligation: "jido.persistence.I6"
  test "portable forward targets are not treated as code references" do
    source = F.agent()

    agent =
      replace_definition(source, %{
        routes:
          source.routes ++
            [
              %{
                path: "send.parent",
                handler: %{kind: :forward, target: %{kind: :parent}},
                state: :unchanged
              }
            ]
      })

    assert {:ok, snapshot} = Persistence.snapshot(agent)
    assert Enum.all?(Map.keys(snapshot.references), &is_atom/1)
    assert {:ok, ^agent} = Persistence.restore(snapshot)
  end

  @tag obligation: "jido.persistence.I6"
  test "saved fields are authoritative even if source provenance is unavailable" do
    agent = %{F.agent() | module: NotLoadedSnapshotOrigin, vsn: 7}
    assert {:ok, snapshot} = Persistence.snapshot(agent)
    assert {:ok, ^agent} = Persistence.restore(snapshot)
  end

  @tag obligation: "jido.persistence.I6"
  test "a stale source schema does not replace saved schema or routes" do
    agent = %{F.agent() | module: F.Worker, name: "changed", vsn: 9}
    assert {:ok, snapshot} = Persistence.snapshot(agent)
    assert {:ok, ^agent} = Persistence.restore(snapshot)
    refute agent.routes == F.Worker.definition().routes
  end

  @tag obligation: "jido.persistence.I7"
  test "changed and unavailable code return reference errors" do
    assert {:ok, snapshot} = Persistence.snapshot(F.agent())
    changed = put_in(snapshot.references[F.Work], <<0::128>>)

    assert {:error,
            %Jido.Error.ValidationError{
              code: :changed_reference,
              path: [0, :references],
              details: %{module: F.Work}
            }} = Persistence.restore(changed)

    missing = %{
      snapshot
      | references: Map.put(snapshot.references, MissingSnapshotCode, <<0::128>>)
    }

    assert {:error,
            %Jido.Error.ValidationError{
              code: :unavailable_reference,
              path: path,
              details: %{module: MissingSnapshotCode}
            }} = Persistence.restore(missing)

    assert List.last(path) == :references
  end

  @tag obligation: "jido.persistence.I6"
  test "snapshot envelope and final state are checked" do
    assert {:ok, snapshot} = Persistence.snapshot(F.agent())

    for invalid <- [
          nil,
          %{},
          Map.put(snapshot, :extra, true),
          %{snapshot | format: 99},
          %{snapshot | agent: nil},
          %{snapshot | references: %{bad: 1}},
          put_in(snapshot.agent.state.count, "bad")
        ] do
      assert {:error, _} = Persistence.restore(invalid)
    end

    assert {:error, _} = Persistence.snapshot(%{F.agent() | state: %{count: "bad"}})

    invalid_references = %{snapshot | references: %{"not-an-atom" => <<0::128>>}}

    assert {:error, %Jido.Error.ValidationError{code: :invalid_snapshot}} =
             Jido.Persistence.Snapshot.envelope(invalid_references)
  end

  @tag obligation: "jido.persistence.I6"
  test "snapshot format 1 rejects other formats" do
    assert {:ok, snapshot} = Persistence.snapshot(F.agent())

    assert {:error,
            %Jido.Error.ValidationError{
              code: :unsupported_snapshot_format,
              path: [:format],
              details: %{format: 2, supported_formats: [1]}
            }} = Persistence.restore(%{snapshot | format: 2})
  end

  @tag obligation: "jido.persistence.I6"
  test "snapshot format 1 rejects the old route shape" do
    assert {:ok, snapshot} = Persistence.snapshot(F.agent())

    [route | routes] = snapshot.agent.routes
    old_agent = %{snapshot.agent | routes: [Map.drop(route, [:state, :reply]) | routes]}

    assert {:error, %Jido.Error.ValidationError{code: :not_canonical}} =
             Persistence.restore(%{snapshot | agent: old_agent})
  end

  @tag obligation: "jido.persistence.I7"
  test "Plugin runtime and Action schemas retain all executable references" do
    plugin_agent =
      Agent.define!(%{
        name: "runtime_reference_snapshot",
        plugins: [
          %{
            id: RuntimePlugin.id(),
            provider: RuntimePlugin,
            vsn: RuntimePlugin.vsn(),
            data: %{}
          },
          %{
            id: StaticExtension.id(),
            provider: StaticExtension,
            vsn: StaticExtension.vsn(),
            data: %{}
          }
        ]
      })
      |> Agent.instantiate!(id: "runtime-reference")

    assert {:ok, plugin_snapshot} = Persistence.snapshot(plugin_agent)

    assert plugin_snapshot.references == %{
             RuntimePlugin => RuntimePlugin.module_info(:md5),
             StaticExtension => StaticExtension.module_info(:md5)
           }

    action_agent =
      Agent.define!(%{
        name: "action_schema_reference_snapshot",
        routes: [
          %{
            path: "schema",
            handler: %{kind: :action, target: SchemaAction},
            state: %{source: :output, path: []}
          }
        ]
      })
      |> Agent.instantiate!(id: "action-schema-reference")

    assert {:ok, action_snapshot} = Persistence.snapshot(action_agent)

    assert action_snapshot.references == %{
             SchemaAction => SchemaAction.module_info(:md5),
             InputCheck => InputCheck.module_info(:md5),
             OutputCheck => OutputCheck.module_info(:md5)
           }
  end

  @tag obligation: "jido.persistence.I7"
  test "an Action route does not treat an unrelated flow function as executable code" do
    agent =
      Agent.define!(%{
        name: "action_with_flow_function_snapshot",
        routes: [
          %{
            path: "action",
            handler: %{kind: :action, target: ActionWithFlowFunction},
            state: :unchanged
          }
        ]
      })
      |> Agent.instantiate!(id: "action-with-flow-function")

    assert {:ok, snapshot} = Persistence.snapshot(agent)

    assert snapshot.references == %{
             ActionWithFlowFunction => ActionWithFlowFunction.module_info(:md5)
           }
  end

  @tag obligation: ["jido.persistence.I7", "jido.persistence.I8"]
  test "upgrade runs before old code resolution and validates only target references" do
    assert {:ok, snapshot} = Persistence.snapshot(F.agent())

    old = %{
      snapshot
      | references: %{MissingOldHandler => <<0::128>>},
        agent: %{
          snapshot.agent
          | routes: [
              %{hd(snapshot.agent.routes) | handler: %{kind: :action, target: MissingOldHandler}}
            ]
        }
    }

    assert {:error, %{code: :unavailable_reference}} = Persistence.restore(old)
    assert {:ok, upgraded} = Persistence.upgrade(old, F.Upgrade)
    assert upgraded.id == snapshot.agent.id
    assert upgraded.routes == []
    assert upgraded.state == %{count: 7}
    assert old.references == %{MissingOldHandler => <<0::128>>}
    assert snapshot.agent == F.agent()
  end

  @tag obligation: "jido.persistence.I8"
  test "upgrade rejects identity changes, invalid state, directives, and invalid results" do
    assert {:ok, snapshot} = Persistence.snapshot(F.agent())

    for mode <- [:state, :nonportable, :raise] do
      assert {:error, _} = Persistence.upgrade(snapshot, F.BadUpgrade, context: %{mode: mode})
    end

    for mode <- [:identity, :origin] do
      assert {:error, %Jido.Error.ValidationError{code: :upgrade_identity, path: [:agent]}} =
               Persistence.upgrade(snapshot, F.BadUpgrade, context: %{mode: mode})
    end

    for mode <- [:directive, :result, :extra] do
      assert {:error, %Jido.Error.ValidationError{code: :invalid_upgrade_result}} =
               Persistence.upgrade(snapshot, F.BadUpgrade, context: %{mode: mode})
    end

    assert {:error, %Jido.Error.ValidationError{code: :invalid_upgrade}} =
             Persistence.upgrade(snapshot, F.Flow)

    assert {:ok, restored} = Persistence.restore(snapshot)
    assert restored === F.agent()
  end

  @tag obligation: "jido.persistence.I8"
  test "upgrade passes context and accepts the exact empty-Directive result" do
    assert {:ok, snapshot} = Persistence.snapshot(F.agent())

    assert {:ok, restored} =
             Persistence.upgrade(snapshot, ContextUpgrade, context: %{observer: self(), mode: :ok})

    assert restored === F.agent()
    assert_receive :upgrade_context

    assert {:error, %Jido.Error.ExecutionError{details: %{reason: :upgrade_rejected}}} =
             Persistence.upgrade(snapshot, ContextUpgrade, context: %{mode: :error})

    assert {:error, _reason} = Persistence.upgrade(snapshot, String)
  end

  @tag obligation: ["jido.persistence.I8", "jido.persistence.I16"]
  test "stored upgrade resolves old code only after the Action and commits the next revision" do
    store = {Persistence.ETS, table: __MODULE__}
    namespace = "stored-upgrade"
    opts = [namespace: namespace]
    agent = %{F.agent() | id: "stored-upgrade-#{System.unique_integer([:positive])}"}
    assert :ok = Persistence.create_agent(store, agent, opts)

    address = Agent.Address.new!(namespace: namespace, id: agent.id)
    key = Persistence.agent_key(address)
    assert {:ok, bytes, condition} = Store.read(store, key)
    assert {:ok, record} = Record.decode(bytes)
    snapshot = Record.checkpoint(record)

    old_snapshot = %{
      snapshot
      | references: %{MissingStoredHandler => <<0::128>>},
        agent: %{
          snapshot.agent
          | routes: [
              %{hd(snapshot.agent.routes) | handler: %{kind: :action, target: MissingStoredHandler}}
            ]
        }
    }

    assert {:ok, old_bytes} = Record.encode(%{record | checkpoint: old_snapshot})
    assert :ok = Store.compare_and_swap(store, key, condition, old_bytes)

    assert {:error, %{code: :unavailable_reference}} =
             Persistence.load_agent(store, agent.module, agent.id, opts)

    assert {:ok, upgraded, 1} =
             Persistence.upgrade_agent(store, agent.module, agent.id, F.Upgrade, opts)

    assert upgraded.id == agent.id
    assert upgraded.routes == []
    assert upgraded.state == %{count: 7}

    assert {:ok, ^upgraded, 1} =
             Persistence.load_agent_with_revision(store, agent.module, agent.id, opts)
  end

  @tag obligation: "jido.persistence.I16"
  test "an explicit legacy module permits an offline rename without losing Session history" do
    module = Jido.Test.AI.SimpleAgent
    legacy = __MODULE__.RemovedRoutingAction
    Module.create(legacy, quote(do: def(old?, do: true)), Macro.Env.location(__ENV__))
    on_exit(fn -> :code.purge(legacy) end)

    {:ok, session} =
      Jido.AI.Thread.Projection.append(Jido.Session.new(), %{role: :user, content: "Keep this ticket history"}, %{}, 1)

    agent = module.instantiate!(id: "rename-routing-action", state: %{session: session})
    store = {Persistence.ETS, table: __MODULE__}
    opts = [namespace: "rename-routing-action"]
    :ok = Persistence.create_agent(store, agent, opts)
    address = Agent.Address.new!(namespace: opts[:namespace], id: agent.id)
    key = Persistence.agent_key(address)
    {:ok, bytes, condition} = Store.read(store, key)
    {:ok, record} = Record.decode(bytes)
    snapshot = record.checkpoint
    {:ok, canonical} = Jido.Agent.Route.normalize(route("ticket.legacy", :action, F.Work))
    routes = [put_in(canonical.handler.target, legacy) | snapshot.agent.routes]

    snapshot = %{
      snapshot
      | agent: %{snapshot.agent | routes: routes},
        references: Map.put(snapshot.references, legacy, <<0::128>>)
    }

    {:ok, old_bytes} = Record.encode(%{record | checkpoint: snapshot})
    :ok = Store.compare_and_swap(store, key, condition, old_bytes)
    assert :code.delete(legacy)
    :code.purge(legacy)

    name = Atom.to_string(legacy)

    assert {:error, {:unavailable_persistence_module, ^name}} =
             Persistence.load_agent(store, module, agent.id, opts)

    assert {:error, {:unavailable_persistence_module, ^name}} =
             Persistence.upgrade_agent(store, module, agent.id, RenameRoutingAction, opts)

    assert {:ok, upgraded, 1} =
             Persistence.upgrade_agent(
               store,
               module,
               agent.id,
               RenameRoutingAction,
               opts ++ [legacy_modules: [legacy], context: %{legacy: legacy}]
             )

    assert upgraded.id == agent.id
    assert upgraded.state.session == session
    assert Enum.any?(upgraded.routes, &(&1.path == "ticket.legacy" and &1.handler.target == F.Work))
    assert {:ok, ^upgraded} = Persistence.load_agent(store, module, agent.id, opts)
  end

  @tag obligation: "jido.persistence.I16"
  test "stored upgrade rejects a nonterminal durable Turn without changing bytes" do
    store = {Persistence.ETS, table: __MODULE__}
    namespace = "stored-upgrade-turn"
    opts = [namespace: namespace]
    agent = %{F.agent() | id: "stored-turn-#{System.unique_integer([:positive])}"}
    assert :ok = Persistence.create_agent(store, agent, opts)

    signal = F.signal([])

    assert {:ok, turn} =
             Jido.Durable.Continuation.running(%{
               id: "turn-1",
               signal: signal,
               admitted_signal: signal,
               context: %{},
               plugin_inputs: %{},
               target: F.Flow,
               expires_at: :infinity
             })

    address = Agent.Address.new!(namespace: namespace, id: agent.id)
    key = Persistence.agent_key(address)
    assert {:ok, bytes, condition} = Store.read(store, key)
    assert {:ok, record} = Record.decode(bytes)
    assert {:ok, turn_bytes} = Record.encode(Map.put(record, :server_turn, turn))
    assert :ok = Store.compare_and_swap(store, key, condition, turn_bytes)

    assert {:error, :turn_in_flight} =
             Persistence.upgrade_agent(store, agent.module, agent.id, F.Upgrade, opts)

    assert {:ok, ^turn_bytes, _condition} = Store.read(store, key)
  end

  @tag obligation: "jido.persistence.I12"
  test "state and replacement definition share one storage revision; conflicts retain bytes" do
    store = {Persistence.ETS, table: __MODULE__}
    opts = [namespace: "evolution"]
    agent = %{F.agent() | id: "snapshot-#{System.unique_integer([:positive])}"}
    assert :ok = Persistence.create_agent(store, agent, opts)

    next =
      replace_definition(agent, %{
        routes: agent.routes ++ [route("new", :action, F.Work)],
        plugins: [
          %{id: F.Counter.id(), provider: F.Counter, vsn: F.Counter.vsn(), data: %{}}
        ]
      })

    assert :ok = Persistence.save_agent(store, next, opts ++ [expected_revision: 0, revision: 1])

    assert {:ok, ^next, 1} =
             Persistence.load_agent_with_revision(store, agent.module, agent.id, opts)

    address = Agent.Address.new!(namespace: "evolution", id: agent.id)
    key = Persistence.agent_key(address)
    assert {:ok, bytes} = Persistence.ETS.get(key, elem(store, 1))

    assert {:error, :conflict} =
             Persistence.save_agent(store, agent, opts ++ [expected_revision: 0, revision: 2])

    assert {:ok, ^next, 1} =
             Persistence.load_agent_with_revision(store, agent.module, agent.id, opts)

    assert {:ok, ^bytes} = Persistence.ETS.get(key, elem(store, 1))
  end

  @tag obligation: "jido.persistence.I7"
  test "a missing reference manifest entry cannot bypass code checks" do
    assert {:ok, snapshot} = Persistence.snapshot(F.agent())

    assert {:error, %{code: :snapshot_references}} =
             Persistence.restore(%{snapshot | references: %{}})

    extra = put_in(snapshot.references[String], String.module_info(:md5))

    assert {:error, %Jido.Error.ValidationError{code: :snapshot_references, path: [:references]}} =
             Persistence.restore(extra)

    assert {:error, _} = Persistence.snapshot(Agent.definition(F.agent()))
  end

  @tag obligation: ["jido.persistence.I6", "jido.persistence.I11"]
  test "custom state conversion cannot replace the accepted definition" do
    original = F.Custom.instantiate!(id: "custom", state: %{count: 4})

    agent = replace_definition(original, %{routes: [route("saved", :action, F.Work)]})

    assert {:ok, snapshot} = Persistence.snapshot(agent)
    assert snapshot.state_format == :custom
    assert snapshot.agent.state == %{id: "custom", saved: 4}
    assert snapshot.references[F.Custom] == F.Custom.module_info(:md5)
    assert {:ok, ^agent} = Persistence.restore(snapshot)
    refute agent.routes == F.Custom.definition().routes
    missing = %{snapshot | references: Map.delete(snapshot.references, F.Custom)}

    assert {:error, %{code: :snapshot_references}} =
             Persistence.restore(missing, context: %{observer: self()})

    refute_received :restored
  end

  @tag obligation: ["jido.persistence.I7", "jido.persistence.I11"]
  test "missing saved declarations stop custom restore before its callback" do
    original = F.Custom.instantiate!(id: "custom-order", state: %{count: 4})

    action = replace_definition(original, %{routes: [route("action", :action, F.Work)]})

    transform =
      replace_definition(original, %{
        routes: [route("transform", :transform, {F.Transform, :run, 1})]
      })

    for {agent, missing} <- [
          {original, F.Custom},
          {action, F.Work},
          {transform, F.Transform}
        ] do
      assert {:ok, snapshot} = Persistence.snapshot(agent)
      snapshot = %{snapshot | references: Map.delete(snapshot.references, missing)}

      assert {:error, %Jido.Error.ValidationError{code: :snapshot_references, path: [:references]}} =
               Persistence.restore(snapshot, context: %{observer: self()})

      refute_received :restored
    end
  end

  @tag obligation: "jido.persistence.I7"
  test "Flow snapshots retain their declared executable dependencies" do
    for module <- [F.Flow, NestedFlow] do
      agent = replace_definition(F.agent(), %{routes: [route("run", :flow, module)]})

      assert {:ok, snapshot} = Persistence.snapshot(agent)
      assert snapshot.references[module] == module.module_info(:md5)
      assert snapshot.references[F.Work] == F.Work.module_info(:md5)
      assert {:ok, ^agent} = Persistence.restore(snapshot)

      assert {:error, %{code: :changed_reference}} =
               Persistence.restore(put_in(snapshot.references[F.Work], <<0::128>>))
    end
  end

  @tag obligation: "jido.persistence.I7"
  test "snapshots retain generated inline Action and Flow references" do
    action = InlineAgent.route_executable!("inline.action")
    flow = InlineAgent.route_executable!("inline.flow")
    agent = InlineAgent.instantiate!(id: "inline-snapshot")

    assert function_exported?(action, :__jido_inline_action__, 0)
    assert function_exported?(flow, :__jido_inline_flow__, 0)
    assert {:ok, snapshot} = Persistence.snapshot(agent)
    assert snapshot.references[action] == action.module_info(:md5)
    assert snapshot.references[flow] == flow.module_info(:md5)
    assert {:ok, ^agent} = Persistence.restore(snapshot)
  end

  @tag obligation: "jido.persistence.I7"
  test "transform MFA handlers retain their callback module" do
    agent =
      Agent.define!(%{
        name: "transform_snapshot",
        routes: [
          %{
            path: "transform",
            handler: %{kind: :transform, target: {F.Transform, :run, 1}}
          }
        ]
      })
      |> Agent.instantiate!(id: "transform-snapshot")

    assert {:ok, snapshot} = Persistence.snapshot(agent)
    assert snapshot.references == %{F.Transform => F.Transform.module_info(:md5)}
    assert {:ok, ^agent} = Persistence.restore(snapshot)
  end

  @tag obligation: "jido.persistence.I7"
  test "schema refinements are code references and tuple defaults remain data" do
    schema =
      Jido.Joi.object(%{
        value: Jido.Joi.any() |> Jido.Joi.refine({F.Checks, :valid, []}) |> Jido.Joi.default({NotAModule, :tuple, []})
      })

    agent = Agent.define!(%{name: "schema", schema: schema}) |> Agent.instantiate!(id: "schema")
    assert {:ok, snapshot} = Persistence.snapshot(agent)
    assert snapshot.references == %{F.Checks => F.Checks.module_info(:md5)}
    assert {:ok, ^agent} = Persistence.restore(snapshot)
    assert {:error, _} = Persistence.snapshot(nil)
  end

  @tag obligation: ["jido.persistence.I6", "jido.persistence.I11"]
  test "a changed source module cannot change saved fields or select new callbacks" do
    module = Module.concat(__MODULE__, "Reloaded#{System.unique_integer([:positive])}")

    Module.create(
      module,
      quote do
        def definition, do: Jido.Agent.define!(%{name: "before", module: __MODULE__})
      end,
      Macro.Env.location(__ENV__)
    )

    on_exit(fn ->
      :code.purge(module)
      :code.delete(module)
    end)

    original = Agent.instantiate!(module, id: "reload")
    assert {:ok, snapshot} = Persistence.snapshot(original)
    refute Map.has_key?(snapshot.references, module)
    :code.purge(module)
    :code.delete(module)

    Module.create(
      module,
      quote do
        def definition,
          do:
            Jido.Agent.define!(%{
              name: "after",
              module: __MODULE__,
              schema: Jido.Joi.object(%{required: Jido.Joi.integer()})
            })

        def checkpoint(_, _), do: raise("new checkpoint must not run")
        def restore(_, _), do: raise("new restore must not run")
      end,
      Macro.Env.location(__ENV__)
    )

    assert {:ok, ^original} = Persistence.restore(snapshot)
  end
end
