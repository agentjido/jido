"""Recognize plain ExUnit edits. All other changes use the full Elixir planner."""

import json
import os
from pathlib import Path
import re
import subprocess


def git(*args):
    return subprocess.check_output(["git", *args]).decode()


def sha(value):
    if not re.fullmatch("[0-9a-f]{40}", value) or value == "0" * 40:
        raise ValueError("missing revision")
    return value


def revisions(event, doc, revision):
    if event == "push" and doc["ref"].startswith("refs/heads/") and doc["after"] == revision:
        return sha(doc["before"]), revision
    if event == "pull_request":
        pr = doc["pull_request"]
        base, head = sha(pr["base"]["sha"]), sha(pr["head"]["sha"])
        if git("show", "-s", "--format=%P", revision).strip() == f"{base} {head}":
            return sha(git("merge-base", "--all", base, head).strip()), head
    raise ValueError("unknown comparison")


def plain(path):
    if not re.fullmatch(r"test/(?:[A-Za-z0-9_-]+/)*[A-Za-z0-9_-]+_test\.exs", path):
        return False
    if set(path.split("/")) & {"support", "fixtures", "external", "perf"}:
        return False
    text = Path(path).read_text(encoding="utf-8")
    if re.search(r":(?:offline_proof|scxml_conformance|bench|throughput)\b", text):
        return False
    # Leave custom cases, inherited suites and tagged commands to test.select.
    uses = re.findall(r"^\s*use\s+([^\s,]+)", text, re.M)
    tags = re.findall(r"^\s*@(?:module|describe)?tag\s+(\S+)", text, re.M)
    return uses == ["ExUnit.Case"] and all(tag == ":tmp_dir" for tag in tags)


def plan(event, doc, revision):
    base, head = revisions(event, doc, sha(revision))
    paths = git("diff", "--no-renames", "--name-only", "-z", base, head, "--").split("\0")[:-1]
    if not 1 <= len(paths) <= 30 or re.search(r"(?:^|\0)(?:120000|160000) ", git("ls-files", "-s", "-z")):
        return
    if not all(plain(path) for path in paths):
        return
    args = " ".join(paths)
    command = f"mix format --check-formatted\nmix compile --warnings-as-errors\nmix test.select --ci --run {args}"
    note = [f"{base}..{head} testing {revision}", *map(json.dumps, paths), f"mix test {args}"]
    note.extend(f"{path} - test edit" for path in paths)
    return {"mode": "selected", "command": command, "note": "\n".join(note)[:12000]}


if __name__ == "__main__":
    env = os.environ
    try:
        event = json.loads(Path(env["GITHUB_EVENT_PATH"]).read_bytes())
        result = plan(env["GITHUB_EVENT_NAME"], event, env["GITHUB_SHA"])
    except (OSError, ValueError, KeyError, TypeError, subprocess.CalledProcessError):
        result = None
    if result:
        with open(env["GITHUB_OUTPUT"], "a") as out:
            print("mode=selected", file=out)
            for key in ("command", "note"):
                print(f"{key}={json.dumps(result[key])}", file=out)
