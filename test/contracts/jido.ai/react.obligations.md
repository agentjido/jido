---
modules:
  - Jido.AI.Reasoning.ReAct
  - Jido.AI.Reasoning.ReAct.Guards
  - Jido.AI.Reasoning.ReAct.ToolRound
  - Jido.AI.Reasoning.ReAct.Actions.Advance
  - Jido.AI.Reasoning.ReAct.Actions.AdvanceLoop
  - Jido.AI.Reasoning.ReAct.Actions.Initialize
  - Jido.AI.Reasoning.ReAct.Actions.DecideNext
  - Jido.AI.Reasoning.ReAct.Actions.DetectToolCycle
  - Jido.AI.Reasoning.ReAct.Actions.ExecuteTool
  - Jido.AI.Reasoning.ReAct.Actions.ExpandNext
  - Jido.AI.Reasoning.ReAct.Actions.RecordToolResults
  - Jido.AI.Reasoning.ReAct.Actions.RequestToolReview
  - Jido.AI.Reasoning.ReAct.Actions.ResolveToolReview
  - Jido.AI.Reasoning.ReAct.ModelRound
  - Jido.AI.Reasoning.ReAct.ToolReview
---

## Purpose

Protect the standard ReAct graph. This component owns model-to-tool routing,
validated parallel and sequential tool execution, approval waits, repeated-call repair,
durable tool-attempt observations, and ReAct limits. It uses the shared turn,
model-execution, conversation, and tools components.

## Obligations

### jido.ai.react.I1 — Validated tool execution

- **scope:** `Jido.AI.Reasoning.ReAct.Actions.ExpandNext`, `ExecuteTool`
- **must:** Resolve every requested tool through the selected Toolset before execution. Execute only validated calls. Give the Action the original model call ID in `context[:jido_tool_call_id]`, including after review and restart. Replace any caller value for that key. Return a safe tool error for an Action, Flow, or source failure.
- **kind:** functional
- **status:** active

### jido.ai.react.I2 — Deterministic tool order

- **scope:** ReAct tool-call Flow expansion and result recording
- **must:** Validate the entire batch before any call starts. By default run independent graph Actions. For sequential execution, finish each Action and recheck the elapsed time before the next can start, including after review and recovery. Append results in model order in both modes.
- **kind:** ordering
- **status:** active

### jido.ai.react.I3 — Approval precedes reviewed execution

- **scope:** `Jido.AI.Reasoning.ReAct.ToolReview`, review Actions
- **must:** Suspend before a reviewed tool executes, accept only the matching wait decision, record the request and decision, and execute only after approval. Use the same duration for the published expiry estimate and the durable timer. In per-call mode, wait in sequence and bind the decision to the request, run, review, round, position and provider ID, including across restart. Only explicit denial with continuation enabled can substitute a refusal for a reviewed call. Preserve the call position during dispatch. Stop before the next wait when time runs out.
- **kind:** ordering
- **status:** active

### jido.ai.react.I4 — Durable resume uses saved checkpoints

- **scope:** ReAct Flow waits and durable AgentServer resume
- **must:** Resume the same saved graph and Turn after restart. Retain the same review wait identity. If the ReAct Iterate has no saved result, resume from the start of that component. Reuse a confirmed tool receipt at the same run, tool round, and position when the validated call matches, even if its provider call ID changes. Reject a changed call at an existing position. A lost process can repeat work that had no confirmed receipt.
- **kind:** persisted-format
- **status:** active

### jido.ai.react.I5 — Repeated tool cycles request repair

- **scope:** `Jido.AI.Reasoning.ReAct.Actions.DetectToolCycle`
- **must:** Detect consecutive tool-call batches with the same names and arguments, ignore provider call IDs, count the cycle, and add one model repair instruction.
- **kind:** functional
- **status:** active

### jido.ai.react.I6 — One durable observation per tool attempt

- **scope:** `Jido.AI.Reasoning.ReAct.Actions.RecordToolResults`
- **must:** Append one versioned `ai_tool_attempt` record for each executed or skipped call with identity, input, status, bounded output, content parts, error, timing, effects count, round, and review state. Record human refusal as skipped and denied, retain its position, count it once, and exclude private reviewer text from model context.
- **kind:** persisted-format
- **status:** active

### jido.ai.react.I7 — Tool limits stop new work

- **scope:** `Jido.AI.Reasoning.ReAct.Actions.DecideNext`, `ResolveToolReview`
- **must:** Enforce configured tool-round and total tool-call limits before a new tool batch starts and return a stable blocked result when a limit is reached. Accept limits up to 64 model calls, 32 tool rounds, and 64 tool calls. Record the matched approval and check the original Turn resource limits again, including after recovery. If a limit is reached, block with `:limits` before any tool starts.
- **kind:** functional
- **status:** active

### jido.ai.react.I8 — Provider options have no hidden generation limits

- **scope:** `Jido.AI.Reasoning.ReAct`
- **must:** Keep omitted provider options empty. Preserve a supplied partial options Map without adding a hidden token, timeout, or temperature value. Runtime budgets remain separate from provider generation options.
- **kind:** functional
- **status:** active

### jido.ai.react.I9 — Terminal loop state carries one Turn

- **scope:** ReAct loop initialization, completion, and review
- **must:** Keep the Turn in the terminal decision and omit the redundant top-level Turn. Preserve the Session, outcome, and effects used by the continuation. The fixed loop and public ModelRound produce the same result for one guarded model call.
- **kind:** functional
- **status:** active

### jido.ai.react.I10 — Agent guard Actions apply through durable resume

- **scope:** `Jido.AI.Reasoning.ReAct.Guards` and stock ReAct
- **must:** Apply an Agent input guard before model work and an Agent output guard before saving or publishing final reply content. Retain both targets across a tool-review wait. Send progress without provider chunks when there is an output guard. Dispatch approved output after the hosted Agent commits. Exclude rejected reply content from the committed Session.
- **kind:** ordering
- **status:** active

### jido.ai.react.I11 — A tool guard can reject one call or result

- **scope:** ReAct tool guards, execution receipts and ordered tool observations
- **must:** Run optional tool guards after validation and approval. A call rejection skips execution. A result rejection preserves effects and withholds the output before storage. Return one bounded error at the original position with the current call ID. Record the stage and execution status. Reuse confirmed decisions across restart. Apply cycle checks and budgets. Stop the Turn on guard failure.
- **kind:** functional
- **status:** active

### jido.ai.react.I12 — Prepare one open context per attempt

- **scope:** The optional Agent function `jido_react_context/2` in standard ReAct
- **must:** Apply the named transform once to each new projection before inference. Keep its changes out of the source Thread. Reject invalid results before calling the provider. Retain the Agent's policy through review. Preserve tool guards, model and tool limits, cycle checks and the default path without a transform.
- **kind:** functional
- **status:** active
