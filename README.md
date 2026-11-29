# Pulsewire

A personal iPhone app that reads selected Apple Health metrics, updates your Slack status with approximate stress and energy scores, and sends JSON to your HTTPS webhook. An optional Cloudflare Workers receiver (with embedded SQLite Durable Object storage and Alarms) gives Grokbot access to uploaded health data through MCP tools and notifications. iOS 27 and Xcode 27; Swift 6 strict concurrency. The iOS app has no third-party dependencies, analytics, account, or HealthKit writes. MIT licensed.

## Use

- **Settings:** enable Slack and save a user OAuth token, or configure an optional HTTPS webhook. Send Test Payload checks only the webhook using synthetic data.
- **Metrics:** enable metrics and tap Review Health Access to request read-only permission for those types. Existing permissions are managed in the Health app. HealthKit does not disclose whether you granted read access.
- **Status:** sync manually and see the last result. Add **Sync Health Now** in Shortcuts, Siri, or an Action Button shortcut.

Supported metrics: sleep stages, heart rate, resting heart rate, heart rate variability (SDNN and RMSSD), walking heart rate average, heart rate recovery (1-min), VO2 max, blood oxygen, sleeping wrist temperature, respiratory rate, breathing disturbances, steps, active energy, exercise minutes, workouts, workout effort (manual and estimated), time in daylight, and mindful minutes.

## Slack without Welltory or a server

Everything runs on your iPhone. An Apple Watch or other Health source supplies the HRV readings. Slack-only use needs no webhook, bot process, Vercel deployment, or additional raw-data store.

