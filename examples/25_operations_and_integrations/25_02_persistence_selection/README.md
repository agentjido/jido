# 25_02 Persistence adapter selection

This lesson validates explicit, disabled, and instance-owned persistence profiles.

## What you will learn

- A persistence profile combines a validated byte Store with a codec.
- Persistence selection is explicit and can be inherited from a Jido instance.
- Adapter validation does not prove service durability or availability.

## Read the code

Compare the three calls in the [test](persistence_selection_test.exs) with the
[adapter selection functions](persistence_selection.ex). Follow the store
configuration through explicit selection and inheritance. Check what the
disabled case returns.

## Run it

`mix test.examples examples/25_operations_and_integrations/25_02_persistence_selection --warnings-as-errors`

Expected result: ETS resolves locally with the default Term codec, `nil` stays
disabled, the inherited profile matches the live instance, and an invalid
adapter is rejected.

## Important behavior

An adapter declaration is shorthand for a profile with
`Jido.Persistence.Codec.Term`. ETS is an in-memory development and test Store.
It does not survive BEAM loss.

## Limits

This lesson does not contact Redis, S3, Ecto, or another external store.

## Core Fit and Gaps

The public persistence resolver makes adapter ownership clear. Each real
adapter must document atomic writes, uncertain outcomes, credentials,
availability, and cleanup.

[Previous: Production configuration](../25_01_production_configuration/README.md)

[Next: Credential boundaries](../25_03_credential_boundaries/README.md)
