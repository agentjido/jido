defmodule Jido.Character.PublicAPITest do
  use Plumbline.APICase, async: true

  public_api Jido.Character.DSL do
    @macro __using__: 1
    @macro character: 1
  end

  public_api Jido.Character.Plugin do
    @spec decode_authoring_data(term(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec encode_authoring_data(map(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec endpoint_kinds() :: [atom()]
    @spec endpoints(map()) :: [map()]
    @spec id() :: String.t()
    @spec lower(map(), map()) :: {:error, term()} | {:ok, map()}
    @spec profile(map()) :: nil | String.t()
    @spec verify(map(), map()) :: :ok | {:error, term()}
    @spec verify_connection(map(), map()) :: :ok | {:error, term()}
    @spec vsn() :: pos_integer()
  end

  public_api Jido.Character do
    @function add_knowledge: 2
    @function add_memory: 2
    @function add_trait: 2
    @function evolve!: 1
    @function evolve: 1
    @function new!: 0
    @function new: 0
    @function to_context: 1
    @function to_system_prompt: 1
    @spec add_expression(t(), String.t() | [String.t()]) :: {:error, errors()} | {:ok, t()}
    @spec add_fact(t(), String.t() | [String.t()]) :: {:error, errors()} | {:ok, t()}
    @spec add_instruction(t(), String.t() | [String.t()]) :: {:error, errors()} | {:ok, t()}
    @spec add_knowledge(t(), String.t() | [String.t() | map()] | map(), keyword()) ::
            {:error, errors()} | {:ok, t()}
    @spec add_memory(t(), String.t() | [String.t() | map()] | map(), keyword()) ::
            {:error, errors()} | {:ok, t()}
    @spec add_quirk(t(), String.t() | [String.t()]) :: {:error, errors()} | {:ok, t()}
    @spec add_trait(t(), String.t() | [String.t() | map()] | map(), keyword()) ::
            {:error, errors()} | {:ok, t()}
    @spec add_value(t(), String.t() | [String.t()]) :: {:error, errors()} | {:ok, t()}
    @spec evolve!(t(), keyword()) :: t()
    @spec evolve(t(), keyword()) :: {:error, errors()} | {:ok, t()}
    @spec new!(map()) :: t()
    @spec new(map()) :: {:error, errors()} | {:ok, t()}
    @spec to_context(t(), keyword()) :: ReqLLM.Context.t()
    @spec to_system_prompt(t(), keyword()) :: String.t()
    @spec update!(t(), map()) :: t()
    @spec update(t(), map()) :: {:error, errors()} | {:ok, t()}
    @spec validate(map()) :: {:error, errors()} | {:ok, t()}
    @type errors() :: [Zoi.Error.t()]
    @type t() :: %{
            :id => String.t(),
            optional(:name) => String.t() | nil,
            optional(:description) => String.t() | nil,
            optional(:identity) => Jido.Character.Schema.Identity.t() | nil,
            optional(:personality) => Jido.Character.Schema.Personality.t() | nil,
            optional(:voice) => Jido.Character.Schema.Voice.t() | nil,
            optional(:memory) => Jido.Character.Schema.Memory.t() | nil,
            optional(:knowledge) => [Jido.Character.Schema.KnowledgeItem.t()],
            optional(:instructions) => [String.t()],
            optional(:extensions) => map(),
            optional(:created_at) => DateTime.t() | nil,
            optional(:updated_at) => DateTime.t() | nil,
            optional(:version) => non_neg_integer()
          }
  end

  public_api Jido.Character.Context.Renderer do
    @function to_context: 1
    @function to_system_prompt: 1
    @spec to_context(map(), keyword()) :: ReqLLM.Context.t()
    @spec to_system_prompt(map(), keyword()) :: String.t()
  end

  public_api Jido.Character.Definition do
    @spec new!(map()) :: t()
    @spec new(map()) :: {:error, term()} | {:ok, t()}
    @spec schema() :: Zoi.schema()
    @struct adapter: :optional,
            adapter_opts: :optional,
            defaults: :optional,
            extensions: :optional,
            module: :required,
            renderer: :optional,
            renderer_opts: :optional
    @type t() :: %Jido.Character.Definition{
            adapter: atom(),
            adapter_opts: [any()],
            defaults: map(),
            extensions: [atom()],
            module: atom(),
            renderer: atom(),
            renderer_opts: [any()]
          }
  end

  public_api Jido.Character.Ontology.Renderer do
    @function to_jsonld: 1
    @function to_owl: 0
    @function to_rdf: 1
    @spec classes() :: [{atom(), String.t()}]
    @spec datatype_properties() :: [{atom(), atom(), atom(), String.t()}]
    @spec object_properties() :: [{atom(), atom(), atom(), String.t()}]
    @spec to_jsonld(map(), keyword()) :: map()
    @spec to_owl(keyword()) :: String.t()
    @spec to_rdf(map(), keyword()) :: String.t()
  end

  public_api Jido.Character.Persistence.Adapter do
    @callback delete(Jido.Character.Definition.t(), String.t()) :: :ok | {:error, term()}
    @callback get(Jido.Character.Definition.t(), String.t()) ::
                {:error, :not_found | term()} | {:ok, map()}
    @callback save(Jido.Character.Definition.t(), map()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.Character.Persistence.Memory do
    @spec clear_all() :: :ok
  end

  public_api Jido.Character.Renderer do
    @callback to_context(character(), opts()) :: ReqLLM.Context.t()
    @callback to_system_prompt(character(), opts()) :: String.t()
    @function to_context: 1
    @function to_system_prompt: 1
    @optional_callbacks to_context: 2
    @spec default_renderer() :: module()
    @spec to_context(character(), opts()) :: ReqLLM.Context.t()
    @spec to_system_prompt(character(), opts()) :: String.t()
    @type character() :: map()
    @type opts() :: keyword()
  end

  public_api Jido.Character.Schema do
    @spec character() :: Zoi.schema()
    @spec identity() :: Zoi.schema()
    @spec knowledge_item() :: Zoi.schema()
    @spec memory() :: Zoi.schema()
    @spec memory_entry() :: Zoi.schema()
    @spec personality() :: Zoi.schema()
    @spec trait() :: Zoi.schema()
    @spec trait_struct() :: Zoi.schema()
    @spec voice() :: Zoi.schema()
  end

  public_api Jido.Character.Schema.Identity do
    @function new!: 0
    @function new: 0
    @spec new!(map()) :: t()
    @spec new(map()) :: {:error, term()} | {:ok, t()}
    @spec schema() :: Zoi.schema()
    @struct age: :optional, age_days: :optional, background: :optional, facts: :optional, role: :optional
    @type t() :: %Jido.Character.Schema.Identity{
            age: binary() | integer() | nil | nil,
            age_days: number() | nil | nil,
            background: binary() | nil | nil,
            facts: [binary()],
            role: binary() | nil | nil
          }
  end

  public_api Jido.Character.Schema.KnowledgeItem do
    @spec new!(map()) :: t()
    @spec new(map()) :: {:error, term()} | {:ok, t()}
    @spec schema() :: Zoi.schema()
    @struct category: :optional, content: :required, importance: :optional
    @type t() :: %Jido.Character.Schema.KnowledgeItem{
            category: binary() | nil | nil,
            content: binary(),
            importance: float()
          }
  end

  public_api Jido.Character.Schema.Memory do
    @function new!: 0
    @function new: 0
    @spec new!(map()) :: t()
    @spec new(map()) :: {:error, term()} | {:ok, t()}
    @spec schema() :: Zoi.schema()
    @struct capacity: :optional, entries: :optional
    @type t() :: %Jido.Character.Schema.Memory{
            capacity: integer(),
            entries: [
              %Jido.Character.Schema.MemoryEntry{
                category: binary() | nil | nil,
                content: binary(),
                decay_rate: float(),
                importance: float(),
                timestamp: DateTime.t() | nil | nil
              }
            ]
          }
  end

  public_api Jido.Character.Schema.MemoryEntry do
    @spec new!(map()) :: t()
    @spec new(map()) :: {:error, term()} | {:ok, t()}
    @spec schema() :: Zoi.schema()
    @struct category: :optional,
            content: :required,
            decay_rate: :optional,
            importance: :optional,
            timestamp: :optional
    @type t() :: %Jido.Character.Schema.MemoryEntry{
            category: binary() | nil | nil,
            content: binary(),
            decay_rate: float(),
            importance: float(),
            timestamp: DateTime.t() | nil | nil
          }
  end

  public_api Jido.Character.Schema.Personality do
    @function new!: 0
    @function new: 0
    @spec new!(map()) :: t()
    @spec new(map()) :: {:error, term()} | {:ok, t()}
    @spec schema() :: Zoi.schema()
    @spec trait_schema() :: Zoi.schema()
    @struct quirks: :optional, traits: :optional, values: :optional
    @type t() :: %Jido.Character.Schema.Personality{
            quirks: [binary()],
            traits: [%Jido.Character.Schema.Trait{intensity: float(), name: binary()} | binary()],
            values: [binary()]
          }
    @type trait() :: Jido.Character.Schema.Trait.t() | String.t()
  end

  public_api Jido.Character.Schema.Trait do
    @spec new!(map()) :: t()
    @spec new(map()) :: {:error, term()} | {:ok, t()}
    @spec schema() :: Zoi.schema()
    @struct intensity: :optional, name: :required
    @type t() :: %Jido.Character.Schema.Trait{intensity: float(), name: binary()}
  end

  public_api Jido.Character.Schema.Voice do
    @function new!: 0
    @function new: 0
    @spec new!(map()) :: t()
    @spec new(map()) :: {:error, term()} | {:ok, t()}
    @spec schema() :: Zoi.schema()
    @struct expressions: :optional, style: :optional, tone: :optional, vocabulary: :optional
    @type t() :: %Jido.Character.Schema.Voice{
            expressions: [binary()],
            style: binary() | nil | nil,
            tone: :casual | :cold | :formal | :friendly | :playful | :professional | :serious | :warm,
            vocabulary: :academic | :conversational | :poetic | :simple | :technical | nil | nil
          }
  end
end
