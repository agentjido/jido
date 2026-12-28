# Jido example instructions

These instructions apply to all files under `examples/`.

## Purpose

A reader must be able to follow one request from input to result, run it
offline and identify the parts to reuse. Keep the lesson and the tests
together. The numbered directories define the inventory. The [index](README.md)
links to the chapters. Each chapter README lists its lessons.

Each example must:

- Teach one primary public contract or application pattern.
- Use the current public Jido API.
- Show production-shaped code.
- Have a deterministic offline run path.
- Test the behavior that its README claims.
- State what it proves and what it does not prove.
- Include failure, recovery, or cleanup behavior when it is part of the claim.

Before adding an example, confirm that it:

- Adds a distinct Jido contract, application pattern, or integration proof.
- Cannot be taught more clearly by extending an existing example.
- Has useful behavior that the offline suite can test.
- Belongs in Jido core examples rather than an ecosystem package or production
  guide.

Do not divide examples into Learn and Prove tracks. Put normal behavior,
validation, failure, recovery, and compatibility in the same sequence.

Small lessons should isolate one contract. Larger application examples can
combine many contracts when their composition is the subject of the example.

## Dogfood Jido core

Use examples as executable design probes. Implement the application with
current public Actions, Flows, Agents, Signals, Sessions, persistence, waits,
and telemetry before a new core abstraction is proposed.

Do not hide an awkward boundary with a private API, test-only callback, or
example-only runtime shim. A local fixture can replace an external service, but
it must keep the same Jido Flow and application boundary.

Use `Core Fit and Gaps` in advanced lessons for design decisions and
reproducible limits. Include only items that help the reader. Consider:

- Public contracts that compose cleanly.
- Repeated glue that might need a reusable helper.
- Missing public operations or unclear ownership.
- Persistence, portability, concurrency, recovery, or replay gaps.
- Weak error, telemetry, security, or testing contracts.
- Performance limits or control points that the application cannot express.

Classify each finding as application code, an ecosystem package concern, a
documentation gap, or a candidate Jido core change. Make each gap concrete and
reproducible. Link a new SDK finding from [the register](core_gaps.md).
Record the observed result, the affected lesson and the remaining decision.
Keep investigation history in the register. Link the resolution from the
lesson when it changes how someone should use the API.

## Learning order and scope

- Use the next available number. Do not reuse a retired lesson ID.
- Keep one index per level. Put proposed coverage in a project plan.
- Keep names and Signal types stable after an example is published.
- Update section READMEs and previous or next links after a move or renumber.
- Do not use a later chapter concept to explain an earlier chapter unless the
  dependency is explicit.
- The first-hour lessons extend one application across six lessons. Keep each
  lesson runnable and clear at its point in the sequence.
- Do not make one numbered example depend on private code from another
  numbered example.

## Action, Flow, and Agent authoring

Follow these rules:

1. Put the main Agent, Flow, or application module first in the primary source
   file.
2. Use `Jido.Joi` schemas at Agent, Action, Flow, Signal, and Plugin boundaries.
3. Use an inline Action or inline Flow step when only one owner uses the work.
4. Use a named Action when it is reused, needs a stable identity, is an
   extension point, or is the subject of the example.
5. Give every Flow an explicit `output` statement.
6. Add `output_schema` when it protects a concrete reusable result or teaches
   output validation. Do not add a broad schema only to fill the option.
7. Use JSON or direct definition forms only when the example teaches those
   forms.
8. Use `as:` for the main Agent routes that a reader calls.
9. Scope Signal types and sources to the section and example.
10. Use Action or Signal input for requested work.
11. Use execution context for runtime services and execution metadata.
12. Use Agent state for portable domain state.
13. Keep clients, callbacks, PIDs, ports, references, functions, and other
    temporary values out of Agent state, Signals, Sessions, Directives, and
    persisted values.
14. Do not call another `Jido.Action` module's `run/2` function directly. Use a
    Flow, an Agent route, or `Jido.Exec` so validation and instrumentation stay
    active.
15. Validate a complete external or model-selected plan before any side effect
    starts.
16. Give every retry, repair loop, tool loop, Map, and Iterate operation an
    explicit bound. Document the result when the bound is reached.
17. Return complete candidate Agent state. Keep post-commit effects in
    Directives and Plugin dispatch.
18. Use declarative topology when the lesson teaches declared topology. Do not
    add an Agent wrapper only to make topology look like another pattern.

