defmodule Jido.Flow.ActionBoundaryTest do
  use ExUnit.Case, async: true

  alias Jido.Flow
  alias Jido.Flow.Ref

  defmodule Increment do
    use Jido.Action,
      name: "flow_action_boundary_increment",
      schema: Jido.Joi.object(%{value: Jido.Joi.integer()}),
      output_schema: Jido.Joi.object(%{value: Jido.Joi.integer()})

    @impl true
    def run(%{value: value}, _context), do: {:ok, %{value: value + 1}, [:incremented]}
  end

  defmodule ExistingFlow do
    use Jido.Flow, name: "flow_action_boundary_existing"

    flow do
      step "increment", action: Increment, params: input()
      output result("increment")
    end
  end

  test "an Action becomes one canonical Flow step" do
    assert {:ok,
            %Flow{
              components: %{
                "action" => %{
                  kind: :call,
                  call: %{kind: :action, target: Increment, params: %Ref{source: :input, path: []}}
                }
              },
              output: %Ref{source: :result, component: "action", path: []}
            } = flow} = Flow.from_action(Increment)

    assert {:ok, %{value: 2}, [:incremented]} = Jido.Exec.run(flow, %{value: 1})
    assert {:error, %Jido.Error.ValidationError{}} = Jido.Exec.run(flow, %{value: "one"})
  end

  defmodule LongAsciiAction do
    @long_name String.duplicate("a", 256)
    use Jido.Action, name: @long_name

    @impl true
    def run(params, _context), do: {:ok, params}
  end

  defmodule LongAsciiActionAlt do
    @long_name String.duplicate("a", 255) <> "b"
    use Jido.Action, name: @long_name

    @impl true
    def run(params, _context), do: {:ok, params}
  end

  defmodule LongUtf8Action do
    @long_name String.duplicate("🚀", 64)
    use Jido.Action, name: @long_name

    @impl true
    def run(params, _context), do: {:ok, params}
  end

  defmodule NonBinaryNameAction do
    @behaviour Jido.Action
    def __jido_codec_kind__, do: :action
    def name, do: 123
    def schema, do: Jido.Joi.map()
    def output_schema, do: Jido.Joi.map()
    @impl true
    def validate_params(params), do: {:ok, params}
    @impl true
    def validate_output(output), do: {:ok, output}
    @impl true
    def run(params, _context), do: {:ok, params}
  end

  defmodule BlankNameAction do
    @behaviour Jido.Action
    def __jido_codec_kind__, do: :action
    def name, do: "   "
    def schema, do: Jido.Joi.map()
    def output_schema, do: Jido.Joi.map()
    @impl true
    def validate_params(params), do: {:ok, params}
    @impl true
    def validate_output(output), do: {:ok, output}
    @impl true
    def run(params, _context), do: {:ok, params}
  end

  defmodule InvalidUtf8NameAction do
    @behaviour Jido.Action
    def __jido_codec_kind__, do: :action
    def name, do: <<255, 254>>
    def schema, do: Jido.Joi.map()
    def output_schema, do: Jido.Joi.map()
    @impl true
    def validate_params(params), do: {:ok, params}
    @impl true
    def validate_output(output), do: {:ok, output}
    @impl true
    def run(params, _context), do: {:ok, params}
  end

  defmodule RaisingNameAction do
    @behaviour Jido.Action
    def __jido_codec_kind__, do: :action
    def name, do: raise("broken name callback")
    def schema, do: Jido.Joi.map()
    def output_schema, do: Jido.Joi.map()
    @impl true
    def validate_params(params), do: {:ok, params}
    @impl true
    def validate_output(output), do: {:ok, output}
    @impl true
    def run(params, _context), do: {:ok, params}
  end

  defmodule RaisingJidoErrorAction do
    @behaviour Jido.Action
    def __jido_codec_kind__, do: :action
    def name, do: raise(Jido.Error.execution_error("explicit jido error"))
    def schema, do: Jido.Joi.map()
    def output_schema, do: Jido.Joi.map()
    @impl true
    def validate_params(params), do: {:ok, params}
    @impl true
    def validate_output(output), do: {:ok, output}
    @impl true
    def run(params, _context), do: {:ok, params}
  end

  def wrap_scalar(value, _opts), do: {:ok, %{value: value}}

  test "the conversion rejects a Flow and non-module values" do
    assert {:error, %Jido.Error.ValidationError{}} = Flow.from_action(ExistingFlow)
    assert {:error, %Jido.Error.ValidationError{}} = Flow.from_action(:not_a_module)
    assert {:error, %Jido.Error.ValidationError{}} = Flow.from_action(%{})
  end

  test "from_action bounds long ASCII and multibyte UTF-8 names to 256 valid UTF-8 bytes" do
    assert {:ok, %Flow{name: ascii_name}} = Flow.from_action(LongAsciiAction)
    assert {:ok, %Flow{name: alt_name}} = Flow.from_action(LongAsciiActionAlt)
    assert {:ok, %Flow{name: utf8_name}} = Flow.from_action(LongUtf8Action)

    for name <- [ascii_name, alt_name, utf8_name] do
      assert String.starts_with?(name, "one_step_")
      assert byte_size(name) <= 256
      assert String.valid?(name)
    end

    assert ascii_name != alt_name
    assert {:ok, %Flow{name: ^ascii_name}} = Flow.from_action(LongAsciiAction)
  end

  test "from_action falls back safely on non-binary, blank, or invalid UTF-8 action names" do
    for mod <- [NonBinaryNameAction, BlankNameAction, InvalidUtf8NameAction] do
      assert {:ok, %Flow{name: name}} = Flow.from_action(mod)
      assert name == "one_step_#{Atom.to_string(mod)}"
      assert byte_size(name) <= 256
      assert String.valid?(name)
    end
  end

  test "from_action wraps raw exceptions in Jido.Error and preserves existing Jido.Error" do
    assert {:error, %Jido.Error.ValidationError{details: %{exception: RuntimeError}}} =
             Flow.from_action(RaisingNameAction)

    assert {:error, %Jido.Error.ExecutionError{message: "explicit jido error"}} =
             Flow.from_action(RaisingJidoErrorAction)
  end

  test "Preparation rejects provably non-map literal outputs on runtime and module Flows" do
    step = %{kind: :step, name: "inc", action: Increment, params: %{value: 1}}

    for schema <- [
          Jido.Joi.any(),
          Jido.Joi.map(coerce: true),
          Jido.Joi.object(%{value: Jido.Joi.integer()}, coerce: true)
        ] do
      flow = Flow.new!(%{name: "non_map_literal", output_schema: schema, components: [step], output: 42})

      assert {:error, %Jido.Error.ValidationError{message: "Flow output must be a map"}} =
               Jido.Flow.Preparation.prepare(flow, [], %{})
    end

    transforming =
      Jido.Joi.any()
      |> Jido.Joi.transform({__MODULE__, :wrap_scalar, []})

    runtime_transform =
      Flow.new!(%{name: "transform_literal", output_schema: transforming, components: [step], output: 42})

    assert {:ok, _attrs, _analysis, _children} =
             Jido.Flow.Preparation.prepare(runtime_transform, [], %{})

    assert {:ok, %{value: 42}, [:incremented]} = Jido.Exec.run(runtime_transform, %{})

    assert {:error, %Jido.Error.ValidationError{message: "Flow output must be a map"}} =
             Jido.Flow.Preparation.prepare(runtime_transform, [ExistingFlow], %{})
  end
end
