# Pulsewire

Pulsewire turns the Apple Health readings you select into a daily report on sleep, recovery, activity, stress and energy. You can use it privately, share an expiring Slack status, or send selected samples and scores to an HTTPS webhook. An optional single-user Cloudflare Worker stores uploads and exposes MCP tools and notifications. The app uses Swift 6 and Apple frameworks on iOS 27. No account, third-party SDK, analytics, or HealthKit writes are required. MIT licensed.

## Use

1. Open **Today → Explore Sample Data** to try 60 days of fictional readings before granting Health access. The example uses the same calculations and never enters the local cache, journal or sync queue.
2. Open **Settings → Health Metrics**. Choose individual metrics or use the stress and energy preset if available. Tap **Review Health Access** to grant read-only access. Manage existing permissions in Health. iOS keeps these permissions private, so missing readings can also mean missing access.
3. Tap **Refresh on This iPhone** on Today. Open a ring for details, inspect the stress and energy breakdown or tap a 15-minute block. **Settings → Data Coverage** shows the latest reading for each selected metric.
4. Sharing is optional. With a destination configured, **Sync Now** replaces local refresh and enables background sync. **Sync Health Now** is also available in Shortcuts. A webhook receives readable history for *all selected metrics* as well as the original stress and energy snapshot. Review the selection before saving a connection.

## Daily report

The iPhone rebuilds a rolling report from up to 61 days of readable samples on each refresh. Edits, deletions and changes to available history can revise past scores. Early days may have too little history for a baseline. Missing readings leave gaps. The protected report file is excluded from backups and cleared when the metric selection changes. Without a destination, refresh is manual.

- **Recovery & vitals** estimates morning recovery from main sleep, overnight HRV, sleeping heart rate and the recent HRV trend. A score needs sleep and at least one heart signal with seven earlier days from the same source. Resting heart rate can substitute for sleeping heart rate. HRV methods stay separate. Tap any measurement to see its history. Personal ranges describe your readings and have no diagnostic meaning. The existing readiness estimate in the stress and energy breakdown includes a weekly comparison and can differ from morning recovery.
- **Sleep** groups overlapping sleep records by source and wake day. Performance gives 85% weight to time asleep against your goal and 15% to continuity. A gap can reduce continuity without an explicit awake sample. Check the night selector if your latest night is incomplete. Set a wake time to see a sleep start based on your goal, seven days of shortfalls, recent strain and naps. Allow extra time to fall asleep. **Sleep & Reminders** can schedule a single silent reminder 30 minutes before this start. Reschedule after changing the plan.
- **Fitness** estimates cardio strain from heart rate reserve and observed time at effort on a logarithmic 0–21 scale. It skips long gaps. Recorded workout effort can substitute when heart rate coverage is low. Five zones begin at 50%, 60%, 70%, 80% and 90% of estimated reserve. The personal range uses at least seven scored days in the previous four weeks and adjusts for available recovery. Strength work and sparse sampling can leave effort understated.
- **Insights** compares 7 or 30 days with the preceding period. Open a row for up to 60 days of values. **Journal & habits** works independently of Health access. Save a mood, note or custom habit, edit a day, or erase the journal. Comparisons require at least five explicit yes days and five no days with next-morning recovery. Skipped answers are excluded. A difference in averages cannot establish cause and effect.
- **Review my day** lists the observations used by an optional on-device recap. On supported iPhones, tap to generate it with Apple Intelligence. Check the observations for accuracy. Journal content never enters this prompt, sync, widgets, or backups.
- **Settings → Widget & Watch** is off by default. Enabling it sends only sleep performance, morning recovery, cardio strain and the refresh timestamp to a protected App Group file for the widget and the paired Watch via Watch Connectivity. The Watch relies on iPhone refreshes. Scores expire at local midnight and may remain visible until the widget refreshes or the Watch reconnects. Consider Lock Screen visibility before enabling.