1. Reuse your existing Slack app's **User OAuth Token** (`xoxp-`), or create a personal Slack app with the user scopes `users.profile:read` and `users.profile:write`. A bot token cannot update a user's status. Reinstall the Slack app in your workspace if you add scopes. [Slack API requirements](https://docs.slack.dev/reference/methods/users.profile.set/).
2. Enter the token privately in Pulsewire Settings, enable Update Slack Automatically, then Save Slack Settings. This enables the core sleep, heart, HRV and activity/workout metrics and requests read-only Health permission. The token stays in the device-only Keychain.
3. Disconnect Welltory's Slack integration and clear its existing status so the two apps do not compete. Pulsewire preserves an active status that it did not publish.
4. Tap Sync Now. Existing Health history can populate the baseline immediately; otherwise the Status screen shows calibration progress. Enable sleep, heart rate, resting heart rate, HRV and activity/workout metrics for both estimates. Review Health Access after updating; existing installations keep their metric selections.

A published status looks like `Stress ~62 · Energy ~48 (est.)`. Both are personal heuristic indices on a 0–100 scale, for approximate/fun use. They are not Welltory scores, measured psychological stress, diagnoses, or remaining calories. Stress and energy are independent; energy is not `100 − stress`. Calculation happens on the iPhone without an LLM or third-party SDK. The exact same snapshot is sent to the webhook even if Slack is disabled or its API fails.

### Calculation: `pulsewire-wellness-v3`

Only enabled, readable metrics are used, over up to **60 prior baseline days** (7 distinct baseline days minimum). Each metric uses one source, selected by the number of distinct days of coverage with a deterministic source-name tie break. Sources and HRV types are never pooled. Comparisons use daily medians and robust deviations from the median (`1.4826 × MAD`, with scale floors); deviations are capped at ±3.

- **Readiness & 60-day SWC:** compares a 7-day rolling mean of overnight `ln(RMSSD)` (minimum 3 nights, falling back to `ln(SDNN)`) and its 7-day coefficient of variation (`hrv7dCVPercent`) against your 60-day Smallest Worthwhile Change (`±0.5 × spread`) to classify HRV status (`normal`, `suppressed`, `elevated`), combined with true overnight sleeping HR (median HR during sleep) and sleep quality into a 0–100 morning `readiness` score.
- **Stress & Autonomic Balance:** compares up to three recent inactive `ln(RMSSD)` readings with prior readings within ±3 hours of that time of day (falling back to SDNN), corroborated 70/30 with nearby inactive HR when available. Movement, workouts, and 30-minute recovery withhold stress. Tracks daytime `stressMinutes`, `recoveryMinutes`, and `activeMinutes` since waking.
- **Sleep Regularity Index (SRI) & Morning Energy:** computes 14-day epoch-by-epoch Sleep Regularity Index (0–100, requiring ≥5 sleep days) alongside duration vs. your Sleep Goal, continuity, overnight HRV, and overnight sleeping HR. Multi-day sleep debt uses exponential decay (`τ = 4 days`) over up to 10 nights.
- **Daytime Energy (Two-Process Model + TRIMP):** combines Borbély's saturating homeostatic sleep pressure (Process S, `τw = 18.2 h`) with a gentle circadian modifier anchored to your habitual sleep midpoint (Process C), plus physical load prioritized from **Banister TRIMP** (Heart Rate Reserve, falling back to `activeEnergy` / `exerciseMinutes` / `steps`), daytime stress load, naps, and rest credits. Also exports 7-day vs. 28-day **EWMA workload** (`trainingLoad`).
- **Multi-Vital Physiological Strain Radar:** evaluates sleeping wrist temperature, overnight sleeping HR, overnight HRV, respiratory rate, blood oxygen, and breathing disturbances against personal 60-day baselines. Two or more co-occurring shifted vitals flag `vitals.status = "elevated"` and lower score confidence without diagnosing illness. The receiver remains backwards-compatible with `v1` and `v2` snapshots.

Stress expires 90 minutes after its supporting HRV reading. Energy requires a heart/HRV reading within 90 minutes and expires with that signal; reopening the app cannot renew old measurements. Slack uses the earliest expiry of the displayed scores. Missing scores display `—`; current activity displays `Stress Active`. Updates depend on HealthKit and iOS background time, not a fixed sampling interval. The Status screen shows each score's confidence; the webhook also includes calculation/measurement/expiry times and context. Tokens remain in Keychain. Active statuses published by another app or manually are preserved.

## Webhook sync and delivery

Anchored HealthKit queries read available history on first use, then additions and deletions, in batches of up to 500 changes per metric. There is no moving date filter that could miss late-arriving samples. Background delivery uses HealthKit observer queries, restored at launch. iOS controls background timing; force-quitting, locked Health data, or system restrictions can delay sync.

Before upload, the app atomically persists the JSON body, request ID, destination, and proposed anchors. Only a 2xx response advances anchors and removes that batch. A failed request stops the sync; the same batch retries on the next manual sync, Health update, app activation, or protected-data unlock notification. There is no guaranteed retry interval or continuous background process.

Requests include `Content-Type: application/json`, `Idempotency-Key`, and an optional `X-Pulsewire-Token`. Redirects are rejected. Receivers should deduplicate both request IDs and sample UUIDs: if the server accepts a request but its response is lost, delivery can repeat. Changing the destination resets anchors and the outbox so available history is exported to the new receiver. Upgrading from the older destination-independent anchor format also restarts history once. Disabling a metric discards an incompatible unsent batch without advancing its anchors.

After each successful webhook sync, an empty heartbeat payload reports `enabledMetrics` and the device sync timestamp, including when there were no new samples. This is retried through the same outbox. A recent heartbeat does not imply recent Watch measurements or prove that HealthKit read access was granted.

Webhook URL, selection, Slack opt-in, and the last published Slack status/sample ID live in UserDefaults. Tokens use the device-only Keychain, accessible after first unlock. The outbox and anchors live in Application Support, excluded from backup and protected until first unlock. They contain sensitive Health data until delivery. Neither tokens nor server response bodies are logged. Raw Health samples go only to the webhook you configure; enabling Slack separately permits the derived status to be sent to your Slack profile.

## Payload

A synthetic example (optional fields omitted):

```json
{
  "version": 1,
  "deviceTimezone": "UTC",
  "syncTimestamp": "2026-01-01T12:00:00Z",
  "samples": [
    {
      "id": "00000000-0000-4000-8000-000000000001",
      "type": "Steps",
      "timestamp": "2026-01-01T11:00:00Z",
      "value": 1234,
      "unit": "count"
    }
  ],
  "deletedSamples": [
    {"id": "00000000-0000-4000-8000-000000000002", "type": "Steps"}
  ]
}
```

Samples may include `endTimestamp` and string-valued `metadata`, including `sourceBundleIdentifier` for provenance. Payloads also include the optional `enabledMetrics` selection. Heart and respiratory rates use count/min, HRV uses ms, temperature uses °C, energy uses kcal, and exercise uses min. Blood oxygen uses HealthKit's fraction (0.98 means 98%) with unit `%`. Sleep values retain HealthKit category codes and a `stage` string. Mindfulness and workouts use duration in minutes. Workout metadata includes the raw HealthKit `activityType` code, energy in kcal, and distance in meters. Summaries belong on the receiver; an incremental batch is not a complete day's data. Test samples carry `metadata.test = "true"` and have no HealthKit UUID.

## Grokbot, Cloudflare Workers, and MCP

The optional `server/` project receives every enabled metric listed above, not just HRV. It is a personal, single-user service running 100% on **Cloudflare Workers** with a single **SQLite-backed Durable Object** (`PulsewireHub`) and **Durable Object Alarms**—no external database, no manual SQL migrations, and no external cron service required. Historical samples stay stored until HealthKit sends deletions or you reset the Durable Object; disabling a toggle stops future collection without erasing past uploads. The optional `estimates` field carries the phone-calculated stress, energy, readiness, and vitals snapshot, separate from raw samples. **Active Energy** samples mean energy burned in kcal, not the energy score.

Flow: Apple Watch → iPhone HealthKit → Pulsewire → Cloudflare Worker → SQLite Durable Object (`PulsewireHub`) → Grokbot MCP tools/routines. Only a new phone upload can supply newer measurements. The server cannot wake the iPhone or force Watch measurements.

### Deploy the receiver (Cloudflare Workers Free plan)

1. In the Cloudflare Dashboard, go to **Workers & Pages → Create → Import a repository** (or deploy locally with `cd server && bunx wrangler login && bunx wrangler deploy`), setting **Path** to `/server`, build command to `bun run check`, and deploy command to `bunx wrangler deploy`.
2. Add production secrets/variables from `server/.env.example` in **Worker → Settings → Variables and Secrets** (or via `bunx wrangler secret put <NAME>`):
   - `PUBLIC_URL`: your stable HTTPS origin (e.g. `https://pulsewire-server.<your-subdomain>.workers.dev` or your custom domain)
   - `INGEST_TOKEN`, `MCP_TOKEN`, `CRON_SECRET`: **three different** random values of at least 32 characters (`openssl rand -hex 32` for each)
   - Optional Grokbot webhook credentials (`GROK_WEBHOOK_URL` + `GROK_WEBHOOK_TOKEN` or `GROK_WEBHOOK_SECRET`)
3. No database setup or migration command is needed: `PulsewireHub` automatically initializes its embedded SQLite schema on first request.
4. In Pulsewire Settings on iPhone, set the webhook URL to `https://<your-worker-host>/api/health` and save `INGEST_TOKEN` as its Keychain auth token. Changing the webhook URL automatically resets HealthKit anchors so your available Apple Health history uploads to the new Worker. Tap **Send Test Payload** to verify auth/parsing (stores nothing and sends no bot notification), then **Sync Now**.
5. Add a remote Streamable HTTP MCP connector to Grokbot for **`/api/mcp`**, with header **`Authorization: Bearer <MCP_TOKEN>`**, using its private credential configuration. Never give Grokbot the upload credentials. The endpoint supports current MCP `2026-07-28` and stateless 2025 clients through the official TypeScript SDK.

The backend uses the official MCP SDK, Zod, and Cloudflare Durable Object SQLite storage. Health samples and credentials are never logged by application code. Responses disable caching. There is no public data endpoint. Protect your Cloudflare account and Worker secrets as stores of private health information.

### Tools and routines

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

### Optional MCP Events

MCP Events adds no additional health fields. It offers another way for a supporting host to react to `health.updated`; the tools and Grokbot webhook continue working independently. The [event extension is a draft](https://github.com/modelcontextprotocol/experimental-ext-triggers-events/blob/main/docs/design-sketch-proposal.md), and Grokbot's support has not been verified. It is **off by default** so an unsupported client loses no existing functionality.

To enable it, set `MCP_EVENTS_ENABLED=true`, a stable `EVENT_SECRET_KEY` (64 hex characters, generated privately), and `EVENT_CALLBACK_ORIGINS` (comma-separated, explicitly trusted HTTPS origins for your MCP host's callbacks). The server implements `events/list`, `events/subscribe`, and `events/unsubscribe` on the same authenticated endpoint. The only event is `health.updated`, optionally filtered with `arguments.metrics`. Delivery is **webhook-only**, with signed callback verification, Standard Webhooks signatures, encrypted signing secrets in PostgreSQL, durable retries, and subscriptions expiring after at most 24 hours. The host must refresh before `refreshBefore`; null/omitted TTL requests receive a finite grant. Callback redirects and origins outside the allowlist are rejected. Keep the encryption key stable; changing it requires clients to resubscribe with their secrets.

This implementation advertises no poll, stream, or cursor replay support (`cursor` is null): subscriptions receive live changes after activation. Initial history and recovery use the MCP tools. Existing in-flight deliveries may complete while a subscription is being removed. Disabling Events stops new event subscriptions and dispatches, without affecting Grokbot's ordinary webhook. Adding this optional path costs subscription storage and callback traffic only when enabled.

## Build and test

Install Xcode 27 and an iOS 27 simulator runtime in Xcode Settings → Components, then:

```sh
brew install xcodegen
xcodegen generate
open Pulsewire.xcodeproj
xcrun simctl list devices available
```

Choose an iPhone simulator UUID from that list:

```sh
xcodebuild build -project Pulsewire.xcodeproj -scheme Pulsewire \
  -destination 'platform=iOS Simulator,id=SIMULATOR_UUID' CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=
xcodebuild test -project Pulsewire.xcodeproj -scheme Pulsewire \
  -destination 'platform=iOS Simulator,id=SIMULATOR_UUID' CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=
```

The generated project is ignored; `project.yml` is the source of truth. Warnings are errors. Tests cover unit conversions, JSON, sleep metadata, ordering, anchors across relaunch, corrupt state, failed writes, Keychain operations, failed-upload replay, stress/energy calibration, sleep/source overlap, activity exclusion and freshness, and Slack status ownership, expiry, and retries. Network tests use an in-process URLProtocol and synthetic data, with no live webhook or Slack account calls.

GitHub Actions uses the [Xcode 27 runner](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md), selects an available iOS 27 iPhone, builds, tests, and uploads logs/results. Simulator CI needs no signing secrets.

## Device and TestFlight

Create **Config/Local.xcconfig** (gitignored) with your own `TEAM_ID` and `BUNDLE_ID`. The tracked configs contain only a placeholder bundle identifier and blank team. Never commit your signing identifiers, tokens, real webhook URLs, or Health data.

Select your team and automatic signing in Xcode. Register the matching app identifier with HealthKit and background delivery enabled. Use a paid Apple Developer membership and create the matching App Store Connect app for TestFlight. Archive for Any iOS Device in Release, then distribute through Organizer to App Store Connect. Complete the required privacy, encryption, and beta testing information there.

Before distributing, verify Health permission prompts, real sample and deletion delivery, background relaunch, locked-device recovery, the Shortcuts intent, live Slack authorization/status updates, VoiceOver, and haptics on your own iOS 27 iPhone. Simulator tests cannot prove device HealthKit background behavior or signing/upload readiness.

See [CONTRIBUTING](CONTRIBUTING.md), [SECURITY](.github/SECURITY.md), and [LICENSE](LICENSE).
