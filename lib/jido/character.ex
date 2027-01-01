defmodule Jido.Character do
  @moduledoc """
  Creates, evolves and renders standalone characters.
  Use `Jido.Character.DSL` to attach a template to an Agent.
  The standalone renderer can include private knowledge and memories.
  For model requests, use the approved `Jido.Character.Plugin.profile/1` instead.

  ## Direct API

      {:ok, bob} = Jido.Character.new(%{name: "Bob"})
      {:ok, bob} = Jido.Character.update(bob, %{identity: %{role: "Assistant"}})
      {:ok, bob} = Jido.Character.validate(bob)
      context = Jido.Character.to_context(bob)
      prompt = Jido.Character.to_system_prompt(bob)

  ## Raising Variants

      bob = Jido.Character.new!(%{name: "Bob"})
      bob = Jido.Character.update!(bob, %{identity: %{role: "Assistant"}})

  ## Module-Based Characters

      defmodule MyApp.Characters.Alice do
        use Jido.Character,
          defaults: %{name: "Alice"}
      end

      {:ok, alice} = MyApp.Characters.Alice.new()

  ## Functions

  - `new/1`, `new!/1` - Create a new character from a map of attributes
  - `update/2`, `update!/2` - Update an existing character with new attributes
  - `validate/1` - Validate a character map
  - `to_context/2` - Convert a character to a ReqLLM.Context struct
  - `to_system_prompt/2` - Generate a system prompt string from a character
  - `evolve/2`, `evolve!/2` - Evolve a character over simulated time

  ## Error Handling

  Functions returning `{:ok, t()} | {:error, errors()}` use Zoi validation errors.
  The `errors()` type is a list of `Zoi.Error.t()` structs with detailed information:

      case Jido.Character.new(%{name: 123}) do
        {:ok, char} -> char
        {:error, errors} ->
          Enum.each(errors, fn error ->
            IO.puts("Field \#{inspect(error.path)}: \#{error.message}")
          end)
      end

  Use the `!` variants (`new!/1`, `update!/2`) when you prefer exceptions over tuples.
  """

  @typedoc """
  A character map with the following fields:

  - `:id` (required) - Unique identifier (String.t())
  - `:name` - Character name (String.t() | nil)
  - `:description` - Character description (String.t() | nil)
  - `:identity` - Who the character is (Schema.Identity.t() | nil)
  - `:personality` - How the character behaves (Schema.Personality.t() | nil)
  - `:voice` - How the character communicates (Schema.Voice.t() | nil)
  - `:memory` - What the character remembers (Schema.Memory.t() | nil)
  - `:knowledge` - Permanent facts the character knows ([Schema.KnowledgeItem.t()])
  - `:instructions` - Behavioral instructions ([String.t()])
  - `:extensions` - Custom extension data (map())
  - `:created_at` - Creation timestamp (DateTime.t() | nil)
  - `:updated_at` - Last update timestamp (DateTime.t() | nil)
  - `:version` - Version number (non_neg_integer())
  """
  @type t :: %{
          required(:id) => String.t(),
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

  @type errors :: [Zoi.Error.t()]

  alias Jido.Character.Renderer
  alias Jido.Character.Schema

  # Defaults come from the schema structs so they cannot drift apart.
  @default_capacity struct(Schema.Memory).capacity
  @default_importance struct(Schema.MemoryEntry).importance
  @default_decay_rate struct(Schema.MemoryEntry).decay_rate

  @doc """
  Validates a character map against `Jido.Character.Schema.character/0`.

  Returns the parsed character with schema defaults applied, such as
  `version: 1`. Unlike `new/1`, it does not generate an `id` or timestamps.

  ## Examples

      {:ok, char} = Jido.Character.validate(%{id: "char-1", name: "Bob"})
      {:error, _errors} = Jido.Character.validate(%{name: "Bob"})
  """
  @spec validate(map()) :: {:ok, t()} | {:error, errors()}
  def validate(attrs) when is_map(attrs) do
    Jido.Joi.parse(Schema.character(), attrs)
  end

  @doc """
  Creates a new character from a map of attributes.

  Generates a UUIDv7 `id` when none is given, sets `created_at` and
  `updated_at`, starts `version` at 1 and validates the result. String keys
  that match existing atoms are converted to atoms.

  ## Examples

      {:ok, bob} = Jido.Character.new(%{name: "Bob"})
      {:error, _errors} = Jido.Character.new(%{name: 123})
  """
  @spec new(map()) :: {:ok, t()} | {:error, errors()}
  def new(attrs \\ %{})

  def new(attrs) when is_map(attrs) do
    attrs
    |> normalize_keys()
    |> ensure_id()
    |> stamp()
    |> Map.put_new(:version, 1)
    |> validate()
  end

  @doc """
  Creates a new character, raising on validation errors.

  ## Examples

      bob = Jido.Character.new!(%{name: "Bob"})

  Raises `ArgumentError` if validation fails.
  """
  @spec new!(map()) :: t()
  def new!(attrs \\ %{}), do: attrs |> new() |> __unwrap__!("Invalid character")

  defp normalize_keys(attrs) do
    Map.new(attrs, fn
      {k, v} when is_binary(k) ->
        atom_key = safe_to_existing_atom(k)
        {atom_key || k, v}

      {k, v} ->
        {k, v}
    end)
  end

  defp safe_to_existing_atom(str) do
    String.to_existing_atom(str)
  rescue
    ArgumentError -> nil
  end

  defp ensure_id(attrs) do
    case Map.get(attrs, :id) do
      nil -> Map.put(attrs, :id, Jido.Id.uuid7())
      _id -> attrs
    end
  end

  defp stamp(attrs) do
    now = DateTime.utc_now()

    attrs
    |> Map.put_new(:created_at, now)
    |> Map.put(:updated_at, now)
  end

  @doc """
  Updates a character with new attributes.

  Nested maps are deep merged, so `%{identity: %{role: "Guide"}}` keeps the
  other identity fields. Lists are replaced, not appended. The `id` and
  `created_at` are preserved, `version` is incremented and `updated_at` is
  refreshed before the result is validated.

  ## Examples

      {:ok, bob} = Jido.Character.update(bob, %{identity: %{role: "Assistant"}})
  """
  @spec update(t(), map()) :: {:ok, t()} | {:error, errors()}
  def update(%{} = character, %{} = attrs) do
    update_at(character, attrs, DateTime.utc_now())
  end

  @doc false
  @spec update_at(t(), map(), DateTime.t()) :: {:ok, t()} | {:error, errors()}
  def update_at(character, attrs, time) do
    character
    |> deep_merge(normalize_keys(attrs))
    |> Map.merge(%{id: character.id, created_at: Map.get(character, :created_at), updated_at: time})
    |> bump_version(character)
    |> validate()
  end

  @doc """
  Updates a character, raising on validation errors.

  ## Examples

      bob = Jido.Character.update!(bob, %{name: "Robert"})

  Raises `ArgumentError` if validation fails.
  """
  @spec update!(t(), map()) :: t()
  def update!(character, attrs), do: character |> update(attrs) |> __unwrap__!("Invalid update")

  defp bump_version(attrs, %{version: version}) when is_integer(version) do
    Map.put(attrs, :version, version + 1)
  end

  defp bump_version(attrs, _), do: Map.put_new(attrs, :version, 1)

  defp deep_merge(map1, map2, scope \\ :schema) when is_map(map1) and is_map(map2) do
    Map.merge(map1, map2, fn key, v1, v2 ->
      cond do
        is_struct(v1) and is_map(v2) and not is_struct(v2) ->
          struct(v1.__struct__, deep_merge(Map.from_struct(v1), normalize_keys(v2)))

        is_map(v1) and is_map(v2) and not is_struct(v1) and not is_struct(v2) ->
          # Extension keys belong to the caller, even when they match schema atoms.
          if scope == :extensions or key == :extensions do
            deep_merge(v1, v2, :extensions)
          else
            deep_merge(v1, normalize_keys(v2))
          end

        true ->
          v2
      end
    end)
  end

  # Shared by the raising functions here and in `use Jido.Character` modules.
  @doc false
  @spec __unwrap__!({:ok, t()} | {:error, term()}, String.t()) :: t()
  def __unwrap__!({:ok, character}, _prefix), do: character
  def __unwrap__!({:error, errors}, prefix), do: raise(ArgumentError, format_errors(prefix, List.wrap(errors)))

  # Applies a module's defaults under the given attributes with the same
  # deep merge as `update/2`.
  @doc false
  @spec __merge_defaults__(map(), map()) :: map()
  def __merge_defaults__(defaults, attrs), do: deep_merge(defaults, normalize_keys(attrs))

  # Combines a module's renderer options with per-call options. Per-call
  # `renderer_opts` merge over the module's; a per-call renderer other than
  # the module's does not receive the module's `renderer_opts`.
  @doc false
  @spec __render_opts__(keyword(), keyword()) :: keyword()
  def __render_opts__(module_opts, opts) do
    module_renderer = module_opts[:renderer]

    module_opts =
      case Keyword.fetch(opts, :renderer) do
        {:ok, renderer} when renderer != module_renderer -> []
        _ -> module_opts
      end

    renderer_opts = Keyword.merge(module_opts[:renderer_opts] || [], opts[:renderer_opts] || [])
    merged = Keyword.merge(module_opts, opts)

    if renderer_opts == [],
      do: Keyword.delete(merged, :renderer_opts),
      else: Keyword.put(merged, :renderer_opts, renderer_opts)
  end

  defp format_errors(prefix, errors) when is_list(errors) do
    details =
      Enum.map_join(errors, ", ", fn
        %{path: path, message: msg} when path != [] ->
          "#{Enum.join(path, ".")}: #{msg}"

        %{message: msg} ->
          msg

        other ->
          inspect(other)
      end)

    "#{prefix}: #{details}"
  end

  @doc """
  Renders a character to a `ReqLLM.Context` with one system message.

  ## Options

  - `:renderer` - module implementing `Jido.Character.Renderer`. Defaults to
    the configured renderer, then `Jido.Character.Context.Renderer`.
  - `:renderer_opts` - options passed to the renderer, merged over the
    configured `renderer_opts`. Other keys are ignored.

  ## Examples

      context = Jido.Character.to_context(bob)
      context = Jido.Character.to_context(bob, renderer: MyApp.CustomRenderer, renderer_opts: [format: :json])
  """
  @spec to_context(t(), keyword()) :: ReqLLM.Context.t()
  def to_context(character, opts \\ [])
  def to_context(%{} = character, opts), do: Renderer.to_context(character, opts)

  @doc """
  Renders a character to a Markdown system prompt string.

  Accepts the same options as `to_context/2`.
  """
  @spec to_system_prompt(t(), keyword()) :: String.t()
  def to_system_prompt(character, opts \\ [])
  def to_system_prompt(%{} = character, opts), do: Renderer.to_system_prompt(character, opts)

  @doc """
  Add knowledge to a character.

  ## Examples

      # String shorthand
      {:ok, char} = Jido.Character.add_knowledge(char, "Expert in Elixir")

      # With options
      {:ok, char} = Jido.Character.add_knowledge(char, "Expert in Elixir", category: "skills", importance: 0.9)

      # Multiple items
      {:ok, char} = Jido.Character.add_knowledge(char, ["Knows Elixir", "Knows Python"])

      # Full map
      {:ok, char} = Jido.Character.add_knowledge(char, %{content: "Expert in Elixir", importance: 0.9})
  """
  @spec add_knowledge(t(), String.t() | map() | [String.t() | map()], keyword()) ::
          {:ok, t()} | {:error, errors()}
  def add_knowledge(character, content, opts \\ [])

  def add_knowledge(character, items, opts) do
    normalized = normalize_items(items, &build_knowledge_item(&1, opts))
    append_to_list(character, :knowledge, normalized)
  end

  defp build_knowledge_item(content, opts) do
    %{content: content}
    |> maybe_put(:category, opts[:category])
    |> maybe_put(:importance, opts[:importance])
  end

  @doc """
  Add an instruction to a character.

  ## Examples

      {:ok, char} = Jido.Character.add_instruction(char, "Always be helpful")

      # Multiple
      {:ok, char} = Jido.Character.add_instruction(char, ["Be helpful", "Be concise"])
  """
  @spec add_instruction(t(), String.t() | [String.t()]) :: {:ok, t()} | {:error, errors()}
  def add_instruction(character, items) when is_binary(items) or is_list(items) do
    append_to_list(character, :instructions, List.wrap(items))
  end

  @doc """
  Add a memory entry to a character.

  Memory entries are subject to the character's memory capacity. When adding
  an entry would exceed capacity, the oldest entries are dropped to make room.

  ## Examples

      # String shorthand
      {:ok, char} = Jido.Character.add_memory(char, "User prefers brief answers")

      # With options
      {:ok, char} = Jido.Character.add_memory(char, "Important event", importance: 0.9, category: "events")

      # Full map
      {:ok, char} = Jido.Character.add_memory(char, %{content: "User said hello", importance: 0.5})

      # Multiple entries, oldest first
      {:ok, char} = Jido.Character.add_memory(char, ["Met the user", "User prefers Elixir"])
  """
  @spec add_memory(t(), String.t() | map() | [String.t() | map()], keyword()) ::
          {:ok, t()} | {:error, errors()}
  def add_memory(character, content, opts \\ [])

  def add_memory(character, items, opts) do
    normalized = normalize_items(items, &build_memory_entry(&1, opts))
    append_memory_entries(character, normalized)
  end

  defp build_memory_entry(content, opts) do
    %{content: content, timestamp: DateTime.utc_now()}
    |> maybe_put(:importance, opts[:importance])
    |> maybe_put(:decay_rate, opts[:decay_rate])
    |> maybe_put(:category, opts[:category])
  end

  defp append_memory_entries(character, added) do
    memory = section(character, :memory)
    entries = Map.get(memory, :entries, [])
    capacity = Map.get(memory, :capacity, @default_capacity)

    new_entries = entries ++ added

    trimmed_entries =
      if length(new_entries) > capacity do
        Enum.drop(new_entries, length(new_entries) - capacity)
      else
        new_entries
      end

    updated_memory = Map.put(memory, :entries, trimmed_entries)
    update(character, %{memory: updated_memory})
  end

  @doc """
  Add a trait to a character's personality.

  ## Examples

      # String shorthand
      {:ok, char} = Jido.Character.add_trait(char, "curious")

      # With intensity
      {:ok, char} = Jido.Character.add_trait(char, "analytical", intensity: 0.9)

      # Multiple
      {:ok, char} = Jido.Character.add_trait(char, ["curious", "patient"])
  """
  @spec add_trait(t(), String.t() | map() | [String.t() | map()], keyword()) ::
          {:ok, t()} | {:error, errors()}
  def add_trait(character, trait, opts \\ [])

  def add_trait(character, items, opts) do
    normalized =
      normalize_items(items, fn trait ->
        if intensity = opts[:intensity], do: %{name: trait, intensity: intensity}, else: trait
      end)

    append_nested(character, :personality, :traits, normalized)
  end

  defp normalize_items(items, build) do
    Enum.map(List.wrap(items), fn
      value when is_binary(value) -> build.(value)
      %{} = item -> item
    end)
  end

  @doc """
  Add a value to a character's personality.

  ## Examples

      {:ok, char} = Jido.Character.add_value(char, "accuracy")
      {:ok, char} = Jido.Character.add_value(char, ["accuracy", "clarity"])
  """
  @spec add_value(t(), String.t() | [String.t()]) :: {:ok, t()} | {:error, errors()}
  def add_value(character, items) when is_binary(items) or is_list(items) do
    append_nested(character, :personality, :values, List.wrap(items))
  end

  @doc """
  Add a quirk to a character's personality.

  ## Examples

      {:ok, char} = Jido.Character.add_quirk(char, "Uses analogies frequently")
      {:ok, char} = Jido.Character.add_quirk(char, ["Uses analogies", "Asks clarifying questions"])
  """
  @spec add_quirk(t(), String.t() | [String.t()]) :: {:ok, t()} | {:error, errors()}
  def add_quirk(character, items) when is_binary(items) or is_list(items) do
    append_nested(character, :personality, :quirks, List.wrap(items))
  end

  @doc """
  Add an expression to a character's voice.

  ## Examples

      {:ok, char} = Jido.Character.add_expression(char, "Let me think about that...")
      {:ok, char} = Jido.Character.add_expression(char, ["Let me think...", "Interesting point!"])
  """
  @spec add_expression(t(), String.t() | [String.t()]) :: {:ok, t()} | {:error, errors()}
  def add_expression(character, items) when is_binary(items) or is_list(items) do
    append_nested(character, :voice, :expressions, List.wrap(items))
  end

  @doc """
  Add a fact to a character's identity.

  ## Examples

      {:ok, char} = Jido.Character.add_fact(char, "Has a PhD in Computer Science")
      {:ok, char} = Jido.Character.add_fact(char, ["Has a PhD", "Worked at 3 startups"])
  """
  @spec add_fact(t(), String.t() | [String.t()]) :: {:ok, t()} | {:error, errors()}
  def add_fact(character, items) when is_binary(items) or is_list(items) do
    append_nested(character, :identity, :facts, List.wrap(items))
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp append_to_list(character, field, items) do
    existing = Map.get(character, field, [])
    update(character, %{field => existing ++ items})
  end

  defp append_nested(character, parent, field, items) do
    section = section(character, parent)
    existing = Map.get(section, field, [])
    update(character, %{parent => Map.put(section, field, existing ++ items)})
  end

  # A section can be absent or nil; both mean empty.
  defp section(character, key), do: Map.get(character, key) || %{}

  @doc """
  Evolve a character over a period of simulated time.

  Time is relative: pass the delta since the last evolution call.
  Set `identity.age_days` to 0 to carry partial years between calls for an
  integer age. Each 365 days adds one year. Two calls of 200 days each add
  one year and leave 35 days. The remainder can include fractional days.
  If the field is absent or nil, each call counts only its own whole years.
  Pass `age?: false` to leave both age fields unchanged.

  ## Options

    * `:days` - number of days to advance (default: 0)
    * `:years` - number of years to advance (default: 0)
    * `:age?` - whether to update integer `identity.age` (default: true)
    * `:memory?` - whether to apply memory decay (default: true)
    * `:memory_prune_below` - drop memories whose decayed importance
        falls below this threshold (default: 0.05, set to nil to disable)

  ## Examples

      # Age by one year
      {:ok, older} = Jido.Character.evolve(char, years: 1)

      # Age by 30 days, decay memories
      {:ok, evolved} = Jido.Character.evolve(char, days: 30)

      # Only decay memories, don't age
      {:ok, evolved} = Jido.Character.evolve(char, days: 7, age?: false)

      # Disable memory pruning
      {:ok, evolved} = Jido.Character.evolve(char, days: 30, memory_prune_below: nil)
  """
  @spec evolve(t(), keyword()) :: {:ok, t()} | {:error, errors()}
  def evolve(%{} = character, opts \\ []) do
    evolve_at(character, opts, DateTime.utc_now())
  end

  @doc false
  @spec evolve_at(t(), keyword(), DateTime.t()) :: {:ok, t()} | {:error, errors()}
  def evolve_at(character, opts, time) do
    days = opts[:days] || 0
    years = opts[:years] || 0
    total_days = days + years * 365

    if total_days <= 0 do
      {:ok, character}
    else
      age? = Keyword.get(opts, :age?, true)
      mem? = Keyword.get(opts, :memory?, true)

      attrs =
        %{}
        |> maybe_put_evolved_age(character, total_days, age?)
        |> maybe_put_evolved_memory(character, total_days, mem?, opts)

      if map_size(attrs) == 0 do
        {:ok, character}
      else
        update_at(character, attrs, time)
      end
    end
  end

  @doc """
  Evolve a character, raising on validation errors.

  ## Examples

      older = Jido.Character.evolve!(char, years: 1)

  Raises `ArgumentError` if validation fails.
  """
  @spec evolve!(t(), keyword()) :: t()
  def evolve!(character, opts \\ []), do: character |> evolve(opts) |> __unwrap__!("Evolution failed")

  defp maybe_put_evolved_age(attrs, _character, _total_days, false), do: attrs

  defp maybe_put_evolved_age(attrs, character, total_days, true) do
    identity = section(character, :identity)

    case identity do
      %{age: age, age_days: days} when is_integer(age) and is_number(days) ->
        elapsed = days + total_days
        years = floor(elapsed / 365)
        Map.put(attrs, :identity, %{age: age + years, age_days: elapsed - years * 365})

      %{age: age} when is_integer(age) ->
        delta_years = trunc(Float.floor(total_days / 365))

        if delta_years > 0 do
          new_identity = Map.put(identity, :age, age + delta_years)
          Map.put(attrs, :identity, new_identity)
        else
          attrs
        end

      _string_or_nil ->
        attrs
    end
  end

  defp maybe_put_evolved_memory(attrs, _character, _total_days, false, _opts), do: attrs

  defp maybe_put_evolved_memory(attrs, character, total_days, true, opts) do
    memory = section(character, :memory)
    entries = Map.get(memory, :entries, [])

    if entries == [] do
      attrs
    else
      min_imp = Keyword.get(opts, :memory_prune_below, 0.05)

      evolved_entries =
        entries
        |> Enum.map(&decay_entry(&1, total_days))
        |> maybe_prune_entries(min_imp)

      if evolved_entries == entries do
        attrs
      else
        new_memory = Map.put(memory, :entries, evolved_entries)
        Map.put(attrs, :memory, new_memory)
      end
    end
  end

  defp decay_entry(entry, total_days) do
    importance = Map.get(entry, :importance, @default_importance)
    decay_rate = Map.get(entry, :decay_rate, @default_decay_rate)

    effective = importance * :math.pow(1.0 - decay_rate, total_days)
    Map.put(entry, :importance, effective)
  end

  defp maybe_prune_entries(entries, nil), do: entries

  defp maybe_prune_entries(entries, min_importance) do
    Enum.filter(entries, fn entry -> Map.get(entry, :importance, @default_importance) >= min_importance end)
  end

  defmacro __using__(opts) do
    quote bind_quoted: [opts: opts] do
      alias Jido.Character
      alias Jido.Character.Definition

      @jido_character_definition %Definition{
        module: __MODULE__,
        extensions: Keyword.get(opts, :extensions, []),
        defaults: Keyword.get(opts, :defaults, %{}),
        adapter: Keyword.get(opts, :adapter, Jido.Character.Persistence.Memory),
        adapter_opts: Keyword.get(opts, :adapter_opts, []),
        renderer: Keyword.get(opts, :renderer, Jido.Character.Context.Renderer),
        renderer_opts: Keyword.get(opts, :renderer_opts, [])
      }

      # Only options the module sets outrank the global renderer config.
      @jido_character_render_opts Keyword.take(opts, [:renderer, :renderer_opts])

      @doc "Return this character module's definition."
      @spec definition() :: Definition.t()
      def definition, do: @jido_character_definition

      @doc "Return configured extensions."
      @spec extensions() :: [atom()]
      def extensions, do: @jido_character_definition.extensions

      @doc "Return default attributes."
      @spec defaults() :: map()
      def defaults, do: @jido_character_definition.defaults

      @doc "Return configured persistence adapter."
      @spec adapter() :: module()
      def adapter, do: @jido_character_definition.adapter

      @doc "Return configured adapter options."
      @spec adapter_opts() :: keyword()
      def adapter_opts, do: @jido_character_definition.adapter_opts

      @doc """
      Return the renderer this module uses: its `renderer:` option, or else
      the configured global renderer, or else `Jido.Character.Context.Renderer`.
      """
      @spec renderer() :: module()
      def renderer do
        Keyword.get(@jido_character_render_opts, :renderer) || Jido.Character.Renderer.default_renderer()
      end

      @doc "Return configured renderer options."
      @spec renderer_opts() :: keyword()
      def renderer_opts, do: @jido_character_definition.renderer_opts

      @doc """
      Create a new character instance from defaults and overrides.

      Overrides are deep merged over `defaults/0`, like `update/2`: nested
      maps keep the default keys they do not set, and lists are replaced.
      """
      @spec new(map()) :: {:ok, Character.t()} | {:error, Character.errors()}
      def new(attrs \\ %{}), do: Character.new(Character.__merge_defaults__(defaults(), attrs))

      @doc "Create a new character instance with `new/1`, raising on error."
      @spec new!(map()) :: Character.t()
      def new!(attrs \\ %{}), do: attrs |> new() |> Character.__unwrap__!("Invalid character")

      @doc "Update an existing character immutably."
      @spec update(Character.t(), map()) :: {:ok, Character.t()} | {:error, Character.errors()}
      def update(character, attrs), do: Character.update(character, attrs)

      @doc "Update an existing character with `update/2`, raising on error."
      @spec update!(Character.t(), map()) :: Character.t()
      def update!(character, attrs), do: character |> update(attrs) |> Character.__unwrap__!("Invalid update")

      @doc "Validate character attributes."
      @spec validate(map()) :: {:ok, Character.t()} | {:error, Character.errors()}
      def validate(attrs), do: Character.validate(attrs)

      @doc "Render this character to LLM context."
      @spec to_context(Character.t(), keyword()) :: ReqLLM.Context.t()
      def to_context(character, opts \\ []) do
        Character.to_context(character, Character.__render_opts__(@jido_character_render_opts, opts))
      end

      @doc "Render this character to a system prompt string."
      @spec to_system_prompt(Character.t(), keyword()) :: String.t()
      def to_system_prompt(character, opts \\ []) do
        Character.to_system_prompt(character, Character.__render_opts__(@jido_character_render_opts, opts))
      end

      @doc "Persist this character using the configured adapter."
      @spec save(Character.t()) :: {:ok, Character.t()} | {:error, term()}
      def save(character) do
        adapter().save(@jido_character_definition, character)
      end

      @doc "Add knowledge to a character."
      @spec add_knowledge(Character.t(), String.t() | map() | [String.t() | map()], keyword()) ::
              {:ok, Character.t()} | {:error, Character.errors()}
      def add_knowledge(character, content, opts \\ []),
        do: Character.add_knowledge(character, content, opts)

      @doc "Add an instruction to a character."
      @spec add_instruction(Character.t(), String.t() | [String.t()]) ::
              {:ok, Character.t()} | {:error, Character.errors()}
      def add_instruction(character, instruction), do: Character.add_instruction(character, instruction)

      @doc "Add a memory entry to a character."
      @spec add_memory(Character.t(), String.t() | map() | [String.t() | map()], keyword()) ::
              {:ok, Character.t()} | {:error, Character.errors()}
      def add_memory(character, content, opts \\ []), do: Character.add_memory(character, content, opts)

      @doc "Add a trait to a character's personality."
      @spec add_trait(Character.t(), String.t() | map() | [String.t() | map()], keyword()) ::
              {:ok, Character.t()} | {:error, Character.errors()}
      def add_trait(character, trait, opts \\ []), do: Character.add_trait(character, trait, opts)

      @doc "Add a value to a character's personality."
      @spec add_value(Character.t(), String.t() | [String.t()]) ::
              {:ok, Character.t()} | {:error, Character.errors()}
      def add_value(character, value), do: Character.add_value(character, value)

      @doc "Add a quirk to a character's personality."
      @spec add_quirk(Character.t(), String.t() | [String.t()]) ::
              {:ok, Character.t()} | {:error, Character.errors()}
      def add_quirk(character, quirk), do: Character.add_quirk(character, quirk)

      @doc "Add an expression to a character's voice."
      @spec add_expression(Character.t(), String.t() | [String.t()]) ::
              {:ok, Character.t()} | {:error, Character.errors()}
      def add_expression(character, expression), do: Character.add_expression(character, expression)

      @doc "Add a fact to a character's identity."
      @spec add_fact(Character.t(), String.t() | [String.t()]) ::
              {:ok, Character.t()} | {:error, Character.errors()}
      def add_fact(character, fact), do: Character.add_fact(character, fact)

      @doc "Evolve a character over a period of simulated time."
      @spec evolve(Character.t(), keyword()) :: {:ok, Character.t()} | {:error, Character.errors()}
      def evolve(character, opts \\ []), do: Character.evolve(character, opts)

      @doc "Evolve a character with `evolve/2`, raising on error."
      @spec evolve!(Character.t(), keyword()) :: Character.t()
      def evolve!(character, opts \\ []), do: character |> evolve(opts) |> Character.__unwrap__!("Evolution failed")

      defoverridable definition: 0,
                     extensions: 0,
                     defaults: 0,
                     adapter: 0,
                     adapter_opts: 0,
                     new: 1,
                     new!: 1,
                     update: 2,
                     update!: 2,
                     validate: 1,
                     to_context: 2,
                     to_system_prompt: 2,
                     save: 1,
                     renderer: 0,
                     renderer_opts: 0,
                     add_knowledge: 3,
                     add_instruction: 2,
                     add_memory: 3,
                     add_trait: 3,
                     add_value: 2,
                     add_quirk: 2,
                     add_expression: 2,
                     add_fact: 2,
                     evolve: 2,
                     evolve!: 2
    end
  end
end
