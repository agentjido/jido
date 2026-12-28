# Security Policy

## Supported Versions

Jido has two supported release lines. Each security fix ships as a new release
on every affected line.

| Release line | Branch | Security fixes |
| --- | --- | --- |
| 3.0 prereleases, such as `3.0.0-beta.3` | `main` | Yes |
| 2.x, such as `2.4.1` | `v2.x` | Yes |
| Releases before 2.0 | None | No |

Jido V3 is in development on `main`. A fix for the 3.0 line ships in the next
prerelease, and earlier prereleases are not patched.

The 2.x line receives security fixes in new patch releases, such as 2.4.1,
which updated Decimal for CVE-2026-97853. Only the latest 2.x release is
patched. 2.x stays supported after 3.0.0 ships and has no planned end date. If
that changes, this file will give the end date.

To get a fix, upgrade to the newest release of your line.

Published security advisories identify the affected versions and the version
that contains the fix.

See the list of
[published security advisories](https://github.com/agentjido/jido/security/advisories).

## Report a Vulnerability

Report a suspected vulnerability with
[GitHub private vulnerability reporting](https://github.com/agentjido/jido/security/advisories/new).

Do not report a vulnerability in a public issue, discussion, or pull request.

Include this information when possible:

- A clear description of the vulnerability
- The affected versions and release lines (3.0 prerelease, 2.x, or both)
- Reproduction steps or a proof of concept
- The affected files or functions
- The possible confidentiality, integrity, or availability impact
- Known workarounds or a proposed fix
- Whether you shared the information with another party
- Whether you want public credit

Do not include real API keys, access tokens, private prompts, or user data.

## What to Expect

We aim to acknowledge a report within two business days. We will assess its
scope and severity, keep the reporter informed of important changes, and
develop and test a fix in private.

We use coordinated vulnerability disclosure. We will agree on a public
disclosure date with the reporter and other coordinators. The date can depend
on severity, active exploitation, fix complexity, and downstream risk.

For vulnerabilities in the Hex package, we can coordinate CVE assignment and
publication with the Erlang Ecosystem Foundation CVE Numbering Authority.

We will give public credit when the reporter requests it.

## Research Guidelines

Make a good-faith effort to:

- Avoid privacy violations
- Avoid service disruption or data destruction
- Access only the data that is necessary to demonstrate the vulnerability
- Keep vulnerability details private during the coordinated disclosure

We will not start legal action for good-faith security research that follows
this policy.

This project does not operate a bug bounty program or promise payment for
reports.