Explain how Jido lowers one Action to a one-step Flow where that is the
subject of the lesson. Link to [Single Action](03_flow_execution/03_01_single_action/README.md)
when another lesson needs that detail.

## Communication and process boundaries

- Use Signals, replies, Directives, and declared connections for application
  communication.
- Do not use raw `send` or `receive` in reader-facing Action or Flow code.
- Raw messages are permitted in tests and local test support for deterministic
  barriers, monitors, and probes.
- Use bounded waits. If a test needs an intentional unbounded wait, prove that
  cancellation and cleanup always terminate it.
- Use stable `Jido.Agent.Address` values when work must survive a process change,
  passivation, or client reconnect.
- Do not store a process identifier as durable or browser-facing identity.

## Runtime inspection and control

Use public APIs such as `Jido.call/4`, `Jido.cast/3`, `Jido.submit/4`,
`Jido.status/3`, `Jido.AgentServer.status/2`,
`Jido.AgentServer.snapshot/2`, `Jido.AgentServer.cancel_turn/3`, and public
telemetry events when they fit the lesson.

Follow these rules:

- Keep the operation under test separate from the code that observes it.
- Do not inspect private process state or depend on undocumented messages,
  functions, tables, or runtime structure.
- Do not add a hidden command, observer callback, or blocking callback only to
  make a test pass.
- Put deterministic blockers and probes in local test support.
- Do not present test support as application architecture.
- Treat `Jido.AgentServer.Status` as operational state.
- Treat `Jido.AgentServer.Snapshot` as a complete private snapshot. Do not send
  it directly to a browser or external caller. Build an application-owned
  public projection.

If a documented behavior cannot be observed or controlled with a clean public
API, record a core gap. Do not hide the gap with an example adapter.

## AI and external services

- Default AI examples use a deterministic `Jido.AI.InferenceClient`.
- Keep the same Action and Flow path in offline and live modes.
- Live model, MCP, database, object-store, and other service runners are
  opt-in.
- State the required service, environment variables, setup, possible cost,
  timeout, and cleanup.
- Fail with a clear setup message when an opt-in requirement is absent.
- Never put credentials in source, fixtures, Signals, Flow input, Agent state,
  Sessions, Threads, tool results, snapshots, telemetry, or test output.
- Provider request `options` are normal Flow input. They are not a secret
  channel.
- Give model retries, fallback models, tool rounds, output repair, token use,
  elapsed time, and cost explicit bounds.
- Record the model and usage when a fallback model serves a request.
- Keep MCP client implementation in `jido_connect`. Jido core receives MCP
  tools through `Jido.AI.ToolSource`.

Memory, retrieval, guardrails, middleware, evaluation, multimodal operations,
compaction, and long-running Session management can be application Flows. Do
not invent a core API for the example. Use the implementation pressure to
identify a justified core gap.

## File layout

Use this layout:

```text
examples/
  support/                    # Stable code used by two or more sections

  NN_section/
    README.md
    support/                  # Stable code used by two or more examples here

    NN_MM_example/
      README.md
      example.ex              # Main reader-facing source
      example_test.exs        # Colocated integration proof
      demo.exs                # Optional executable runner
      support/                # Scaffolding local to this example
      fixtures/               # Local JSON, media, and other input data
```

Apply these placement rules:

- Keep reader-facing code in the numbered example directory.
- Keep first-class Agents, Flows, Plugins, adapters, and worker roles at the
  example root when they are part of the lesson.
- Put fake services, probes, barriers, and other scaffolding in local
  `support/`.
- Move code to section support only when two or more examples need one stable
  building block.
- Move code to `examples/support/` only when two or more sections need it.
- Use `Jido.Examples.Support.*` for shared support modules.
- Use specific role names. Do not create generic `Helpers` modules.
- Prefer small local duplication when it keeps a lesson self-contained.
- Keep fixture data beside its consumer.
- Split files by domain role, not by line count.
- Do not hide a role that the lesson teaches in a generic support file.

## README contract

Write for a developer who opened one lesson from a search result. Give
each numbered lesson a short `README.md`. Use the exact `## Read the code`
heading. The Explorer also shows this section above each source file.

1. **Title and result.** Name the task and show the visible change. Include
   a concrete input and its expected output, error or state.
