# 23_07 Peer deliberation

Two reviewers decide whether to release a build. Operations votes to
defer in round one. In round two both approve. Only the public
statements go into the transcript.

## Run it

```sh
mix test.examples examples/23_collaborative_agent_systems/23_07_peer_deliberation --warnings-as-errors
```

Check the round count and the ballot for each ID. One missing vote
returns `:incomplete`. A complete split after the last round returns
`:no_consensus`.

## Read the code

Start with the [two-round test](example_test.exs). It calls
[Panel.seat/2 and Panel.run/2](example.ex) to give each reviewer a
stable ID and a voting rule. `deliberation/0` builds an Iterate over
the `Round` Flow. Its Reduce adds one statement at a time in seat
order. Its Map sends each reviewer the same discussion in a
`release.panel.vote` Signal. `Jido.Agent.cmd/3` returns a new Agent.

The inline tally keeps successful ballots by ID, checks for missing
votes before checking agreement and returns the next roster. The
second round reads the votes from the new Agents. Compare the first
reviewer's initial and final vote lists.

### Update the roster between speakers

The [one-round variant](between_speakers.ex) uses the same Agents
and tally. Follow the [ordered turn test](between_speakers_test.exs).
Operations requests a rollback check. Build sees the request and
confirms it. Reading the initial Agent twice would produce two
requests.

- The input order contains stable reviewer IDs. The Reduce reads
  each current Agent from the accumulator's roster by ID.
- The child Flow publishes a statement, maps a hearing Signal over all
  reviewers, then replaces each Agent by ID before the next turn.
  A pass supplies an empty list. The speaker can still hear later turns.
- The transcript contains only speakers and public rollback status.
  Private state and votes stay with the roster and tally.
- The ballot Map can run two calls at once. The test holds the first
  worker until the second exits. Only that test puts an observer in
  execution context. The roster contains no worker or observer IDs.

## Limits

The panel accepts one to twelve distinct seats and one to five rounds.
A ten-second execution deadline bounds this in-memory example. The
application owns the candidate Agents and the private ballot map.
Return only the outcome and public statements to spectators.
Nothing survives a restart.

## Core Fit and Gaps

The voting threshold is an application rule. It makes the change of
vote predictable. It cannot measure persuasion. The Flow owns the
discussion order and stop rule. Each reviewer owns its own state.

Previous lesson [Nested organization](../23_06_nested_organization/README.md)

Next lesson [Moderated discussion](../23_08_moderated_discussion/README.md)
