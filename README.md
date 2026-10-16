# Pulsewire

A personal iPhone app that reads selected Apple Health metrics, updates your Slack status with approximate stress and energy scores, and sends JSON to your HTTPS webhook. An optional Vercel receiver gives Grokbot access to uploaded health data through MCP tools and notifications. iOS 27 and Xcode 27; Swift 6 strict concurrency. The iOS app has no third-party dependencies, analytics, account, or HealthKit writes. MIT licensed.

## Use

- **Settings:** enable Slack and save a user OAuth token, or configure an optional HTTPS webhook. Send Test Payload checks only the webhook using synthetic data.
- **Metrics:** enable metrics and tap Review Health Access to request read-only permission for those types. Existing permissions are managed in the Health app. HealthKit does not disclose whether you granted read access.
- **Status:** sync manually and see the last result. Add **Sync Health Now** in Shortcuts, Siri, or an Action Button shortcut.

Supported metrics: sleep stages, heart rate, resting heart rate, heart rate variability (SDNN and RMSSD), walking heart rate average, blood oxygen, sleeping wrist temperature, respiratory rate, steps, active energy, exercise minutes, workouts, and mindful minutes.

## Slack without Welltory or a server

Everything runs on your iPhone. An Apple Watch or other Health source supplies the HRV readings. Slack-only use needs no webhook, bot process, Vercel deployment, or additional raw-data store.

