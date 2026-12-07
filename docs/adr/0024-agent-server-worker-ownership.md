# ADR 0024 — Assign AgentServer Worker responsibilities

- Status: Accepted
- Date: 2026-12-06

## Context

`Jido.AgentServer.Worker` uses a state machine to run Turns and manage a
resident Agent. State changes, task deadlines, and public views need clear
owners. A durable Turn can run several storage operations with the same
Turn ID.

## Decision

Keep event routing in `Worker`. Use `Control` for activation control
requests, `Activation` for admission state and idle residency, and
`Turns` for the Turn queue and transitions. Use `Projection` to build
status, snapshots, replies, and effect contexts from Worker state.

Use `Execution` to start and stop operation tasks. Attach each durable
storage timeout to its task reference. Cancel the timer when that task
completes or stops. Handle an expiry only while its task is the active
operation.

## Consequences

A late timeout message from a completed storage operation leaves later
operations alone. If the active storage operation expires, the Worker
still marks the activation for reconciliation.
