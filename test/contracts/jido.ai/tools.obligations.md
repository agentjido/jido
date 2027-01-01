---
modules:
  - Jido.AI.RequestPolicy
  - Jido.AI.Skill
  - Jido.AI.ToolResult
  - Jido.AI.ToolSource
  - Jido.AI.Toolset
  - Jido.AI.Browser
  - Jido.AI.Browser.Address
  - Jido.AI.Browser.Fetch
  - Jido.AI.Browser.Policy
  - Jido.AI.Browser.Search
  - Jido.AI.Browser.Transport
---

## Purpose

Protect AI tool capability selection and result projection. This component
owns the static Action allowlist, trusted runtime sources, request-level
selection, tool argument validation, portable execution identity, and bounded
model-visible results. It does not own ReAct routing or approval waits.

## Obligations

### jido.ai.tools.I1 — Protected static allowlist

- **scope:** `Jido.AI.Toolset`
- **must:** Accept ordered Jido Action and Flow modules in an Agent definition. Return a tagged error for malformed lists, duplicate modules, or duplicate model tool names.
- **kind:** security
- **status:** active

### jido.ai.tools.I2 — Trusted dynamic sources

- **scope:** `Jido.AI.ToolSource.load/1`, `run/3`
- **must:** Load dynamic tools only from the trusted `jido_ai_tool_sources` execution context. Validate the source behavior and keep request data unable to add a capability.
- **kind:** security
- **status:** active

### jido.ai.tools.I3 — Request policy only reduces capability

- **scope:** `Jido.AI.Toolset.select/2`, `narrow_policy/2`, `Jido.AI.RequestPolicy`
- **must:** Apply Agent policy before the selected root Flow reads the request in direct and live commands. Preserve Agent instructions and limits, and keep review for Agent-reviewed tools that remain visible. Keep sequential execution if either the Agent or the request requires it. A request cannot relax the Agent review scope or change terminal denial to continuation. Disabling optional tools removes their inherited review. Use the selected Toolset for the model context and provider options. Reject unknown tool names.
- **kind:** security
- **status:** active

### jido.ai.tools.I4 — Calls validate before execution

- **scope:** `Jido.AI.Toolset.resolve_call/2`, `validate_call/2`
- **must:** Resolve a call by exact model tool name and validate or coerce its arguments through the selected Action, Flow, or dynamic definition before execution.
- **kind:** functional
- **status:** active

### jido.ai.tools.I5 — Portable source and tool identity

- **scope:** dynamic source configuration, resolved execution data, tool observations
- **must:** Reject process-local or non-canonical source data. Store portable source execution data and a stable tool identity without storing executable callbacks in the graph.
- **kind:** persisted-format
- **status:** active

### jido.ai.tools.I6 — Bounded structured and content-part results

- **scope:** `Jido.AI.ToolResult`
- **must:** Keep local result data separate from bounded model content. Preserve valid ReqLLM content parts, including inline images and files, and result metadata through tool result serialization. Replace oversized or invalid content with a safe portable result.
- **kind:** security
- **status:** active

### jido.ai.tools.I7 — Bounded browser access

- **scope:** `Jido.AI.Browser`, `Jido.AI.Browser.Policy`, `Jido.AI.Browser.Address`, `Jido.AI.Browser.Transport`
- **must:** Expose browser Actions through the Agent tool path. Filter search results by the host and Agent allowlists. Check the destination before each page connection and redirect. Pass only a checked public address to the page transport. The default transport connects to that address. A custom page transport comes from trusted host configuration and must honor the checked address. Bound responses by time and bytes. Use plain text by default and apply the same limits when the host opts into Markdown.
- **kind:** security
- **status:** active
