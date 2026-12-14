# 10_02 Direct Connections

Explicit outputs form a local root → worker → sink → root pipeline.

## What you will learn

- How an explicit forward sends the request to a named Agent.
- How connections route new outputs between named Agents.
- How a transform creates a receipt Signal without an Action.

## Read the code

1. The [first test](direct_connections_test.exs) sends a request with value
   3 to the [root](direct_connections.ex). Find `forward to: agent(:worker)`.
2. The [worker](worker.ex) doubles 3 and emits a completion Signal.
   Follow the first connection to the [sink](sink.ex). Its transform
   returns a receipt. The second connection sends the receipt to the root.
3. The [runtime helper](../support/runtime.ex) waits for the root to record
   `completed == 6`. The root has committed twice. The worker and sink
   have each committed once.

## Run it

```sh
mix test.examples examples/10_declared_agent_topologies/10_02_direct_connections --warnings-as-errors
```

Expected result: the request commits at the root, the worker doubles its value, the sink transforms completion into a receipt, and the root commits the receipt. An incompatible destination is rejected. Owner shutdown stops all runtimes.

## Important behavior

```elixir
connections do
  connect "examples.topology.pipeline.completed", from: :worker, to: :sink
  connect "examples.topology.pipeline.receipt", from: :sink, to: :root
end
```

The root uses a route body with `forward to: agent(:worker)`.
An Action emits with `Jido.Agent.Directive.emit/1`. A transform route returns
`{:ok, signal}` or an error. Accepting input in an ordinary Action does not
automatically emit output.

Routes select the first matching handler. Connections select all matching
edges for the logical source and output type. Use distinct request and result
types to avoid an unintended cycle. Jido checks that destinations accept the
Signal type. Output production remains `:unchecked`.

## Limits

The root call confirms its own commit. Every destination commits a separate
Turn. Delivery uses best-effort casts. There is no pipeline transaction or
durable acknowledgement. Use the Bus lesson for counted broadcast.

Previous: [Named Agents](../10_01_named_agents/README.md) | Next: [Local Bus Broadcast](../10_03_bus_broadcast/README.md)
