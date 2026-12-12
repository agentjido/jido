defmodule Jido.Flow.StructuralHardeningTest do
  use Covenant.Case, component: "jido.flow", async: true
  @moduletag obligation: "jido.flow.I8"

  alias Jido.Error.ValidationError
  alias Jido.Flow
  alias Jido.Flow.Identity
  alias Jido.Flow.Ref
  alias Jido.Test.Action.Fixtures.Actions.EchoParamsAction

  @step %{kind: :step, name: "load", action: EchoParamsAction}

  defp definition(overrides),
    do: Map.merge(%{name: "hardening", components: [@step], output: Ref.result("load")}, overrides)

  defp flow!(overrides \\ %{}), do: Flow.new!(definition(overrides))

  # A struct update skips `new/1`, so it can hold an invalid graph.
  defp cyclic_flow do
    flow = flow!()
    node = flow.components["load"]

    %{
      flow
      | components: %{"a" => %{node | needs: ["b"]}, "b" => %{node | needs: ["a"]}},
        output: Ref.result("a")
    }
  end

  defp scope(fields),
    do: definition(%{components: [Map.merge(%{kind: :scope, name: "load"}, fields)]})

  defp carried(errors), do: %ValidationError{message: "carried", details: %{flow_field_errors: errors}}

  describe "Flows that a Scope contains" do
    test "a valid branch and failure Flow are accepted" do
      assert {:ok, flow} = Flow.new(scope(%{branches: [flow!()], on_failure: flow!()}))
      assert {:ok, ^flow} = Flow.validate(flow)
      assert {:ok, %{digest: digest}} = Flow.semantic_identity(flow)
      assert is_binary(digest)
    end

    test "an invalid branch fails with a path into the branch" do
      assert {:error, %ValidationError{message: "flow dependency graph contains a cycle"} = error} =
               Flow.new(scope(%{branches: [flow!(), cyclic_flow()]}))

      assert error.details.path == [:components, 0, :branches, 1, :components]
    end

    test "an invalid failure Flow fails with a path into that Flow" do
      invalid = %{flow!() | name: 1}

      assert {:error, %ValidationError{} = error} =
               Flow.new(scope(%{branches: [flow!()], on_failure: invalid}))

      assert error.details.path == [:components, 0, :on_failure, :name]
    end

    test "inspection returns an error for an invalid branch in a canonical Flow" do
      outer = flow!(scope(%{branches: [flow!()]}))
      scope_node = %{outer.components["load"] | branches: [cyclic_flow()]}
      invalid = %{outer | components: %{"load" => scope_node}}

      for operation <- [&Flow.validate/1, &Flow.explain/1, &Flow.semantic_identity/1, &Flow.dependencies/1] do
        assert {:error, %ValidationError{} = error} = operation.(invalid)
        assert error.details.path == [:components, "load", :branches, 0, :components]
      end
    end

    test "validates a shared child once across different branch paths" do
      leaf = flow!()
      template = flow!(scope(%{branches: [leaf]}))

      flow =
        Enum.reduce(1..12, leaf, fn _level, child ->
          left = scope_with_branches(template, "left", [child])
          right = scope_with_branches(template, "right", [child])
          scope_with_branches(template, "parent", [left, right])
        end)

      {:reductions, before_check} = Process.info(self(), :reductions)
      assert {:ok, ^flow} = Flow.validate(flow)
      {:reductions, after_check} = Process.info(self(), :reductions)

      assert after_check - before_check < 500_000
    end

    test "keeps each error path when a shared child has an invalid graph" do
      valid = flow!()
      invalid = %{cyclic_flow() | name: valid.name}
      definition = scope(%{branches: [valid, invalid, invalid], on_failure: invalid})

      assert {:error, issues} = Flow.Definition.diagnose(definition)

      assert Enum.map(issues, & &1.location) == [
               [:components, 0, :branches, 1, :components],
               [:components, 0, :branches, 2, :components],
               [:components, 0, :on_failure, :components]
             ]
    end

    test "a nested Scope is checked at every level" do
      inner = flow!(scope(%{branches: [flow!()]}))
      inner_scope = %{inner.components["load"] | branches: [cyclic_flow()]}
      invalid_inner = %{inner | components: %{"load" => inner_scope}}

      assert {:error, %ValidationError{} = error} = Flow.new(scope(%{branches: [invalid_inner]}))

      assert error.details.path ==
               [:components, 0, :branches, 0, :components, "load", :branches, 0, :components]
    end
  end

  defp scope_with_branches(template, name, branches) do
    component = %{template.components["load"] | branches: branches}
    %{template | name: name, components: %{"load" => component}}
  end

  describe "a carried field error in a data definition" do
    test "is rejected in each position that reads one" do
      definitions = [
        definition(%{name: carried([])}),
        definition(%{name: carried([:not_an_error])}),
        definition(%{name: carried(:not_a_list)}),
        definition(%{output: carried([])}),
        definition(%{components: [@step, carried([])]}),
        definition(%{components: [%{@step | action: carried([])}]}),
        definition(%{components: [%{@step | name: carried([:not_an_error])}]}),
        definition(%{
          components: [
            %{
              kind: :choice,
              name: "load",
              options: [%{name: "first", condition: true, action: EchoParamsAction}, carried([])],
              fallback: %{action: EchoParamsAction}
            }
          ]
        })
      ]

      for definition <- definitions do
        assert {:error, %ValidationError{message: "Flow field is invalid"}} = Flow.new(definition)
      end
    end

    test "names the field that it replaced" do
      assert {:error, %ValidationError{details: %{path: [:name]}}} =
               Flow.new(definition(%{name: carried([])}))

      assert {:error, %ValidationError{details: %{path: [:components, 1]}}} =
               Flow.new(definition(%{components: [@step, carried([])]}))

      assert {:error, %ValidationError{details: %{path: [:components, 0, :call, :target]}}} =
               Flow.new(definition(%{components: [%{@step | action: carried([])}]}))
    end
  end

  describe "new/1" do
    test "rejects a value that is not a plain definition map" do
      for value <- [flow!(), :not_a_map, [name: "list"], nil] do
        assert {:error, %ValidationError{message: "flow definition must be a map"}} = Flow.new(value)
      end
    end

    test "reports a Selection without options as a missing field" do
      assert {:error, %ValidationError{message: "Flow field is required"} = error} =
               Flow.new(definition(%{components: [%{kind: :selection, name: "load"}]}))

      assert error.details.path == [:components, 0, :options]
    end

    test "reads a nil Iterate state schema and a nil on_error as their defaults" do
      iterate = %{
        kind: :iterate,
        name: "load",
        action: EchoParamsAction,
        state: %{schema: nil, initial: %{}, update: %{}},
        completion: true,
        max_iterations: 1
      }

      assert {:ok, flow} = Flow.new(definition(%{components: [iterate]}))
      assert flow.components["load"].state.schema == Jido.Joi.map()
      assert {:ok, ^flow} = Flow.validate(flow)

      map = %{kind: :map, name: "load", collection: [], action: EchoParamsAction, on_error: nil}
      assert {:ok, flow} = Flow.new(definition(%{components: [map]}))
      assert flow.components["load"].on_error == :fail_fast
    end
  end

  describe "validate/1 error paths" do
    test "identify a component by its name" do
      flow = flow!()
      node = flow.components["load"]

      unknown = %{flow | components: %{"load" => node, "a" => %{node | needs: ["missing"]}}}

      assert {:error, %ValidationError{message: "Flow reference points to an unknown component"} = error} =
               Flow.validate(unknown)

      assert error.details.path == [:components, "a"]

      handoff = %{
        kind: :handoff,
        needs: [],
        meta: %{},
        selector: %{kind: :action, target: EchoParamsAction, params: %{}}
      }

      misplaced = %{flow | components: %{"load" => node, "next" => handoff}}

      assert {:error, %ValidationError{message: "Handoff must be the final component in the Flow"} = error} =
               Flow.validate(misplaced)

      assert error.details.path == [:components, "next"]
    end

    test "identify an authored component by its index" do
      components = [@step, %{@step | name: "a"} |> Map.put(:needs, ["missing"])]

      assert {:error, %ValidationError{details: %{path: [:components, 1]}}} =
               Flow.new(definition(%{components: components}))
    end
  end

  describe "a Flow struct that was not validated" do
    test "to_map/1 and the Runic identity raise a clear error" do
      for operation <- [&Flow.to_map/1, &Runic.Identity.Projectable.identity_document/1] do
        error = assert_raise ArgumentError, fn -> operation.(cyclic_flow()) end
        assert error.message =~ "Jido.Flow.validate/1"
      end

      assert_raise ArgumentError, ~r/canonical Flow component map/, fn ->
        Flow.to_map(%{flow!() | components: :invalid})
      end
    end
  end

  describe "the executable digest" do
    test "keeps the stored value for a Flow whose targets are loaded" do
      flow = flow!()
      versions = [{EchoParamsAction, EchoParamsAction.module_info(:md5)}]

      stored =
        :sha256
        |> :crypto.hash(:erlang.term_to_binary({flow, versions}, [:deterministic]))
        |> Base.encode16(case: :lower)

      assert Identity.executable_digest(flow) == stored
    end

    test "changes, and does not raise, when a target module is gone" do
      flow = flow!()
      node = flow.components["load"]
      missing = %{node | call: %{node.call | target: Jido.Flow.StructuralHardeningTest.Removed}}
      changed = %{flow | components: %{"load" => missing}}

      assert is_binary(Identity.executable_digest(changed))
      assert Identity.executable_digest(changed) != Identity.executable_digest(flow)
      assert is_binary(Identity.executable_digest(Jido.Flow.StructuralHardeningTest.Removed))
    end
  end
end