2. **Run it.** Give the exact command from the project root. Include setup,
   the command for each runner and what the reader should see. A passing
   test count alone does not explain a result.
3. **Read the code.** Trace one request in execution order. Link the call
   site, the route or Flow, and the test that checks the result. Include
   direct links to the source and test in this section. Name the important
   functions, Signal types or steps.
   Explain which values cross each file boundary and where the state changes.
   For a small lesson, one paragraph is enough.
4. **Limits.** State the important failure, cleanup and recovery behavior.
   Distinguish candidate state from committed state. State which external
   behavior the local fixture cannot prove.
5. For an advanced lesson, explain ownership, persistence, retries and
   idempotency where they affect the result. Use the gap guidance above.

In `Read the code`, link every lesson file and each shared file the example
loads. Use relative Markdown links. Explain what each file supplies at its
first useful reference.
Separate reusable application code from setup, fixtures and test probes.
Link any test helper that hides important setup. Use the [support guide](support/README.md)
for common helpers. Avoid a second file list after the walkthrough.

Use previous and next links for a sequence. Label optional jumps by task.
Check the neighboring lessons after a move. Keep chapter summaries short.

### Comments in the source

- Put a short explanation beside a non-obvious handoff. Name the receiving
  function or step and its relative file path when it lives elsewhere.
- Explain why a decision matters. For example, state why a repeated call must
  keep its operation ID, or which test holds a worker before a crash.
- Do not paraphrase the next line, repeat the README or use line numbers.
  Do not add a comment when the function name and call site are sufficient.

See [Hosted Agent](00_start_here/00_05_hosted_agent/README.md) for a small
lesson and [Support Desk](24_application_patterns/24_09_support_desk/README.md)
for a request that crosses several modules.

## Behavior tests

Every supported example must have a colocated `*_test.exs` file with
`@moduletag :integration`.

The tests must:

- Use public Jido APIs.
- Prove the main README claim. Check the underlying result when a fixture
  supplies the final reply. Use an input that would expose the wrong result.
- Use a barrier or recorded events for concurrency claims. Ordered output
  alone cannot show that work overlapped.
- Cover the main success path.
- Cover the stated validation, failure, recovery, or cleanup path.
- Use deterministic adapters and explicit synchronization.
- Avoid `Process.sleep/1` and timing-only assertions.
- Confirm process and resource cleanup when the example starts children or
  external resources.
- Use unique IDs, namespaces, handler IDs, and temporary paths.
- Leave global application configuration as it was before the test.

Keep detailed core edge cases in `test/jido/`. Example tests must read as a
clear proof of documented behavior, not as a copy of the core test suite.

Run a focused example with:

```sh
mix test.examples examples/NN_section/NN_MM_example --warnings-as-errors
```

Run the full offline example suite after shared support, example discovery, or
more than one section changes:

```sh
mix test.examples.all --warnings-as-errors
```

## Executable runners

An offline `demo.exs` or `run.exs` must:

- Load its own reader-facing source and required public support files.
- Run from the repository root with the documented command.
- Avoid `test/support`, Mimic, ExUnit, and private test helpers.
- Produce one clear result and terminate.
- Return a nonzero exit status on failure.
- Need no credentials or network access.

Put live, paid, or external-service runners behind an explicit opt-in command.
Do not make an offline runner silently select a live provider.

## Inventory integrity

The folder tree is the source of truth for example inventory. Verify:

- Section and example IDs and order.
- Required README, source, and test files.
- README links and exact commands.
- Every supported example is included in `mix test.examples.all`.
- No stable example test is skipped.
- Every runner named in a README exists and runs.

Do not write manual example counts or dated pass totals in documentation unless
a tool generates and verifies them.

## Review checklist

1. Open the lesson from the chapter README. Follow its links without a search.
2. Trace one input to the assertion. Identify what to reuse and what to replace.
3. Keep reader-facing source self-contained and production-shaped.
4. Check schemas, explicit Flow output, bounds, portability, and cleanup.
5. Check support-file scope and remove private cross-example dependencies.
6. Check the README and `Limits`. Add `Core Fit and Gaps` where useful.
7. Run the focused example test and every documented runner.
8. Run `mix format --check-formatted`.
9. Run the full example suite when the change has shared scope.
10. After a move or removal, delete empty directories and verify all links.
    Run `mix test.examples examples/support/lesson_links_test.exs` to check
    the chapter index, lesson links and file references.
