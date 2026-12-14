# 19_08 Non-AI Session use

This lesson uses Session and Thread values as portable history for a support case.

## What you will learn

- Session and Thread are generic value-model contracts, not AI-only storage.
- The application owns event kinds and its public projection.

## Read the code

The [test](non_ai_session_test.exs) opens `case-7` and assigns it to
the payments team. Follow both calls to [`SupportCase.record/3`](non_ai_session.ex).
Compare the ordered events with the metadata on the Session. The original
Session stays at revision 0. The recorded value survives encoding and decoding.

## Run it

`mix test.examples examples/19_sessions_and_conversations/19_08_non_ai_session --warnings-as-errors`

Expected result: two support events remain ordered and survive Session encoding.

## Important behavior

Append returns a new Session. The source remains unchanged.

## Limits

This is an event history value, not an event store. It does not provide
concurrent writer control, subscriptions, or retention policy.

## Core Fit and Gaps

The generic Session and Thread contracts compose without AI APIs. Storage,
authorization, and event-schema evolution remain application concerns.

[Previous: Persistence and restoration](../19_07_persistence_and_restoration/README.md)
