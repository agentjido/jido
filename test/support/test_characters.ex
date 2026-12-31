defmodule Jido.Character.Test.Adapter do
  @moduledoc false
  @behaviour Jido.Character.Persistence.Adapter

  @impl true
  def save(_defn, char), do: {:ok, char}

  @impl true
  def get(_defn, _id), do: {:error, :not_found}

  @impl true
  def delete(_defn, _id), do: :ok
end

defmodule Jido.Character.Test.SimpleCharacter do
  @moduledoc false
  use Jido.Character,
    defaults: %{
      name: "Simple",
      personality: %{values: ["helpfulness"]}
    }
end

defmodule Jido.Character.Test.ConfiguredCharacter do
  @moduledoc false
  use Jido.Character,
    extensions: [:memory, :goals],
    defaults: %{
      name: "Configured",
      description: "A configured character"
    },
    adapter: Jido.Character.Test.Adapter,
    adapter_opts: [table: :test_chars]
end

defmodule Jido.Character.Test.Renderer do
  @moduledoc false
  @behaviour Jido.Character.Renderer

  @impl true
  def to_system_prompt(char, opts) do
    prefix = Keyword.get(opts, :prefix, "Custom")
    "#{prefix}: #{char.name}"
  end

  @impl true
  def to_context(char, opts) do
    prompt = to_system_prompt(char, opts)
    ReqLLM.Context.new([ReqLLM.Context.system(prompt)])
  end
end

defmodule Jido.Character.Test.CustomRendererCharacter do
  @moduledoc false
  use Jido.Character,
    defaults: %{name: "CustomRendered"},
    renderer: Jido.Character.Test.Renderer,
    renderer_opts: [prefix: "Module"]
end

defmodule Jido.Character.Test.AliceAssistant do
  @moduledoc "Full-featured test character for integration tests"

  use Jido.Character,
    extensions: [:memory],
    defaults: %{
      name: "Alice",
      description: "A curious AI assistant who loves helping people learn",
      identity: %{
        role: "Research Assistant",
        age: "30s",
        background: "Former academic with expertise in emerging technologies",
        facts: [
          "Has a PhD in Computer Science",
          "Worked at three startups before this role"
        ]
      },
      personality: %{
        traits: [
          %{name: "curious", intensity: 0.9},
          %{name: "methodical", intensity: 0.7},
          "patient"
        ],
        values: ["accuracy", "clarity", "helping others learn"],
        quirks: [
          "Often uses analogies to explain complex topics",
          "Tends to ask clarifying questions before answering"
        ]
      },
      voice: %{
        tone: :warm,
        style: "Conversational but precise. Uses clear language and avoids jargon unless necessary.",
        vocabulary: :conversational
      },
      knowledge: [
        %{content: "Expert in Elixir and functional programming", category: "skills"},
        %{content: "Familiar with machine learning concepts", category: "skills"}
      ],
      instructions: [
        "Always cite sources when providing factual information",
        "Ask for clarification if a question is ambiguous",
        "Prefer concise answers but offer to elaborate if needed"
      ]
    }
end

defmodule Jido.Character.Test.AgingCharacter do
  @moduledoc false
  use Jido.Character, defaults: %{name: "Test", identity: %{age: 25}}
end

defmodule Jido.Character.Test.DeepDefaultsCharacter do
  @moduledoc false
  use Jido.Character,
    defaults: %{
      name: "Deep",
      identity: %{role: "Researcher", background: "Academic", facts: ["Has PhD"]}
    }
end

defmodule Jido.Character.Test.OverridingCharacter do
  @moduledoc false
  use Jido.Character, defaults: %{name: "Over"}, adapter: Jido.Character.Test.Adapter

  def new(attrs), do: super(Map.put(attrs, :description, "from new/1"))
  def update(char, attrs), do: super(char, Map.put(attrs, :description, "from update/2"))
  def evolve(char, opts), do: {:ok, Map.put(char, :description, "from evolve/2 #{opts[:days]}")}
  def adapter, do: Jido.Character.Persistence.Memory
  def defaults, do: %{name: "Overridden"}
end

defmodule Jido.Character.Test.ColdRenderer do
  @moduledoc false
  @behaviour Jido.Character.Renderer

  @impl true
  def to_system_prompt(_char, _opts), do: "fallback"

  @impl true
  def to_context(_char, _opts), do: ReqLLM.Context.new([ReqLLM.Context.system("custom context")])
end

defmodule Jido.Character.Test.OptsRenderer do
  @moduledoc false
  @behaviour Jido.Character.Renderer

  @impl true
  def to_system_prompt(_char, opts), do: inspect(Enum.sort(opts))
end

defmodule Jido.Character.Test.OptsCharacter do
  @moduledoc false
  use Jido.Character,
    defaults: %{name: "Opts"},
    renderer: Jido.Character.Test.OptsRenderer,
    renderer_opts: [format: :compact, depth: 1]
end
