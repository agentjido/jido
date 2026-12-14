# 24_03 Runtime Subscription

A stateful Plugin keeps desired subscriptions in committed state and rebuilds
replaceable input resources after a restart.

## What you will learn

- How typed Plugin Directives change committed Plugin state.
- How a Plugin runtime reconstructs resources from committed state and version.
- How replacement rejects a stale resource and cleans the old process.

## Read the code

Start at state version 0 in the [test](subscription_test.exs). Follow the
desired subscriptions from the [Agent](subscription.ex) to the [Plugin
runtime](subscription_plugin.ex). Compare resource generations 1 and 2 before
checking recovery.

## Run it

```sh
mix test.examples examples/24_application_patterns/24_03_runtime_subscription --warnings-as-errors
```

Expected result: a subscription commits, resource replacement rejects the old
handle, and a restarted Plugin runtime reconstructs the same subscription and
state version. Agent shutdown stops the replacement resource.

## Important behavior

The desired subscription is committed Plugin-owned Agent data. `Jido.Plugin.Init`
gives each runtime generation one matching committed state and state version.
The runtime handle is temporary. A stale handle cannot submit input after a
new generation replaces it. The Agent owns the runtime and all its resources.

## Limits

The external subscription service is a local deterministic process. Provider
replay, duplicate event IDs, retry policy, and network errors are not part of
this example.

Previous: [Inbox](../24_02_inbox/README.md) |
Next: [Purpose Loop](../24_04_purpose_loop/README.md)
