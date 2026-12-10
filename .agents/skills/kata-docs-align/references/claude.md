# Guide writing with Claude

Use `$claude` from the Jido package root. Read the Claude skill and use its
runner in edit mode with `--model claude-opus-5-5`. Use the path from the
installed skill. On Mike's checkout, the skill is at
`/Users/mhostetler/Source/Skills/local/skills/claude/SKILL.md` and the runner is
`scripts/run.py` relative to it.

If the host cannot invoke a skill directly, follow the `$claude` procedure and
pass the brief to the runner. Replace the bracketed fields before starting.

```sh
python3 "$claude_runner" --model claude-opus-5-5 --edit <<'CLAUDE_GOAL_EOF'
Write or revise the specified Jido guides in ASD-STE100 Simplified Technical
English. Read AGENTS.md and [applicable project instruction paths] first.

Allowed files and formats: [exact guide paths, each with .md or .livemd]
Reader and task: [audience, prerequisites, expected result, guide order]
Verified API and examples: [source and test paths, exact names and outcomes]
Navigation: [titles and links from the structure plan]
Checks: [offline commands or examples to check and expected results]

Preserve pre-existing edits. Edit only the allowed files. Keep the assigned
formats. For Livebooks, give a setup cell, run order, and expected results.
Follow the permission limits of this task. Leave Git state, dependencies,
mix.exs, inline docs, and external systems alone. Report changed files, checks
and results, and the evidence for any open finding.
CLAUDE_GOAL_EOF
```

Give the command a short initial tool yield. Poll the same session through
exit. Read `result.json` from the run directory and verify the edits in the
checkout. Use the runner's logs to diagnose a failure. If authentication is
missing, report that Claude needs `claude auth login`. If the model is
unavailable, keep the model assignment and report the error. Record the
unfinished guide batch and continue independent work.
