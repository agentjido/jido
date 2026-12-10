---
name: kata-docs-align
description: Align Jido core's inline API documentation, ExDoc guide table of contents, and module groups in one checked run. Use when the maintainer invokes kata-docs-align to find and fix documentation drift across the package. Keep a mix of Livebooks and written guides.
metadata:
  schema: kata.skill/v1
  subject: jido-documentation
  practice: align
  object: package-documentation
  profile: coordination
  authority: local-write
  consumes: "repository-instructions, documentation-coverage-report, public-api, guide-inventory"
  produces: "aligned-documentation, findings-report, verification-evidence"
---

# Align Jido Documentation

`$kata-docs-align` starts one run for the Jido core package. Find and fix drift
in public API docs, the guide table of contents, and ExDoc module groups. Return
the local changes, evidence from the checks, and any findings still open.

## Establish the baseline

1. Work from the checkout of `agentjido/jido`. From the Jido workspace root,
   use `jido_core/jido`. Read its `AGENTS.md` and any instructions for the
   affected paths. Check the origin, branch, status, and staged and unstaged
   diffs. Record existing edits and preserve them during the run. Use temporary
   files for the run record, reports, and generated docs.
2. Run `MIX_ENV=dev mix doctor --full`. If Doctor is unavailable as a Mix task,
   run `sh .agents/skills/kata-docs-align/scripts/doctor.sh --full`. Save the
   report and exit status. A report with failed coverage checks is a baseline.
   If the command cannot produce a report, record the error and continue the
   source review. Use the package's setup instructions for missing dependencies.
3. Run `mix docs --no-open -f html --warnings-as-errors --output <temp-dir>` in
   the dev environment. Inventory published modules and guides, any warnings,
   and the public API entry points used in guides. Read current code, tests,
   and accepted contracts to check behavior. Use Doctor to find documentation
   gaps. Check guide accuracy, links, and navigation separately.
4. Compare `guide_toc/0` in `mix.exs` with the files in `guides/` and the built
   sidebar. Find duplicate paths, titles that do not match the content, slug
   collisions, missing or unlisted files, stale links, and gaps in the reader's
   path. The list can contain planned guides that ExDoc skips when files are
   absent. Check which entries are intentional backlog and which need repair.
   Compare `groups_for_modules` with the actual published API modules. Record
   a missing grouping configuration as a finding.

## Define the structure

Use GPT-6.2 Sol with `xhigh` reasoning for the structure. If the active agent
has those settings, do this step in the current run. Otherwise, use a Codex
subagent with `model: gpt-6.2-sol` and `reasoning_effort: xhigh`. Give it the
baseline and a read-only scope. If the host has no subagent route, use an
ephemeral, read-only Codex CLI run from the package root. Pass the structure
brief on standard input.

```sh
codex exec --ephemeral --sandbox read-only -m gpt-6.2-sol \
  -c 'model_reasoning_effort="xhigh"' -
```

Make one plan for all three surfaces. For each finding, record the source
evidence, an affected path or API, the repair or reason to defer it, and its
check. Specify the guide paths, titles, order, audience, and format. Map each
published API module to a group and review pattern overlap and ExDoc's group
order. Specify what belongs in inline API docs and which guide teaches each
larger task. Keep names consistent across them. Continue with independent
checks if the requested model is unavailable. Keep the structure step open
and report the model error.

Keep the explicit guide list. Use `.livemd` for lessons that the reader runs
cell by cell. Use `.md` for concepts, reference, and procedures that the reader
uses without a notebook. Keep both formats in the published set. Keep existing
paths and formats where they still serve the reader. When a published path must
change, update its links and preserve its published URL with an ExDoc redirect
where appropriate.

## Apply the plan

Work through the findings in related batches. Edit inline `@moduledoc` and
`@doc` text to match the current API, including inputs, results, errors, and
examples where relevant. Review intentional `@doc false` and `@moduledoc false`
entries, generated functions, and other Doctor false positives before changing
them. Keep intentional visibility and coverage settings. Limit source edits to
documentation. Update `guide_toc/0` and `groups_for_modules` in the docs config
in `mix.exs`. Keep guide publication explicit and group names useful to readers.

Use the [Claude guide-writing handoff](references/claude.md) for each batch of
new or revised guides. Give Opus 5.5 the paths, formats, checked API facts, and
expected reader results from the structure plan. Keep `mix.exs` and inline
documentation edits with the coordinating agent. Check Claude's diff and use
the same requested model for guide corrections. If the writer is unavailable,
continue any independent repairs and report the guide files still open.

Keep this invocation active through the checks. Follow long commands and writer
sessions in short polls. Give progress updates when a batch passes, a new issue
changes the plan, or work needs the maintainer. Continue the next ready batch
until the whole scope passes or only blocked findings remain. Keep commits,
pushes, and publication outside this run unless separately authorized.

## Check and return

1. Rerun Doctor with the baseline command and configuration. Compare the
   reports. Account for every remaining relevant gap and check for new
   findings. Record existing failures and any tool limits with evidence.
2. Rebuild ExDoc with the baseline command. Inspect the generated sidebar and
   API reference. Check that every guide to be published appears once in its
   intended section, that both formats appear, and that every public module
   appears in its intended group. Compare the configured guide list with disk
   again because ExDoc silently skips missing paths in Jido's table of contents.
   Check local links, anchors, redirects, and public API references.
3. Run changed executable examples against the checkout. For a Livebook, check
   the cells in order with its setup and prerequisites. Use package tests or
   temporary scripts for reproducible offline checks. Use a live service only
   when authorized. Record which examples ran and any untested cells or claims.
   Run focused package checks and `mix format --check-formatted`.
4. Inspect the final Git diff, including new files, against the initial state.
   Correct findings that fail a check and rerun the affected checks. Return the
   findings and their dispositions, changes to navigation, Doctor before and
   after results, exact validation results, and any remaining blocker and its
   cause. State whether alignment is complete. A failed or unavailable check
   still needs a reported disposition.
