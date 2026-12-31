# 11_18 Carry a Character through a checkpoint

Ada starts at age 28. Two assignments of 200 days advance her age to 29
and leave 35 days for the next year.

## Run it

Run `mix deps.get` once. Run the offline example from the repository root.

```sh
mix test.examples examples/11_built_in_capabilities/11_18_character --warnings-as-errors
```

## Read the code

[The test](example_test.exs) creates a [FieldGuide](example.ex) and calls
`finish_assignment/2`. It sends `jido.character.evolve` with the current
version and elapsed days. The Plugin updates only `:character`. The test
restores the first result, rejects negative days, then completes the second
assignment. Set `age_days` to zero to carry partial years.

## Limits

Only a trusted service should set the change permission. A direct command
returns a new Agent. Keep the result on success. The snapshot stays in
memory. This example makes no model calls.

[Previous example](../11_17_bus_receipts/README.md) ·
[Use a Character in an AI Agent](../../15_ai_agents/15_17_character/README.md)
