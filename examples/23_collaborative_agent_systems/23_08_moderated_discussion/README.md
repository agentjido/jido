# 23_08 Moderated discussion

Operations asks the build reviewer for a reply. The moderator accepts
the question and that reply. A duplicate, a reply from a third person
and an extra turn from operations stay out of the transcript.

## Run it

```sh
mix test.examples examples/23_collaborative_agent_systems/23_08_moderated_discussion --warnings-as-errors
```

The two accepted speakers meet the quorum. The silent stream stops
after three attempts with `:no_quorum`.

## Read the code

Follow the [question and three rejected attempts](example_test.exs)
into [Moderator.moderate/2](example.ex). The host takes a bounded
prefix of the request stream. The Reduce runs `Admit` in order.
Each request uses one attempt. Only accepted statements use a
speaker's allowance. A reply must name a prior question that invited
its speaker. The last step counts distinct accepted speakers.

## Limits

The host must authenticate the speaker IDs. Duplicate detection
covers accepted IDs for this run. The input source must yield each
item. A bound on item count cannot interrupt a blocked source. There
is no persisted state or retry.

## Core Fit and Gaps

The moderator owns the invitation and quorum rules. A Reduce carries
both counts and decisions. A separate process per speaker would be
useful only if the application needs independent speaker lifetimes.

Previous lesson [Peer deliberation](../23_07_peer_deliberation/README.md)
