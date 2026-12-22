# 20_06 Evidence and evolving beliefs

A log says “Badge 7 opened the release room”. The panel can verify that
quote. Three reviewers say Ada held the badge. The log cannot identify
the person, so the panel keeps those statements as inferences.

## Run it

```sh
mix test.examples examples/20_context_and_memory_flows/20_06_evidence_and_beliefs --warnings-as-errors
```

One case shortens a log and omits a record. Only the quote from the
visible log changes a belief. The panel rejects text from the hidden
suffix, the omitted record and a different visible source.

## Read the code

The [tests](example_test.exs) select a prefix of each permitted record
with [`Evidence.visible_sources/2`](example.ex). Each limit counts
graphemes, so the cut keeps the last emoji sequence intact. Pass this
same map to the panel and to `Evidence.review/2`. Keep the full records
outside the reviewer.

A Reduce passes each claim and the current reviewer to `Consider`.
It sends a `release.evidence.claim` Signal. The Agent checks only the
named source. A speaker can supply a separate `quote` to support an
inference. Otherwise the Agent looks for the statement itself.

The Agent records the first exact match. `byte_start` is a zero-based
UTF-8 byte offset. `byte_length` counts bytes. To recover the quote from
a statement with a citation, use the same source version.

```elixir
%{source: id, citation: span} = statement
binary_part(state.evidence[id], span.byte_start, span.byte_length)
```

The tests recover a name with a combining mark and an emoji sequence from
both the prefix and the original. Only a statement that repeats the quote
verbatim enters `beliefs` with its source ID. A different statement can
keep the same citation as an inference. Repetition never adds evidence.

## Limits

The caller supplies finite lists and trusted source limits. A bad Signal
schema stops the Reduce. A missing or blank quote adds no belief. The
comparison preserves the original bytes, including Unicode normalization.
A match proves that the text appeared in the selected source. It cannot
prove that a fragment is complete, true or sufficient to support a
conclusion. This run keeps candidate state in memory.

## Core Fit and Gaps

The application owns source access, retention and belief revision.
The existing Flow, Agent and Signal APIs are sufficient. A persistent
application must keep the cited version to recover a span later.

Previous lesson [Long running agent](../20_05_long_running_agent/README.md)
