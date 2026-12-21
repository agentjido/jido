# 20_06 Evidence and evolving beliefs

The record `ci-7` says the build passed. A reviewer can accept that
claim and cite its source. Three repetitions of “All customers
approved” leave the evidence and the reviewer's beliefs unchanged.

## Run it

```sh
mix test.examples examples/20_context_and_memory_flows/20_06_evidence_and_beliefs --warnings-as-errors
```

The first case records two sources. The second reports three
unsupported statements, including one that cites a real record with
the wrong text.

## Read the code

The [tests](example_test.exs) pass trusted records and a separate
stream of public claims to [Evidence.review/2](example.ex). A Reduce
passes the current reviewer and the next claim to `Consider`. It
sends a `release.evidence.claim` Signal. The Agent stores the
statement, checks the source and records a belief only when its
text matches the original record exactly. The next step receives the
updated Agent.

## Limits

The inputs are finite lists supplied by a trusted caller. Exact
comparison cannot verify a paraphrase or determine whether a source
is trustworthy. This run keeps candidate state in memory. A schema
error stops the Reduce. Repeated statements remain in the record.

## Core Fit and Gaps

Source trust and belief revision belong to the application. A map
of immutable records and a separate map of accepted beliefs are
sufficient for this exercise. A persistent deployment must decide
which records each model can read.

Previous lesson [Long running agent](../20_05_long_running_agent/README.md)
