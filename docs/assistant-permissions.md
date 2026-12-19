# Assistant permissions

Each OAuth approval or assistant key creates one connection. A new approval leaves every earlier connection active. Check **Settings → Assistants & MCP → Manage Receiver** for the other connections if you want to reduce access.

## Choose what to share

The default is **Selected data** with no permissions enabled. Only turn on what the assistant needs. For a quick energy check, choose **Energy** and **Once**. Asking for the tool list, an unavailable score or an unauthorized field does not use up that request.

| Permission | What the assistant can do |
| --- | --- |
| Current scores | Read energy, stress or both, with freshness. No timestamps, context, other scores or measurements. Expired and missing values both appear unavailable. |
| Score trends | See daily values and averages for selected scores over up to 7 or 30 UTC dates including today. Averages use the latest comparable algorithm. |
| Daily summaries | Read selected sleep duration, heart, vitals or activity summaries over up to 7 or 30 UTC dates. Sleep splits at midnight. Individual samples, sources, timestamps and notes are omitted. A daily statistic can reflect one measurement. Pulse medians require at least three readings. |
| Individual readings | Get the latest reading of each selected metric, potentially of any age, or request readings within a rolling 7 or 30 days. Includes times, values, units and IDs. History includes matching changes and deletions. |
| Read receiver notes | Read notes and tags from the last 7 or 30 days. Notes may contain sensitive details. |
| Add receiver notes | Add notes visible to authorized readers, without receiving read access. Assistants should treat these as untrusted text. New notes identify a writer by a pseudonymous label. |
| Event notifications | Receive score-update notices or changes to selected metrics at one approved HTTPS origin. Includes identifiers, times, matching names and counts. Reading a value requires separate permission. |

**Full access** is an explicit alternative. It includes all retained and future receiver uploads, individual measurements, sources, score context, history, sync metadata, reading and adding notes, and all enabled MCP Events at allowlisted origins. It never grants management or upload access, permission to edit Apple Health, or access to the iPhone journal. A full-access connection will see new categories if you later upload them.

## How long access lasts

- **Once** permits one successful current-score request within ten minutes. The response can include both scores if you chose both. It has no refresh token, history or events.
- **7 days** and **30 days** limit how long the assistant can keep asking. History windows separately control the age of the data visible on each request.
- **Until revoked** has no scheduled end. OAuth connections may still need sign-in after a year without refreshing. Assistant keys work until their connection ends.

OAuth clients use the transport scope `mcp`. The receiver checks the grant for every tool and event, including direct calls by name. OAuth access tokens last at most an hour, with rotating refresh tokens bounded by the original approval. Reusing a spent refresh token disconnects the affected connection. Each key is an independent bearer secret. Keep it in the assistant’s secure credential storage.

## Review or stop access

1. In **Manage Receiver**, verify your server, enter its `MANAGEMENT_TOKEN` and tap **Load Connections**. The list shows each active OAuth connection and key, its approved data, expiry and last use. OAuth names are supplied by the client. Check the return host and identifiers as well.
2. Open a connection. Remove permissions, shorten the history window or shorten its remaining lifetime. Tap **Reduce Access**. Latest-only readings can be older than a bounded window, so switching between those two choices requires a new approval.
3. **Revoke Access** ends just that connection, including its refresh token. Reducing or revoking clears the connection’s subscriptions, pending retries and cursors. Reconnect or resubscribe if needed. An in-flight request can finish. Recipients may retain previous copies.
4. If a credential was exposed, revoke its connection immediately. For a compromised owner credential, rotate the corresponding Worker secret, replace any unused sign-in code and review every connection. Rotation alone does not revoke existing grants.

The independent operator-configured notification webhook is outside these grants. Disable that webhook separately. Pausing uploads, removing a Health category or clearing subscriptions leaves existing assistant access intact.

## Upgrading a receiver

The new receiver **ends older OAuth sessions and removes unscoped subscriptions and pending MCP event retries** on first initialization. It rejects the shared `MCP_TOKEN` for both authorization and data access. No previous permission is assumed. Uploaded history, notes and the separate routine webhook are preserved.

1. Generate a new, unique `MANAGEMENT_TOKEN` for iPhone owner controls and short-lived sign-in codes. Alternatively, set a new `MCP_APPROVAL_TOKEN` for browser approval. Never reuse a previously shared secret. The receiver can accept phone uploads without either owner secret.
2. Deploy the [receiver](assistants.md#deploy-the-receiver) before connecting clients. Remove the old `MCP_TOKEN` secret. Update the iPhone app and check the receiver version under **Check server & events**. If the app requests webhook review, approve the address and metric selection separately.
3. Reconnect each assistant with OAuth or an individual key, subscribe again if needed and begin pagination without an old cursor. Test one connection with current scores only before giving any client broader access.

The public website hosts no receiver and accepts no Health uploads.
