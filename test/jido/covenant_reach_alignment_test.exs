defmodule Jido.CovenantReachAlignmentTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias Jido.Test.CovenantReachAlignment
  alias Mix.Tasks.Jido.Covenant.Align, as: AlignTask

  @base_reach """
  [
    layers: [
      primitives: [
        "Jido.Alpha",
        "Jido.Alpha.*",
        "Jido.Id",
        "Jido.Error"
      ],
      value_model: [
        "Jido.Beta*",
        "Jido.Signal"
      ],
      live_runtime: [
        "Jido.AgentServer.*"
      ]
    ]
  ]
  """

  describe "check/2" do
    @tag :tmp_dir
    test "passes for block, inline, empty, nested, and retired-legacy obligations", %{tmp_dir: root} do
      write_fixture!(root, @base_reach, %{
        "jido/alpha.obligations.md" => """
        ---
        modules:
          - Jido.Alpha
          - Jido.Alpha.Helper
        ---

        ## Purpose

        Alpha component.

        ### jido.alpha.I1 — Alpha rule
        - **status:** active
        """,
        "jido/beta.obligations.md" => """
        ---
        modules: [Jido.Beta, Jido.BetaCore]
        ---

        ## Purpose

        Beta component.

        ### jido.beta.I1 — Beta rule
        - **status:** active
        """,
        "jido.agent_server/composition.obligations.md" => """
        ---
        modules:
          - Jido.AgentServer.Topology
        ---

        ## Purpose

        Composition component.

        ### jido.agent_server.composition.I1 — Composition rule
        - **status:** active
        """,
        "jido_action/retired_legacy.obligations.md" => """
        ---
        modules: []
        ---

        ## Purpose

        Retired component.

        ### jido_action.retired_legacy.I1 — Retired rule
        - **status:** retired
        """,
        "jido/empty.obligations.md" => """
        ## Purpose

        Component without frontmatter.
        """
      })

      assert CovenantReachAlignment.check(root, module_exists?: fn _mod -> true end) == :ok

      report = CovenantReachAlignment.report(root, module_exists?: fn _mod -> true end)
      assert report.checked_components == 5
      assert report.checked_modules == 5
      assert report.violations == []

      composition = Enum.find(report.components, &(&1.component == "jido.agent_server.composition"))
      assert composition.resolved_layers == [:live_runtime]
      assert composition.active?
    end

    @tag :tmp_dir
    test "reports :missing_module when a listed module does not exist without creating atoms", %{tmp_dir: root} do
      missing_name = "Jido.Alpha.NeverCompiledForAlignmentTest#{System.unique_integer([:positive])}"

      write_fixture!(root, @base_reach, %{
        "jido/alpha.obligations.md" => """
        ---
        modules:
          - Jido.Alpha
          - #{missing_name}
        ---

        ### jido.alpha.I1 — Rule
        - **status:** active
        """
      })

      assert {:error, [violation]} =
               CovenantReachAlignment.check(root, module_exists?: &(&1 == "Jido.Alpha"))

      assert violation.kind == :missing_module
      assert violation.component == "jido.alpha"
      assert violation.module == missing_name
      assert violation.resolved_layers == [:primitives]
      assert violation.conflict =~ missing_name

      assert {:error, violations} = CovenantReachAlignment.check(root)
      assert Enum.any?(violations, &(&1.kind == :missing_module and &1.module == missing_name))

      assert_raise ArgumentError, fn ->
        String.to_existing_atom("Elixir." <> missing_name)
      end
    end

    @tag :tmp_dir
    test "reports :layer_mismatch when a module matches zero or multiple Reach layers", %{tmp_dir: root} do
      overlapping_reach = """
      [
        layers: [
          layer_a: ["Jido.Shared*"],
          layer_b: ["Jido.Shared.Overlap"]
        ]
      ]
      """

      write_fixture!(root, overlapping_reach, %{
        "jido/unmapped.obligations.md" => """
        ---
        modules: [Jido.Unmapped, Jido.Shared.Overlap]
        ---

        ### jido.unmapped.I1 — Rule
        - **status:** active
        """
      })

      assert {:error, violations} =
               CovenantReachAlignment.check(root, module_exists?: fn _mod -> true end)

      by_module = Map.new(violations, &{&1.module, &1})

      assert %{
               kind: :layer_mismatch,
               component: "jido.unmapped",
               module: "Jido.Unmapped",
               resolved_layers: []
             } = by_module["Jido.Unmapped"]

      assert %{
               kind: :layer_mismatch,
               component: "jido.unmapped",
               module: "Jido.Shared.Overlap",
               resolved_layers: [:layer_a, :layer_b]
             } = by_module["Jido.Shared.Overlap"]

      assert by_module["Jido.Shared.Overlap"].conflict =~ "layer_a"
      assert by_module["Jido.Shared.Overlap"].conflict =~ "layer_b"
    end

    @tag :tmp_dir
    test "reports :cross_layer_component when a component owns modules across Reach layers", %{tmp_dir: root} do
      write_fixture!(root, @base_reach, %{
        "jido/mixed.obligations.md" => """
        ---
        modules:
          - Jido.Alpha
          - Jido.Beta
        ---

        ### jido.mixed.I1 — Mixed rule
        - **status:** active
        """
      })

      assert {:error, [violation]} =
               CovenantReachAlignment.check(root, module_exists?: fn _mod -> true end)

      assert violation.kind == :cross_layer_component
      assert violation.component == "jido.mixed"
      assert violation.module == nil
      assert violation.resolved_layers == [:primitives, :value_model]
      assert violation.conflict =~ "Jido.Alpha (primitives)"
      assert violation.conflict =~ "Jido.Beta (value_model)"
    end

    @tag :tmp_dir
    test "reports :duplicate_owner when two components claim the same module", %{tmp_dir: root} do
      write_fixture!(root, @base_reach, %{
        "jido/first.obligations.md" => """
        ---
        modules:
          - Jido.Alpha
        ---

        ### jido.first.I1 — First rule
        - **status:** active
        """,
        "jido/second.obligations.md" => """
        ---
        modules:
          - Jido.Alpha
        ---

        ### jido.second.I1 — Second rule
        - **status:** active
        """
      })

      assert {:error, [violation]} =
               CovenantReachAlignment.check(root, module_exists?: fn _mod -> true end)

      assert violation.kind == :duplicate_owner
      assert violation.module == "Jido.Alpha"
      assert violation.resolved_layers == [:primitives]
      assert violation.component =~ "jido.first"
      assert violation.component =~ "jido.second"
      assert violation.conflict =~ "jido.first"
      assert violation.conflict =~ "jido.second"
    end

    @tag :tmp_dir
    test "reports :legacy_component_id for active jido_action.* and jido_ai.* components", %{tmp_dir: root} do
      write_fixture!(root, @base_reach, %{
        "jido_action/sample.obligations.md" => """
        ---
        modules:
          - Jido.Alpha
        ---

        ### jido_action.sample.I1 — Legacy action rule
        - **status:** active
        """,
        "jido_ai/sample.obligations.md" => """
        ---
        modules:
          - Jido.Beta
        ---

        ### jido_ai.sample.I1 — Legacy AI rule
        status: active
        """
      })

      assert {:error, violations} =
               CovenantReachAlignment.check(root, module_exists?: fn _mod -> true end)

      assert Enum.map(violations, &{&1.kind, &1.component, &1.resolved_layers}) == [
               {:legacy_component_id, "jido_action.sample", [:primitives]},
               {:legacy_component_id, "jido_ai.sample", [:value_model]}
             ]
    end
  end

  describe "Mix.Tasks.Jido.Covenant.Align" do
    setup do
      previous_shell = Mix.shell()
      Mix.shell(Mix.Shell.IO)
      on_exit(fn -> Mix.shell(previous_shell) end)
      :ok
    end

    @tag :tmp_dir
    test "supports --report mode and strict mode", %{tmp_dir: root} do
      write_fixture!(root, @base_reach, %{
        "jido/mixed.obligations.md" => """
        ---
        modules:
          - Jido.Id
          - Jido.Signal
        ---

        ### jido.mixed.I1 — Mixed rule
        - **status:** active
        """
      })

      report_output =
        capture_io(fn ->
          assert :ok = AlignTask.run(["--report", "--root", root])
        end)

      assert report_output =~ "cross_layer_component"
      assert report_output =~ "jido.mixed"

      assert_raise Mix.Error, ~r/cross_layer_component/, fn ->
        AlignTask.run(["--root", root])
      end
    end

    @tag :tmp_dir
    test "prints OK summary when alignment passes", %{tmp_dir: root} do
      write_fixture!(root, @base_reach, %{
        "jido/primitives.obligations.md" => """
        ---
        modules:
          - Jido.Id
          - Jido.Error
        ---

        ### jido.primitives.I1 — Primitives rule
        - **status:** active
        """
      })

      output =
        capture_io(fn ->
          assert :ok = AlignTask.run(["--root", root])
        end)

      assert output =~ "Covenant <-> Reach alignment OK"
    end
  end

  describe "repository alignment" do
    test "all repository Covenant obligations align with .reach.exs" do
      assert CovenantReachAlignment.check(".") == :ok
    end
  end

  defp write_fixture!(root, reach_source, contracts) do
    File.write!(Path.join(root, ".reach.exs"), reach_source)

    Enum.each(contracts, fn {relative_path, content} ->
      path = Path.join([root, "test/contracts", relative_path])
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, content)
    end)
  end
end
