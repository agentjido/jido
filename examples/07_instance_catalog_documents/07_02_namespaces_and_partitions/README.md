# 07_02 Namespaces and partitions

Use the same Agent ID safely in separate application and tenant scopes.

## What you will learn

- A stable identity is the exact `{namespace, partition, id}` tuple.
- One instance accepts only Addresses from its bound namespace.
- Separate partitions keep state and processes independent.

## Read the code

Follow `InstanceIsolation.address/3` in the [test](isolation_test.exs) to the
[Address builder](isolation.ex). Keep the ID `counter` and change the partition
from `team-a` to `team-b`. Compare both counts before you change the instance.

## Run it

`mix test.examples examples/07_instance_catalog_documents/07_02_namespaces_and_partitions --warnings-as-errors`

Expected result: three `counter` Agents commit independent counts of 2, 1,
and 1. A cross-namespace create request fails.

## Important behavior

Namespace and partition scope identity. They do not grant access.

## Limits

This lesson uses local instances. It does not prove distributed placement or
tenant authorization.

Previous: [Instance configuration](../07_01_instance_configuration/README.md) | Next: [Stable Address and process replacement](../07_04_logical_identity/README.md)
