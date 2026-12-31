defmodule Jido.MixProject do
  use Mix.Project

  @version "3.0.0-beta.3"
  @description "A durable actor and agent framework for Elixir"
  @source_url "https://github.com/agentjido/jido"
  @source_ref "v#{@version}"

  def project do
    [
      app: :jido,
      version: @version,
      name: "Jido",
      description: @description,
      source_url: @source_url,
      homepage_url: "https://jido.run",
      elixir: "~> 1.18",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      build_path: if(playground?(), do: "_build/playground", else: "_build"),
      deps: deps(),
      aliases: aliases(),
      dialyzer: [plt_add_apps: [:ex_unit, :mix], ignore_warnings: ".dialyzer_ignore.exs"],
      docs: docs(),
      package: package(),
      test_ignore_filters: test_ignore_filters(),
      test_coverage: test_coverage()
    ]
  end

  # Run "mix help compile.app" to learn about applications.
  def application do
    [
      mod: {Jido.Application, []},
      extra_applications: [:crypto, :inets, :logger, :public_key, :ssl, :xmerl]
    ]
  end

  def cli do
    [
      preferred_envs: [
        bench: :prod,
        "bench.ai.fresh_workflow": :prod,
        "bench.ai.state_growth": :prod,
        ci: :test,
        coveralls: :test,
        "coveralls.json": :test,
        "jido_v3.recovery": :test,
        quality: :test,
        "test.authoring": :test,
        "test.all": :test,
        "test.bench": :test,
        "test.ci": :test,
        "test.contracts": :test,
        "test.examples": :test,
        "test.examples.all": :test,
        "test.examples.slow": :test,
        "test.fuzz": :test,
        "test.integration": :test,
        "test.live": :test,
        "test.load": :test,
        "test.peer": :test,
        "test.property": :test,
        "test.select": :test,
        "test.services": :test,
        "test.slow": :test
      ]
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]

  defp docs do
    published_guides =
      guide_toc()
      |> Enum.map(fn {section, guides} ->
        guides = Enum.filter(guides, fn {_title, path} -> File.regular?(path) end)
        {section, guides}
      end)
      |> Enum.reject(fn {_section, guides} -> guides == [] end)

    [
      main: "Jido",
      api_reference: true,
      source_url: @source_url,
      source_ref: @source_ref,
      extra_section: "Guides",
      skip_code_autolink_to: &skip_internal_doc_link?/1,
      groups_for_modules: module_groups(),
      extras: for({_section, guides} <- published_guides, {title, path} <- guides, do: {path, title: title}),
      groups_for_extras:
        for(
          {section, guides} <- published_guides,
          do: {section, Enum.map(guides, &elem(&1, 1))}
        )
    ]
  end

  defp module_groups do
    [
      Deprecated: &(&1[:deprecated] != nil),
      Exceptions: &(&1[:kind] == :exception),
      "Jido Instances": [Jido, ~r/^Jido\.(?:Application|Instance|Cluster)(?:\.|$)/],
      "Agents and Agent Servers": ~r/^Jido\.(?:Agent|AgentOwnership|AgentServer)(?:\.|$)/,
      "Actions and Flows": ~r/^Jido\.(?:Action|Exec|Flow|Instruction)(?:\.|$)/,
      Signals: ~r/^Jido\.Signal(?:\.|$)/,
      Plugins: ~r/^Jido\.(?:BehaviorTree|Blackboard|Character|OpenWorkflow|Plugin|Regulator|Statechart)(?:\.|$)/,
      "AI Agents": ~r/^Jido\.AI(?:\.|$)/,
      "Persistence and Durability": ~r/^Jido\.(?:Durable|Persistence)(?:\.|$)/,
      "Data and Contracts": ~r/^Jido\.(?:Catalog|Codec|Error|Expr|Id|Joi|Session|Thread)(?:\.|$)/,
      "Telemetry and Tracing": ~r/^Jido\.(?:Telemetry|Trace)(?:\.|$)/,
      "Persistence Tasks": ~r/^Mix\.Tasks\.Jido\.Persistence\./
    ]
  end

  defp skip_internal_doc_link?("c:Jido.Agent.Extension." <> _callback), do: true

  defp skip_internal_doc_link?(reference)
       when reference in [
              "Jido.Agent.Codec",
              "Jido.Codec.Compiler",
              "Jido.Flow.Codec",
              "Jido.Exec.Runtime",
              "Jido.Exec.Fact",
              "Jido.Instruction.Compiler",
              "Jido.Instruction.Config",
              "Jido.Persistence.Codec.JSON.decode/2",
              "Jido.Persistence.Codec.JSON.encode/1",
              "Jido.Persistence.Codec.Term.decode/2",
              "Jido.Persistence.Codec.Term.encode/1",
              "Jido.Persistence.Record",
              "Jido.Telemetry.set_debug/2"
            ],
       do: true

  defp skip_internal_doc_link?(_reference), do: false

  # This exact list is the guide backlog. Add content at a listed path to
  # publish it. Do not replace the list with a guides/ wildcard: files that are
  # not listed here are not part of this guide set.
  defp guide_toc do
    [
      {:"Start Here",
       [
         {"Jido Mental Model", "guides/start-here/jido-mental-model.md"},
         {"Getting Started", "guides/start-here/getting-started.livemd"},
         {"Start a Jido Instance", "guides/start-here/start-a-jido-instance.livemd"},
         {"Build Your First Action", "guides/start-here/first-action.livemd"},
         {"Build Your First Flow", "guides/start-here/build-your-first-flow.livemd"},
         {"Build Your First Agent", "guides/start-here/first-agent.livemd"},
         {"Test Jido Code", "guides/start-here/testing-jido-code.livemd"}
       ]},
      {:"Core Concepts",
       [
         {"Definitions and Runtime", "guides/core-concepts/definitions-instances-activations.md"},
         {"OTP Concepts for Jido", "guides/core-concepts/otp-concepts-for-jido.md"},
         {"Pure or Live Execution", "guides/core-concepts/pure-or-live-execution.md"},
         {"Life of a Signal", "guides/core-concepts/signal-to-effects.md"},
         {"Turns and Effects", "guides/core-concepts/turns-commits-and-effects.md"}
       ]},
      {:"From TypeScript",
       [
         {"Node.js and the BEAM", "guides/from-typescript/nodejs-and-the-beam.md"},
         {"TypeScript Concept Map", "guides/from-typescript/typescript-concept-map.md"},
         {"Types and Validation", "guides/from-typescript/types-and-validation.md"},
         {"Effects as Data", "guides/from-typescript/effects-as-data.md"},
         {"Errors and Async", "guides/from-typescript/errors-and-async.md"}
       ]},
      {:Actions,
       [
         {"Actions", "guides/actions/actions.md"},
         {"Schemas and Validation", "guides/actions/schemas-validation.md"},
         {"Outputs and Effects", "guides/actions/action-effects.livemd"},
         {"Instructions and Targets", "guides/actions/instructions.md"},
         {"Action Context", "guides/actions/action-context.md"},
         {"Execution Policy", "guides/actions/action-execution-policy.md"},
         {"Test Actions", "guides/actions/testing-actions.livemd"}
       ]},
      {:"Author Flows",
       [
         {"Flows", "guides/flows/flows.md"},
         {"Flow DSL Tour", "guides/flows/flow-language.livemd"},
         {"Steps and Output", "guides/flows/flow-steps.md"},
         {"Inline Actions", "guides/flows/inline-actions.md"},
         {"Inline Action DSLs", "guides/flows/building-dsls-with-inline-actions.md"},
         {"References and Data", "guides/flows/flow-references.livemd"},
         {"Expressions", "guides/flows/flow-expressions.md"},
         {"Flow Dependencies", "guides/flows/flow-dependencies.livemd"},
         {"Choices and Conditions", "guides/flows/flow-choices.md"},
         {"Map and Reduce", "guides/flows/flow-collections.md"},
         {"Iterate and State", "guides/flows/flow-iterate-state.md"},
         {"Nested Flows", "guides/flows/nested-flows.livemd"},
         {"Dynamic Flows", "guides/flows/dynamic-flows.md"},
         {"Flow Extensions", "guides/flows/flow-modules.md"}
       ]},
      {:"Flows as Data",
       [
         {"Authoring Runtime Data", "guides/flow-data/authoring-runtime-data.md"},
         {"Flow Data Definitions", "guides/flow-data/flow-data.md"},
         {"Store Flows as JSON", "guides/flow-data/flow-storage.md"},
         {"Inspect Flows", "guides/flow-data/flow-inspection.md"},
         {"Flow Identity", "guides/flow-data/flow-identity-and-versioning.md"}
       ]},
      {:"Run Flows",
       [
         {"Execution", "guides/flow-runtime/execution.md"},
         {"Execute Flows", "guides/flow-runtime/flow-execution.livemd"},
         {"Direct Runic Execution", "guides/flow-runtime/managed-execution.md"},
         {"Flow Waits", "guides/flow-runtime/flow-waits.md"},
         {"Flow Errors", "guides/flow-runtime/flow-errors.md"},
         {"Debug Flows", "guides/flow-runtime/debugging-flows.md"},
         {"Test Flows", "guides/flow-runtime/testing-flows.livemd"},
         {"Flow Security", "guides/flow-runtime/flow-security.md"}
       ]},
      {:"Author Agents",
       [
         {"Define an Agent", "guides/agents/define-and-instantiate-an-agent.livemd"},
         {"Agent State and Schemas", "guides/agents/agent-state-and-schemas.md"},
         {"Routes and Handlers", "guides/agents/build-agent-routes.livemd"},
         {"Agent Turns and Replies", "guides/agents/turns-state-and-replies.md"},
         {"State and Directives", "guides/agents/agent-results-and-directives.md"},
         {"Transforms and Forwards", "guides/agents/route-transforms-and-forwards.md"},
         {"Documents and Views", "guides/agents/agent-documents-and-views.md"},
         {"Agent Callbacks", "guides/agents/agent-callbacks.md"},
         {"Test Agent Definitions", "guides/agents/testing-agent-definitions.livemd"}
       ]},
      {:"Compose Agents",
       [
         {"Composition Vocabulary", "guides/composition/composition-vocabulary.md"},
         {"Declare Agent Topology", "guides/composition/declare-agent-topology.livemd"},
         {"Connect Agent Outputs", "guides/composition/connect-agent-outputs.livemd"},
         {"Parent and Child Agents", "guides/composition/parent-and-child-agents.md"}
       ]},
      {:Signals,
       [
         {"Custom Signals", "guides/signals/signals-and-custom-types.md"},
         {"CloudEvents Context", "guides/signals/cloudevents-envelope-and-context.md"},
         {"Signal Data Schemas", "guides/signals/signal-data-schemas.md"},
         {"Signal Wire Format", "guides/signals/signal-codecs.md"},
         {"Signal Routing", "guides/signals/routing-and-router-dsl.md"},
         {"Signal Dispatch Adapters", "guides/signals/dispatch-adapters.md"},
         {"Signal Bus", "guides/signals/signal-bus-and-subscriptions.md"},
         {"Durable Subscriptions", "guides/signals/durable-subscriptions.md"},
         {"Signal Boundaries", "guides/signals/signal-boundaries.md"}
       ]},
      {:"Build Plugins",
       [
         {"Plugin Design", "guides/plugins/plugin-design.md"},
         {"Write a Stateful Plugin", "guides/plugins/write-a-stateful-plugin.livemd"},
         {"Plugin Routing", "guides/plugins/plugin-input-and-routes.md"},
         {"Plugin State", "guides/plugins/plugin-state-and-directives.md"},
         {"Plugin Persistence", "guides/plugins/plugin-persistence.md"},
         {"Post-Commit Work", "guides/plugins/plugin-post-commit-work.md"},
         {"Custom Directives", "guides/plugins/plugin-custom-directives.livemd"},
         {"Supervised Resources", "guides/plugins/plugin-supervised-resources.livemd"},
         {"Test Plugins", "guides/plugins/testing-plugins.livemd"}
       ]},
      {:"Built-In Plugins",
       [
         {"Character", "guides/built-in-plugins/character.md"},
         {"Behavior Trees", "guides/built-in-plugins/behavior-trees.md"},
         {"Audit Records", "guides/built-in-plugins/audit-records.md"},
         {"Shared Blackboard", "guides/built-in-plugins/shared-blackboard.md"},
         {"Signal Bus Plugin", "guides/built-in-plugins/signal-bus-plugin.livemd"},
         {"Statecharts", "guides/built-in-plugins/statecharts.md"},
         {"Open Workflow", "guides/built-in-plugins/open-workflow.md"},
         {"Timers", "guides/built-in-plugins/timers.livemd"},
         {"Regulator", "guides/built-in-plugins/regulator.md"},
         {"Periodic Timer Signals", "guides/built-in-plugins/heartbeats.livemd"},
         {"Managed Sensors", "guides/built-in-plugins/managed-sensors.livemd"}
       ]},
      {:"Run Agent Servers",
       [
         {"Start and Address Agents", "guides/agent-servers/start-and-address-live-agents.livemd"},
         {"Call, Cast, and Await", "guides/agent-servers/send-signals-to-live-agents.livemd"},
         {"Admission and Deadlines", "guides/agent-servers/agent-server-admission.md"},
         {"Status and Snapshots", "guides/agent-servers/status-and-history.md"},
         {"Cancel Turns", "guides/agent-servers/cancel-turns.livemd"},
         {"Control Activations", "guides/agent-servers/inspect-and-control-activations.livemd"},
         {"Start and Transfer Child Agents", "guides/agent-servers/child-agents-and-adoption.md"},
         {"Agent Lifecycle", "guides/agent-servers/agent-activation-control.md"},
         {"Hibernate and Thaw", "guides/agent-servers/hibernate-thaw-and-activate.md"},
         {"Runtime Effects", "guides/agent-servers/runtime-directives-and-effects.md"},
         {"Upgrade a Running Agent", "guides/agent-servers/upgrade-live-agents.md"}
       ]},
      {:Durability,
       [
         {"Durability Model", "guides/durability/durability-model.md"},
         {"Make an Agent Durable", "guides/durability/make-an-agent-durable.livemd"},
         {"Durable Agent Activation", "guides/durability/durable-agent-activation.livemd"},
         {"Durable Turns and Flows", "guides/durability/durable-turns-and-flows.livemd"},
         {"Durable Topology", "guides/durability/durable-topology.md"},
         {"Deletion and Tombstones", "guides/durability/deletion-and-tombstones.md"},
         {"Checkpoints and Upgrades", "guides/durability/checkpoints-and-data-upgrades.md"},
         {"Revisions and Conflicts", "guides/durability/durable-revisions-and-conflicts.md"},
         {"Recovery Limits", "guides/durability/recovery-and-effect-limits.md"}
       ]},
      {:Storage,
       [
         {"Storage Model", "guides/storage/persistence-storage-model.md"},
         {"Local Stores", "guides/storage/local-persistence-adapters.md"},
         {"Persistence Adapters", "guides/storage/persistence-adapters.livemd"},
         {"Ecto Storage", "guides/storage/ecto-persistence.md"},
         {"Redis and S3 Stores", "guides/storage/redis-and-s3-persistence.md"},
         {"Continuation Storage", "guides/storage/flow-continuations.md"},
         {"Custom Adapters", "guides/storage/custom-persistence-adapter.md"}
       ]},
      {:"AI Agents",
       [
         {"Graph-First AI Agents", "guides/ai/graph-first-ai-agents.livemd"},
         {"Reasoning Setup", "guides/ai/reasoning-flows-models-and-limits.md"},
         {"AI Requests and Sessions", "guides/ai/requests-responses-and-sessions.livemd"},
         {"Model Context Lifecycle", "guides/ai/model-context-lifecycle.md"},
         {"Thread Projection", "guides/ai/thread-projection.md"},
         {"Long-Running Conversations", "guides/ai/long-running-conversations.livemd"},
         {"Inference Clients", "guides/ai/inference-clients.md"},
         {"Run a Release Review", "guides/ai/release-review.md"},
         {"Configure ReqLLM", "guides/ai/req-llm-configuration.livemd"},
         {"Model Capabilities", "guides/ai/model-capabilities.md"},
         {"Tools and Toolsets", "guides/ai/tools-skills-and-toolsets.livemd"},
         {"Search and Read Web Pages", "guides/ai/basic-web-browser.livemd"},
         {"Tool Calls and Results", "guides/ai/tool-calls-and-results.md"},
         {"Model Budgets and Usage", "guides/ai/budgets-and-usage.md"},
         {"ReAct Reasoning", "guides/ai/react-reasoning.livemd"},
         {"Tool Review", "guides/ai/tool-review.md"},
         {"Reasoning Strategies", "guides/ai/reasoning-strategies.md"},
         {"Custom Reasoning Flows", "guides/ai/custom-reasoning-flows.livemd"},
         {"Test AI Agents", "guides/ai/testing-ai-agents.livemd"}
       ]},
      {:"Data and Contracts",
       [
         {"Jido.Joi Validation", "guides/data/joi-validation.md"},
         {"Jido.Codec Documents", "guides/data/versioned-documents.md"},
         {"Portable Values", "guides/data/portable-values-and-references.md"},
         {"Catalog and Discovery", "guides/data/catalog.md"},
         {"Sessions and Threads", "guides/data/sessions-and-threads.md"},
         {"Identifiers and UUIDv7", "guides/data/identifiers.md"},
         {"Jido Error Contracts", "guides/data/error-contracts.md"},
         {"Trace Context", "guides/data/trace-context.md"}
       ]},
      {:"Operate Jido",
       [
         {"Instances and Tenants", "guides/operations/configuration-and-tenant-isolation.md"},
         {"Production Setup", "guides/operations/production-configuration.md"},
         {"Observe Agent Turns", "guides/operations/observe-agent-turns.livemd"},
         {"Metrics and OTel", "guides/operations/metrics-and-open-telemetry.md"},
         {"Telemetry and Tracing", "guides/operations/telemetry-tracing-and-logs.md"},
         {"Runtime Debugging", "guides/operations/runtime-state-and-debugging.md"},
         {"Shutdown and Recovery", "guides/operations/shutdown-and-recovery.md"},
         {"Test Jido Systems", "guides/operations/test-jido-systems.livemd"},
         {"Load Testing", "guides/operations/load-and-performance-testing.md"},
         {"Deployment and Sizing", "guides/operations/deployment-and-performance.md"},
         {"Security Model", "guides/operations/security.md"},
         {"Jido v3 Recovery Gate", "guides/operations/jido-v3-recovery.md"}
       ]},
      {:Reference,
       [
         {"Behavior Tree Migration", "guides/reference/behavior-tree-migration.md"},
         {"Configuration Reference", "guides/reference/configuration-reference.md"},
         {"Package Consolidation", "guides/reference/consolidated-package-migration.md"},
         {"Public API Guide", "guides/reference/public-api-reference.md"},
         {"Module and Namespace Map", "guides/reference/module-and-namespace-map.md"},
         {"Telemetry Events", "guides/reference/telemetry-event-reference.md"},
         {"Persistence Matrix", "guides/reference/persistence-adapter-matrix.md"},
         {"Reasoning Matrix", "guides/reference/reasoning-strategy-matrix.md"},
         {"V2 to V3 Migration", "guides/reference/v2-to-v3-migration.md"}
       ]}
    ]
  end

  defp test_coverage do
    [
      tool: ExCoveralls,
      output: "cover",
      ignore_modules: [
        ~r/^Inspect\.Jido/,
        ~r/^Jido\.Test\./,
        ~r/^Jido\.Flow\.DSL\.Forms\.Flow\./,
        ~r/^Jido\.Flow\.DSL\.(?:Entity|Step|Output)$/,
        ~r/^Jido\.Flow\.DSL\.Forms\.(?:Map|Reduce|Choice(?:\.Option|\.Otherwise)?|Parallel(?:\.Action)?|Iterate(?:\.State)?|Invoke|Wait\.(?:Await|Timer|Selection(?:\.Await|\.Timer)?))$/,
        ~r/^Jido\.Action\.Generated\.Inline\./,
        ~r/^Jido\.Flow\.Generated\.Inline\./
      ],
      summary: [threshold: 90]
    ]
  end

  # Plumbline requires Elixir 1.20. Keep the dependency in the lock on older versions.
  defp plumbline_envs do
    if Version.match?(System.version(), "~> 1.20"), do: [:dev, :test], else: []
  end

  # GuardedStruct requires Elixir 1.20. Retain the optional Hex requirement on older hosts.
  defp guarded_struct_envs do
    if Version.match?(System.version(), "~> 1.20"), do: [:dev, :test, :prod], else: []
  end

  defp deps do
    [
      # Runtime
      {:multigraph, "~> 0.16.1-mg.5"},
      {:mint, "~> 1.12"},
      {:req, "~> 0.7"},
      {:req_llm, "~> 1.30"},
      {:runic, "~> 0.1.0-alpha.14"},
      {:sched_ex, "~> 1.2.1"},
      {:spark, "~> 2.7.3"},
      {:splode, "~> 0.3.0"},
      {:telemetry, "~> 1.3"},
      {:telemetry_metrics, "~> 1.2"},
      {:yaml_elixir, "~> 2.13"},
      {:zoi, "0.20.1"},

      # Optional integrations
      {:ecto_sql, "~> 3.14", optional: true},
      {:guarded_struct, "~> 0.1.12", optional: true, only: guarded_struct_envs()},
      {:html2markdown, "~> 0.4.0", optional: true},
      {:opentelemetry_api, "~> 1.0", optional: true},
      {:phoenix_pubsub, "~> 2.1", optional: true},

      # Development and test tools
      {:covenant, "~> 0.2.0", only: [:dev, :test], runtime: false},
      {:credence, "~> 0.8.1", only: [:dev, :test], runtime: false},
      {:plumbline, "1.0.0-rc.4", only: plumbline_envs(), runtime: false},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false},
      {:ex_dna, "~> 1.5", only: [:dev, :test], runtime: false},
      {:ex_doc, "~> 0.40", only: :dev, runtime: false},
      {:excoveralls, "~> 0.18.5", only: [:dev, :test]},
      {:ex_slop, "~> 0.4", only: [:dev, :test], runtime: false},
      {:git_ops, "~> 2.12", only: :dev, runtime: false},
      {:reach, "~> 2.8", only: [:dev, :test], runtime: false},

      # Test support
      {:bedrock, "~> 0.7.2", only: :test, runtime: false},
      {:dns_cluster, "~> 0.2", only: :test},
      {:ecto_sqlite3, "~> 0.27.0", only: :test},
      {:ex_aws, "~> 2.7", only: :test},
      {:ex_aws_s3, "~> 2.5", only: :test},
      {:libcluster, "~> 3.5", only: :test},
      {:mimic, "~> 2.0", only: :test},
      {:opentelemetry, "~> 1.0", only: :test, runtime: false},
      {:plug, "~> 1.0", only: [:dev, :test]},
      {:postgrex, "~> 0.19 or ~> 1.0", only: :test},
      {:stream_data, "~> 1.4", only: :test, runtime: false},
      {:sweet_xml, "~> 0.7", only: :test}
    ] ++ playground_deps()
  end

  defp playground_deps do
    # Keep the Playground pins in the dependency graph even when the tools are off.
    envs = if playground?(), do: [:dev, :test], else: []

    [
      {:lumis, "~> 0.10.9", only: envs},
      {:lumis_wasm_elixir, "~> 0.26.10", only: envs},
      {:mdex, "~> 0.16.0", only: envs},
      # mdex_native 0.5.0 cannot compile against the node structs in mdex_core 0.3.
      {:mdex_core, "~> 0.2.0", only: envs},
      {:mdex_native, "~> 0.5.0", only: envs},
      {:phoenix_playground, "~> 0.1.9", only: envs}
    ]
  end

  defp playground?, do: System.get_env("JIDO_PLAYGROUND") == "1"

  defp aliases do
    [
      test: &run_tests/1,
      "test.slow": &run_slow_tests/1,
      plumbline: &run_assessment("plumbline", &1),
      "plumbline.climb": &run_assessment("plumbline.climb", &1),
      bench: "run test/perf/jido_ai/react_memory.exs",
      "bench.ai.fresh_workflow": "run test/perf/jido_ai/react_fresh_workflow.exs",
      "bench.ai.state_growth": "run test/perf/jido_ai/react_state_growth.exs",
      ci: [
        "compile --warnings-as-errors",
        "format --check-formatted",
        "test.ci",
        "credo --strict --min-priority higher",
        "credo --strict --mute-exit-status",
        "dialyzer --list-unused-filters",
        "ex_dna --max-clones 0",
        "reach.check --arch --smells",
        "jido.covenant.align"
      ],
      quality: [
        "compile --warnings-as-errors",
        "format --check-formatted",
        "credo --strict --min-priority higher",
        "credo --strict --mute-exit-status",
        "dialyzer --list-unused-filters",
        "ex_dna --max-clones 0",
        "reach.check --arch --smells",
        "jido.covenant.align"
      ],
      "jido_v3.recovery":
        "test --seed 0 test/jido/agent_server/durable_activation_contract_test.exs test/jido/plugin/timer/runtime_contract_test.exs",
      "test.authoring": test_alias("test/authoring", :authoring),
      "test.all": "test.ci",
      "test.bench": test_alias("test/perf", :bench),
      "test.ci": &run_test_ci/1,
      "test.contracts": "covenant.check",
      "test.examples": &run_examples(:fast, &1),
      "test.examples.all": test_alias("examples", :integration),
      "test.examples.slow": &run_examples(:slow, &1),
      "test.fuzz": fn args ->
        run_tagged_tests("test/property", :fuzz, args)
        check_property_report!(args, :fuzz)
      end,
      "test.integration": test_alias(["test", "examples"], :integration),
      "test.live": test_alias("test/external/jido_ai", :live),
      "test.load": test_alias("test/perf", :load),
      "test.peer": test_alias("test", :peer),
      "test.property": fn args ->
        run_tagged_tests("test/property", :property, args)
        check_property_report!(args, :property)
      end,
      "test.services": test_alias("test/external", :service)
    ]
  end

  defp run_assessment(task, args) do
    with_plumbline_results(fn -> Mix.Task.run(task, args) end)
  end

  # Keep the directory private to one assessment. A failed suite must never
  # leave a passing report for the next run or a concurrent checkout.
  @doc false
  def with_plumbline_results(run) do
    with_results_dir(fn dir ->
      old = System.get_env("JIDO_PLUMBLINE_RESULTS")
      System.put_env("JIDO_PLUMBLINE_RESULTS", dir)

      try do
        run.()
      after
        if old, do: System.put_env("JIDO_PLUMBLINE_RESULTS", old), else: System.delete_env("JIDO_PLUMBLINE_RESULTS")
      end
    end)
  end

  defp with_results_dir(run) do
    dir = Path.join(System.tmp_dir!(), "jido-contracts-#{System.pid()}-#{System.unique_integer([:positive])}")
    File.mkdir!(dir)

    try do
      run.(dir)
    after
      File.rm_rf!(dir)
    end
  end

  # Keep real release builds, real lease expiry, and long recovery runs
  # intact. An explicit path (including "test") always wins over this list.
  @slow_units ~w(
    test/jido/action/inline_host_build_test.exs
    test/jido/agent_server/durable_activation_contract_test.exs
    test/jido/ai/reasoning/react/runtime_contract_test.exs
    test/jido/ai/reasoning/react/runtime_recovery_contract_test.exs
    test/jido/cluster/instance_manager_lease_test.exs
  )

  # ExUnit applies tags after compiling the entire file. Skip that work for
  # suites with no default tests. Mixed files still go through ExUnit.
  @opt_in_units ~w(
    test/jido/agent_server/peer_case_test.exs
    test/jido/flow/builder_waits_test.exs
    test/jido/joi_rebuild_test.exs
    test/jido/persistence/cross_beam_atom_test.exs
    test/jido/persistence/mnesia_disk_restart_test.exs
    test/jido/plugin/statechart/w3c_test.exs
  )

  @doc false
  def unit_paths(:slow), do: @slow_units

  def unit_paths(:opt_in) do
    @opt_in_units ++
      Path.wildcard("test/jido/**/*_peer_test.exs") ++
      Path.wildcard("test/{authoring,external,perf,property}/**/*_test.exs")
  end

  def unit_paths(:fast), do: Path.wildcard("test/**/*_test.exs") -- (@slow_units ++ unit_paths(:opt_in))

  # Leave selectors, coverage, stale runs, and unknown flags to Mix. Only
  # options that affect reporting or scheduling can use the local default.
  @doc false
  def local_unit_run?(args) do
    options = [
      warnings_as_errors: :boolean,
      seed: :integer,
      formatter: :keep,
      trace: :boolean,
      max_cases: :integer,
      max_failures: :integer,
      slowest: :integer
    ]

    match?({_, [], []}, OptionParser.parse(args, strict: options))
  end

  defp run_tests(args) do
    cond do
      dir = System.get_env("JIDO_PLUMBLINE_RESULTS") ->
        System.delete_env("JIDO_PLUMBLINE_RESULTS")
        System.put_env("COVENANT_RESULTS_DIR", dir)
        Mix.Task.run("test", ["--formatter", "Covenant.Formatter" | args])

      local_unit_run?(args) ->
        Mix.shell().info("Running fast tests. Use mix test.slow for slow tests or mix test test for both.")
        run_fast_tests(args)

      true ->
        Mix.Task.run("test", args)
    end
  end

  # Covenant.Case reloads every component for each test module. Parse the full
  # contract once, then let Case check tags against the same Markdown without
  # re-parsing decision records and module ownership YAML hundreds of times.
  defp run_fast_tests(args) do
    Mix.Task.run("loadpaths")
    source = Application.fetch_env!(:covenant, :contracts_dir)
    contract = Covenant.load!()

    with_results_dir(fn dir ->
      write_unit_contracts(contract, dir)
      Application.put_env(:covenant, :contracts_dir, dir)

      try do
        Mix.Task.run("test", unit_paths(:fast) ++ args)
      after
        Application.put_env(:covenant, :contracts_dir, source)
      end
    end)
  end

  @doc false
  def write_unit_contracts(contract, dir) do
    for {_, component} <- contract.components, component.form != :primitive do
      target = Path.join(dir, Path.relative_to(component.file, contract.dir))
      File.mkdir_p!(Path.dirname(target))
      markdown = File.read!(component.file)

      # Leave blank lines so Covenant still reports the original obligation line.
      body = Regex.replace(~r/\A---\r?\n.*?^[ \t]*---[ \t]*\r?$/ms, markdown, &String.replace(&1, ~r/[^\n]+/, ""))
      File.write!(target, body)
    end

    # Plumbline also reads the coverage report and its README.
    for file <- Path.wildcard(Path.join(contract.dir, "*.{md,json}")),
        do: File.cp!(file, Path.join(dir, Path.basename(file)))
  end

  defp run_slow_tests(args) do
    paths = if Enum.any?(args, &test_path?/1), do: [], else: unit_paths(:slow)
    Mix.Task.run("test", paths ++ args)
  end

  # Select files before ExUnit loads them. --only integration would include
  # the peer tests even if we added another exclusion to test_helper.exs.
  @slow_examples [
    "examples/11_built_in_capabilities/11_11_shared_blackboard/swarm_test.exs",
    "examples/13_durable_execution/13_01_saved_agent/saved_agent_test.exs",
    "examples/13_durable_execution/13_03_vm_recovery/vm_recovery_test.exs",
    "examples/13_durable_execution/13_08_waterpark/waterpark_test.exs",
    "examples/20_context_and_memory_flows/20_05_long_running_agent/",
    "examples/26_distributed_agents/"
  ]

  @doc false
  def example_paths(scope) when scope in [:fast, :slow] do
    for path <- Path.wildcard("examples/**/*_test.exs"),
        String.starts_with?(path, @slow_examples) == (scope == :slow),
        do: path
  end

  defp run_examples(scope, args) do
    if Enum.any?(args, &test_path?/1) do
      run_tagged_tests([], :integration, args)
    else
      paths = example_paths(scope)
      if paths == [], do: Mix.raise("No #{scope} example tests found")

      if scope == :fast do
        Mix.shell().info(
          "Running fast examples. Use mix test.examples.slow for slow examples or mix test.examples.all for both."
        )
      end

      run_tagged_tests(paths, :integration, args)
    end
  end

  defp test_alias(default_paths, tag) do
    fn args -> run_tagged_tests(default_paths, tag, args) end
  end

  defp run_tagged_tests(default_paths, tag, args) do
    explicit_path? = Enum.any?(args, &test_path?/1)
    existing_paths = default_paths |> List.wrap() |> Enum.filter(&File.exists?/1)

    if existing_paths != [] or explicit_path? do
      paths = if explicit_path?, do: [], else: existing_paths
      Mix.Task.run("test", ["--only", Atom.to_string(tag), "--seed", "0"] ++ paths ++ args)
    else
      Mix.shell().info("No #{tag} tests found under #{Enum.join(List.wrap(default_paths), ", ")}")
    end
  end

  # Closing a port closes stdin but does not stop its OS process.
  # Watch that pipe in each child Mix VM.
  if System.get_env("JIDO_TEST_CI_CHILD") == "1" do
    spawn(fn ->
      if IO.read(:stdio, :eof) == :eof, do: System.halt(1)
    end)
  end

  defp run_test_ci([]) do
    with_results_dir(fn dir ->
      run_mix_task!(
        ~w(test test --seed 0 --formatter ExUnit.CLIFormatter --formatter Covenant.Formatter),
        [{~c"COVENANT_RESULTS_DIR", String.to_charlist(dir)}]
      )

      run_mix_task!(["test.authoring"])
      unless File.regular?(Path.join(dir, "jido.json")), do: Mix.raise("Missing Covenant results from mix test")
      run_mix_task!(["covenant.check", "--no-run", "--results-dir", dir])
    end)

    [
      ["test.integration"],
      ["run", "examples/support/migration_guides.exs"],
      ["test.property"],
      ["test.fuzz"],
      ["test", "test/jido/plugin/statechart/w3c_test.exs", "--only", "scxml_conformance", "--warnings-as-errors"],
      ["test.load"],
      ["test.peer"],
      ["test.bench"]
    ]
    |> Enum.each(&run_mix_task!/1)
  end

  defp run_test_ci(args), do: Mix.raise("mix test.ci does not accept arguments: #{inspect(args)}")

  defp run_mix_task!([task | _] = args, env \\ []) do
    mix = System.find_executable("mix") || Mix.raise("mix executable is not available")
    command = "mix #{Enum.join(args, " ")}"
    Mix.shell().info("test.ci: #{command}")
    started = System.monotonic_time(:millisecond)

    port =
      Port.open({:spawn_executable, mix}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: args,
        env: [{~c"MIX_ENV", ~c"test"}, {~c"JIDO_TEST_CI_CHILD", ~c"1"} | env]
      ])

    step = if "scxml_conformance" in args, do: "scxml_conformance", else: task
    status = stream_step(port, "[#{step}] ", "", true)
    elapsed = System.monotonic_time(:millisecond) - started

    if status == 0 do
      Mix.shell().info("test.ci: #{command} passed in #{elapsed} ms")
    else
      Mix.raise("#{command} failed with status #{status} after #{elapsed} ms")
    end
  end

  # Stream progress dots immediately. A port chunk can end inside a UTF-8 character.
  defp stream_step(port, prefix, pending, line_start?) do
    receive do
      {^port, {:data, data}} ->
        {text, rest} =
          case :unicode.characters_to_binary(pending <> data) do
            {:incomplete, text, rest} -> {text, rest}
            {:error, text, rest} -> {text <> String.replace_invalid(rest), ""}
            text -> {text, ""}
          end

        {held, next_line?} = write_step(text, prefix, line_start?)
        stream_step(port, prefix, held <> rest, next_line?)

      {^port, {:exit_status, status}} ->
        if line_start? and pending != "", do: IO.write(prefix)
        unless line_start? and pending == "", do: IO.puts(String.replace_invalid(pending))
        status
    end
  end

  defp write_step(text, prefix, line_start?) do
    # Leave ExUnit's summary at column one even when its label spans chunks.
    label = if line_start? and not String.starts_with?(text, ["\n", "Result: "]), do: prefix, else: ""

    case :binary.split(text, "\n") do
      [line, rest] ->
        IO.puts([label, line])
        write_step(rest, prefix, true)

      [fragment] ->
        if line_start? and String.starts_with?("Result: ", fragment) do
          {fragment, true}
        else
          IO.write([label, fragment])
          {"", false}
        end
    end
  end

  defp test_path?(argument) do
    not String.starts_with?(argument, "-") and File.exists?(String.replace(argument, ~r/(:\d+)+$/, ""))
  end

  defp check_property_report!(args, suite) do
    paths = Enum.filter(args, &test_path?/1)
    all? = paths == [] or Enum.any?(paths, &(Path.expand(&1) == Path.expand("test/property")))

    Code.require_file("test/property/support/report.exs")
    Jido.Test.Property.Report.check!(full: all?, suite: suite)
  end

  defp test_ignore_filters do
    [
      ~r/^test\/consumers\//,
      ~r/^test\/contracts\//,
      ~r/^test\/authoring\/support\//,
      fn path ->
        String.starts_with?(path, "examples/") and not String.ends_with?(path, "_test.exs")
      end,
      ~r{^test/perf/(?:jido_ai/(?:conversation_report|react_conversation|react_restart|react_fresh_workflow|react_memory|react_state_growth|react_stress|react_support)|jido_exec/(?:flow_run|flow_scaling|flow_cost)|jido_flow/(?:dsl_compile|flow_compile)|jido_signal/run)\.exs$},
      ~r{^test/perf/jido_durable/(?:run|workload|storage|load|recovery|child)\.exs$},
      ~r{^test/perf/(?:jido_signal/support|support)/},
      ~r{^test/property/(?:support|[^/]+/support)/},
      ~r{^test/external/(?:support|(?:minio|redis)/support\.exs)}
    ]
  end

  defp package do
    guide_files =
      for {_section, guides} <- guide_toc(),
          {_title, path} <- guides,
          File.regular?(path),
          do: path

    [
      files:
        [
          ".formatter.exs",
          "CHANGELOG.md",
          "LICENSE",
          "README.md",
          "lib",
          "mix.exs",
          "test/support/joi_adapter_case.exs",
          "usage-rules.md"
        ] ++ guide_files,
      maintainers: ["Mike Hostetler"],
      licenses: ["Apache-2.0"],
      links: %{
        "Changelog" => "#{@source_url}/blob/#{@source_ref}/CHANGELOG.md",
        "Documentation" => "https://hexdocs.pm/jido",
        "GitHub" => @source_url,
        "Website" => "https://jido.run"
      }
    ]
  end
end
