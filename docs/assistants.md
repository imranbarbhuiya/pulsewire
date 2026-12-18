# Connect an assistant

Pulsewire uses a single-user HTTPS receiver. You need a deployed receiver for remote assistants. You can use the rest of the iPhone app with no server.

1. [Set up the receiver](#deploy-the-receiver) and sync your iPhone. Check which Health metrics you have enabled before the first upload.
2. Open **Settings → Assistants & MCP**. Pulsewire derives the public `/api/mcp` address from your approved `/api/health` webhook. You can also enter the HTTPS origin here without changing sync settings. Addresses containing credentials, queries, fragments or custom paths are rejected.
3. Tap **Check server & events**. This checks the resource address and event names in public OAuth metadata. It sends no Health data or tokens. Older receivers may omit the event list. A successful check only confirms discovery.
4. Choose your assistant and follow the setup sheet.
   - **Grok Bot** and **Muse** give you a message to send in a private chat.
   - **[ChatGPT Dot](https://learn.chatgpt.com/docs/dots/computers-and-apps)** copies the URL and opens ChatGPT Plugins. Install the MCP plugin on the account your dot uses. Check **Customize → Plugins** in your dot’s profile.
   - **[Claude Duet](https://support.claude.com/en/articles/17631495-get-started-with-claude-duet)** copies the URL and opens Claude Connectors. Add Pulsewire as a custom connector on the same Claude account. Duet inherits connected apps.
   - **Instinct** and **Something else** give you the URL to paste into the client. **[OpenClaw](https://docs.openclaw.ai/cli/mcp)** and **Hermes Agent** give you OAuth commands to run on the machine hosting the agent. **[Poke](https://poke.com/docs/mcp-servers)** opens a prefilled integration.
5. Approve access on your own receiver’s authorization page. Check its hostname and the redirect host. Enter `MCP_TOKEN` only on that page. Use automatic OAuth registration (DCR) if prompted. For a trusted client with no OAuth support, use its private bearer credential setting. Never send keys in chat or put them in links.
6. Ask the assistant to call `get_sync_status` and confirm the last upload time. Hosted accounts may restrict custom connectors or require admin approval.

**Access granted.** An authorized client can read the entire retained upload history, read and write server notes and subscribe to enabled events. Metric filters narrow notifications only. The private iPhone journal stays on device. Do not share access with a team bot unless everyone who can use it should have this access.

[Granular assistant access](assistant-permissions.md) is a proposal. Current connections have the full access described above.

## Deploy the receiver

The optional `server/` project receives every [selected metric](wellness.md). It is a personal, single-user service running 100% on **Cloudflare Workers** with a single **SQLite-backed Durable Object** (`PulsewireHub`) and **Durable Object Alarms**—no external database, no manual SQL migrations, and no external cron service required. Historical samples stay stored until HealthKit sends deletions or you reset the Durable Object; disabling a toggle stops future collection without erasing past uploads. The optional `estimates` field carries the phone-calculated stress, energy, readiness, and vitals snapshot, separate from raw samples. **Active Energy** samples mean energy burned in kcal, not the energy score.

Flow: Apple Watch → iPhone HealthKit → Pulsewire → Cloudflare Worker → SQLite Durable Object (`PulsewireHub`) → Grokbot MCP tools/routines. Only a new phone upload can supply newer measurements. The server cannot wake the iPhone or force Watch measurements.

1. In the Cloudflare Dashboard, go to **Workers & Pages → Create → Import a repository** (or deploy locally with `cd server && bunx wrangler login && bunx wrangler deploy`), setting **Path** to `/server`, build command to `bun run check`, and deploy command to `bunx wrangler deploy`.
2. Add production secrets/variables from `server/.env.example` in **Worker → Settings → Variables and Secrets** (or via `bunx wrangler secret put <NAME>`):
   - `PUBLIC_URL`: your stable HTTPS origin (e.g. `https://pulsewire-server.<your-subdomain>.workers.dev` or your custom domain)
   - `INGEST_TOKEN`, `MCP_TOKEN`, `CRON_SECRET`: **three different** random values of at least 32 characters (`openssl rand -hex 32` for each)
   - Optional Grokbot webhook credentials (`GROK_WEBHOOK_URL` + `GROK_WEBHOOK_TOKEN` or `GROK_WEBHOOK_SECRET`)
3. No database setup or migration command is needed: `PulsewireHub` automatically initializes its embedded SQLite schema on first request.
4. In **Settings → Custom Webhook** on iPhone, enter `https://<your-worker-host>/api/health` and the `INGEST_TOKEN` value as its auth token. Tap **Review Sharing**, check the destination and data, then **Allow Webhook Uploads**. Automatic sync can start as soon as you approve. Changing the address can resend history. **Send Test Payload** checks authentication and parsing without storing the fictional sample or sending notifications on this receiver. Tap **Sync Now** for a manual sync.

The backend uses the official MCP SDK, Zod, and Cloudflare Durable Object SQLite storage. Health samples and credentials are never logged by application code. Responses disable caching. There is no public data endpoint. Protect your Cloudflare account and Worker secrets as stores of private health information.

## Manage access and erase uploads

Owner controls are optional. On the receiver, generate a fresh random secret (for example, `openssl rand -hex 32`) and save it as `MANAGEMENT_TOKEN` in Worker secrets. It must be at least 32 characters and different from all other secrets. Leaving it unset disables `/api/manage`. Never give this token to an assistant.

1. Open **Settings → Assistants & MCP** and enter your receiver’s HTTPS origin. Choose **Manage Receiver** and verify the displayed origin before entering the management token. It stays in memory until you leave the screen or background the app.
2. Tap **Load Connections**. Active OAuth clients appear with their registration IDs. Client names are self-reported. The delivery times show the latest successful and failed MCP event attempts since the receiver upgrade. These times remain after clearing subscriptions.
3. **Revoke Access** invalidates a client’s access and refresh tokens, pending codes, linked subscriptions and queued retries. A fresh OAuth approval can reconnect it. A callback already sent cannot be recalled.
4. **Clear All Subscriptions** removes all MCP event subscriptions and retries. This includes older subscriptions without an owner and those created with a shared token. Expired clients can leave subscriptions until their own expiry (at most 24 hours). Clearing subscriptions leaves OAuth access and separately configured notifications in place. Rotate `MCP_TOKEN` to end direct bearer access. Rotation alone does not revoke OAuth grants.
5. To erase uploaded history, stop other uploaders and choose **Settings → Custom Webhook → Disconnect Webhook**. Re-enter the receiver origin in **Assistants & MCP** and open **Manage Receiver → Erase Uploaded History**. Confirm only after checking the host. This removes uploaded samples, deletion records, batches, scores, sync state and queued deliveries. It preserves receiver notes, OAuth grants, subscriptions and the two event activity timestamps. Reconnecting can upload history again. Third-party copies and backups are outside these controls.

The owner endpoint accepts authenticated native requests only. Management requests use no saved upload credentials. Update the receiver before using the new controls. Older versions return 404.

## Tools and routines

| MCP tool | Returns |
| --- | --- |
| `get_latest_health` | Latest sample per metric, plus sync freshness; omit `metrics` or pass `[]` for all |
| `get_health_history` | Samples within required ISO 8601 `from`/`to` bounds; optional `metrics`, `limit` (1–500), and `cursor`; follow `nextCursor` until null |
| `get_health_changes` | Current sample additions/updates and deletion IDs ordered by upload revision, including late-arriving old measurements; follow `cursor` while `hasMore`, and save it after processing for the next run |
| `get_sync_status` | Last received upload, device sync timestamp, enabled/supported metrics, sample count, pending/exhausted notifications, and freshness caveats |
| `get_daily_summary` | Per-day rolled-up health summary (up to 92 days) with single-source provenance deduplication, unioned sleep duration/timing, heart/HRV/vitals medians, activity/workouts, and logged context notes |
| `get_wellness_trends` | Daily history and averages of phone-calculated `estimates` snapshots over the past 1–60 days (stress, energy, readiness, SRI, sleeping HR, TRIMP workload, vitals status) |
| `log_health_note` | Record lightweight lifestyle/symptom context tags (e.g. `alcohol`, `late_meal`, `caffeine`, `travel`, `sick`) and optional notes for correlation with biometric shifts |
| `get_health_notes` | Query logged context notes filtered by date range and optional tags |

`get_sync_status` and `get_latest_health` (under `sync.estimates`) return the latest phone snapshot. `get_health_changes` includes `estimates` on every response, even when its raw-data cursor has not advanced. Read that field on every run: estimates are separate from raw metric filtering and the sample cursor. Missing/expired scores are null, with validity and context retained; a late retry cannot replace a newer calculation. Compare score trends within the same algorithm version; a model update is not a physiological change. No estimates are fabricated for older app builds. An estimates-only upload can wake the webhook routine. Score history is not exposed by `get_health_history`.

These tools read stored data and cannot modify HealthKit or Slack. Overlapping Health sources can record the same activity: use provenance and time ranges before calculating daily totals. The server preserves sample values and units and returns the phone-calculated estimates without recalculating them. Deleted samples disappear from subsequent reads, including their stored measurement data; tombstones retain only type/UUID to prevent delayed uploads resurrecting them.

For periodic review, ask your Grokbot to create a routine such as: **“Every hour, use Pulsewire's get_sync_status and get_health_changes to review uploaded health data. Initially omit the cursor; thereafter use your saved cursor. Apply samples by type/UUID, remove deletedSamples, and save each returned cursor only after processing the page. Continue while hasMore. Check measurement timestamps and treat missing or stale data as unknown. Report meaningful changes here; keep quiet when nothing changed. Do not update Slack.”** Check its saved schedule/time zone and run a safe test.

The changes cursor tracks uploads, independently of measurement timestamps and seven-day notification retention. A measurement written late or deleted later is therefore discoverable on a subsequent review. Repeated changes to one sample can coalesce into its latest state. Omit the cursor to start over if you change the metric filter or recreate the database. Use `get_health_history` for date-based analysis; its pagination cursor is separate.

For notifications, ask the bot to add a webhook trigger to that routine. [Grokbot's routine panel](https://prod.cursor.com/help/grok-bot/routines) supplies a **POST URL and bearer key**. Save them privately in Cloudflare Workers secrets as `GROK_WEBHOOK_URL` and `GROK_WEBHOOK_TOKEN`. Alternatively, [Grok automation webhooks](https://docs.x.ai/grok/automations/webhooks) supply a `whsec_` signing secret; use `GROK_WEBHOOK_SECRET` instead of the bearer key. Set exactly one credential. These are different webhook authentication formats.

The receiver persists samples and notification work in one atomic SQLite Durable Object transaction before acknowledging the phone. Notifications contain only an event ID and batch/metric/count summary. Grokbot fetches actual values through MCP; configure it to deduplicate repeated `eventId` values. Grok notifications coalesce the backlog and run at most once per `GROK_MIN_INTERVAL_SECONDS` (default 900). The first notification can arrive during the initial history import: the hourly routine should revisit data until the import finishes. This is a rate limit, not a guaranteed delivery interval.

Failed callbacks use durable leases and exponential backoff, stop after eight attempts, and remain visible as failed deliveries until cleanup. Redirects are rejected. **Durable Object Alarms** automatically wake `PulsewireHub` right when a rate-limit cooldown or retry backoff expires, and run daily cleanup for 7-day event metadata and expired subscriptions—no external cron job required. You can also trigger dispatch manually via an authenticated call to **`/api/dispatch`** using `Authorization: Bearer <CRON_SECRET>`. Each pass handles at most 20 notifications. Event summaries and their deliveries expire after seven days; sample history, context notes, and idempotency receipts are retained. Use the hourly MCP routine to recover from missed notifications.

## MCP Events

Webhook notifications are optional and off by default. A client must implement [MCP Events](https://developers.openai.com/plugins/build/mcp-events). Connecting a server alone creates no subscription.

| Event | When it fires | Callback contents |
| --- | --- | --- |
| `health.updated` | Upload with samples, deletions or estimates | Batch ID, metric names, counts and an estimate flag. Supply `arguments.metrics` to limit events to matching samples or deletions. Only matching names and counts appear and the estimate flag is omitted. |
| `wellness.updated` | A batch contains a phone estimate snapshot, including calibration or unavailable states | Batch ID and estimate flag, empty metrics and zero counts. Use `get_sync_status` to check actual values and expiry. |

Set the following on the Worker, then check the server again on the iPhone.

- Set `MCP_EVENTS_ENABLED=true`.
- Generate a stable 64-character hex `EVENT_SECRET_KEY` privately with `openssl rand -hex 32`. The receiver encrypts callback signing secrets in SQLite. Rotating the key requires resubscription.
- Set `EVENT_CALLBACK_ORIGINS` to a comma-separated list of exact trusted HTTPS origins belonging to your assistant’s callback service. Omit paths and trailing slashes. Never allow user-controlled destinations. Verification and delivery reject redirects.

Use **Copy event request** after connecting or ask the client to call `events/list`, then `events/subscribe` with the event name, arguments, webhook URL and signing secret. The receiver requires a signed challenge echo and caches successful checks for up to five minutes per subscription and key. Verify Standard Webhooks signatures and deduplicate retries by event ID. Renew before `refreshBefore` (up to 24 hours). Use `events/unsubscribe` with the same name, arguments and delivery URL to stop. In-flight requests may still complete.

Subscriptions are live only. Use `get_health_changes` to catch up after downtime. Disabling events stops new subscriptions, queueing and dispatch. Existing unexpired pending deliveries can resume if enabled again. The separate routine webhook and ordinary MCP tools work independently.

[Assistant icon sources and credits](assistant-icons.md)
