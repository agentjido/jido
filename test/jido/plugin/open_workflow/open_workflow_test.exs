defmodule Jido.OpenWorkflowTest do
  use Covenant.Case, component: "jido.plugin.open_workflow", async: false

  alias Jido.{Action.Output, Agent, Durable, Error, Exec, Flow, OpenWorkflow, Signal}
  alias Jido.Agent.Directive.{Emit, Reply}

  @document %{"dsl" => "1.1.0", "namespace" => "test", "name" => "open-workflow-test", "version" => "1.0.0"}
  @source """
  document:
    dsl: '1.1.0'
    namespace: test
    name: open-workflow-test
    version: '1.0.0'
  do:
    - fixed:
        set: {value: fixed}
  """

  defmodule Workflow do
    use Jido.Flow, name: "open-workflow-test", extensions: [Jido.OpenWorkflow.Extension]

    flow do
      open_workflow("""
      document: {dsl: '1.1.0', namespace: test, name: open-workflow-test, version: '1.0.0'}
      do:
        - fixed:
            set: {value: fixed}
      """)
    end
  end

  defmodule Multiply do
    use Jido.Action,
      name: "ows_multiply",
      schema: Jido.Joi.object(%{"value" => Jido.Joi.integer(), "by" => Jido.Joi.integer()})

    @impl true
    def run(%{"value" => value, "by" => by}, _context), do: {:ok, %{"product" => value * by}}
  end

  defmodule EchoRequest do
    use Jido.Action, name: "ows_echo_request", schema: Jido.Joi.map()

    @impl true
    def run(params, _context), do: {:ok, %{"request" => params}}
  end

  defmodule WorkflowAgent do
    use Jido.Agent,
      name: "ows_test_agent",
      plugins: [
        {Jido.Plugin.OpenWorkflow, %{workflow: Workflow, signal: "test.ows.request", as: :run_workflow}}
      ]

    routes do
      signal_source "/test/ows"
    end
  end

  defmodule ScopedWorkflow do
    use Jido.Flow, name: "ows-scoped", extensions: [Jido.OpenWorkflow.Extension]

    flow do
      open_workflow("""
      document: {dsl: '1.1.0', namespace: test, name: ows-scoped, version: '1.0.0'}
      do:
        - handle:
            try:
              - emitDiscarded:
                  emit:
                    event:
                      with: {source: /test/ows, type: test.ows.discarded}
              - fault:
                  raise:
                    error: {type: 'urn:test:ows', status: 422}
            catch:
              errors: {with: {status: 422}}
              as: problem
              do:
                - collect:
                    for: {in: '${ [.id] }', each: id}
                    do:
                      - keep:
                          set: {status: '${ $problem.status }', original: '${ $id }'}
        - race:
            fork:
              compete: true
              branches:
                - winner:
                    set: '${ . + {won: true} }'
                    then: end
                - failure:
                    raise:
                      error: {type: 'urn:test:ows', status: 500}
        - mustNotRun:
            set: '${ error("skipped") }'
      """)
    end
  end

  defmodule ScopedAgent do
    use Jido.Agent,
      name: "ows_scoped_agent",
      plugins: [{Jido.Plugin.OpenWorkflow, %{workflow: ScopedWorkflow, signal: "test.ows.scoped"}}]

    routes do
      signal_source "/test/ows"
    end
  end

  @tag obligation: "jido.plugin.open_workflow.I1"
  test "YAML, JSON and maps produce the same canonical artifact" do
    document = document([%{"fixed" => %{"set" => %{"value" => "fixed"}}}])
    assert {:ok, %Flow{} = flow} = OpenWorkflow.compile(document)
    assert OpenWorkflow.from_yaml(JSON.encode!(document)) == {:ok, flow}
    assert OpenWorkflow.from_yaml(@source) == {:ok, flow}
    assert Workflow.flow() == flow
  end

  @tag obligation: "jido.plugin.open_workflow.I1"
  test "stores the imported artifact with a normal trusted Flow Catalog" do
    catalog =
      Jido.Catalog.from_targets!(__MODULE__, :jido, %{
        {"test/ows/action", 1} => Jido.OpenWorkflow.Task,
        {"test/ows/schema", 1} => Jido.Joi.map()
      })

    opts = [catalog: catalog, codec: Jido.Flow.Codec]

    for flow <- [Workflow.flow(), ScopedWorkflow.flow()] do
      assert {:ok, json} = Jido.Codec.encode_json(flow, opts)
      assert {:ok, ^flow} = Jido.Codec.decode_json(json, opts)
    end
  end

  @tag obligation: "jido.plugin.open_workflow.I1"
  test "rejects duplicate YAML keys, dangling and cross-scope targets, unsupported tasks, and cycles" do
    duplicate = String.replace(@source, "set: {value: fixed}", "set: {value: one, value: two}")
    assert {:error, duplicate_error} = OpenWorkflow.from_yaml(duplicate)
    assert duplicate_error.details.path == ["do", 0, "fixed", "set", "value"]

    first = %{"first" => %{"set" => %{}, "then" => "second"}}
    second = %{"second" => %{"set" => %{}, "then" => "first"}}
    nested = %{"scope" => %{"do" => [first]}}
    unsupported = %{"pending" => %{"wait" => %{"seconds" => 1}}}

    for {tasks, reason} <- [
          {[first], :unknown_task},
          {[nested, second], :unknown_task},
          {[first, second], :cyclic_control_flow},
          {[unsupported], :unsupported_feature}
        ] do
      assert {:error, error} = OpenWorkflow.compile(document(tasks))
      assert error.details.ows_reason == reason
    end
  end

  @tag obligation: "jido.plugin.open_workflow.I1"
  test "rejects documents outside the supported profile at the offending path" do
    set = %{"set" => %{}}

    for {document, path, reason} <- [
          {put_in(document([%{"a" => set}]), ["document", "dsl"], "1.0.0"), ["document", "dsl"], :unsupported_version},
          {put_in(document([%{"a" => set}]), ["document", "name"], "Bad Name"), ["document", "name"],
           :invalid_document},
          {put_in(document([%{"a" => set}]), ["document", "version"], "one"), ["document", "version"],
           :invalid_document},
          {put_in(document([%{"a" => set}]), ["document", "version"], 1), ["document", "version"], :invalid_document},
          {Map.put(document([%{"a" => set}]), "evaluate", %{"language" => "js"}), ["evaluate"], :unsupported_feature},
          {document([]), ["do"], :invalid_document},
          {document([%{"a" => set, "b" => set}]), ["do", 0], :invalid_document},
          {document([%{"a" => set}, %{"a" => set}]), ["do", 1, "a"], :duplicate_task},
          {document([%{"a" => "set"}]), ["do", 0, "a"], :invalid_document},
          {document([%{"a" => %{"set" => %{}, "raise" => %{}}}]), ["do", 0, "a"], :invalid_document},
          {document([%{"a" => %{"set" => %{}, "timeout" => 5}}]), ["do", 0, "a", "timeout"], :unsupported_feature},
          {document([%{"a" => %{"set" => 5}}]), ["do", 0, "a", "set"], :invalid_document},
          {document([%{"a" => %{"raise" => %{"error" => "ref"}}}]), ["do", 0, "a", "raise", "error"],
           :unsupported_feature},
          {document([%{"a" => %{"raise" => %{"error" => %{"type" => "urn:e", "status" => "bad"}}}}]),
           ["do", 0, "a", "raise", "error", "status"], :invalid_document},
          {document([%{"a" => %{"switch" => [%{"x" => %{"then" => "end"}}, %{"y" => %{"then" => "end"}}]}}]),
           ["do", 0, "a", "switch"], :invalid_document},
          {document([%{"a" => %{"fork" => %{"branches" => [%{"b" => set}]}}}]), ["do", 0, "a", "fork"],
           :unsupported_feature},
          {document([%{"a" => %{"emit" => %{"event" => %{"with" => %{"source" => "/test"}}}}}]),
           ["do", 0, "a", "emit", "event", "with"], :invalid_document},
          {document([%{"a" => %{"for" => %{"in" => [1], "each" => "x", "at" => "x"}, "do" => [%{"b" => set}]}}]),
           ["do", 0, "a", "for"], :invalid_document},
          {document([%{"a" => %{"for" => %{"in" => [1]}, "do" => [%{"b" => set}, %{"c" => set}]}}]),
           ["do", 0, "a", "do"], :unsupported_feature},
          {document([%{"a" => %{"try" => [%{"b" => set}], "catch" => %{"as" => "input"}}}]),
           ["do", 0, "a", "catch", "as"], :unsupported_feature},
          {document([%{"a" => %{"call" => "unknown"}}]), ["do", 0, "a", "call"], :unsupported_feature}
        ] do
      assert {:error, %Error.ValidationError{details: %{path: ^path, ows_reason: ^reason}}} =
               OpenWorkflow.compile(document),
             "expected #{reason} at #{inspect(path)}"
    end
  end

  @tag obligation: "jido.plugin.open_workflow.I1"
  test "the calls registry accepts only named Jido Action modules" do
    tasks = [%{"a" => %{"set" => %{}}}]

    for {opts, path, reason} <- [
          {[calls: %{"multiply" => String}], ["calls", "multiply"], :invalid_registry},
          {[calls: %{multiply: Multiply}], ["calls"], :invalid_registry},
          {[calls: [{"multiply", Multiply}]], ["calls"], :invalid_registry},
          {[timeout: 5], [], :invalid_options}
        ] do
      assert {:error, %Error.ValidationError{details: %{path: ^path, ows_reason: ^reason}}} =
               OpenWorkflow.compile(document(tasks), opts)
    end
  end

  @tag obligation: "jido.plugin.open_workflow.I2"
  test "call runs a registered Action with templated arguments" do
    tasks = [
      %{"multiply" => %{"call" => "multiply", "with" => %{"value" => "${ .value }", "by" => 3}}},
      %{"report" => %{"set" => %{"answer" => "${ .product }"}}}
    ]

    assert {:ok, flow} = OpenWorkflow.compile(document(tasks), calls: %{"multiply" => Multiply})
    assert {:ok, %{"answer" => 12}} = Exec.run(flow, %{"value" => 4})

    assert {:error,
            %Error.ValidationError{
              details: %{
                module: Multiply,
                node: "/do/0/multiply/$invoke",
                errors: [%{code: :invalid_type, path: ["value"]}]
              }
            }} = Exec.run(flow, %{"value" => "four"})
  end

  @tag obligation: "jido.plugin.open_workflow.I2"
  test "switch takes the first matching case, its default, or the next task" do
    route = fn cases ->
      [
        %{"route" => %{"switch" => cases}},
        %{"fallthrough" => %{"set" => %{"size" => "unmatched"}, "then" => "end"}},
        %{"small" => %{"set" => %{"size" => "small"}, "then" => "end"}},
        %{"large" => %{"set" => %{"size" => "large"}, "then" => "end"}}
      ]
    end

    big = %{"big" => %{"when" => "${ .n > 10 }", "then" => "large"}}
    huge = %{"huge" => %{"when" => "${ .n > 100 }", "then" => "small"}}
    default = %{"other" => %{"then" => "small"}}

    assert {:ok, with_default} = OpenWorkflow.compile(document(route.([big, huge, default])))
    assert {:ok, %{"size" => "large"}} = Exec.run(with_default, %{"n" => 200})
    assert {:ok, %{"size" => "small"}} = Exec.run(with_default, %{"n" => 1})

    assert {:ok, without_default} = OpenWorkflow.compile(document(route.([big])))
    assert {:ok, %{"size" => "unmatched"}} = Exec.run(without_default, %{"n" => 1})

    broken = %{"broken" => %{"when" => "${ .n.value > 10 }", "then" => "large"}}
    assert {:ok, broken_guard} = OpenWorkflow.compile(document(route.([broken])))

    assert {:error,
            %Error.ExecutionError{details: %{node: "/do/0/route", ows_reason: :jq_failed, ows_error: ows_error}}} =
             Exec.run(broken_guard, %{"n" => "x"})

    assert %{"status" => 400, "type" => "https://open-workflow-specification.org/spec/1.0.0/errors/expression"} =
             ows_error
  end

  @tag obligation: "jido.plugin.open_workflow.I2"
  test "for folds each item into the state and rejects a non-list collection" do
    tasks = [
      %{
        "total" => %{
          "for" => %{"in" => "${ .items }", "each" => "item", "at" => "position"},
          "do" => [%{"add" => %{"set" => "${ . + {sum: ((.sum // 0) + $item), last: $position} }"}}]
        }
      }
    ]

    assert {:ok, flow} = OpenWorkflow.compile(document(tasks))
    assert {:ok, %{"sum" => 6, "last" => 2}} = Exec.run(flow, %{"items" => [1, 2, 3]})

    assert {:error, %{details: %{ows_reason: :for_collection_limit}}} =
             Exec.run(flow, %{"items" => Enum.to_list(1..65)})

    assert {:error, %{details: %{node: "/do/0/total", ows_error: %{"status" => 400, "type" => type}}}} =
             Exec.run(flow, %{"items" => "abc"})

    assert type == "https://open-workflow-specification.org/spec/1.0.0/errors/validation"
  end

  @tag obligation: "jido.plugin.open_workflow.I2"
  test "a registered http call receives its endpoint with scalar input placeholders filled" do
    tasks = [
      %{
        "fetch" => %{
          "call" => "http",
          "with" => %{"method" => "get", "endpoint" => %{"uri" => "https://api.test/users/{id}/{rank}"}}
        }
      }
    ]

    assert {:ok, flow} = OpenWorkflow.compile(document(tasks), calls: %{"http" => EchoRequest})

    assert {:ok, %{"request" => %{"endpoint" => %{"uri" => "https://api.test/users/a%2Fb%20c/3"}}}} =
             Exec.run(flow, %{"id" => "a/b c", "rank" => 3})

    assert {:error, %{details: %{ows_reason: :invalid_uri_parameter}}} =
             Exec.run(flow, %{"id" => %{"nested" => true}, "rank" => 3})
  end

  @tag :tmp_dir
  @tag obligation: "jido.plugin.open_workflow.I1"
  test "open_workflow_file compiles a fold from a file and rejects invalid sources", %{tmp_dir: tmp_dir} do
    path = Path.join(tmp_dir, "total.yaml")

    File.write!(path, """
    document: {dsl: '1.1.0', namespace: test, name: ows-file, version: '1.0.0'}
    do:
      - total:
          for: {in: '${ .items }', each: item}
          do:
            - add:
                set: '${ . + {sum: ((.sum // 0) + $item)} }'
    """)

    [{module, _binary}] =
      Code.compile_string("""
      defmodule Jido.OpenWorkflowTest.FileWorkflow do
        use Jido.Flow, name: "ows-file", extensions: [Jido.OpenWorkflow.Extension]

        flow do
          open_workflow_file(#{inspect(path)})
        end
      end
      """)

    assert {:ok, %{"sum" => 9}} = Exec.run(module.flow(), %{"items" => [4, 5]})

    for {body, message} <- [
          {~s|open_workflow("document: {dsl: '9.9.0'}")|, ~s|at ["document"|},
          {"open_workflow(String.duplicate(\"x\", 2))", "expected a literal Open Workflow string"}
        ] do
      error =
        assert_raise CompileError, fn ->
          Code.compile_string("""
          defmodule Jido.OpenWorkflowTest.InvalidWorkflow#{:erlang.phash2(body)} do
            use Jido.Flow, name: "ows-invalid", extensions: [Jido.OpenWorkflow.Extension]

            flow do
              #{body}
            end
          end
          """)
        end

      assert Exception.message(error) =~ message
    end
  end

  @tag obligation: "jido.plugin.open_workflow.I1"
  test "malformed map data returns an import error at the source path" do
    task = %{"tryTask" => %{"try" => [%{<<255>> => %{"set" => %{}}}], "catch" => %{}}}

    for {tasks, path} <- [
          {[task], ["do", 0, "tryTask", "try", 0, <<255>>]},
          {[%{"valid" => %{"set" => %{}}} | :invalid], ["do", 1]},
          {[%{"setTask" => %{"set" => %{"data" => %{1 => 2}}}}], ["do", 0, "setTask", "set", "data", 1]}
        ] do
      assert {:error, %Error.ValidationError{details: %{path: ^path, ows_reason: :invalid_document}}} =
               OpenWorkflow.compile(document(tasks))
    end
  end

  @tag obligation: "jido.plugin.open_workflow.I2"
  test "filters input, skips task work, exports context, and exits only the nested scope" do
    tasks = [
      %{
        "group" => %{
          "input" => %{"from" => ".nested"},
          "do" => [
            %{"skip" => %{"if" => ".enabled", "set" => ~s|error("must not run")|}},
            %{
              "preserve" => %{
                "set" => %{"user" => "${ .user }"},
                "export" => %{"as" => ~s|{unfiltered: $workflow.input.extra, value: .user}|},
                "then" => "exit"
              }
            },
            %{"unreachable" => %{"set" => ~s|error("must not run")|}}
          ],
          "output" => %{"as" => ~s|{user: .user, enabled: $input.enabled}|}
        }
      },
      %{"finish" => %{"set" => ~s|{user: .user, check: $context, scope_input: .enabled}|}}
    ]

    assert {:ok, flow} = OpenWorkflow.compile(document(tasks))
    input = %{"nested" => %{"user" => "${ error(\"from data\") }", "enabled" => false}, "extra" => 3}

    assert {:ok, result} = Exec.run(flow, input)

    assert result == %{
             "user" => input["nested"]["user"],
             "scope_input" => false,
             "check" => %{"value" => input["nested"]["user"], "unfiltered" => 3}
           }
  end

  @tag obligation: "jido.plugin.open_workflow.I2"
  test "emit returns a Signal directive and a later fault discards it" do
    emit = %{
      "emit" => %{
        "emit" => %{"event" => %{"with" => %{"type" => "test.ows.event", "source" => "/test/ows", "data" => 5}}}
      }
    }

    assert {:ok, flow} = OpenWorkflow.compile(document([emit]))

    assert {:ok, %{"specversion" => "1.0", "data" => 5}, [%Emit{signal: %Signal{type: "test.ows.event"}}]} =
             Exec.run(flow, %{})

    raise_task = %{"fault" => %{"raise" => %{"error" => %{"type" => "urn:test:error", "status" => 422}}}}
    assert {:ok, flow} = OpenWorkflow.compile(document([emit, raise_task]))

    assert {:error, %{details: %{ows_error: %{"status" => 422, "instance" => "/do/1/fault"}}}} =
             Exec.run(flow, %{})
  end

  @tag obligation: "jido.plugin.open_workflow.I2"
  test "multiple jq outputs become a list and an error after a value faults" do
    assert {:ok, flow} = OpenWorkflow.compile(document([%{"collect" => %{"set" => ".values[]"}}]))
    assert {:ok, %Output{kind: :raw, value: [1, 2]}} = Exec.run(flow, %{"values" => [1, 2]})
    assert {:ok, %Output{kind: :raw, value: nil}} = Exec.run(flow, %{"values" => []})

    assert {:ok, flow} = OpenWorkflow.compile(document([%{"fault" => %{"set" => ~s|1, error("private")|}}]))
    assert {:error, %{details: %{ows_error: %{"status" => 400}}} = error} = Exec.run(flow, %{})
    refute inspect(error) =~ "private"
  end

  @tag obligation: "jido.plugin.open_workflow.I2"
  test "catch-all matches a jq expression fault and propagates host configuration errors" do
    task = %{
      "handle" => %{
        "try" => [%{"evaluate" => %{"set" => ~s|error("invalid")|}}],
        "catch" => %{"do" => [%{"fallback" => %{"set" => %{"caught" => true}}}]}
      }
    }

    assert {:ok, flow} = OpenWorkflow.compile(document([task]))
    assert {:ok, %{"caught" => true}} = Exec.run(flow, %{})

    path = System.get_env("PATH")
    on_exit(fn -> if path, do: System.put_env("PATH", path), else: System.delete_env("PATH") end)
    System.put_env("PATH", "/dev/null")

    assert {:error, %Error.ValidationError{kind: :config, details: %{ows_reason: :jq_unavailable}}} =
             Exec.run(flow, %{})
  end

  @tag obligation: "jido.plugin.open_workflow.I3"
  test "Agent routes run stored scope semantics and discard effects from a caught fault" do
    flow = ScopedWorkflow.flow()
    assert %{kind: :scope, on_failure: %Flow{}} = flow.components["/do/0/handle/$scope"]
    assert %{kind: :scope, branches: [%Flow{}, %Flow{}]} = flow.components["/do/1/race/$scope"]
    agent = ScopedAgent.instantiate!(id: "ows-scoped")
    signal = Signal.new!("test.ows.scoped", %{"id" => "request"}, source: "/test/client")

    assert {:ok, _candidate, [%Reply{signal: reply}]} = Agent.cmd(agent, signal)
    assert reply.data == %{"status" => 422, "original" => "request", "won" => true}
  end

  @tag obligation: "jido.plugin.open_workflow.I3"
  test "the Plugin contributes a Flow route and a successful reply" do
    assert Jido.Plugin.OpenWorkflow in Jido.Catalog.Discovery.included_plugins()
    assert %{routes: [%{as: :run_workflow, handler: %{kind: :flow, target: Workflow}}]} = WorkflowAgent.definition()
    agent = WorkflowAgent.instantiate!(id: "ows-route")
    signal = Signal.new!("test.ows.request", %{"id" => "ows"}, source: "/test/ows-client")

    assert {:ok, candidate, [%Reply{signal: reply}]} = Agent.cmd(agent, signal)
    assert candidate.state == agent.state
    assert reply.type == "test.ows.request.completed"
    assert reply.data == %{"value" => "fixed"}
  end

  @tag obligation: "jido.plugin.open_workflow.I2"
  test "the canonical Flow completes through the standalone durable entry point" do
    start_supervised!(
      {Jido,
       name: __MODULE__.Instance,
       namespace: "test/ows/durable",
       persistence: {Jido.Persistence.ETS, table: __MODULE__.Store}}
    )

    request = Signal.new!("test.ows.durable", %{}, source: "/test/ows-client")

    assert {:ok, %Durable.Status{state: :completed, ref: ref}} =
             Durable.start(__MODULE__.Instance, Workflow.flow(), request)

    assert Durable.result(__MODULE__.Instance, ref) == {:ok, %{"value" => "fixed"}}
    assert {:ok, %Durable.Status{state: :completed}} = Durable.resume(__MODULE__.Instance, ref)
  end

  defp document(tasks), do: %{"document" => @document, "do" => tasks}
end
