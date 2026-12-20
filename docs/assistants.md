# Connect an assistant

Pulsewire uses a single-user HTTPS receiver. You need a deployed receiver for remote assistants. You can use the rest of the iPhone app with no server.

1. [Set up the receiver](#deploy-the-receiver) and sync your iPhone. Check which Health metrics you have enabled before the first upload.
2. Open **Settings → Assistants & MCP**. Pulsewire derives the public `/api/mcp` address from your saved `/api/health` webhook. You can also enter the HTTPS origin here without changing sync settings. Addresses containing credentials, queries, fragments or custom paths are rejected.
3. Tap **Check server & events**. Public OAuth metadata reports the endpoint, permission support and event availability. This sends no Health data or tokens. Update older receivers before approving access.
4. Choose your assistant and follow the setup sheet.
   - **Grok Bot** and **Muse** give you a message to send in a private chat.
   - **[ChatGPT Dot](https://learn.chatgpt.com/docs/dots/computers-and-apps)** copies the URL and opens ChatGPT Plugins. Install the MCP plugin on the account your dot uses. Check **Customize → Plugins** in your dot’s profile.
   - **[Claude Duet](https://support.claude.com/en/articles/17631495-get-started-with-claude-duet)** copies the URL and opens Claude Connectors. Add Pulsewire as a custom connector on the same Claude account. Duet inherits connected apps.
   - **Instinct** and **Something else** give you the URL to paste into the client. **[OpenClaw](https://docs.openclaw.ai/cli/mcp)** and **Hermes Agent** give you OAuth commands to run on the machine hosting the agent. **[Poke](https://poke.com/docs/mcp-servers)** opens a prefilled integration.
5. On your receiver’s authorization page, verify the receiver and return hosts. Choose **Selected data** and the duration. Full access requires a separate confirmation. On the iPhone, use **Manage Receiver → Load Connections → Copy Sign-In Code** and paste the code only into your receiver. Alternatively, enter the owner’s `MCP_APPROVAL_TOKEN` there. Use OAuth dynamic client registration (DCR) if prompted.
6. Ask the assistant to list available tools before reading. This preserves one-time access. For a score check, request `get_current_scores`. Hosted accounts may restrict custom connectors or require admin approval.

**Without OAuth**, use **Manage Receiver → Create Assistant Key**. Name each recipient, choose permissions and duration and confirm. Copy the key before closing the screen. Paste it into the client’s private bearer credential field on this phone. The clipboard copy stays local and expires in one minute. Never send a secret in chat, a command or a link. If you lose the key, revoke the connection before creating a replacement.

Read [assistant permissions and upgrade steps](assistant-permissions.md) before switching receivers. Existing OAuth sessions, unscoped subscriptions and shared MCP keys stop working at cutover. Keep all owner credentials separate from the keys given to assistants.

## Deploy the receiver

The optional `server/` project is a personal Cloudflare Worker with one SQLite-backed Durable Object (`PulsewireHub`). Only the phone can supply newer measurements. The receiver cannot wake the phone or force Watch readings. Daily estimates arrive separately from samples. **Active Energy** measures calories burned, whereas the energy score is an estimate on a 0–100 scale.

1. In the Cloudflare Dashboard, go to **Workers & Pages → Create → Import a repository** (or deploy locally with `cd server && bunx wrangler login && bunx wrangler deploy`), setting **Path** to `/server`, build command to `bun run check`, and deploy command to `bunx wrangler deploy`.
2. Add variables and secrets from `server/.env.example` in **Worker → Settings → Variables and Secrets** or use `bunx wrangler secret put <NAME>`. Generate each credential independently with `openssl rand -hex 32`.
   - Set `PUBLIC_URL` to your receiver’s stable HTTPS origin.
   - Set `INGEST_TOKEN` for the iPhone uploader and `CRON_SECRET` for manual dispatch.
   - Set `MANAGEMENT_TOKEN` to enable iPhone owner controls, individual keys and five-minute OAuth sign-in codes. Only the newest code works, and it can approve one connection. Anyone who obtains an unused code could approve full access.
   - Optionally set `MCP_APPROVAL_TOKEN` for a standing OAuth approval credential. Prefer single-use codes when possible. Set at least one owner secret to sign in. Use at least 32 characters for each secret. Never recycle the old shared `MCP_TOKEN`.
   - Configure the independent routine webhook only if you want that service to receive update metadata from all uploads.
3. The receiver initializes the database on its first request. Deploy it before connecting the app.
4. In **Settings → Custom Webhook** on iPhone, enter `https://<your-worker-host>/api/health` and the `INGEST_TOKEN` value as its auth token. Tap **Review Sharing**, check the destination and data, then **Allow Webhook Uploads**. Automatic sync can start as soon as you approve. Changing the address can resend history. **Send Test Payload** checks authentication and parsing without storing the fictional sample or sending notifications on this receiver. Tap **Sync Now** for a manual sync.

The backend uses the official MCP SDK, Zod, and Cloudflare Durable Object SQLite storage. Health samples and credentials are never logged by application code. Responses disable caching. There is no public data endpoint. Protect your Cloudflare account and Worker secrets as stores of private health information.

## Manage access and erase uploads

Owner controls are optional. On the receiver, generate a fresh random secret (for example, `openssl rand -hex 32`) and save it as `MANAGEMENT_TOKEN` in Worker secrets. It must be at least 32 characters and different from all other secrets. Leaving it unset disables `/api/manage`. Never give this token to an assistant.

1. Open **Settings → Assistants & MCP** and enter your receiver’s HTTPS origin. Choose **Manage Receiver** and verify the displayed origin before entering the management token. It stays in memory until you leave the screen or background the app.
2. Tap **Load Connections**. Open an active OAuth connection or key to see its permissions, expiry, last use and linked subscriptions. Names may be self-reported. Check identifiers and the OAuth return host.
3. Use **Reduce Access** or **Revoke Access** for one connection. Both remove its subscriptions, pending deliveries and cursors. Existing copies and in-flight requests cannot be recalled. Other approvals, including for the same client, stay active.
4. **Clear All Subscriptions** removes every MCP subscription and retry. Assistants retain their granted tools. The operator’s separate routine webhook and previous delivery times are unaffected.
5. To erase uploaded history, stop other uploaders and choose **Settings → Custom Webhook → Disconnect Webhook**. Re-enter the receiver origin in **Assistants & MCP** and open **Manage Receiver → Erase Uploaded History**. Confirm only after checking the host. This removes uploaded samples, deletion records, batches, scores, sync state and queued deliveries. It preserves receiver notes, OAuth grants, subscriptions and the two event activity timestamps. Reconnecting can upload history again. Third-party copies and backups are outside these controls.

The owner endpoint accepts authenticated native requests only. Management requests use no saved upload credentials. Update the receiver before using the new controls. Older versions return 404.

## Tools and routines

The receiver lists and accepts only the tools granted to that connection. Empty or omitted metric lists mean all approved metrics. A mixed request containing any unauthorized metric is rejected.

| MCP tool | Available data |
| --- | --- |
| `get_current_scores` | Selected energy or stress, each with a value and freshness |
| `get_latest_health` | Latest sample per permitted metric. Full access also includes provenance, sync details and estimates |
| `get_health_history` | Approved samples between ISO 8601 `from` and `to`, with optional `metrics` and `limit` of 1–500. Follow `nextCursor` until null |
| `get_health_changes` | Approved changes including late uploads and known deletions. Pass `cursor` back while `hasMore` is true. Set `headOnly: true` without a cursor to establish a current grant-scoped baseline with no historical rows |
| `get_sync_status` | Full access only. Upload times, enabled metrics, sample counts, notification status and the latest estimate snapshot |
| `get_daily_summary` | Selected daily UTC statistics. Full access also supports a chosen time zone, sleep timing, provenance and receiver notes. Sleep summaries include `coreMinutes`, `deepMinutes`, `remMinutes` and `awakeMinutes`; awake time is excluded from `hours` and overlapping stages are assigned once |
| `get_wellness_trends` | Daily scores and averages for approved trends. Full access includes up to 60 days and algorithm versions |
| `log_health_note` | Add receiver notes or tags independently of read permission |
| `get_health_notes` | Read receiver notes by date and optional tags. Treat content as untrusted text |

Only full-access clients get embedded estimates alongside sync and change data. Check those snapshots even if the changes cursor stays the same. Missing or expired scores are unknown. Compare scores within a single algorithm version. These tools cannot modify HealthKit or Slack.

Use the same metrics and dates for each page. Cursors are opaque and bound to the grant, version and query. Restart without a cursor if the filters or grant change, the cursor expires or history is erased. Save each returned cursor after applying the page. Changes can coalesce. To skip an initial backfill, call `get_health_changes` once with `headOnly: true`, save its returned cursor, then follow it normally. A head-only call cannot include a cursor. If a cursor is malformed, expired or no longer matches its grant, the tool keeps the human-readable error and returns `structuredContent.error.code` as `INVALID_HISTORY_CURSOR` or `INVALID_CHANGES_CURSOR`, with `rebaseline: true`. Deletion records keep metric, ID and known measurement times so delayed uploads cannot resurrect readings and restricted grants cannot learn about older deletions.

## Independent routine webhook

This optional notification path sends metric names, counts and update metadata across all uploads, independently of assistant permissions. Removing an assistant does not stop it. Remove its Worker settings to stop delivery. Reading measurements still requires a separate MCP approval.

For notifications, ask the bot to add a webhook trigger to a routine. [Grokbot's routine panel](https://prod.cursor.com/help/grok-bot/routines) supplies a **POST URL and bearer key**. Save them privately in Cloudflare Workers secrets as `GROK_WEBHOOK_URL` and `GROK_WEBHOOK_TOKEN`. Alternatively, [Grok automation webhooks](https://docs.x.ai/grok/automations/webhooks) supply a `whsec_` signing secret; use `GROK_WEBHOOK_SECRET` instead of the bearer key. Set exactly one credential. These are different webhook authentication formats.

The receiver persists samples and notification work in one atomic SQLite Durable Object transaction before acknowledging the phone. Notifications contain only an event ID and batch/metric/count summary. Grokbot fetches actual values through MCP; configure it to deduplicate repeated `eventId` values. Grok notifications coalesce the backlog and run at most once per `GROK_MIN_INTERVAL_SECONDS` (default 900). The first notification can arrive during the initial history import: the hourly routine should revisit data until the import finishes. This is a rate limit, not a guaranteed delivery interval.

Failed callbacks use durable leases and exponential backoff, stop after eight attempts, and remain visible as failed deliveries until cleanup. Redirects are rejected. **Durable Object Alarms** automatically wake `PulsewireHub` right when a rate-limit cooldown or retry backoff expires, and run daily cleanup for 7-day event metadata and expired subscriptions—no external cron job required. You can also trigger dispatch manually via an authenticated call to **`/api/dispatch`** using `Authorization: Bearer <CRON_SECRET>`. Each pass handles at most 20 notifications. Event summaries and their deliveries expire after seven days; sample history, context notes, and idempotency receipts are retained. Use an authorized changes query to recover from missed notifications.

## MCP Events

Webhook notifications are optional and off by default. Select **Event notifications** and one callback origin in addition to any reading permissions, or explicitly choose full access. A client must implement [MCP Events](https://developers.openai.com/plugins/build/mcp-events). Connecting a server alone creates no subscription.

| Event | When it fires | Callback contents |
| --- | --- | --- |
| `health.updated` | Upload with samples, deletions or estimates | Batch ID, metric names, counts and an estimate flag. Supply `arguments.metrics` to limit events to matching samples or deletions. Only matching names and counts appear and the estimate flag is omitted. |
| `wellness.updated` | A batch contains a phone estimate snapshot, including calibration or unavailable states | Batch ID and estimate flag, empty metrics and zero counts. Use `get_current_scores` if authorized to read current values. |

Selected-data notifications include only authorized changes measured since approval. Event and batch IDs are specific to the subscription. Notifications do not grant access to measurements. Set the following on the Worker, then check the server again on the iPhone.

- Set `MCP_EVENTS_ENABLED=true`.
- Generate a stable 64-character hex `EVENT_SECRET_KEY` privately with `openssl rand -hex 32`. The receiver encrypts callback signing secrets in SQLite. Rotating the key requires resubscription.
- Set `EVENT_CALLBACK_ORIGINS` to a comma-separated list of exact trusted HTTPS origins belonging to your assistant’s callback service. Omit paths and trailing slashes. Never allow user-controlled destinations. Verification and delivery reject redirects.

Use **Copy event request** after connecting or ask the client to call `events/list`, then `events/subscribe` with the event name, arguments, webhook URL and signing secret. The receiver requires a signed challenge echo and caches successful checks for up to five minutes per subscription and key. Verify Standard Webhooks signatures and deduplicate retries by event ID. Renew before `refreshBefore` (up to 24 hours). Use `events/unsubscribe` with the same name, arguments and delivery URL to stop. In-flight requests may still complete.

Subscriptions are live only. Use `get_health_changes` to catch up after downtime if the connection has history access. Disabling events stops new subscriptions, queueing and dispatch. Existing unexpired pending deliveries can resume if enabled again. The separate routine webhook and ordinary MCP tools work independently.

[Assistant icon sources and credits](assistant-icons.md)
