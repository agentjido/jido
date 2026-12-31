defmodule Jido.Character.Context.Renderer do
  @moduledoc """
  Default Markdown renderer for characters.

  Produces Markdown-formatted prompts that effectively communicate
  the character's identity, personality, and behavioral guidelines to an LLM.

  This is the default implementation of `Jido.Character.Renderer`. To use a
  custom renderer, see `Jido.Character.Renderer` for configuration options.
  """

  @behaviour Jido.Character.Renderer

  alias ReqLLM.Context
  import ReqLLM.Context, only: [system: 1]

  @impl true
  @doc "Render a character to a system prompt string."
  @spec to_system_prompt(map(), keyword()) :: String.t()
  def to_system_prompt(%{} = char, _opts \\ []) do
    sections = [
      render_header(char),
      render_identity(Map.get(char, :identity)),
      render_personality(Map.get(char, :personality)),
      render_voice(Map.get(char, :voice)),
      render_memory(Map.get(char, :memory)),
      render_knowledge(Map.get(char, :knowledge, [])),
      render_instructions(Map.get(char, :instructions, []))
    ]

    sections
    |> Enum.reject(&is_nil/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n\n")
  end

  @impl true
  @doc "Render a character to a ReqLLM.Context."
  @spec to_context(map(), keyword()) :: Context.t()
  def to_context(%{} = char, opts \\ []) do
    prompt = to_system_prompt(char, opts)
    Context.new([system(prompt)])
  end

  defp render_header(char) do
    name = Map.get(char, :name, "Unnamed Character")
    desc = Map.get(char, :description)

    header = "# Character: #{name}"

    if desc && String.trim(desc) != "" do
      header <> "\n\n" <> desc
    else
      header
    end
  end

  defp section(title, items, separator \\ "\n") do
    case Enum.reject(items, &is_nil/1) do
      [] -> nil
      lines -> IO.iodata_to_binary(["## ", title, "\n\n", Enum.intersperse(lines, separator)])
    end
  end

  defp render_identity(nil), do: nil

  defp render_identity(identity) do
    fields =
      for key <- [:role, :age, :background], value = Map.get(identity, key), value do
        "- #{String.capitalize(to_string(key))}: #{value}"
      end

    section("Identity", fields ++ Enum.map(Map.get(identity, :facts, []), &"- #{&1}"))
  end

  defp render_personality(nil), do: nil

  defp render_personality(personality) do
    traits = Map.get(personality, :traits, [])
    values = Map.get(personality, :values, [])
    quirks = Map.get(personality, :quirks, [])

    section(
      "Personality",
      [
        if(traits != [], do: ["Traits: ", Enum.map_intersperse(traits, ", ", &format_trait/1)]),
        if(values != [], do: ["Values: ", Enum.intersperse(values, ", ")]),
        if(quirks != [], do: ["Quirks:\n- ", Enum.intersperse(quirks, "\n- ")])
      ],
      "\n\n"
    )
  end

  defp format_trait(trait) when is_binary(trait), do: trait

  defp format_trait(%{name: name, intensity: intensity}) do
    level =
      cond do
        intensity >= 0.8 -> "high"
        intensity >= 0.5 -> "moderate"
        true -> "low"
      end

    "#{name} (#{level})"
  end

  defp format_trait(%{"name" => name, "intensity" => intensity}) do
    format_trait(%{name: name, intensity: intensity})
  end

  defp render_voice(nil), do: nil

  defp render_voice(voice) do
    expressions = Map.get(voice, :expressions, [])

    section("Voice", [
      if(tone = Map.get(voice, :tone), do: "Tone: #{String.capitalize(to_string(tone))}"),
      if(style = Map.get(voice, :style), do: "Style: #{style}"),
      if(vocab = Map.get(voice, :vocabulary), do: "Vocabulary: #{String.capitalize(to_string(vocab))}"),
      if(expressions != [], do: ["Expressions: ", Enum.intersperse(expressions, ", ")])
    ])
  end

  defp render_memory(%{entries: entries}) when is_list(entries) do
    lines =
      entries
      |> Stream.filter(&(Map.get(&1, :importance, 0.5) >= 0.5))
      |> Enum.take(10)
      |> Enum.map(&"- #{field(&1, :content)}")

    section("Recent Memories", lines)
  end

  defp render_memory(_), do: nil

  defp render_knowledge(knowledge) do
    lines =
      Enum.map(knowledge, fn item ->
        content = field(item, :content)
        if category = field(item, :category), do: "- #{content} (#{category})", else: "- #{content}"
      end)

    section("Knowledge", lines)
  end

  defp field(item, key), do: Map.get(item, key) || Map.get(item, Atom.to_string(key))

  defp render_instructions(items), do: section("Instructions", Enum.map(items, &"- #{&1}"))
end
