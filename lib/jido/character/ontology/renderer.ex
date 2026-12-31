defmodule Jido.Character.Ontology.Renderer do
  @moduledoc """
  Renders character schemas and data to semantic web formats.

  Supports exporting:
  - **OWL/RDF-XML** - Schema (TBox) as OWL ontology
  - **RDF Triples** - Data (ABox) as N-Triples or Turtle
  - **JSON-LD** - Combined schema context + data for APIs

  ## Namespace

  The default namespace is `http://jido.ai/character#`. Override with the `:namespace` option.

  ## Examples

      # Export schema as OWL
      Jido.Character.Ontology.Renderer.to_owl()

      # Export character as RDF triples
      {:ok, char} = Jido.Character.new(%{name: "Alex"})
      Jido.Character.Ontology.Renderer.to_rdf(char)

      # Export as JSON-LD
      Jido.Character.Ontology.Renderer.to_jsonld(char)
  """

  @default_namespace "http://jido.ai/character#"
  @rdf_ns "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
  @rdfs_ns "http://www.w3.org/2000/01/rdf-schema#"
  @owl_ns "http://www.w3.org/2002/07/owl#"
  @xsd_ns "http://www.w3.org/2001/XMLSchema#"

  @classes [
    {:Character, "A character entity with identity, personality, voice, and memory"},
    {:Identity, "Who the character is - age, background, role, facts"},
    {:Personality, "How the character behaves - traits, values, quirks"},
    {:Trait, "A personality trait with optional intensity"},
    {:Voice, "How the character communicates - tone, style, vocabulary"},
    {:Memory, "Container for character memories with capacity limit"},
    {:MemoryEntry, "Individual memory item with decay properties"},
    {:KnowledgeItem, "Permanent fact the character knows"}
  ]

  @object_properties [
    {:hasIdentity, :Character, :Identity, "Links character to identity"},
    {:hasPersonality, :Character, :Personality, "Links character to personality"},
    {:hasVoice, :Character, :Voice, "Links character to voice"},
    {:hasMemory, :Character, :Memory, "Links character to memory"},
    {:hasKnowledge, :Character, :KnowledgeItem, "Links character to knowledge items"},
    {:hasTrait, :Personality, :Trait, "Links personality to traits"},
    {:hasEntry, :Memory, :MemoryEntry, "Links memory to entries"}
  ]

  @datatype_properties [
    {:name, :Character, :string, "Character's name"},
    {:description, :Character, :string, "Character description"},
    {:age, :Identity, :string, "Age (integer or descriptive string)"},
    {:role, :Identity, :string, "Character's role"},
    {:background, :Identity, :string, "Character's background"},
    {:fact, :Identity, :string, "A fact about the character"},
    {:traitName, :Trait, :string, "Name of the trait"},
    {:intensity, :Trait, :float, "Trait intensity (0.0-1.0)"},
    {:value, :Personality, :string, "A value the character holds"},
    {:quirk, :Personality, :string, "A quirk or idiosyncrasy"},
    {:tone, :Voice, :string, "Communication tone"},
    {:style, :Voice, :string, "Communication style"},
    {:vocabulary, :Voice, :string, "Vocabulary level"},
    {:expression, :Voice, :string, "Common expression"},
    {:content, :MemoryEntry, :string, "Memory content"},
    {:importance, :MemoryEntry, :float, "Memory importance (0.0-1.0)"},
    {:decayRate, :MemoryEntry, :float, "Memory decay rate (0.0-1.0)"},
    {:category, :MemoryEntry, :string, "Memory category"},
    {:timestamp, :MemoryEntry, :dateTime, "When memory was created"},
    {:capacity, :Memory, :integer, "Maximum memory entries"},
    {:knowledgeContent, :KnowledgeItem, :string, "Knowledge content"},
    {:knowledgeCategory, :KnowledgeItem, :string, "Knowledge category"},
    {:knowledgeImportance, :KnowledgeItem, :float, "Knowledge importance"}
  ]

  @doc """
  Exports the character ontology schema as OWL/RDF-XML.

  ## Options

  - `:namespace` - Base namespace URI (default: `#{@default_namespace}`)

  ## Examples

      iex> owl = Jido.Character.Ontology.Renderer.to_owl()
      iex> String.contains?(owl, "owl:Class")
      true
  """
  @spec to_owl(keyword()) :: String.t()
  def to_owl(opts \\ []) do
    ns = Keyword.get(opts, :namespace, @default_namespace)

    """
    <?xml version="1.0" encoding="UTF-8"?>
    <rdf:RDF
      xmlns="#{ns}"
      xmlns:rdf="#{@rdf_ns}"
      xmlns:rdfs="#{@rdfs_ns}"
      xmlns:owl="#{@owl_ns}"
      xmlns:xsd="#{@xsd_ns}"
      xml:base="#{ns}">

      <owl:Ontology rdf:about="">
        <rdfs:label>Jido Character Ontology</rdfs:label>
        <rdfs:comment>Ontology for AI character definitions including identity, personality, voice, and memory.</rdfs:comment>
      </owl:Ontology>

    #{render_owl_classes(ns)}
    #{render_properties(@object_properties, "ObjectProperty", ns)}
    #{render_properties(@datatype_properties, "DatatypeProperty", ns)}
    </rdf:RDF>
    """
  end

  @doc """
  Exports a character as RDF triples.

  ## Options

  - `:namespace` - Base namespace URI (default: `#{@default_namespace}`)
  - `:format` - Output format: `:ntriples` (default) or `:turtle`

  ## Examples

      iex> {:ok, char} = Jido.Character.new(%{name: "Alex"})
      iex> triples = Jido.Character.Ontology.Renderer.to_rdf(char)
      iex> String.contains?(triples, "rdf:type")
      true
  """
  @spec to_rdf(map(), keyword()) :: String.t()
  def to_rdf(%{} = character, opts \\ []) do
    ns = Keyword.get(opts, :namespace, @default_namespace)
    format = Keyword.get(opts, :format, :ntriples)

    triples = character_to_triples(character, ns)

    case format do
      :turtle -> render_turtle(triples, ns)
      :ntriples -> render_ntriples(triples)
    end
  end

  @doc """
  Exports a character as JSON-LD with embedded context.

  ## Options

  - `:namespace` - Base namespace URI (default: `#{@default_namespace}`)

  ## Examples

      iex> {:ok, char} = Jido.Character.new(%{name: "Alex"})
      iex> jsonld = Jido.Character.Ontology.Renderer.to_jsonld(char)
      iex> is_map(jsonld)
      true
  """
  @spec to_jsonld(map(), keyword()) :: map()
  def to_jsonld(%{} = character, opts \\ []) do
    ns = Keyword.get(opts, :namespace, @default_namespace)

    context = %{
      "@vocab" => ns,
      "xsd" => @xsd_ns,
      "name" => %{"@type" => "xsd:string"},
      "description" => %{"@type" => "xsd:string"},
      "age" => %{"@type" => "xsd:string"},
      "intensity" => %{"@type" => "xsd:float"},
      "importance" => %{"@type" => "xsd:float"},
      "decayRate" => %{"@type" => "xsd:float"},
      "capacity" => %{"@type" => "xsd:integer"},
      "timestamp" => %{"@type" => "xsd:dateTime"}
    }

    data = character_to_jsonld_data(character, ns)

    Map.put(data, "@context", context)
  end

  @doc """
  Returns the list of ontology classes.
  """
  @spec classes() :: [{atom(), String.t()}]
  def classes, do: @classes

  @doc """
  Returns the list of object properties.
  """
  @spec object_properties() :: [{atom(), atom(), atom(), String.t()}]
  def object_properties, do: @object_properties

  @doc """
  Returns the list of datatype properties.
  """
  @spec datatype_properties() :: [{atom(), atom(), atom(), String.t()}]
  def datatype_properties, do: @datatype_properties

  defp render_owl_classes(ns) do
    Enum.map_join(@classes, "\n", fn {name, comment} ->
      """
        <owl:Class rdf:about="#{ns}#{name}">
          <rdfs:label>#{name}</rdfs:label>
          <rdfs:comment>#{comment}</rdfs:comment>
        </owl:Class>
      """
    end)
  end

  defp render_properties(properties, kind, ns) do
    Enum.map_join(properties, "\n", fn {name, domain, range, comment} ->
      range_ns = if kind == "DatatypeProperty", do: @xsd_ns, else: ns

      """
        <owl:#{kind} rdf:about="#{ns}#{name}">
          <rdfs:label>#{name}</rdfs:label>
          <rdfs:comment>#{comment}</rdfs:comment>
          <rdfs:domain rdf:resource="#{ns}#{domain}"/>
          <rdfs:range rdf:resource="#{range_ns}#{range}"/>
        </owl:#{kind}>
      """
    end)
  end

  # Percent-encodes the id so any string makes a valid IRI in every format.
  defp character_uri(char, ns) do
    "#{ns}character/#{URI.encode(Map.get(char, :id, "unnamed"), &URI.char_unreserved?/1)}"
  end

  defp character_to_triples(char, ns) do
    char_uri = character_uri(char, ns)

    triples = [
      {char_uri, "#{@rdf_ns}type", "#{ns}Character"}
    ]

    triples = add_literal_triple(triples, char_uri, "#{ns}name", Map.get(char, :name))
    triples = add_literal_triple(triples, char_uri, "#{ns}description", Map.get(char, :description))

    triples = add_identity_triples(triples, char_uri, Map.get(char, :identity), ns)
    triples = add_personality_triples(triples, char_uri, Map.get(char, :personality), ns)
    triples = add_voice_triples(triples, char_uri, Map.get(char, :voice), ns)
    triples = add_memory_triples(triples, char_uri, Map.get(char, :memory), ns)
    add_knowledge_triples(triples, char_uri, Map.get(char, :knowledge, []), ns)
  end

  defp add_identity_triples(triples, _char_uri, nil, _ns), do: triples

  defp add_identity_triples(triples, char_uri, identity, ns) do
    identity_uri = "#{char_uri}/identity"

    triples = [
      {identity_uri, "#{@rdf_ns}type", "#{ns}Identity"},
      {char_uri, "#{ns}hasIdentity", identity_uri}
      | triples
    ]

    triples = add_literal_triple(triples, identity_uri, "#{ns}age", Map.get(identity, :age))
    triples = add_literal_triple(triples, identity_uri, "#{ns}role", Map.get(identity, :role))
    triples = add_literal_triple(triples, identity_uri, "#{ns}background", Map.get(identity, :background))

    facts = Map.get(identity, :facts, [])

    Enum.reduce(facts, triples, fn fact, acc ->
      add_literal_triple(acc, identity_uri, "#{ns}fact", fact)
    end)
  end

  defp add_personality_triples(triples, _char_uri, nil, _ns), do: triples

  defp add_personality_triples(triples, char_uri, personality, ns) do
    personality_uri = "#{char_uri}/personality"

    triples = [
      {personality_uri, "#{@rdf_ns}type", "#{ns}Personality"},
      {char_uri, "#{ns}hasPersonality", personality_uri}
      | triples
    ]

    traits = Map.get(personality, :traits, [])

    triples =
      traits
      |> Stream.with_index()
      |> Enum.reduce(triples, fn {trait, idx}, acc ->
        add_trait_triples(acc, personality_uri, trait, idx, ns)
      end)

    values = Map.get(personality, :values, [])

    triples =
      Enum.reduce(values, triples, fn value, acc ->
        add_literal_triple(acc, personality_uri, "#{ns}value", value)
      end)

    quirks = Map.get(personality, :quirks, [])

    Enum.reduce(quirks, triples, fn quirk, acc ->
      add_literal_triple(acc, personality_uri, "#{ns}quirk", quirk)
    end)
  end

  defp add_trait_triples(triples, personality_uri, trait, idx, ns) when is_binary(trait) do
    trait_uri = "#{personality_uri}/trait/#{idx}"

    [
      {trait_uri, "#{@rdf_ns}type", "#{ns}Trait"},
      {personality_uri, "#{ns}hasTrait", trait_uri},
      {trait_uri, "#{ns}traitName", {:literal, trait}}
      | triples
    ]
  end

  defp add_trait_triples(triples, personality_uri, trait, idx, ns) when is_map(trait) do
    trait_uri = "#{personality_uri}/trait/#{idx}"
    name = Map.get(trait, :name)
    intensity = Map.get(trait, :intensity)

    triples = [
      {trait_uri, "#{@rdf_ns}type", "#{ns}Trait"},
      {personality_uri, "#{ns}hasTrait", trait_uri}
      | triples
    ]

    triples = add_literal_triple(triples, trait_uri, "#{ns}traitName", name)
    add_literal_triple(triples, trait_uri, "#{ns}intensity", intensity)
  end

  defp add_voice_triples(triples, _char_uri, nil, _ns), do: triples

  defp add_voice_triples(triples, char_uri, voice, ns) do
    voice_uri = "#{char_uri}/voice"

    triples = [
      {voice_uri, "#{@rdf_ns}type", "#{ns}Voice"},
      {char_uri, "#{ns}hasVoice", voice_uri}
      | triples
    ]

    tone = Map.get(voice, :tone)
    triples = add_literal_triple(triples, voice_uri, "#{ns}tone", tone && to_string(tone))
    triples = add_literal_triple(triples, voice_uri, "#{ns}style", Map.get(voice, :style))

    vocabulary = Map.get(voice, :vocabulary)
    triples = add_literal_triple(triples, voice_uri, "#{ns}vocabulary", vocabulary && to_string(vocabulary))

    expressions = Map.get(voice, :expressions, [])

    Enum.reduce(expressions, triples, fn expr, acc ->
      add_literal_triple(acc, voice_uri, "#{ns}expression", expr)
    end)
  end

  defp add_memory_triples(triples, _char_uri, nil, _ns), do: triples

  defp add_memory_triples(triples, char_uri, memory, ns) do
    memory_uri = "#{char_uri}/memory"

    triples = [
      {memory_uri, "#{@rdf_ns}type", "#{ns}Memory"},
      {char_uri, "#{ns}hasMemory", memory_uri}
      | triples
    ]

    triples = add_literal_triple(triples, memory_uri, "#{ns}capacity", Map.get(memory, :capacity))

    entries = Map.get(memory, :entries, [])

    entries
    |> Stream.with_index()
    |> Enum.reduce(triples, fn {entry, idx}, acc ->
      add_memory_entry_triples(acc, memory_uri, entry, idx, ns)
    end)
  end

  defp add_memory_entry_triples(triples, memory_uri, entry, idx, ns) do
    entry_uri = "#{memory_uri}/entry/#{idx}"

    triples = [
      {entry_uri, "#{@rdf_ns}type", "#{ns}MemoryEntry"},
      {memory_uri, "#{ns}hasEntry", entry_uri}
      | triples
    ]

    triples = add_literal_triple(triples, entry_uri, "#{ns}content", Map.get(entry, :content))
    triples = add_literal_triple(triples, entry_uri, "#{ns}importance", Map.get(entry, :importance))
    triples = add_literal_triple(triples, entry_uri, "#{ns}decayRate", Map.get(entry, :decay_rate))
    triples = add_literal_triple(triples, entry_uri, "#{ns}category", Map.get(entry, :category))

    timestamp = Map.get(entry, :timestamp)

    if timestamp do
      add_literal_triple(triples, entry_uri, "#{ns}timestamp", DateTime.to_iso8601(timestamp))
    else
      triples
    end
  end

  defp add_knowledge_triples(triples, _char_uri, [], _ns), do: triples

  defp add_knowledge_triples(triples, char_uri, knowledge, ns) do
    knowledge
    |> Stream.with_index()
    |> Enum.reduce(triples, fn {item, idx}, acc ->
      item_uri = "#{char_uri}/knowledge/#{idx}"

      acc = [
        {item_uri, "#{@rdf_ns}type", "#{ns}KnowledgeItem"},
        {char_uri, "#{ns}hasKnowledge", item_uri}
        | acc
      ]

      acc = add_literal_triple(acc, item_uri, "#{ns}knowledgeContent", Map.get(item, :content))
      acc = add_literal_triple(acc, item_uri, "#{ns}knowledgeCategory", Map.get(item, :category))
      add_literal_triple(acc, item_uri, "#{ns}knowledgeImportance", Map.get(item, :importance))
    end)
  end

  defp add_literal_triple(triples, _subject, _predicate, nil), do: triples

  defp add_literal_triple(triples, subject, predicate, value) do
    [{subject, predicate, {:literal, value}} | triples]
  end

  defp render_ntriples(triples) do
    triples
    |> Enum.reverse()
    |> Enum.map_join("\n", &format_ntriple/1)
  end

  defp format_ntriple({subject, predicate, {:literal, value}}) do
    escaped = escape_literal(value)
    "<#{subject}> <#{predicate}> #{format_literal(escaped)} ."
  end

  defp format_ntriple({subject, predicate, object}) do
    "<#{subject}> <#{predicate}> <#{object}> ."
  end

  defp format_literal(value) when is_binary(value), do: "\"#{value}\""
  defp format_literal(value) when is_integer(value), do: "\"#{value}\"^^<#{@xsd_ns}integer>"
  defp format_literal(value) when is_float(value), do: "\"#{value}\"^^<#{@xsd_ns}float>"
  defp format_literal(value) when is_boolean(value), do: "\"#{value}\"^^<#{@xsd_ns}boolean>"
  defp format_literal(value), do: "\"#{value}\""

  defp escape_literal(value) when is_binary(value) do
    value
    |> String.replace("\\", "\\\\")
    |> String.replace("\"", "\\\"")
    |> String.replace("\n", "\\n")
    |> String.replace("\r", "\\r")
  end

  defp escape_literal(value), do: value

  defp render_turtle(triples, ns) do
    prefixes = """
    @prefix : <#{ns}> .
    @prefix rdf: <#{@rdf_ns}> .
    @prefix rdfs: <#{@rdfs_ns}> .
    @prefix xsd: <#{@xsd_ns}> .

    """

    grouped =
      triples
      |> Enum.reverse()
      |> Enum.group_by(fn {subject, _, _} -> subject end)

    body =
      Enum.map_join(grouped, "\n\n", fn {subject, subject_triples} ->
        predicates =
          Enum.map_join(subject_triples, " ;\n", fn {_, predicate, object} ->
            pred = shorten_uri(predicate, ns)
            obj = format_turtle_object(object, ns)
            "  #{pred} #{obj}"
          end)

        "<#{subject}>\n#{predicates} ."
      end)

    prefixes <> body
  end

  # Writes a prefixed name only when the local part is a valid Turtle local
  # name, such as `Character`. Resource paths like `character/ada/identity`
  # contain `/`, which a local name cannot, so they stay full IRIs.
  defp shorten_uri(uri, ns) do
    Enum.find_value([{"", ns}, {"rdf", @rdf_ns}, {"rdfs", @rdfs_ns}, {"xsd", @xsd_ns}], "<#{uri}>", fn
      {prefix, base} ->
        local = String.replace_prefix(uri, base, "")
        if String.starts_with?(uri, base) and local =~ ~r/^[A-Za-z_][A-Za-z0-9_-]*$/, do: "#{prefix}:#{local}"
    end)
  end

  defp format_turtle_object({:literal, value}, _ns) when is_binary(value) do
    "\"#{escape_literal(value)}\""
  end

  defp format_turtle_object({:literal, value}, _ns) when is_integer(value) do
    "#{value}"
  end

  defp format_turtle_object({:literal, value}, _ns) when is_float(value) do
    "#{value}"
  end

  defp format_turtle_object({:literal, value}, _ns) do
    "\"#{value}\""
  end

  defp format_turtle_object(uri, ns), do: shorten_uri(uri, ns)

  defp character_to_jsonld_data(char, ns) do
    data = %{
      "@id" => character_uri(char, ns),
      "@type" => "Character"
    }

    data = put_if_present(data, "name", Map.get(char, :name))
    data = put_if_present(data, "description", Map.get(char, :description))

    data = add_identity_jsonld(data, Map.get(char, :identity))
    data = add_personality_jsonld(data, Map.get(char, :personality))
    data = add_voice_jsonld(data, Map.get(char, :voice))
    data = add_memory_jsonld(data, Map.get(char, :memory))
    add_knowledge_jsonld(data, Map.get(char, :knowledge, []))
  end

  defp add_identity_jsonld(data, nil), do: data

  defp add_identity_jsonld(data, identity) do
    identity_data = %{"@type" => "Identity"}
    identity_data = put_if_present(identity_data, "age", Map.get(identity, :age))
    identity_data = put_if_present(identity_data, "role", Map.get(identity, :role))
    identity_data = put_if_present(identity_data, "background", Map.get(identity, :background))

    facts = Map.get(identity, :facts, [])
    identity_data = if facts != [], do: Map.put(identity_data, "facts", facts), else: identity_data

    Map.put(data, "identity", identity_data)
  end

  defp add_personality_jsonld(data, nil), do: data

  defp add_personality_jsonld(data, personality) do
    personality_data = %{"@type" => "Personality"}

    traits = Map.get(personality, :traits, [])

    trait_data =
      Enum.map(traits, fn
        trait when is_binary(trait) ->
          %{"@type" => "Trait", "name" => trait}

        trait when is_map(trait) ->
          %{
            "@type" => "Trait",
            "name" => Map.get(trait, :name),
            "intensity" => Map.get(trait, :intensity)
          }
      end)

    personality_data = if trait_data != [], do: Map.put(personality_data, "traits", trait_data), else: personality_data

    values = Map.get(personality, :values, [])
    personality_data = if values != [], do: Map.put(personality_data, "values", values), else: personality_data

    quirks = Map.get(personality, :quirks, [])
    personality_data = if quirks != [], do: Map.put(personality_data, "quirks", quirks), else: personality_data

    Map.put(data, "personality", personality_data)
  end

  defp add_voice_jsonld(data, nil), do: data

  defp add_voice_jsonld(data, voice) do
    voice_data = %{"@type" => "Voice"}
    tone = Map.get(voice, :tone)
    voice_data = put_if_present(voice_data, "tone", tone && to_string(tone))
    voice_data = put_if_present(voice_data, "style", Map.get(voice, :style))
    vocabulary = Map.get(voice, :vocabulary)
    voice_data = put_if_present(voice_data, "vocabulary", vocabulary && to_string(vocabulary))

    expressions = Map.get(voice, :expressions, [])
    voice_data = if expressions != [], do: Map.put(voice_data, "expressions", expressions), else: voice_data

    Map.put(data, "voice", voice_data)
  end

  defp add_memory_jsonld(data, nil), do: data

  defp add_memory_jsonld(data, memory) do
    memory_data = %{"@type" => "Memory"}
    memory_data = put_if_present(memory_data, "capacity", Map.get(memory, :capacity))

    entries = Map.get(memory, :entries, [])

    entry_data =
      Enum.map(entries, fn entry ->
        entry_map = %{"@type" => "MemoryEntry"}
        entry_map = put_if_present(entry_map, "content", Map.get(entry, :content))
        entry_map = put_if_present(entry_map, "importance", Map.get(entry, :importance))
        entry_map = put_if_present(entry_map, "decayRate", Map.get(entry, :decay_rate))
        entry_map = put_if_present(entry_map, "category", Map.get(entry, :category))

        timestamp = Map.get(entry, :timestamp)

        if timestamp do
          Map.put(entry_map, "timestamp", DateTime.to_iso8601(timestamp))
        else
          entry_map
        end
      end)

    memory_data = if entry_data != [], do: Map.put(memory_data, "entries", entry_data), else: memory_data

    Map.put(data, "memory", memory_data)
  end

  defp add_knowledge_jsonld(data, []), do: data

  defp add_knowledge_jsonld(data, knowledge) do
    knowledge_data =
      Enum.map(knowledge, fn item ->
        item_map = %{"@type" => "KnowledgeItem"}
        item_map = put_if_present(item_map, "content", Map.get(item, :content))
        item_map = put_if_present(item_map, "category", Map.get(item, :category))
        put_if_present(item_map, "importance", Map.get(item, :importance))
      end)

    Map.put(data, "knowledge", knowledge_data)
  end

  defp put_if_present(map, _key, nil), do: map
  defp put_if_present(map, key, value), do: Map.put(map, key, value)
end
