# 16_03 Human review

This durable Flow waits for an approved, denied, or expired policy decision and
completes once after an accepted Signal. A decision counts only for the content
the reviewer saw. An approval of `sha256:other` leaves a review of `sha256:abc`
waiting.

## What you will learn

- How a normal Flow Selection expresses a human review boundary.
- How `Jido.Durable` saves the Wait and resumes it from a correlated Signal.
- How `match` binds a decision to the request and to the content digest that
  the reviewer saw.
- How a repeated approval returns the same completed durable status.

## Read the code

Start at the waiting status in the [test](human_review_test.exs). Find the
`decision` selection in the [Flow](human_review.ex). The caller sends the
Signal with the saved reference and wait ID. Both `await` branches match the
Signal's `request_id` and `content_digest` against the prepared request. Check
the approved result and the empty list of waits.

The second test runs once for approval and once for denial. A decision that
names `sha256:other`, or names no digest, returns `:unmatched_input`. The
status stays `:waiting` with the same wait ID. The decision for `sha256:abc`
then completes the Flow.

## Run it

`mix test.examples examples/16_guardrail_flows/16_03_human_review --warnings-as-errors`

Expected result: the Flow enters `:waiting`, accepts one correlated approval,
returns `:approved`, and reports the same completion for a duplicate approval.
A later denial returns `:stale_target` and the result stays `:approved`. A
decision for other content leaves the Wait open on both paths.

## Important behavior

Three values correlate a reply with this review. The durable reference names
one execution, the wait ID names one saved Wait in it, and `match` compares the
Signal's `request_id` with the prepared request. Correlation alone does not
show what the reviewer saw, so `match` also compares `content_digest`. The
application computes the digest of the content it displays and sends it with
the decision.

The persisted execution record is the canonical state owner. The Jido process
hosts the durable execution, but process identity is not the review identity.
Completion is the commit point. A repeated Signal returns the completed status
and cannot change the committed result.

## Limits

ETS provides deterministic local persistence. It does not survive BEAM loss.
The example does not authenticate the reviewer or prove delivery from a user
interface.

The digest check shows that a decision names the content of this request. The
example does not compute the digest or prove that the interface displayed that
content. The request holds one digest for its whole life. When content can
change while a review is open, compare the reviewed revision with current
state before acting, as
[Approval Workflow](../../24_application_patterns/24_01_approval_workflow/README.md)
does in `ApproveBooking`.

## Core Fit and Gaps

Flow Selection, Signals, and `Jido.Durable` compose without a new human-review
API. The application owns reviewer authentication and its public audit view.
The duplicate Signal returns the completed durable status. Applications that
need a separate duplicate acknowledgement must define that response at their
delivery boundary.

- Logical owner: durable review reference.
- Process owner: the named Jido instance.
- Canonical state owner: the persisted durable execution record.
- Commit point: saved completed execution.
- Persisted data: Flow input, execution progress, Wait, accepted Signal, and
  result.
- Retry boundary: Signal delivery to one Wait ID.
- Idempotency rule: one Wait accepts one decision that matches the request ID
  and the content digest.
- Injected failure: a decision for other content, a duplicate approval and a
  denial after completion.
- Recovery result: the Wait stays open for the unmatched decision. After
  completion the first result remains unchanged.
- Limits and non-guarantees: ETS does not survive BEAM loss and reviewer
  identity is not authenticated.

[Previous: Tool boundary policy](../16_02_tool_boundary_policy/README.md)

[Next: Check ticket policy with stock ReAct](../16_04_support_desk/README.md)
