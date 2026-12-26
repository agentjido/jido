# Contributing to Jido

Jido is an Elixir framework for durable actors, Agents, Actions, Flows,
Signals, plugins, persistence, and AI capabilities.

## Development setup

Jido requires Elixir `~> 1.18` and OTP 27 or later.

```sh
git clone --branch main https://github.com/agentjido/jido.git
cd jido
mix deps.get
mix test
```

## Work rules

- Keep one `:jido` OTP application and one `Jido.Application` composition root.
- Keep dependency directions consistent with `.reach.exs`.
- Keep public tagged tuple and structured error contracts stable.
- Add or update tests in the same change as behavior.
- Use Conventional Commits.
- Do not edit `CHANGELOG.md`. The release process generates it.

## Optional format check while editing

Run this in Bash from the repository root. It checks the working copy of
staged, unstaged and untracked files. For partially staged files, that includes
your unstaged edits. Mix uses `.formatter.exs` and `Jido.Formatter` and names
the files that need formatting.

```bash
(
  echo 'Format only. Still run mix format --check-formatted, mix test.ci and mix quality.'
  files=()
  # Only use the selection if Git finishes successfully (an extra NUL).
  while IFS= read -r -d '' entry; do
    if [[ -z $entry && ${#files[@]} -gt 0 ]]; then
      exec mix format --check-formatted "${files[@]}"
    fi
    path=${entry:3}
    case "$path" in
      ''|.formatter.exs|*/.formatter.exs|lib/jido/formatter.ex|mix.exs|mix.lock) break ;;
      *.md) continue ;;
    esac
    [[ ${entry:0:2} == *D* && ! -e $path ]] && continue
    [[ -f $path && ! -L $path ]] || break
    [[ $path =~ ^(config|lib|test|examples|tools)/[a-zA-Z0-9_./\ -]+\.exs?$ ]] || break
    files+=("$path")
  done < <(git status --porcelain=v1 -z --no-renames -uall && printf '\0')
  echo 'Checking all formatter inputs.'
  mix format --check-formatted
)
```

The command skips deleted files and Markdown. It checks all formatter inputs
if Git fails, formatter settings change, or the selection is empty or uncertain.

## Required checks

Run the checks that match your change. Finish with the main offline gates.

```sh
mix format --check-formatted
mix test.ci
mix quality
```

On Elixir 1.20, `mix plumbline` runs the Plumbline standard in `.plumbline.exs`,
as CI does. A change to a public module's functions, specs, types or struct
fields also needs a matching change to its contract under `test/plumbline/`.

Use the focused commands in [AGENTS.md](AGENTS.md) for authoring, property,
system, performance, service, and live-provider changes. External-service and
paid-provider checks require an approved test environment.

## Concurrent local builds

Mix takes one lock per build directory, such as `_build/dev` or `_build/test`.
Two commands that compile into the same directory run one at a time. The second
prints `Waiting for lock on the build directory`. Different environments and the
Playground (`JIDO_PLAYGROUND=1`, which builds in `_build/playground`) already
use separate directories, so they do not wait for each other. Separate
checkouts and worktrees each have their own `_build`.

Give a writer its own build root only when it must not share artifacts with
another writer in the same checkout, such as a long-running agent next to your
editor. Use Mix's `MIX_BUILD_ROOT` variable with a name under `_build`. Avoid
the names `dev`, `test`, `prod` and `playground`:

```sh
MIX_BUILD_ROOT=_build/agent-a mix test
```

`MIX_BUILD_ROOT` replaces the Playground root. Give a Playground writer its own
root, such as `_build/agent-a-playground`. Each new root compiles every
dependency once (about 2 minutes and 75 MB in `dev` on a 4-core machine), and
concurrent compiles then compete for CPU instead of the lock.
`tools/build_isolation/check.sh` measures lock wait, compile time, elapsed time
and disk use for shared and isolated roots. It also cancels one of two builds of
different revisions and checks that the other loads its own modules. Keep Mix
locking enabled.

## Pull requests

Create V3 work from `main`. Create V2 maintenance work from `v2.x`. Explain
public or compatibility changes in the pull request. Include the commands and
results that prove the change.

Before starting work on an issue and again before opening a pull request, list
open pull requests. Searching by issue number alone can miss work.

```sh
gh pr list --state open --limit 1000 --json number,title,body,baseRefName,files
```

Read any that name the issue, target the same base branch, or change the same
files. If a pull request already covers the work, stop and report it to the
requester instead of opening another.

Name the issue in every pull request body. Use `Closes #N` when the change
resolves the issue or `Refs #N` for related work. This also applies when you
skip the template with `gh pr create --body` or the API.

See [the documentation index](docs/README.md), [the architecture map](docs/architecture/module-dependency-map.md), and [the usage rules](usage-rules.md) for more project context.
