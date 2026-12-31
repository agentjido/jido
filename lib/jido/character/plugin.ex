defmodule Jido.Character.Plugin do
  @moduledoc """
  Owns one Character in Agent state. Use `Jido.Character.DSL` or pass the
  same attributes as a map in `plugins: [{Jido.Character.Plugin, attrs}]`.

  Send `jido.character.update` with `:changes` or `jido.character.evolve`
  with positive elapsed `:days`. Both require the current `:version` and
  trusted host context `allow_character_change: true`. Keep that permission
  out of user input. Supply Signal time to record a new update timestamp.
  The next Turn sees the new profile.
  """

  use Jido.Plugin, id: "jido.character"

  alias Jido.Agent.Schema
  alias Jido.Character
  alias Jido.Character.Context.Renderer
  alias Jido.Joi

  @update "jido.character.update"
  @evolve "jido.character.evolve"
  @change_handler %{kind: :action, target: Jido.Character.Change}
  # Keep elapsed days plus a partial year within the exact integer range
  # of the floating-point arithmetic used for age and decay.
  @max_days 9_007_199_254_740_991 - 365
  @fields [:name, :description, :identity, :personality, :voice, :instructions, :memory, :knowledge]

  @impl Jido.Agent.Extension
  def normalize(data) do
    with {:ok, attrs} <- Schema.fields(data, @fields),
         :ok <- Schema.static(attrs),
         {:ok, parsed} <- validate_attrs(attrs),
         :ok <- check_keys(attrs, parsed, []) do
      {:ok, attrs}
    end
  end

  # Validate without allocating an instance or storing structs in the definition.
  defp validate_attrs(attrs), do: attrs |> Map.put(:id, "template") |> Character.validate() |> validation_result()

  defp validation_result({:ok, _} = ok), do: ok

  defp validation_result({:error, [first | _] = errors}),
    do: Jido.Error.validation_result(:invalid_character, first.path, Joi.prettify_errors(errors))

  # The standalone schemas accept extra fields. Authoring must catch typos.
  defp check_keys(input, parsed, path) when is_map(input) and is_map(parsed) and not is_struct(input) do
    Enum.reduce_while(input, :ok, fn {key, value}, :ok ->
      case Map.fetch(parsed, key) do
        {:ok, child} ->
          check_child(value, child, [key | path])

        :error ->
          {:halt,
           Jido.Error.validation_result(:unknown_fields, Enum.reverse([key | path]), "Unknown field #{inspect(key)}")}
      end
    end)
  end

  defp check_keys(input, parsed, path) when is_list(input) and is_list(parsed) do
    Enum.zip(input, parsed)
    |> Enum.with_index()
    |> Enum.reduce_while(:ok, fn {{value, child}, index}, :ok -> check_child(value, child, [index | path]) end)
  end

  defp check_keys(_, _, _), do: :ok

  defp check_child(value, child, path) do
    case check_keys(value, child, path) do
      :ok -> {:cont, :ok}
      error -> {:halt, error}
    end
  end

  @impl Jido.Agent.Extension
  def derive_routes(_data) do
    for {path, name} <- [{@update, :character_update}, {@evolve, :character_evolve}] do
      %{path: path, as: name, handler: @change_handler, state: :unchanged}
    end
  end

  # All successful routes run reducers. A wildcard must never bypass the
  # Action that checks permission to change the Character.
  @doc "Checks that only the Character change Action handles the two change Signals."
  @impl Jido.Agent.Extension
  def verify(_data, %{routes: routes}) do
    case Enum.find(routes, &overlaps_change?/1) do
      nil ->
        :ok

      route ->
        Jido.Error.validation_result(:character_route_conflict, [], "Route #{route.path} overlaps a Character change")
    end
  end

  defp overlaps_change?(%{handler: @change_handler}), do: false
  defp overlaps_change?(%{path: path}), do: Schema.matches?(@update, path) or Schema.matches?(@evolve, path)

  @impl true
  def state_spec(_opts), do: {:character, Joi.map() |> Joi.refine({__MODULE__, :check_state, []})}

  @impl true
  def init_state(opts), do: opts |> Map.new() |> Character.new() |> validation_result()

  @doc false
  def check_state(%{created_at: %DateTime{}, updated_at: %DateTime{}} = state, _opts) do
    with true <- Jido.Codec.Term.valid?(state),
         {:ok, ^state} <- Character.validate(state) do
      :ok
    else
      _ -> {:error, "Expected a complete portable Character"}
    end
  end

  def check_state(_, _), do: {:error, "Expected Character timestamps"}

  @impl true
  def prepare(%{signal: %{type: type}}, _opts) when type in [@update, @evolve], do: {:ok, nil}

  def prepare(%{plugin_state: character}, _opts) do
    profile =
      character
      |> Map.take([:name, :instructions])
      |> Map.put(:identity, fields(character, :identity, [:role]))
      |> Map.put(:personality, fields(character, :personality, [:traits, :values]))
      |> Map.put(:voice, fields(character, :voice, [:tone, :style, :vocabulary]))

    {:ok, Renderer.to_system_prompt(profile)}
  end

  defp fields(character, key, names), do: Map.take(Map.get(character, key) || %{}, names)

  @doc "Returns the approved profile from this Turn, or nil for an Agent without Character."
  @spec profile(map()) :: String.t() | nil
  def profile(context), do: get_in(context, [:plugin_inputs, __MODULE__, Access.key(:prepared)])

  @impl true
  def reduce(%{signal: %{type: type} = signal, plugin_state: state}, _opts) when type in [@update, @evolve] do
    with {:ok, version, change} <- validate_change(type, signal.data),
         :ok <- current_version(version, state.version),
         {:ok, time} <- event_time(signal.time, state.updated_at) do
      apply_change(change, state, time)
    end
  end

  def reduce(%{plugin_state: state}, _opts), do: {:ok, state}

  defp validate_change(@update, %{version: version, changes: attrs} = data)
       when map_size(data) == 2 and is_integer(version) and version >= 0 and map_size(attrs) > 0,
       do: {:ok, version, {:update, attrs}}

  defp validate_change(@evolve, %{version: version, days: days} = data)
       when map_size(data) == 2 and is_integer(version) and version >= 0 and is_number(days) and days > 0 and
              days <= @max_days,
       do: {:ok, version, {:evolve, days}}

  defp validate_change(_, _), do: {:error, :invalid_character_change}

  defp current_version(version, version), do: :ok
  defp current_version(_, _), do: {:error, :character_version_mismatch}

  defp event_time(nil, previous), do: {:ok, previous}

  defp event_time(time, previous) when is_binary(time) do
    case DateTime.from_iso8601(time) do
      {:ok, at, _} -> {:ok, if(DateTime.compare(at, previous) == :lt, do: previous, else: at)}
      _ -> {:error, :invalid_character_time}
    end
  end

  defp event_time(_, _), do: {:error, :invalid_character_time}

  defp apply_change({:update, changes}, state, time) do
    with {:ok, attrs} <- normalize(changes), do: Character.update_at(state, attrs, time)
  end

  defp apply_change({:evolve, days}, state, time) do
    # Standalone evolution may be a no-op. Each committed Signal must
    # consume its version so that replay cannot apply the same interval.
    case Character.evolve_at(state, [days: days], time) do
      {:ok, ^state} -> Character.update_at(state, %{}, time)
      result -> result
    end
  end

  @impl true
  def dump(state, _context, _opts) do
    with :ok <- check_state(state, []), do: {:ok, state}
  end

  @impl true
  def load(state, context, opts), do: dump(state, context, opts)
end

defmodule Jido.Character.Change do
  @moduledoc false
  use Jido.Action, name: "character_change", schema: Jido.Joi.map()

  @impl true
  def run(_params, %{allow_character_change: true}), do: {:ok, %{}}
  def run(_params, _context), do: {:error, :character_change_denied}
end
