# 05_11 Secure Signal

Two Plugins verify encrypted input before decryption and encrypt a reply before
it is signed.

## What you will learn

- How Plugin order protects secure Signal admission and dispatch.
- How decrypted data stays in a temporary package-owned input.

## Read the code

The [test](secure_signal_test.exs) uses [local cryptographic
helpers](../support/crypto.ex) to prepare the request. Check Plugin order in
the [Agent](secure_signal.ex). The [identity Plugin](identity_plugin.ex)
verifies the encrypted message before the [secure
Plugin](secure_signal_plugin.ex) decrypts it. The caller decrypts the reply to
check the receipt.

## Run it

```sh
mix test.examples examples/05_plugins/05_11_secure_signal --warnings-as-errors
```

Expected result: the Agent accepts a signed encrypted request and returns a
signed encrypted reply without committing plaintext secure data.

## Important behavior

Identity verification runs before secure admission. Secure admission writes
plaintext only to `context.plugin_inputs[SecureSignal.Plugin].runtime`. The
signed ciphertext Signal stays unchanged. On dispatch, encryption runs before
identity signing.

Decryption needs a live runtime because the key is private runtime state.
Therefore, direct `Jido.Agent.cmd/3` does not decrypt this Signal.

## Limits

The symmetric key is a deterministic local fixture. This example does not show
key exchange, rotation, or secure hardware storage.

Previous: [Identity](../05_10_identity/README.md) |
Next: [Authoring Extension](../05_12_authoring_extension/README.md)
