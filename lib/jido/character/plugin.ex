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
  defp validate_attrs(attrs) do
    case Character.validate(Map.put(attrs, :id, "template")) do
      {:ok, _} = ok ->
        ok

      {:error, [first | _] = errors} ->
        Jido.Error.validation_result(:invalid_character, first.path, Joi.prettify_errors(errors))
    end
  end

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
    |> Enum.reduce_while(:ok, fn {value, child}, :ok -> check_child(value, child, path) end)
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
      %{path: path, as: name, handler: %{kind: :action, target: Jido.Character.Change}, state: :unchanged}
    end
  end

  @impl true
  def state_spec(_opts), do: {:character, Joi.map() |> Joi.refine({__MODULE__, :check_state, []})}

  @impl true
  def init_state(opts), do: Character.new(Map.new(opts))

  @doc false
  def check_state(%{created_at: %DateTime{}, updated_at: %DateTime{}} = state, _opts) do
    case Character.validate(state) do
      {:ok, ^state} -> :ok
      _ -> {:error, "Expected a complete validated Character"}
    end
  end

  def check_state(_, _), do: {:error, "Expected Character timestamps"}

  @impl true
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
    with %{version: version} when version === state.version <- signal.data,
         {:ok, time} <- event_time(signal.time, state.updated_at) do
      change(type, signal.data, state, time)
    else
      {:error, _} = error -> error
      _ -> {:error, :character_version_mismatch}
    end
  end

  def reduce(%{plugin_state: state}, _opts), do: {:ok, state}

  defp event_time(nil, previous), do: {:ok, previous}

  defp event_time(time, _) do
    case DateTime.from_iso8601(time) do
      {:ok, at, _} -> {:ok, at}
      _ -> {:error, :invalid_character_time}
    end
  end

  defp change(@update, %{changes: changes} = data, state, time)
       when map_size(data) == 2 and is_map(changes) and map_size(changes) > 0 do
    with {:ok, attrs} <- normalize(changes), do: Character.update_at(state, attrs, time)
  end

  defp change(@evolve, %{days: days} = data, state, time)
       when map_size(data) == 2 and is_number(days) and days > 0 do
    Character.evolve_at(state, [days: days], time)
  end

  defp change(_, _, _, _), do: {:error, :invalid_character_change}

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
