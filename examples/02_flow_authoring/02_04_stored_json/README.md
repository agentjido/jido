# 02_04 Stored JSON

A trusted Catalog encodes and decodes one Flow as a portable JSON document.

## What you will learn

- How `Jido.Codec` stores a Flow through `Jido.Catalog` references.
- How an unknown Action reference returns a structured issue.

## Read the code

Follow the stored document through [`decode/0`](stored_json.ex). The
[test](stored_json_test.exs) compares it with the original Flow and checks that
the only component is `echo`.

## Run it

`mix test.examples examples/02_flow_authoring/02_04_stored_json --warnings-as-errors`

Expected result: the trusted document restores the canonical `echo` Flow, and
an untrusted target is rejected.

## Important behavior

The document stores trusted references. It does not store or evaluate Elixir
source code. `Jido.Catalog.Discovery.bundled_codec/2` selects the exact Flow
reader without a published Catalog or codec index. Decode uses the explicit
Catalog from the application.

## Limits

Catalog trust and document transport remain application responsibilities.
The bundled selector supports only the Agent and Flow document types and
versions that ship with this Jido release. Application codecs still use an
explicit codec module or the published codec index.

[Previous: DSL Flow](../02_03_dsl_flow/README.md) |
[Next: Authoring Equivalence](../02_05_authoring_equivalence/README.md)
