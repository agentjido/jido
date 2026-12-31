defmodule Jido.Character.Ontology.RendererTest do
  use Covenant.Case, component: "jido.plugin.character", async: true
  @moduletag obligation: "jido.plugin.character.I3"

  alias Jido.Character.Ontology.Renderer

  @default_ns "http://jido.ai/character#"

  describe "to_owl/1" do
    test "generates OWL/RDF-XML with every class and property" do
      owl = Renderer.to_owl()

      expected =
        [
          ~s(<?xml version="1.0" encoding="UTF-8"?>),
          "<rdf:RDF",
          "<owl:Ontology",
          "</rdf:RDF>",
          "<owl:ObjectProperty",
          "<owl:DatatypeProperty"
        ] ++
          for(
            name <-
              ~w(Character Identity Personality Trait Voice Memory MemoryEntry KnowledgeItem) ++
                ~w(hasIdentity hasPersonality name intensity),
            do: ~s(rdf:about="#{@default_ns}#{name}")
          )

      for fragment <- expected, do: assert(owl =~ fragment)
    end

    test "respects custom namespace" do
      custom_ns = "http://example.com/my-ontology#"
      owl = Renderer.to_owl(namespace: custom_ns)

      assert owl =~ ~s(xmlns="#{custom_ns}")
      assert owl =~ ~s(rdf:about="#{custom_ns}Character")
    end
  end

  describe "to_rdf/2" do
    setup do
      {:ok, char} =
        Jido.Character.new(%{
          name: "Alex",
          description: "A test character",
          identity: %{
            age: 30,
            role: "Researcher",
            background: "Academic background",
            facts: ["Has PhD", "Likes coffee"]
          },
          personality: %{
            traits: ["curious", %{name: "patient", intensity: 0.8}],
            values: ["honesty"],
            quirks: ["Uses analogies"]
          },
          voice: %{
            tone: :warm,
            style: "Conversational",
            expressions: ["Great question!"]
          },
          memory: %{
            capacity: 50,
            entries: [
              %{content: "User prefers Elixir", importance: 0.9, decay_rate: 0.05}
            ]
          },
          knowledge: [
            %{content: "Expert in Elixir", category: "skills", importance: 0.95}
          ]
        })

      %{char: char}
    end

    test "generates N-Triples for every section by default", %{char: char} do
      rdf = Renderer.to_rdf(char)

      assert rdf =~ "<http://www.w3.org/1999/02/22-rdf-syntax-ns#type> <#{@default_ns}Character>"

      for term <-
            ~w(hasIdentity Identity hasPersonality Personality hasTrait Trait hasVoice Voice) ++
              ~w(hasMemory Memory hasEntry MemoryEntry hasKnowledge KnowledgeItem) do
        assert rdf =~ "<#{@default_ns}#{term}>"
      end

      for literal <- [
            "Alex",
            "Researcher",
            "Has PhD",
            "curious",
            "patient",
            "warm",
            "User prefers Elixir",
            "Expert in Elixir"
          ] do
        assert rdf =~ ~s("#{literal}")
      end

      assert rdf =~ "0.8"
    end

    test "generates Turtle format when requested", %{char: char} do
      rdf = Renderer.to_rdf(char, format: :turtle)

      for fragment <- ["@prefix :", "@prefix rdf:", "rdf:type", ":Character"], do: assert(rdf =~ fragment)
    end

    test "handles minimal character" do
      {:ok, minimal} = Jido.Character.new(%{name: "Min"})
      rdf = Renderer.to_rdf(minimal)

      assert rdf =~ ~s("Min")
      assert rdf =~ "#{@default_ns}Character"
    end
  end

  describe "to_jsonld/2" do
    test "renders context, id, type and nested sections" do
      {:ok, char} =
        Jido.Character.new(%{
          name: "Alex",
          identity: %{role: "Researcher"},
          personality: %{traits: ["curious", %{name: "patient", intensity: 0.8}]},
          knowledge: [%{content: "Expert in Elixir", category: "skills"}]
        })

      jsonld = Renderer.to_jsonld(char)

      assert jsonld["@context"]["@vocab"] == @default_ns
      assert jsonld["@id"] =~ "character/"
      assert jsonld["@type"] == "Character"
      assert jsonld["name"] == "Alex"
      assert %{"@type" => "Identity", "role" => "Researcher"} = jsonld["identity"]

      assert %{
               "@type" => "Personality",
               "traits" => [%{"name" => "curious"}, %{"name" => "patient", "intensity" => 0.8}]
             } =
               jsonld["personality"]

      assert [%{"@type" => "KnowledgeItem", "content" => "Expert in Elixir", "category" => "skills"}] =
               jsonld["knowledge"]

      custom_ns = "http://example.com/my-ontology#"
      custom = Renderer.to_jsonld(char, namespace: custom_ns)
      assert custom["@context"]["@vocab"] == custom_ns
      assert String.starts_with?(custom["@id"], custom_ns)
    end
  end

  describe "literal encoding" do
    setup do
      {:ok, char} =
        Jido.Character.new(%{
          id: "lit",
          name: ~s(Say "hi"\nthen \\ leave),
          memory: %{
            capacity: 50,
            entries: [
              %{
                content: "Met the user",
                importance: 0.75,
                timestamp: ~U[2026-01-02 03:04:05Z]
              }
            ]
          }
        })

      %{char: char, uri: "#{@default_ns}character/lit"}
    end

    test "N-Triples escapes strings and types numbers", %{char: char, uri: uri} do
      lines = char |> Renderer.to_rdf() |> String.split("\n")

      assert ~s(<#{uri}> <#{@default_ns}name> "Say \\"hi\\"\\nthen \\\\ leave" .) in lines

      assert ~s(<#{uri}/memory> <#{@default_ns}capacity> "50"^^<http://www.w3.org/2001/XMLSchema#integer> .) in lines

      assert ~s(<#{uri}/memory/entry/0> <#{@default_ns}importance> "0.75"^^<http://www.w3.org/2001/XMLSchema#float> .) in lines

      assert ~s(<#{uri}/memory/entry/0> <#{@default_ns}timestamp> "2026-01-02T03:04:05Z" .) in lines
    end

    test "Turtle writes bare numbers and escaped strings", %{char: char} do
      turtle = Renderer.to_rdf(char, format: :turtle)

      assert turtle =~ ~s(:name "Say \\"hi\\"\\nthen \\\\ leave")
      assert turtle =~ ~r/:capacity 50( ;| \.)/
      assert turtle =~ ~r/:importance 0\.75( ;| \.)/
      assert turtle =~ ~s(:timestamp "2026-01-02T03:04:05Z")
    end
  end

  describe "IRIs in RDF exports" do
    test "keeps the standalone Turtle, N-Triples, JSON-LD and OWL output" do
      {:ok, char} =
        Jido.Character.new(%{
          id: "ada lovelace/1",
          name: "Ada",
          identity: %{role: "Mentor"},
          personality: %{traits: ["curious"]},
          memory: %{entries: [%{content: "Met Sam"}]},
          knowledge: [%{content: "Elixir"}]
        })

      # Captured from jido_character 051ecef and parsed with RDF.ex.
      fixture = fn name -> File.read!(Path.join([__DIR__, "fixtures", name])) end
      assert Renderer.to_rdf(char, format: :turtle) == fixture.("ada.ttl")
      assert Renderer.to_rdf(char) == fixture.("ada.nt")
      assert Renderer.to_jsonld(char) == Jason.decode!(fixture.("ada.jsonld"))
      assert Renderer.to_owl() == fixture.("character.owl")
    end
  end

  describe "to_jsonld/2 with every section" do
    test "renders identity, personality, voice, memory and knowledge" do
      {:ok, char} =
        Jido.Character.new(%{
          id: "full",
          description: "Complete",
          identity: %{age: 30, facts: ["Has PhD"]},
          personality: %{values: ["honesty"], quirks: ["Uses analogies"]},
          voice: %{tone: :warm, style: "Direct", vocabulary: :technical, expressions: ["Hmm"]},
          memory: %{
            capacity: 5,
            entries: [
              %{
                content: "Saw it",
                importance: 0.9,
                decay_rate: 0.2,
                category: "events",
                timestamp: ~U[2026-01-02 03:04:05Z]
              },
              %{content: "No time"}
            ]
          },
          knowledge: [%{content: "Elixir", importance: 0.7}]
        })

      jsonld = Renderer.to_jsonld(char)

      assert jsonld["description"] == "Complete"
      assert jsonld["identity"] == %{"@type" => "Identity", "age" => 30, "facts" => ["Has PhD"]}

      assert jsonld["personality"] == %{
               "@type" => "Personality",
               "values" => ["honesty"],
               "quirks" => ["Uses analogies"]
             }

      assert jsonld["voice"] == %{
               "@type" => "Voice",
               "tone" => "warm",
               "style" => "Direct",
               "vocabulary" => "technical",
               "expressions" => ["Hmm"]
             }

      assert jsonld["memory"] == %{
               "@type" => "Memory",
               "capacity" => 5,
               "entries" => [
                 %{
                   "@type" => "MemoryEntry",
                   "content" => "Saw it",
                   "importance" => 0.9,
                   "decayRate" => 0.2,
                   "category" => "events",
                   "timestamp" => "2026-01-02T03:04:05Z"
                 },
                 %{"@type" => "MemoryEntry", "content" => "No time", "importance" => 0.5, "decayRate" => 0.1}
               ]
             }

      assert jsonld["knowledge"] == [%{"@type" => "KnowledgeItem", "content" => "Elixir", "importance" => 0.7}]
    end

    test "omits sections the character does not have" do
      {:ok, char} = Jido.Character.new(%{id: "bare", name: "Bare"})

      jsonld = Renderer.to_jsonld(char)

      for key <- ~w(identity personality voice memory knowledge description) do
        refute Map.has_key?(jsonld, key), "unexpected #{key}"
      end
    end
  end

  test "classes/0, object_properties/0 and datatype_properties/0 describe the ontology" do
    assert Enum.sort(Enum.map(Renderer.classes(), &elem(&1, 0))) ==
             Enum.sort([:Character, :Identity, :Personality, :Trait, :Voice, :Memory, :MemoryEntry, :KnowledgeItem])

    props = Renderer.object_properties()
    assert length(props) >= 5
    assert {:hasIdentity, :Character, :Identity, "Links character to identity"} in props

    datatype = Renderer.datatype_properties()
    assert {:name, :Character, :string, "Character's name"} in datatype
    assert {:intensity, :Trait, :float, "Trait intensity (0.0-1.0)"} in datatype
  end
end
