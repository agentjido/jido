defmodule Jido.Test.AI.Tools.Add do
  @moduledoc false
  use Jido.Action,
    id: "jido.ai/examples/tools/add",
    name: "add",
    description: "Add two numbers.",
    schema: Jido.Joi.object(%{left: Jido.Joi.number(), right: Jido.Joi.number()}),
    output_schema: Jido.Joi.object(%{value: Jido.Joi.number()})

  @impl Jido.Action
  def run(%{left: left, right: right}, _context), do: {:ok, %{value: left + right}}
end

defmodule Jido.Test.AI.Tools.AddFlow do
  @moduledoc false
  use Jido.Flow,
    id: "jido.ai/examples/tools/add-flow",
    vsn: 1,
    name: "add_flow",
    description: "Add two numbers through a Flow.",
    schema: Jido.Joi.object(%{left: Jido.Joi.number(), right: Jido.Joi.number()}),
    output_schema: Jido.Joi.object(%{value: Jido.Joi.number()})

  flow do
    step "add", action: Jido.Test.AI.Tools.Add, params: input([])
    output result("add")
  end
end

defmodule Jido.Test.AI.Tools.Multiply do
  @moduledoc false
  use Jido.Action,
    id: "jido.ai/examples/tools/multiply",
    name: "multiply",
    description: "Multiply two numbers.",
    schema: Jido.Joi.object(%{left: Jido.Joi.number(), right: Jido.Joi.number()}),
    output_schema: Jido.Joi.object(%{value: Jido.Joi.number()})

  @impl Jido.Action
  def run(%{left: left, right: right}, _context), do: {:ok, %{value: left * right}}
end

defmodule Jido.Test.AI.Tools.LargeOutput do
  @moduledoc false
  use Jido.Action,
    id: "jido.ai/examples/tools/large-output",
    name: "large_output",
    description: "Return a large local value.",
    schema: Jido.Joi.object(%{}),
    output_schema: Jido.Joi.map()

  @impl Jido.Action
  def run(_params, _context), do: {:ok, %{content: String.duplicate("local-only-", 1_000)}}
end

defmodule Jido.Test.AI.Tools.ImageResult do
  @moduledoc false
  use Jido.Action,
    id: "jido.ai/examples/tools/image-result",
    name: "image_result",
    description: "Return an image as model content.",
    schema: Jido.Joi.object(%{}),
    output_schema: ReqLLM.ToolResult.schema()

  @impl Jido.Action
  def run(_params, _context) do
    {:ok,
     Jido.Action.Output.preserve(%ReqLLM.ToolResult{
       output: %{asset_id: "asset-123"},
       content: [
         ReqLLM.Message.ContentPart.text("The generated chart is attached."),
         ReqLLM.Message.ContentPart.image_url("https://example.com/chart.png")
       ],
       metadata: %{source: "chart-service"}
     })}
  end
end

defmodule Jido.Test.AI.DynamicToolSource do
  @moduledoc false
  @behaviour Jido.AI.ToolSource

  @impl Jido.AI.ToolSource
  def list_tools(_config, _context) do
    {:ok,
     [
       %{
         name: "dynamic_echo",
         description: "Echo text through a runtime tool source.",
         parameter_schema: %{
           "type" => "object",
           "properties" => %{"text" => %{"type" => "string"}},
           "required" => ["text"],
           "additionalProperties" => false
         }
       }
     ]}
  end

  @impl Jido.AI.ToolSource
  def run_tool(%{name: "dynamic_echo", arguments: arguments}, config, _context) do
    prefix = Map.get(config, :prefix, Map.get(config, "prefix", "dynamic"))
    text = Map.get(arguments, :text, Map.get(arguments, "text"))
    {:ok, %{echo: "#{prefix}:#{text}"}}
  end

  def run_tool(call, _config, _context), do: {:error, {:unknown_dynamic_tool, call.name}}
end

defmodule Jido.Test.AI.SimpleAgent do
  @moduledoc false
  use Jido.AI.Agent,
    name: "jido_ai_simple_agent",
    description: "Answer one request with guardrails and multiple tools",
    id: "jido.ai/agents/simple",
    vsn: 3

  ai do
    reasoning Jido.AI.Reasoning.ReAct

    tools do
      action Jido.Test.AI.Tools.Add
      action Jido.Test.AI.Tools.Multiply
    end
  end
end

defmodule Jido.Test.AI.FlowToolAgent do
  @moduledoc false
  use Jido.AI.Agent,
    name: "jido_ai_flow_tool_agent",
    description: "Execute one Flow as a model tool",
    id: "jido.ai/agents/flow-tool",
    vsn: 1

  ai do
    reasoning Jido.AI.Reasoning.ReAct

    tools do
      flow Jido.Test.AI.Tools.AddFlow
    end
  end
end

defmodule Jido.Test.AI.ConfiguredAgent do
  @moduledoc false
  use Jido.AI.Agent,
    name: "jido_ai_configured_agent",
    description: "Use compile-time defaults for the canonical ReAct graph",
    id: "jido.ai/agents/configured",
    vsn: 1

  ai do
    reasoning Jido.AI.Reasoning.ReAct do
      instructions "Answer as a careful support specialist."
      model "anthropic:claude-sonnet-4-5"
      fallback_models ["openai:gpt-5-mini"]

      limits do
        model_calls 6
        tool_rounds 3
        tool_calls 6
        retries 1
      end

      context do
        max_messages 32
        max_bytes 100_000
      end

      prompt_cache do
        enabled true
        ttl "5m"
      end
    end

    tools do
      action Jido.Test.AI.Tools.Add
      action Jido.Test.AI.Tools.Multiply
    end
  end
end

defmodule Jido.Test.AI.ChainOfThoughtAgent do
  @moduledoc false
  use Jido.AI.Agent,
    name: "jido_ai_chain_of_thought_agent",
    description: "Solve one request with a variable-length numbered reasoning chain",
    id: "jido.ai/agents/chain-of-thought",
    vsn: 1

  ai do
    reasoning Jido.AI.Reasoning.ChainOfThought
  end
end

defmodule Jido.Test.AI.LargeOutputAgent do
  @moduledoc false
  use Jido.AI.Agent,
    name: "jido_ai_large_output_agent",
    description: "Test bounded tool result projection",
    id: "jido.ai/agents/large-output",
    vsn: 1

  ai do
    reasoning Jido.AI.Reasoning.ReAct

    tools do
      action Jido.Test.AI.Tools.LargeOutput
    end
  end
end

defmodule Jido.Test.AI.ContentPartAgent do
  @moduledoc false
  use Jido.AI.Agent,
    name: "jido_ai_content_part_agent",
    description: "Test model-visible tool content parts",
    id: "jido.ai/agents/content-part",
    vsn: 1

  ai do
    reasoning Jido.AI.Reasoning.ReAct

    tools do
      action Jido.Test.AI.Tools.ImageResult
    end
  end
end
