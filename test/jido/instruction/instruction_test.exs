defmodule Jido.InstructionTest do
  use Covenant.Case, component: "jido.instruction", async: true

  alias Jido.Instruction
  alias Jido.Test.Flow.Fixtures.MathFlow

  alias Jido.Test.Action.Fixtures.Actions.{
    Add,
    BasicAction,
    MissingRun,
    MissingValidateParams,
    MissingValidateOutput
  }

  describe "template/3" do
    @describetag obligation: "jido.instruction.I2"

    test "creates an inert module template without loading the target" do
      target = Module.concat(__MODULE__, "NotLoaded#{System.unique_integer([:positive])}")

      assert :code.is_loaded(target) == false

      assert %Instruction{
               kind: :action,
               target: ^target,
               params: %{},
               context: %{},
               metadata: %{source: :stored}
             } = Instruction.template(:action, target, %{source: :stored})

      assert :code.is_loaded(target) == false
    end

    test "requires a declared kind, module atom, and metadata map" do
      assert_raise ArgumentError, ~r/kind/, fn ->
        apply(Instruction, :template, [:worker, BasicAction])
      end

      for target <- ["Elixir.MyApp.Action", nil, 42] do
        assert_raise ArgumentError, ~r/module atom/, fn ->
          apply(Instruction, :template, [:action, target])
        end
      end

      for metadata <- [[source: :stored], URI.parse("https://example.com")] do
        assert_raise ArgumentError, ~r/metadata/, fn ->
          apply(Instruction, :template, [:action, BasicAction, metadata])
        end
      end

      for non_portable <- [
            %{owner: self()},
            %{ref: make_ref()},
            %{callback: fn -> :ok end},
            %{list: [1 | :tail]},
            %{bits: <<1::1>>},
            %{nested: %{pid: self()}}
          ] do
        assert_raise ArgumentError, ~r/portable/, fn ->
          Instruction.template(:action, BasicAction, non_portable)
        end
      end
    end
  end

  describe "bind/4" do
    @describetag obligation: "jido.instruction.I2"

    test "binds and validates an Action template" do
      template =
        Instruction.template(:action, BasicAction, %{
          jido_flow: %{source: :authored},
          retained: true
        })

      assert {:ok, instruction} =
               Instruction.bind(
                 template,
                 %{value: 42},
                 %{tenant: "acme"},
                 %{jido_flow: %{occurrence: "one"}, runtime: true}
               )

      assert instruction == %Instruction{
               kind: :action,
               target: BasicAction,
               params: %{value: 42},
               context: %{tenant: "acme"},
               metadata: %{
                 jido_flow: %{occurrence: "one"},
                 retained: true,
                 runtime: true
               }
             }
    end

    test "binds and validates a Flow template" do
      template = Instruction.template(:flow, MathFlow)

      assert {:ok,
              %Instruction{
                kind: :flow,
                target: MathFlow,
                params: %{value: 2},
                context: %{},
                metadata: %{}
              }} = Instruction.bind(template, %{value: 2}, %{})
    end

    test "confirms the declared target kind" do
      template = Instruction.template(:flow, BasicAction)

      assert {:error,
              %Jido.Error.ValidationError{
                details: %{
                  declared: :flow,
                  actual: :action,
                  reason: :target_kind_changed
                }
              }} = Instruction.bind(template, %{}, %{})
    end

    test "validates the executable callbacks" do
      for {target, callback} <- [
            {MissingRun, "run/2"},
            {MissingValidateParams, "validate_params/1"},
            {MissingValidateOutput, "validate_output/1"}
          ] do
        template = Instruction.template(:action, target)

        assert {:error, %Jido.Error.ValidationError{} = error} =
                 Instruction.bind(template, %{}, %{})

        assert error.details == %{target: target, reason: "missing #{callback}"}
      end
    end

    test "keeps raw parameters for target input validation" do
      template = Instruction.template(:action, BasicAction)

      for params <- [[value: 1], nil, 123] do
        assert {:ok, %Instruction{params: ^params}} =
                 Instruction.bind(template, params, %{})
      end
    end

    test "requires map context and metadata" do
      template = Instruction.template(:action, BasicAction)

      for {context, metadata, field} <- [
            {[tenant: "acme"], %{}, :context},
            {URI.parse("https://example.com"), %{}, :context},
            {%{}, [source: :runtime], :metadata},
            {%{}, URI.parse("https://example.com"), :metadata}
          ] do
        assert {:error,
                %Jido.Error.ValidationError{
                  message: message,
                  details: %{field: ^field, value: value, reason: :invalid_binding_data}
                }} = Instruction.bind(template, %{}, context, metadata)

        assert value === if(field == :context, do: context, else: metadata)
        assert String.contains?(message, Atom.to_string(field))
      end
    end

    test "rejects bound or malformed template values" do
      for {template, reason} <- [
            {nil, :invalid_template},
            {%{}, :invalid_template},
            {%Instruction{kind: nil, target: BasicAction}, :invalid_kind},
            {%Instruction{kind: :action, target: "BasicAction"}, :invalid_target},
            {%Instruction{kind: :action, target: nil}, :invalid_target},
            {%Instruction{kind: :action, target: BasicAction, params: %{value: 1}}, :bound_params},
            {%Instruction{kind: :action, target: BasicAction, params: URI.parse("https://example.com")}, :bound_params},
            {%Instruction{kind: :action, target: BasicAction, context: %{tenant: "acme"}}, :bound_context},
            {%Instruction{kind: :action, target: BasicAction, context: URI.parse("https://example.com")},
             :bound_context},
            {%Instruction{kind: :action, target: BasicAction, metadata: nil}, :invalid_metadata},
            {%Instruction{kind: :action, target: BasicAction, metadata: []}, :invalid_metadata},
            {%Instruction{kind: :action, target: BasicAction, metadata: URI.parse("https://example.com")},
             :invalid_metadata},
            {%Instruction{kind: :action, target: BasicAction, metadata: %{owner: self()}}, :invalid_metadata},
            {%Instruction{kind: :action, target: BasicAction, metadata: %{ref: make_ref()}}, :invalid_metadata},
            {%Instruction{kind: :action, target: BasicAction, metadata: %{cb: fn -> :ok end}}, :invalid_metadata},
            {%Instruction{kind: :action, target: BasicAction, metadata: %{bad: [1 | :tail]}}, :invalid_metadata},
            {%Instruction{kind: :action, target: BasicAction, metadata: %{bits: <<1::1>>}}, :invalid_metadata}
          ] do
        assert {:error, %Jido.Error.ValidationError{} = error} =
                 Instruction.bind(template, %{}, %{})

        assert error.details == %{template: template, reason: reason}
        assert String.contains?(error.message, "template")
      end
    end
  end

  describe "new/1" do
    @describetag obligation: "jido.instruction.I3"

    test "exposes the resolved kind and four call-data fields" do
      assert Instruction.new!(target: BasicAction)
             |> Map.from_struct()
             |> Map.keys()
             |> Enum.sort() ==
               [:context, :kind, :metadata, :params, :target]
    end

    test "rejects removed fields in map and keyword constructors even when empty" do
      for {field, value} <- [
            action: BasicAction,
            flow: MathFlow,
            opts: [timeout: 10],
            action: nil,
            flow: nil,
            opts: [],
            opts: nil,
            id: "old"
          ],
          base <- [%{}, %{target: BasicAction}],
          attrs <- [Map.put(base, field, value), Map.to_list(Map.put(base, field, value))] do
        assert {:error, %Jido.Error.ValidationError{details: details} = error} =
                 Instruction.new(attrs)

        assert details == %{fields: [field], reason: :removed_instruction_fields}
        assert byte_size(error.message) > 0
        refute Jido.Error.retryable?(error)

        assert_raise Jido.Error.ValidationError, error.message, fn ->
          Instruction.new!(attrs)
        end
      end
    end

    test "reports all removed fields in stable order" do
      attrs = %{target: BasicAction, opts: [], flow: nil, action: nil, id: "old"}

      assert {:error, %Jido.Error.ValidationError{details: details}} =
               Instruction.new(attrs)

      assert details == %{
               fields: [:id, :action, :flow, :opts],
               reason: :removed_instruction_fields
             }
    end

    test "removed fields cannot appear in struct literals" do
      for field <- [:action, :flow, :opts] do
        literal = {:%, [], [Instruction, {:%{}, [], [{field, nil}]}]}
        assert_raise KeyError, fn -> Code.eval_quoted(literal) end
      end
    end

    test "creates an instruction with defaults" do
      assert {:ok, instruction} = Instruction.new(target: BasicAction)
      assert instruction.target == BasicAction
      assert instruction.params == %{}
      assert instruction.context == %{}
      assert instruction.metadata == %{}
    end

    test "creates an instruction with all fields" do
      assert {:ok, instruction} =
               Instruction.new(%{
                 target: BasicAction,
                 params: [value: 42],
                 context: [request_id: "req-1"],
                 metadata: [source: %{name: "api"}, tags: ["new"]]
               })

      assert instruction.target == BasicAction
      assert instruction.params == %{value: 42}
      assert instruction.context == %{request_id: "req-1"}
      assert instruction.metadata == %{source: %{name: "api"}, tags: ["new"]}
    end

    test "normalizes nil invocation maps" do
      assert {:ok, instruction} =
               Instruction.new(%{
                 target: BasicAction,
                 params: nil,
                 context: nil,
                 metadata: nil
               })

      assert instruction.params == %{}
      assert instruction.context == %{}
      assert instruction.metadata == %{}
    end

    test "stores Flow module targets" do
      assert {:ok, instruction} =
               Instruction.new(
                 target: MathFlow,
                 params: %{value: 2},
                 context: %{tenant: "acme"},
                 metadata: %{request: %{id: "req-1"}}
               )

      assert instruction.target == MathFlow
      assert instruction.params == %{value: 2}
      assert instruction.context == %{tenant: "acme"}
      assert instruction.metadata == %{request: %{id: "req-1"}}
    end

    test "stores runtime Flow values without conversion" do
      flow = MathFlow.flow()

      assert {:ok, instruction} =
               Instruction.new(
                 target: flow,
                 params: %{value: 2},
                 metadata: %{origin: :runtime}
               )

      assert instruction.target === flow
      assert instruction.metadata == %{origin: :runtime}
    end

    test "returns structured errors for missing and invalid targets" do
      assert {:error, %Jido.Error.ValidationError{} = error} =
               Instruction.new(%{params: %{value: 1}})

      assert error.details == %{field: :target, reason: :missing}
      assert byte_size(error.message) > 0

      for target <- ["not_a_module", nil] do
        assert {:error, %Jido.Error.ValidationError{details: details}} =
                 Instruction.new(%{target: target})

        assert details.target == target
      end
    end

    test "rejects invalid invocation maps" do
      assert {:error, %Jido.Error.ValidationError{} = params_error} =
               Instruction.new(target: BasicAction, params: ["not", "keyword"])

      refute Jido.Error.retryable?(params_error)
      assert params_error.details.params == ["not", "keyword"]
      assert byte_size(params_error.details.expected_format) > 0

      assert {:error, %Jido.Error.ValidationError{}} =
               Instruction.new(target: BasicAction, context: ["not", "keyword"])

      assert {:error, %Jido.Error.ValidationError{message: params_message}} =
               Instruction.new(target: BasicAction, params: 123)

      assert params_message =~ "Invalid params format"

      assert {:error, %Jido.Error.ValidationError{message: context_message}} =
               Instruction.new(target: BasicAction, context: 123)

      assert context_message =~ "Invalid context format"

      assert {:error, %Jido.Error.ValidationError{message: metadata_message}} =
               Instruction.new(target: BasicAction, metadata: 123)

      assert metadata_message =~ "Invalid metadata format"

      uri = URI.parse("https://example.com")

      for field <- [:params, :context, :metadata] do
        assert {:error, %Jido.Error.ValidationError{message: message, details: details}} =
                 Instruction.new(%{field => uri, target: BasicAction})

        assert message =~ "Invalid #{field} format"
        assert details[field] == uri
      end
    end

    test "rejects structs as top-level constructor attributes" do
      for invalid <- [URI.parse("https://example.com"), Instruction.new!(target: BasicAction)] do
        assert {:error, %Jido.Error.ValidationError{details: details}} =
                 Instruction.new(invalid)

        assert details.reason == :invalid_attributes
      end
    end

    test "rejects unknown fields in map and keyword constructors" do
      assert {:error, %Jido.Error.ValidationError{details: details} = error} =
               Instruction.new(%{target: BasicAction, zeta: 1, alpha: 2})

      assert details == %{fields: [:alpha, :zeta], reason: :unknown_instruction_fields}
      assert byte_size(error.message) > 0

      assert {:error, %Jido.Error.ValidationError{details: kw_details}} =
               Instruction.new(target: BasicAction, timeout: 10)

      assert kw_details == %{fields: [:timeout], reason: :unknown_instruction_fields}

      assert {:error, %Jido.Error.ValidationError{details: str_details}} =
               Instruction.new(%{"target" => BasicAction})

      assert str_details == %{fields: ["target"], reason: :unknown_instruction_fields}

      assert {:error, %Jido.Error.ValidationError{details: removed_details}} =
               Instruction.new(%{target: BasicAction, action: BasicAction, extra: 1})

      assert removed_details == %{fields: [:action], reason: :removed_instruction_fields}
    end

    test "rejects invalid declared kind values cleanly before target classification" do
      for invalid_kind <- [:bogus, "action", 123, true] do
        assert {:error, %Jido.Error.ValidationError{kind: :input, subject: :kind, details: details} = error} =
                 Instruction.new(kind: invalid_kind, target: BasicAction)

        assert details == %{field: :kind, value: invalid_kind, reason: :invalid_kind}
        assert error.message == "Instruction kind must be :action or :flow"
      end

      assert {:ok, %Instruction{kind: :action, target: BasicAction}} =
               Instruction.new(kind: nil, target: BasicAction)
    end

    test "rejects flattening a bound Instruction with raw non-map or struct params" do
      template = Instruction.template(:action, BasicAction)

      for raw <- ["raw payload", URI.parse("https://example.com")] do
        assert {:ok, bound} = Instruction.bind(template, raw, %{})

        assert {:error, %Jido.Error.ValidationError{message: message, details: details}} =
                 Instruction.new(target: bound)

        assert message =~ "Invalid params format"
        assert details.params == raw

        assert {:ok, %Instruction{params: ^raw}} = Instruction.resolve(bound)
      end
    end

    test "does not accept tuple instruction shims" do
      assert {:error, %Jido.Error.ValidationError{details: details}} =
               Instruction.new({BasicAction, %{value: 1}})

      assert details.reason == :invalid_attributes
    end

    test "returns a validation error for malformed list attributes" do
      assert {:error, %Jido.Error.ValidationError{message: message}} =
               Instruction.new([:not_keyword])

      assert message == "Invalid instruction configuration"
    end
  end

  describe "normalize!/3" do
    @describetag obligation: ["jido.instruction.I4", "jido.instruction.I3"]

    for field <- [:params, :context, :metadata] do
      @field field
      test "rejects false #{@field} in a raw Instruction" do
        attrs = %{@field => false, target: Add}
        assert {:error, %Jido.Error.ValidationError{} = error} = Instruction.new(attrs)
        assert error.details[@field] == false

        assert_raise Jido.Error.ValidationError, error.message, fn ->
          Instruction.new!(attrs)
        end

        instruction = struct!(Instruction, attrs)

        assert_raise Jido.Error.ValidationError,
                     ~r/Invalid #{to_string(@field)}/i,
                     fn -> Instruction.normalize!(instruction, %{override: 1}, %{override: 2}) end
      end
    end

    test "normalizes nil raw fields and preserves false values inside maps" do
      instruction = %Instruction{target: Add, params: nil, context: nil, metadata: nil}
      normalized = Instruction.normalize!(instruction, %{enabled: false}, %{enabled: false})
      assert normalized.params == %{enabled: false}
      assert normalized.context == %{enabled: false}
      assert normalized.metadata == %{}
    end

    test "uses shallow call-site overrides and preserves caller metadata" do
      metadata = %{timeout: 0, task_supervisor: :description_only, nested: %{id: "one"}}

      base =
        Instruction.new!(
          target: Add,
          params: %{nested: %{old: true}, keep: 1},
          context: %{nested: %{old: true}, keep: 2},
          metadata: metadata
        )

      normalized = Instruction.normalize!(base, [nested: %{new: true}], nested: nil)

      assert normalized.params == %{nested: %{new: true}, keep: 1}
      assert normalized.context == %{nested: nil, keep: 2}
      assert normalized.metadata === metadata
    end

    test "builds an instruction from an action module" do
      instruction = Instruction.normalize!(Add, [amount: 2], trace_id: "trace")

      assert %Instruction{target: Add, params: %{amount: 2}, context: %{trace_id: "trace"}} =
               instruction
    end

    test "builds from an instruction and merges call-site overrides" do
      base =
        Instruction.new!(
          target: Add,
          params: %{amount: 1, value: 5},
          context: %{trace_id: "base"}
        )

      instruction =
        Instruction.normalize!(
          base,
          %{amount: 3},
          %{tenant_id: "tenant"}
        )

      assert instruction.target == Add
      assert instruction.params == %{amount: 3, value: 5}
      assert instruction.context == %{trace_id: "base", tenant_id: "tenant"}
      assert instruction.metadata == %{}
    end

    test "keeps nested metadata when it normalizes an instruction" do
      metadata = %{
        request: %{id: "req-1", source: %{name: "api"}},
        tags: ["flow", "priority"]
      }

      base =
        Instruction.new!(
          target: MathFlow.flow(),
          params: %{value: 1},
          context: %{trace_id: "base"},
          metadata: metadata
        )

      instruction = Instruction.normalize!(base, %{value: 2}, %{tenant: "acme"})

      assert instruction.target === base.target
      assert instruction.params == %{value: 2}
      assert instruction.context == %{trace_id: "base", tenant: "acme"}
      assert instruction.metadata === metadata
    end

    test "builds from a runtime Flow target" do
      flow = MathFlow.flow()
      instruction = Instruction.normalize!(flow, %{value: 2}, %{tenant: "acme"})

      assert instruction.target === flow
      assert instruction.params == %{value: 2}
      assert instruction.context == %{tenant: "acme"}
      assert instruction.metadata == %{}
    end

    test "normalizes nil params and context" do
      instruction = Instruction.normalize!(Add, nil, nil)

      assert instruction.params == %{}
      assert instruction.context == %{}
    end

    test "rejects invalid normalization inputs" do
      assert_raise Jido.Error.ValidationError, ~r/unknown Instruction target/, fn ->
        Instruction.normalize!(nil)
      end

      invalid = %Instruction{target: "not executable"}

      assert_raise Jido.Error.ValidationError,
                   ~r/unknown Instruction target/,
                   fn -> Instruction.normalize!(invalid) end

      assert_raise ArgumentError, ~r/expected params to be a map or keyword list/, fn ->
        apply(Instruction, :normalize!, [Add, 123])
      end

      assert_raise ArgumentError, ~r/expected a map or keyword list/, fn ->
        Instruction.normalize!(Add, [:not, :keyword])
      end

      assert_raise ArgumentError, ~r/expected context to be a map or keyword list/, fn ->
        apply(Instruction, :normalize!, [Add, %{}, 123])
      end

      uri = URI.parse("https://example.com")

      assert {:error, %Jido.Error.ValidationError{message: params_msg}} =
               Instruction.resolve(Add, uri, %{})

      assert params_msg =~ "Invalid params format"

      assert {:error, %Jido.Error.ValidationError{message: context_msg}} =
               Instruction.resolve(Add, %{}, uri)

      assert context_msg =~ "Invalid context format"

      assert_raise ArgumentError, ~r/expected params to be a map or keyword list/, fn ->
        apply(Instruction, :normalize!, [Add, uri, %{}])
      end

      assert_raise ArgumentError, ~r/expected context to be a map or keyword list/, fn ->
        apply(Instruction, :normalize!, [Add, %{}, uri])
      end
    end
  end

  describe "new!/1" do
    @describetag obligation: "jido.instruction.I3"

    test "returns the instruction on success" do
      instruction = Instruction.new!(target: BasicAction, params: %{value: 7})
      assert instruction.target == BasicAction
      assert instruction.params == %{value: 7}
      assert instruction.metadata == %{}
    end

    test "raises on invalid input" do
      assert_raise Jido.Error.ValidationError, fn ->
        Instruction.new!(params: %{value: 1})
      end
    end

    test "raises underlying exception errors" do
      assert_raise Jido.Error.ValidationError, ~r/Invalid params format/, fn ->
        Instruction.new!(target: BasicAction, params: 123)
      end
    end
  end
end