Supported metrics: sleep stages, heart rate, resting heart rate, heart rate variability (SDNN and RMSSD), walking heart rate average, heart rate recovery (1-min), VO2 max, blood oxygen, sleeping wrist temperature, respiratory rate, breathing disturbances, steps, active energy, exercise minutes, workouts, workout effort (manual and estimated), time in daylight, and mindful minutes.

## Optional Slack status

Everything runs on your iPhone. An Apple Watch or other Health source supplies the HRV readings. Slack works without a webhook or server.

1. Reuse your existing Slack app's **User OAuth Token** (`xoxp-`), or create a personal Slack app with the user scopes `users.profile:read` and `users.profile:write`. A bot token cannot update a user's status. Reinstall the Slack app in your workspace if you add scopes. [Slack API requirements](https://docs.slack.dev/reference/methods/users.profile.set/).
2. Enter the token privately in Pulsewire Settings, enable Update Slack Automatically, then Save Slack Settings. With no webhook this selects the core sleep, heart, HRV and activity metrics. With a webhook it preserves the existing selection. Review the read-only Health request. The token stays in the device-only Keychain.
3. Disconnect any competing status integration and clear its existing status. Pulsewire preserves an active status that it did not publish.
4. Tap Sync Now. Existing Health history can populate the baseline immediately; otherwise Today shows calibration progress. Enable sleep, heart rate, resting heart rate, HRV and activity/workout metrics for both estimates. Review Health Access after updating; existing installations keep their metric selections.

A published status looks like `Stress ~62 · Energy ~48 (est.)`. Slack uses the earliest expiry of the displayed scores. Unavailable scores display `—` and recent activity displays `Stress Active`. The app leaves active manual statuses alone.

## How the estimates work

**These 0–100 scores are personal wellness estimates.** Physical activation has many causes. The scores cannot identify emotions, diagnose illness, measure remaining calories or guide treatment. Confidence describes available evidence. The coefficients, cutoffs and scores have no clinical validation.

### Personal baseline

The `pulsewire-wellness-v4` calculator uses only selected, readable inputs. It looks back up to 60 prior days with one source per metric. A current source with at least eight days of coverage takes priority, followed by coverage and a stable source identifier tie-break. Workouts from any source can exclude a resting reading. HRV methods stay separate. Typical levels use daily medians, and deviations use the median absolute deviation scaled by 1.4826, a minimum spread and a cap of three in either direction.

### Stress and daytime balance

- Compare quiet, awake HRV with at least seven prior days within three hours of the same local clock time. Movement, workouts and 30 minutes of workout recovery suppress stress. A reading from before a nap or workout cannot resume the score afterward.
- Use the freshest qualifying HRV method, preferring RMSSD on ties. Combine up to three five-minute groups from the last 90 minutes on a log scale. When available, nearby resting heart rate contributes 30% and HRV contributes 70%. Lower HRV and higher heart rate raise the score from a typical value of 30. Isolated HRV or strongly conflicting signals reduce the size of the change.
- The timeline assigns each completed 15-minute period since wake its own evidence. A reading can support just one block. Values of 55 or more count as elevated and 25 or less as restful. Activity, naps and gaps have separate labels. These are classified intervals, not continuous measurements.
- Stress expires 90 minutes after its HRV reading. Energy requires a heart rate or HRV reading within 90 minutes and expires with that signal. Refreshing cannot extend validity. A cached v3 display is replaced at the next calculation.

### Recovery and energy

- Morning energy needs a main sleep of at least three hours ending within the last 30 hours and seven earlier sleep days. Duration versus goal, continuity, regularity, overnight HRV and heart rate inform the starting value. The shortfall is a weighted average of missed sleep across up to ten calendar days with a four-day decay constant. Missing nights are skipped.
- Sleep regularity compares 15-minute samples of asleep stages across 14 complete local days. It requires five adjacent day pairs and skips missing days and daylight-saving transitions. Sleeping heart rate needs three readings during recorded sleep. Resting heart rate can separately inform energy.
- Readiness compares at least three recorded nights in the latest seven wake dates with at least seven earlier nights outside that window. It combines sleep, overnight recovery and the weekly log-HRV trend. Multiple shifted vitals or an extreme deviation lower confidence. No vitals status is shown without a comparison.
- Time awake, activity and observed stress draw down energy proportionally. The model uses saturating sleep pressure, a small body-clock adjustment anchored to habitual sleep midpoint, and capped nap and rest credits. The point breakdown reconciles to the displayed estimate.
- Heart-rate-reserve workload (TRIMP) requires paired readings during exercise or active movement. With insufficient workout evidence, the calculator uses one available activity measure in priority order of active energy, exercise minutes or steps. The current workout total follows wake time when known. The 7-day and 28-day exponentially weighted averages use calendar days to avoid charging overnight activity twice.

For background on the design, see [HRV measurement conditions](https://pubmed.ncbi.nlm.nih.gov/31451951/), [ambulatory measurement and confounding factors](https://pmc.ncbi.nlm.nih.gov/articles/PMC11539922/) and [the two-process model of sleep regulation](https://pubmed.ncbi.nlm.nih.gov/26762182/). These references describe underlying concepts. The scoring formula is specific to Pulsewire.

**Rollout order** — Update the receiver before releasing the iPhone build. Older receivers reject v4. The updated receiver accepts queued v1–v3 uploads as well as v4. The trends tool retains daily history across versions and limits summary averages and elevated-vitals counts to the latest version in the window. See `summary.algorithm` and `summary.daysInAverages`.

## Webhook sync and delivery

Initial webhook sync reads up to 30 days of heart rate, steps, exercise minutes and active energy, and 90 days of other selected metrics. Subsequent anchored queries read additions and deletions in batches of up to 500 changes per metric. Background delivery uses HealthKit observer queries, restored at launch. iOS controls background timing; force-quitting, locked Health data, or system restrictions can delay sync.

Before upload, the app atomically persists the JSON body, request ID, destination, and proposed anchors. Only a 2xx response advances anchors and removes that batch. A failed request stops the sync; the same batch retries on the next manual sync, Health update, app activation, or protected-data unlock notification. There is no guaranteed retry interval or continuous background process.

Requests include `Content-Type: application/json`, `Idempotency-Key`, and an optional `X-Pulsewire-Token`. Redirects are rejected. Receivers should deduplicate both request IDs and sample UUIDs: if the server accepts a request but its response is lost, delivery can repeat. Changing the destination resets anchors and the outbox so available history is exported to the new receiver. Upgrading from the older destination-independent anchor format also restarts history once. Disabling a metric discards an incompatible unsent batch without advancing its anchors.

The final batch includes the estimate snapshot, `enabledMetrics` and the device sync timestamp even when there are no new samples. This is retried through the same outbox. A recent heartbeat does not imply recent Watch measurements or prove that HealthKit read access was granted.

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

Install Xcode 27 with the watchOS 27 SDK and an iOS 27 simulator runtime in Xcode Settings → Components, then:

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

Select your team and automatic signing in Xcode. Register the app identifier with HealthKit and background delivery enabled. Also provision the widget (append `.widget`) and Watch app (append `.watchkitapp`). Enable the same App Group, `group.$(BUNDLE_ID)` with your bundle ID substituted, for the iPhone and widget targets. Use a paid Apple Developer membership and create the matching App Store Connect app for TestFlight. Archive for Any iOS Device in Release, then distribute through Organizer to App Store Connect. Complete the required privacy, encryption, and beta testing information there.

Before distributing, verify Health permission prompts, real sample and deletion delivery, background relaunch, locked-device recovery, the Shortcuts intent, live Slack authorization/status updates, VoiceOver, and haptics on your own iOS 27 iPhone. Test the widget and paired Watch with sharing on and off, confirm reminder delivery, and check the optional recap with Apple Intelligence available and unavailable. Simulator tests cannot prove device HealthKit background behavior or signing/upload readiness.

See [CONTRIBUTING](CONTRIBUTING.md), [SECURITY](.github/SECURITY.md), and [LICENSE](LICENSE).