1. Reuse your existing Slack app's **User OAuth Token** (`xoxp-`), or create a personal Slack app with the user scopes `users.profile:read` and `users.profile:write`. A bot token cannot update a user's status. Reinstall the Slack app in your workspace if you add scopes. [Slack API requirements](https://docs.slack.dev/reference/methods/users.profile.set/).
2. Enter the token privately in Pulsewire Settings, enable Update Slack Automatically, then Save Slack Settings. This enables the core sleep, heart, HRV and activity/workout metrics and requests read-only Health permission. The token stays in the device-only Keychain.
3. Disconnect Welltory's Slack integration and clear its existing status so the two apps do not compete. Pulsewire preserves an active status that it did not publish.
4. Tap Sync Now. Existing Health history can populate the baseline immediately; otherwise the Status screen shows calibration progress. Enable sleep, heart rate, resting heart rate, HRV and activity/workout metrics for both estimates. Review Health Access after updating; existing installations keep their metric selections.

A published status looks like `Stress ~62 · Energy ~48 (est.)`. Both are personal heuristic indices on a 0–100 scale, for approximate/fun use. They are not Welltory scores, measured psychological stress, diagnoses, or remaining calories. Stress and energy are independent; energy is not `100 − stress`. Calculation happens on the iPhone without an LLM or third-party SDK. The exact same snapshot is sent to the webhook even if Slack is disabled or its API fails.

### Calculation: `pulsewire-wellness-v2`

Only enabled, readable metrics are used, over the last 29 days. Each metric uses one source, selected by the number of distinct days of coverage with a deterministic source-name tie break. Sources and HRV types are never pooled. Comparisons use up to 28 prior days, daily medians, and robust deviations from the median (`1.4826 × MAD`, with scale floors); deviations are capped at ±3. Seven distinct baseline days are required. These constants and weights are app conventions, not clinically validated parameters.

- **Stress:** compare the median of up to three recent inactive log-RMSSD readings with prior readings within ±3 hours of that time of day. Fall back to SDNN with its own baseline. Where a nearby heart-rate measurement and baseline exist, combine 70% HRV suppression with 30% heart-rate elevation; otherwise use HRV alone with low confidence. Map activation to `clamp(30 + 20 × deviation, 0…100)`. Ignore explicitly active heart readings and workout/recovery periods in the heart-rate baseline. Workouts plus 30 minutes of recovery, over 150 steps in the preceding 15 minutes, five exercise minutes, or explicit active heart-rate context withhold current stress rather than treating movement as psychological stress.
- **Morning energy:** identify the most recent main sleep (at least three hours, ending within 30 hours). Union overlapping sleep intervals and group segments separated by at most 90 minutes. Require seven prior sleep days. Sleep contributes 60%, overnight HRV 25%, and resting HR 15%, reweighting available components. Sleep is 80% duration relative to your configurable Sleep Goal (default eight hours) and 20% continuity. Recovery components start at 75 and move by 12 points per robust deviation. Neither REM nor deep-sleep minutes receive speculative extra weights.
- **Daytime energy:** reduce the morning reserve by four points per average hour of sleep shortfall over three nights. Accumulate a load of two points per hour awake, plus up to 30 for physical load. Physical load uses active calories relative to your median daily load, falling back to exercise minutes or steps; these overlapping signals are never added together. Supported elevated-stress intervals add at most six load points per hour; an HRV observation only supports 30 minutes of this history. Low-stress intervals can restore up to five points; recorded naps up to ten. Unobserved intervals are not assumed calm. Remaining reserve is `morningReserve × exp(−accumulatedLoad / morningReserve)` (zero when the morning reserve is zero), then nap/rest credits are added and the result is clamped to 0–100. This proportional drain avoids repeatedly clamping an ordinary long day to zero, while allowing very low reserves under extreme load. Version 1 directly subtracted all load from the morning score and could exhaust the index too quickly; the receiver still accepts queued version-1 snapshots.
- **Context and confidence:** unusual wrist temperature, respiratory rate or blood oxygen relative to their own baselines lowers confidence rather than diagnosing illness or directly multiplying stress. Mindful minutes alone do not award recovery. Walking HR is exported as context, not included in scoring. Sparse HRV lowers energy confidence. Calibration and missing scores remain explicit.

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

## Grokbot, Vercel, and MCP

The optional `server/` project receives every enabled metric listed above, not just HRV. It is a personal, single-user service: one database and one set of credentials per installation. It does not export every possible HealthKit type. Enable all the metric toggles if you want all supported data. Historical samples stay stored until HealthKit sends deletions or you erase the server database; disabling a toggle stops future collection without erasing past uploads. The optional `estimates` field carries the phone-calculated stress and energy snapshot, separate from raw samples. **Active Energy** samples mean energy burned in kcal, not the energy score.

Flow: Apple Watch → iPhone HealthKit → Pulsewire → HTTPS receiver → Neon PostgreSQL → Grokbot MCP tools/routines. Only a new phone upload can supply newer measurements. The server cannot wake the iPhone or force Watch measurements.

### Deploy the receiver

1. Create a private Neon PostgreSQL database. In Vercel, import this repository with **Root Directory `server`**, framework **Other**, and **Node.js 24**. The committed `vercel.json` configures the API function and a daily retry/cleanup cron.
2. Set production environment variables from `server/.env.example`. `DATABASE_URL` is the Neon connection string; `PUBLIC_URL` is your stable HTTPS deployment origin. Generate **different** random values of at least 32 characters for `INGEST_TOKEN`, `MCP_TOKEN`, and `CRON_SECRET` (for example, run `openssl rand -hex 32` privately for each). Do not commit the values or put them in a URL. Optional variables can remain unset. Redeploy after changing Vercel environment variables.
3. Install the schema once. In `server/`, run `npm ci --ignore-scripts`, create a gitignored `.env` containing your database connection string, then run `node --env-file=.env --import tsx migrate.ts`. The migration is repeatable. Use a separate database and credentials for preview deployments; do not connect public previews to your personal health database.
4. In Pulsewire, set the webhook to your deployment's **`/api/health`** and save `INGEST_TOKEN` as its Keychain auth token. Enable the desired metrics, review Health access, and Sync Now. Send Test Payload verifies authentication and parsing but deliberately stores nothing and sends no bot notification.
5. Add a remote Streamable HTTP MCP connector to Grokbot for **`/api/mcp`**, with header **`Authorization: Bearer <MCP_TOKEN>`**, using its private credential configuration. Never give Grokbot the upload or database credentials. The endpoint supports current MCP `2026-07-28` and stateless 2025 clients through the official TypeScript SDK. A host that only accepts OAuth connectors needs a separate supported authentication setup; OAuth is not implemented here.

The backend uses the official MCP SDK, Neon driver, Vercel background helper, and Zod. Health samples and credentials are never logged by application code. Responses disable caching. PostgreSQL access belongs only to the server; there is no public data endpoint. Protect your Vercel project, database, and backups as stores of private health information.

### Tools and routines

| MCP tool | Returns |
| --- | --- |
| `get_latest_health` | Latest sample per metric, plus sync freshness; omit `metrics` or pass `[]` for all |
| `get_health_history` | Samples within required ISO 8601 `from`/`to` bounds; optional `metrics`, `limit` (1–500), and `cursor`; follow `nextCursor` until null |
| `get_health_changes` | Current sample additions/updates and deletion IDs ordered by upload revision, including late-arriving old measurements; follow `cursor` while `hasMore`, and save it after processing for the next run |
| `get_sync_status` | Last received upload, device sync timestamp, enabled/supported metrics, sample count, pending/exhausted notifications, and freshness caveats |

`get_sync_status` and `get_latest_health` (under `sync.estimates`) return the latest phone snapshot. `get_health_changes` includes `estimates` on every response, even when its raw-data cursor has not advanced. Read that field on every run: estimates are separate from raw metric filtering and the sample cursor. Missing/expired scores are null, with validity and context retained; a late retry cannot replace a newer calculation. Compare score trends within the same algorithm version; a model update is not a physiological change. No estimates are fabricated for older app builds. An estimates-only upload can wake the webhook routine. Score history is not exposed by `get_health_history`.

These tools read stored data and cannot modify HealthKit or Slack. Overlapping Health sources can record the same activity: use provenance and time ranges before calculating daily totals. The server preserves sample values and units and returns the phone-calculated estimates without recalculating them. Deleted samples disappear from subsequent reads, including their stored measurement data; tombstones retain only type/UUID to prevent delayed uploads resurrecting them.

For periodic review, ask your Grokbot to create a routine such as: **“Every hour, use Pulsewire's get_sync_status and get_health_changes to review uploaded health data. Initially omit the cursor; thereafter use your saved cursor. Apply samples by type/UUID, remove deletedSamples, and save each returned cursor only after processing the page. Continue while hasMore. Check measurement timestamps and treat missing or stale data as unknown. Report meaningful changes here; keep quiet when nothing changed. Do not update Slack.”** Check its saved schedule/time zone and run a safe test.

The changes cursor tracks uploads, independently of measurement timestamps and seven-day notification retention. A measurement written late or deleted later is therefore discoverable on a subsequent review. Repeated changes to one sample can coalesce into its latest state. Omit the cursor to start over if you change the metric filter or recreate the database. Use `get_health_history` for date-based analysis; its pagination cursor is separate.

For notifications, ask the bot to add a webhook trigger to that routine. [Grokbot's routine panel](https://prod.cursor.com/help/grok-bot/routines) supplies a **POST URL and bearer key**. Save them privately in Vercel as `GROK_WEBHOOK_URL` and `GROK_WEBHOOK_TOKEN`. Alternatively, [Grok automation webhooks](https://docs.x.ai/grok/automations/webhooks) supply a `whsec_` signing secret; use `GROK_WEBHOOK_SECRET` instead of the bearer key. Set exactly one credential. These are different webhook authentication formats.

The receiver persists samples and notification work in one PostgreSQL transaction before acknowledging the phone. Notifications contain only an event ID and batch/metric/count summary. Grokbot fetches actual values through MCP; configure it to deduplicate repeated `eventId` values. Grok notifications coalesce the backlog and run at most once per `GROK_MIN_INTERVAL_SECONDS` (default 900). The first notification can arrive during the initial history import: the hourly routine should revisit data until the import finishes. This is a rate limit, not a guaranteed delivery interval.

Failed callbacks use durable leases and exponential backoff, stop after eight attempts, and remain visible as failed deliveries until cleanup. Redirects are rejected. Retries run after uploads or authenticated calls to **`/api/dispatch`**; Vercel's daily cron is a fallback compatible with Hobby. For more frequent retries, configure repository Actions secrets **`PULSEWIRE_DISPATCH_URL`** (the production `/api/dispatch` URL) and **`PULSEWIRE_CRON_SECRET`** (same value as `CRON_SECRET`). The included workflow requests a dispatch every 15 minutes and otherwise does nothing. GitHub schedules can be delayed or disabled after inactivity; for stronger timing use a suitably frequent external scheduler or a paid Vercel cron. Each worker handles at most 20 notifications; repeat dispatch to drain a larger backlog. Event summaries and their deliveries expire after seven days; sample history and idempotency receipts are retained. Use the hourly MCP routine to recover from missed notifications.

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
