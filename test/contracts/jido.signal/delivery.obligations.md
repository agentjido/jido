---
modules:
  - Jido.Signal.Bus
  - Jido.Signal.Bus.DurableSubscription
  - Jido.Signal.Bus.RecordedSignal
  - Jido.Signal.Bus.Selector
  - Jido.Signal.Bus.Server
  - Jido.Signal.Bus.Store
  - Jido.Signal.Bus.Store.Memory
  - Jido.Signal.Bus.Subscriptions
  - Jido.Signal.Bus.Subscriptions.Runtime
  - Jido.Signal.Bus.Subscriptions.Subscriber
  - Jido.Signal.Dispatch
  - Jido.Signal.Dispatch.Adapter
  - Jido.Signal.Dispatch.Bus
  - Jido.Signal.Dispatch.Http
  - Jido.Signal.Dispatch.LoggerAdapter
  - Jido.Signal.Dispatch.PidAdapter
  - Jido.Signal.Dispatch.PubSub
  - Jido.Signal.Dispatch.Target
---

# Signal delivery obligations

## Purpose

Protect local Signal Bus publication, selection, durable subscriptions,
storage cursors, and synchronous Signal Dispatch adapters and boundaries.

## Obligations

### jido.signal.delivery.I1 — Ordered local Bus publication, selection, isolation, and cleanup

- **scope:** `Jido.Signal.Bus`, `Jido.Signal.Bus.Server`, `Jido.Signal.Bus.Selector`, `Jido.Signal.Bus.Subscriptions*`
- **must:** Publish Signals in order to local subscribers matched by type path (including Signal modules) and optional exact `source` and `subject` selectors without allocating routing errors on misses. Keep default Bus keys distinct by resource type and scope in Jido.GlobalRegistry, preserve custom Registry behavior, reject remote targets and malformed inputs without crashing the Bus, and remove exited or unsubscribed targets cleanly while preserving remaining subscribers.
- **kind:** ordering
- **status:** active

### jido.signal.delivery.I2 — Durable Bus subscriptions, cursor acknowledgement, and Store contract

- **scope:** `Jido.Signal.Bus.DurableSubscription`, `Jido.Signal.Bus.RecordedSignal`, `Jido.Signal.Bus.Store`, `Jido.Signal.Bus.Store.Memory`
- **must:** Deliver one recorded Signal at a time per durable subscription, advance cursors only on acknowledgement from the owning subscriber, retain and redeliver unacknowledged records across target exit or detach, block eviction of records needed by active durable cursors, enforce atomic cursor ordering and normalized `Store` callbacks, and return timeout errors when a Store stalls.
- **kind:** ordering
- **status:** active

### jido.signal.delivery.I3 — Ordered synchronous Dispatch validation, adapters, and scope inheritance

- **scope:** `Jido.Signal.Dispatch`, `Jido.Signal.Dispatch.Adapter`, `Jido.Signal.Dispatch.Target`, and built-in adapters (`Bus`, `Http`, `LoggerAdapter`, `PidAdapter`, `PubSub`)
- **must:** Validate and normalize single or nested target tuples with adapter Joi schemas before ordered synchronous delivery, reject unloaded or invalid adapters and remote PIDs, preserve explicit and inherited Bus instance scopes, and aggregate multi-target delivery errors in target order.
- **kind:** functional
- **status:** active

### jido.signal.delivery.I4 — Safe Dispatch boundary redaction, error normalization, and transport hygiene

- **scope:** `Jido.Signal.Dispatch`, `Jido.Signal.Dispatch.Http`, `Jido.Signal.Dispatch.LoggerAdapter`
- **must:** Normalize dispatch and transport failures into structured `Jido.Error` values, emit telemetry with redacted URL credentials and query strings, reject unsafe HTTP URLs and headers, and redact sensitive values and compound keys before logging.
- **kind:** security
- **status:** active
