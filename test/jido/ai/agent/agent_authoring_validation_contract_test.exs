defmodule Jido.AI.Agent.AuthoringValidationContractTest do
  use Covenant.Case, component: "jido.ai.agent_authoring", async: true

  @tag obligation: "jido.ai.agent_authoring.I2"
  test "the AI DSL rejects invalid block shapes and dynamic configuration" do
    assert_compile_error(~r/An Agent can define only one ai block/, """
    ai do
      reasoning Jido.AI.Reasoning.ReAct
    end

    ai do
      reasoning Jido.AI.Reasoning.ReAct
    end
    """)

    assert_compile_error(~r/An Agent can define at most one tools block/, """
    ai do
      reasoning Jido.AI.Reasoning.ReAct
      tools do
      end
      tools do
      end
    end
    """)

    assert_compile_error(~r/ai accepts only reasoning and tools declarations/, """
    ai do
      reasoning Jido.AI.Reasoning.ReAct
      unexpected true
    end
    """)

    assert_compile_error(~r/tools accepts action, flow, and at most one browser block/, """
    ai do
      reasoning Jido.AI.Reasoning.ReAct
      tools do
        unexpected Jido.Test.AI.Tools.Add
      end
    end
    """)

    assert_compile_error(~r/reasoning input cannot be a default/, """
    ai do
      reasoning Jido.AI.Reasoning.ReAct do
        input "reserved"
      end
    end
    """)

    assert_compile_error(~r/reasoning defines model more than once/, """
    ai do
      reasoning Jido.AI.Reasoning.ReAct do
        model "first:model"
        model "second:model"
      end
    end
    """)

    assert_compile_error(~r/model requires a compile-time literal value/, """
    value = "runtime:model"

    ai do
      reasoning Jido.AI.Reasoning.ReAct do
        model value
      end
    end
    """)

    assert_compile_error(~r/reasoning must reference a compiled Jido Flow module/, """
    ai do
      reasoning String
    end
    """)
  end

  @tag obligation: "jido.ai.agent_authoring.I2"
  test "the browser block requires literal allow rules and a supported expose list" do
    for {browser, message} <- [
          {"browser", "browser requires a block"},
          {"browser do\n  allow host()\n  expose [:fetch]\nend", "browser requires literal allow rules"},
          {"browser do\n  allow \"hexdocs.pm\"\nend",
           "browser requires an allowlist and expose [:search, :fetch] or a subset"},
          {"browser do\n  allow \"hexdocs.pm\"\n  expose [:click]\nend",
           "browser requires an allowlist and expose [:search, :fetch] or a subset"}
        ] do
      assert_compile_error(~r/#{Regex.escape(message)}/, """
      ai do
        reasoning Jido.AI.Reasoning.ReAct
        tools do
          #{browser}
        end
      end
      """)
    end

    assert_compile_error(~r/reasoning.model accepts only named literal values and nested blocks/, """
    ai do
      reasoning Jido.AI.Reasoning.ReAct do
        model do
          "first:model"
        end
      end
    end
    """)
  end

  @tag obligation: ["jido.ai.agent_authoring.I1", "jido.ai.agent_authoring.I4"]
  test "a closed Joi object can be declared once and overridden for a request" do
    module = Module.concat(__MODULE__, "Schema#{System.unique_integer([:positive])}")

    Code.compile_string("""
    defmodule #{inspect(module)} do
      alias Jido.Joi
      @answer Joi.to_json_schema(Joi.object(%{answer: Joi.string()}, unrecognized_keys: :error))
      use Jido.AI.Agent, name: "schema_from_attribute"
      ai do
        reasoning Jido.AI.Reasoning.ReAct do
          model "offline:review"
          output_schema(@answer)
        end
      end
    end
    """)

    assert {:ok, %{params: %{output_schema: schema}}} = module.preflight(%{input: "Review"})
    assert schema["required"] == ["answer"]
    assert schema["additionalProperties"] == false
    assert schema["properties"]["answer"]["type"] == "string"
    assert {:ok, _} = ReqLLM.Schema.validate(%{"answer" => "yes"}, schema)
    assert {:error, _} = ReqLLM.Schema.validate(%{}, schema)
    assert {:error, _} = ReqLLM.Schema.validate(%{"answer" => "yes", "extra" => false}, schema)

    override = %{"type" => "object", "properties" => %{"decision" => %{"type" => "boolean"}}}
    assert {:ok, %{params: %{output_schema: ^override}}} = module.preflight(%{input: "Check", output_schema: override})
    assert {:error, _} = module.preflight(%{input: "Bad", output_schema: %{"type" => "bogus"}})
  end

  @tag obligation: "jido.ai.agent_authoring.I2"
  test "output_schema accepts only static object schemas" do
    assert_compile_error(~r/output_schema/, """
    ai do
      reasoning Jido.AI.Reasoning.ReAct do
        output_schema(%{"type" => "bogus"})
      end
    end
    """)

    for value <- [
          "fn -> :secret end",
          "%{type: :bogus}",
          "%{type: :object, properties: 42}",
          "%{type: :object, properties: %{answer: %{type: :invented}}}"
        ] do
      assert_compile_error(~r/output_schema/, """
      @bad #{value}
      ai do
        reasoning Jido.AI.Reasoning.ReAct do
          output_schema(@bad)
        end
      end
      """)
    end

    assert_compile_error(~r/requires a compile-time literal/, """
    ai do
      reasoning Jido.AI.Reasoning.ReAct do
        output_schema(System.get_env("JIDO_SCHEMA"))
      end
    end
    """)
  end

  defp assert_compile_error(pattern, body) do
    module = Module.concat(__MODULE__, "Invalid#{System.unique_integer([:positive])}")

    source = """
    defmodule #{inspect(module)} do
      use Jido.AI.Agent, name: "#{module |> Module.split() |> List.last() |> Macro.underscore()}"
      #{body}
    end
    """

    assert_raise CompileError, pattern, fn -> Code.compile_string(source) end
  end
end
