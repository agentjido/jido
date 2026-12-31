# Give an Agent a Character

Use `Jido.Character` directly for templates, evolution and rendering.
Add `Jido.Character.DSL` to keep a Character in Agent state and prepare
a profile for each Turn. The Plugin is optional.

## Replace the standalone dependency

Use only one package that defines `Jido.Character`. Standalone applications
can keep `{:jido_character, "~> 1.0"}` and their current lock. If you also
need Jido, stay on a version from before the move until you can switch.

Check your Elixir version and lock file first. Standalone Character 1.0
supports Elixir 1.17. This checkout requires Elixir `~> 1.18`, Zoi
`0.20.1` and ReqLLM `~> 1.30`. If an older ReqLLM locks Zoi to a
different version, update the two dependencies together.

1. Run `mix deps.tree`. Check each direct and indirect dependency on
   `:jido_character`. If another package requires it, update that package
   first or wait for a compatible release.
2. Remove `:jido_character` and select a Jido release that includes
   Character in the same change. For a local trial, use
   `{:jido, path: "../jido"}` with this checkout. Do not add a second
   entry if you already depend on Jido.
3. Move global renderer configuration to `config :jido, Jido.Character.Renderer, ...`.
   The standalone API still reads the old key as a fallback.
4. Run `mix deps.unlock --unused`, `mix deps.clean --unused`, `mix deps.get`
   and `mix test`. Run `mix deps.tree` again. Check that the old package is
   absent and review the lock changes. Commit the requirements and lock
   together. To roll back, restore both files and rebuild with the old set.

Keep existing `use Jido.Character` templates and calls. The standalone
renderer can include memories and knowledge. Review its output before
sending it to a model.

```elixir
defmodule Ada do
  use Jido.Character,
    defaults: %{name: "Ada", identity: %{role: "Researcher", age: 28, age_days: 0}}
end

{:ok, ada} = Ada.new()
{:ok, older} = Ada.evolve(ada, days: 400)
%{age: 29, age_days: 35} = older.identity
```

## Declare one persona

Use this block after `use Jido.Agent` or `use Jido.AI.Agent`.

```elixir
defmodule Researcher do
  use Jido.Agent, name: "researcher"
  use Jido.Character.DSL

  character do
    name "Ada"

    identity do
      role "Researcher"
      age 28
      age_days 0
    end

    personality do
      trait "curious", intensity: 0.9
      value "Accuracy"
    end

    voice do
      style "Concise"
    end

    instruction "Cite the evidence for each claim."
  end
end
```

To reuse the template, replace the entire block with `character Ada`.
The declaration reads `Ada.defaults/0` at compile time. Convert string
keys to known atom keys and remove `:extensions` from template defaults
before you use the template with the Plugin. A map declaration
such as `plugins: [{Jido.Character.Plugin, %{name: "Ada"}}]` uses the same
validation. Use atom keys. Keep instance IDs, times and versions out of
definitions. Supply a complete Character under `state: %{character: ada}`
if you already have one. Otherwise each instance gets a fresh Character.
The Plugin owns `:character`. Remove any previous Agent schema declaration
for that field when you enable the Plugin.

## Change the committed state

```elixir
agent = Researcher.instantiate!(id: "reviewer")
signal = Researcher.character_update_signal!(
  %{version: 1, changes: %{identity: %{role: "Reviewer"}}},
  source: "/staff", time: "2026-12-31T12:00:00Z"
)
{:ok, next, []} = Researcher.cmd(agent, signal, context: %{allow_character_change: true})
%{version: 2, identity: %{role: "Reviewer", age: 28}} = next.state.character
```

Reserve the two change Signals for the Character Plugin. If you use a
wildcard route, narrow its pattern so it cannot match either Signal.
Jido rejects overlapping handlers when it checks the Agent definition.

Authorize changes in trusted host code only. Never copy that permission
from a Signal. Send `jido.character.update` with `:changes` or
`jido.character.evolve` with positive `:days`. Use the current version.
Each accepted Signal advances the version once, even if evolution has no
visible effect. A replay fails with `:character_version_mismatch`. A missing
or malformed version returns `:invalid_character_change`. Use atom keys.
An update merges nested maps and replaces lists. Evolution uses the supplied
interval for age and memory decay. Set `age_days` to zero to carry partial
years. The Plugin rejects intervals above 9,007,199,254,740,626 days to keep
whole days within the precision of its calculations.

Supply Signal time to advance `updated_at`. An older or missing time keeps
the previous timestamp. A failed Turn leaves the last commit intact.

Agent checkpoints include the Character. Use portable data in extensions.
Jido rejects process IDs, references and functions in Character state.
Only standalone calls to `Ada.save/1` use the template's persistence adapter.
If you add this Plugin to an existing Agent, migrate its checkpoints first.
Supply a complete `:character` value in the restored state. Restore skips
`init_state/1`, so it cannot create a missing Character.

## Control what reaches a model

The built-in reasoning Flows read the committed profile at Turn start.
The next Turn sees a successful change. The profile includes the name,
role, traits, values, tone, style, vocabulary and instructions. Treat
these fields as trusted configuration. The Plugin bypasses custom renderers
and excludes background, facts, memories, knowledge and extensions.

The Agent's own Session supplies its conversation. For a replacement
Session from the caller, mark public messages with `refs.audience` set to
`:public`. Use one audience key per message. Private records, ambiguous
labels and prior tool exchanges stay out of the history. History keeps
the text from a multimodal message and omits attachments.

When you reuse `response.session_entries`, decode them with
`Jido.Thread.Entry.decode/1`. Review the user and assistant messages and
mark only those you want to share. Append the entries to the Session and
pass it back in `jido_ai_session`. Unmarked messages remain private.

A custom Action can call `Jido.AI.Context.compose/2` with
`character: Jido.Character.Plugin.profile(context)`. Use only one of
`:character` and `:profile`. A [granted recall](../ai/inference-clients.md)
can supply evidence separately. Character has no dependency on Jido Memory.
