# ADR 0032 Store Ecto Agent checkpoints in SQL rows

- Status: Proposed
- Date: 2026-12-18

## Context

A developer who investigates a stopped Agent needs its Address, revision,
state and last Turn status. A single encoded checkpoint makes this difficult
in SQL. A second table with a copy of that state can diverge from recovery.
The current pre-release permits a change to the Ecto storage format.

## Decision

Keep identity, revision checks, upgrades, topology and logical deletion in
`Jido.Persistence`. An internal Agent backend reads a logical record with
its write condition. It prepares the next representation before Jido pins
a namespace. A conditional write commits that representation once.

- Ecto uses one row in `jido_agents` per Address. A fresh write token protects
  each replacement, including a tombstone. SQL columns hold identity,
  revisions, state, Turn metadata and timestamps.
- The state column contains JSON. The recovery column stores the remaining
  checkpoint, type information and values that need a lossless representation.
  A read recombines the columns and validates the logical record.
- Other adapters use the existing binary Store. Ecto still uses that Store for
  namespace manifests, execution data and wakes. A Mesh authority converts
  the peer protocol to its local storage format.
- The namespace manifest pins the Agent layout. Migration 2 creates the
  schema. It does not copy pre-release Agent records.

## Consequences

An operator can query ordinary domain state with SQL. The host application
must protect access to these columns. Only Jido writes the rows. Direct
edits can bypass revision checks or invalidate recovery. Existing Ecto
installations need a fresh namespace or an explicit data conversion.
This decision leaves application-owned tables under their current owners.

## References

- [Ecto storage](../../guides/storage/ecto-persistence.md)
- [One owner for each state field](0019-one-owner-for-agent-state-fields.md)
- [SQL recovery and Mesh tests](../../test/jido/persistence/native_agent_test.exs)
