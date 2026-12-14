# 07_07 Codec documents

Store a trusted Agent definition and its logical address as separate bounded
documents.

## What you will learn

- `Jido.Codec` routes a versioned Agent definition through a trusted Catalog.
- `Jido.Agent.Address` has a separate exact public representation.
- Complete-document byte, duplicate-key, and nesting limits apply before use.

## Read the code

The [test](codec_documents_test.exs) builds an Address for `agent-7` in
`tenant-a`. Follow both encoders in the [codec example](codec_documents.ex).
Compare each decoded value with its source to see what belongs in the
definition and what belongs in the Address.

## Run it

`mix test.examples examples/07_instance_catalog_documents/07_07_codec_documents --warnings-as-errors`

Expected result: the definition and Address round trip. Oversized, duplicate-key,
and deeply nested documents fail with explicit reasons.

## Important behavior

The Catalog resolves only installed trusted targets. A stored document does
not install code or grant permission to run it.

## Limits

The codec does not upgrade old documents automatically. Application code owns
version selection and migration.

## Core Fit and Gaps

Definition codecs, Catalog references, stable Agent Addresses, and document
limits compose through public APIs. The application must still define which
Catalog entries are allowed for each stored-document source. This is an
authorization policy, not a Codec responsibility.

`Jido.Catalog.Discovery.bundled_codec/2` selects the exact Agent or Flow reader
from the stored document type and version. It reads no published state. The
selector does not authorize Catalog entries. The application still supplies
the explicit trusted Catalog for decode.

Previous: [Portable values](../07_06_portable_values/README.md) | Next: [Application supervision](../07_08_application_supervision/README.md)
