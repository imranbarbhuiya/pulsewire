# Granular assistant access

**Proposal for review.** The current receiver grants full MCP access. It can expose all retained uploads and estimates, server notes and enabled events. Until narrower grants ship, connect only a client you trust with all of that data. The private iPhone journal is never uploaded.

## What someone would see

When connecting an assistant, show its registered client name, redirect host and receiver address on the receiver’s authorization screen. Explain that a client name is self-reported. Show what the assistant requested, what will actually be shared and when access ends. A request alone grants nothing.

For “How much energy do I have today?”, offer **Current energy** and **Current stress** as separate switches. Suggest just the requested score, or both if the client requests a general wellness check-in. Show the latest available value and freshness, without disclosing raw readings, activity, source, baseline or other scores. Leave the other permissions off.

Offer **Once**, **7 days**, and **30 days**. A one-time grant allows a single successful score read. A recurring routine needs an explicit duration. Use separate controls for how far back the assistant can look and how long it can keep asking.

| Optional permission | Limit chosen by the owner | Example |
| --- | --- | --- |
| Score trends | Specific scores and a rolling 7 or 30 days | Compare energy across the week |
| Daily summaries | Selected categories and a rolling 7 or 30 days | Compare nightly sleep duration without revealing each stage |
| Individual readings | Exact metric names, latest only or a rolling 7 or 30 days | Read the latest heart rate |
| Read receiver notes | Separate switch and lookback | Include recent context in a recap |
| Add receiver notes | Separate switch, no implied read access | Log a late meal |
| Event notifications | Specific event, allowed metrics and approved callback origin | Notify a routine when a new sleep record arrives |

People can cancel, approve less than requested, or decline entirely. Adding a category in Apple Health or reviewing a custom webhook never gives an assistant a new permission. Under **Manage Receiver**, show each grant’s recipient, permissions, expiry and last use. Let the owner narrow or revoke it. Broader access always requires a new approval. Copies already obtained by a recipient cannot be recalled.

## Enforcement in the receiver

- Store each grant against a receiver, OAuth client and grant ID. Bind the authorization code, short-lived access token, rotating refresh token, and event subscriptions to that grant. Refresh can never extend the original deadline or add privileges. Consume a one-time grant atomically. Disable refresh and events for one-time reads.
- Keep the MCP transport scope separate from data permissions. Older clients that only request `mcp` still see the owner’s permission screen. A token without a valid grant cannot read health data. Never use a client’s requested fields as evidence of consent.
- Add a narrow current-score tool. Allow only the approved score values and freshness. Omit exact timestamps by default. Do not serialize the entire phone snapshot. Missing and stale values should reveal no activity or calibration details.
- Authorize every request before reading data. Filter in storage before aggregation, pagination or counting. Apply the lookback to measurement dates, including late uploads, and prevent boundary-spanning samples from exposing prohibited times. Restrict both the inputs and returned fields of summaries. A sleep-only summary cannot include workout totals, notes, source IDs or HRV.
- Treat omitted or empty metric lists as “all permitted metrics.” Reject explicit out-of-scope fields and unknown permissions. Scope and version cursors to the grant, reject replay across clients, and avoid leaking hidden revisions through totals, deletion IDs, empty pages or cursor gaps.
- Remove embedded snapshots from `get_sync_status`, `get_latest_health` and `get_health_changes` unless separately allowed. Filter sync metadata, counts, context, averages, trend inputs and nested notes. Keep tool listings, text output and structured output consistent. Check authorization even if a hidden tool is called by name.
- Require separate permission to subscribe. Intersect event filters with approved metrics at subscription, queueing and each delivery attempt. Recompute counts from visible changes only. Drop empty events, expire subscriptions no later than the grant, and discard pending deliveries when permission ends. Keep callback verification, signing and origin checks.
- Keep owner operations and uploads outside MCP. Never give a client a management or ingest credential. Record grant changes, expiry and use without tokens, measurements, note text or private URLs.

## Migration and release checks

1. Show an upgrade notice explaining that broad access will stop. Require a new approval for legacy OAuth clients. Invalidate old refresh tokens, subscriptions and queued callbacks at cutover.
2. Replace shared bearer access with individually revocable, scoped client keys for non-OAuth assistants. A shared key cannot identify recipients. Disable the legacy full-access path at cutover, including fallback through older endpoints.
3. Test two clients with disjoint grants against every tool, output format, omitted filters, nested fields, late readings, deletions, cursor replay and cross-client event delivery. Verify narrowing, concurrent one-time reads, expiry, token rotation, revoked retries and upgrades all fail closed.
4. Publish the new permission screen, owner controls, policy and migration guide together. A phone connected to an older receiver must keep warning that access is broad.
