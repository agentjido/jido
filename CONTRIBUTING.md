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
