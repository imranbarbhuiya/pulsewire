# Pulsewire

A personal iPhone app that reads selected Apple Health metrics, updates your Slack status with an HRV strain estimate, and optionally sends JSON to your HTTPS webhook. iOS 27 and Xcode 27; Swift 6 strict concurrency. No Pulsewire account, analytics, third-party dependencies, or HealthKit writes. MIT licensed.

## Use

- **Settings:** enable Slack and save a user OAuth token, or configure an optional HTTPS webhook. Send Test Payload checks only the webhook using synthetic data.
- **Metrics:** enable metrics and tap Review Health Access to request read-only permission for those types. Existing permissions are managed in the Health app. HealthKit does not disclose whether you granted read access.
- **Status:** sync manually and see the last result. Add **Sync Health Now** in Shortcuts, Siri, or an Action Button shortcut.

Supported metrics: sleep stages, heart rate, resting heart rate, heart rate variability (SDNN and RMSSD), walking heart rate average, blood oxygen, sleeping wrist temperature, respiratory rate, steps, active energy, exercise minutes, workouts, and mindful minutes.

## Slack without Welltory or a server

Everything runs on your iPhone. An Apple Watch or other Health source supplies the HRV readings. Slack-only use needs no webhook, bot process, Vercel deployment, or additional raw-data store.

1. Reuse your existing Slack app's **User OAuth Token** (`xoxp-`), or create a personal Slack app with the user scopes `users.profile:read` and `users.profile:write`. A bot token cannot update a user's status. Reinstall the Slack app in your workspace if you add scopes. [Slack API requirements](https://docs.slack.dev/reference/methods/users.profile.set/).
2. Enter the token privately in Pulsewire Settings, enable Update Slack Automatically, then Save Slack Settings. This enables the two HRV metrics and requests read-only Health permission. The token stays in the device-only Keychain.
3. Disconnect Welltory's Slack integration and clear its existing status so the two apps do not compete. Pulsewire preserves an active status that it did not publish.
4. Tap Sync Now. Existing Health history can populate the baseline immediately; otherwise the Status screen shows calibration progress.

A published status looks like `HRV strain: 72/100 (estimate)`. **This is an HRV-relative index, not a measured stress percentage, a diagnosis, or Welltory's algorithm.** It does not estimate energy. Breathing, posture, exercise, illness, and measurement conditions can affect HRV; a high or low index does not establish how you feel.

The calculation is deliberately inspectable:

- Prefer RMSSD when it has a sufficient baseline; otherwise use SDNN with its own baseline. Availability depends on what your Watch or another source actually writes to Health.
- Keep HRV metrics and source bundle identifiers separate.
- Use the latest reading from the last 90 minutes. Compare it with the median for each of at least **7 distinct prior days** within the preceding 30 days, using readings within 3 hours of the same local clock time. Each day gets equal weight.
- Score = `100 × (1 − percentile rank)` among those daily medians, counting ties halfway. A reading near the baseline median gives 50; below all baseline medians gives 100; above all gives 0. Seven days and the time window are app conventions, not clinical validation.

The app reads this history directly from HealthKit on sync and stores only its last published status and sample ID for retry/ownership checks. It sends Slack only the status text, emoji, and expiration. Raw HRV, sleep, and other Health samples are not sent to Slack.

Statuses expire **90 minutes after the measurement**, even if the app is terminated. Old data never extends a status indefinitely. API/network failures retry on the next sync while a reading remains fresh; repeated successful readings are deduplicated. A user-set active status is preserved. iOS controls background execution, and Apple Watch readings are intermittent: this is not a continuously live monitor or a guaranteed update interval.

## Webhook sync and delivery

Anchored HealthKit queries read available history on first use, then additions and deletions, in batches of up to 500 changes per metric. There is no moving date filter that could miss late-arriving samples. Background delivery uses HealthKit observer queries, restored at launch. iOS controls background timing; force-quitting, locked Health data, or system restrictions can delay sync.

Before upload, the app atomically persists the JSON body, request ID, destination, and proposed anchors. Only a 2xx response advances anchors and removes that batch. A failed request stops the sync; the same batch retries on the next manual sync, Health update, app activation, or protected-data unlock notification. There is no guaranteed retry interval or continuous background process.

Requests include `Content-Type: application/json`, `Idempotency-Key`, and an optional `X-Pulsewire-Token`. Redirects are rejected. Receivers should deduplicate both request IDs and sample UUIDs: if the server accepts a request but its response is lost, delivery can repeat. Changing the destination or disabling a metric discards an incompatible unsent batch without advancing its anchors, so still-enabled data can be read again. Previously acknowledged history is not resent to a new destination.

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
      "id": "00000000-0000-0000-0000-000000000001",
      "type": "Steps",
      "timestamp": "2026-01-01T11:00:00Z",
      "value": 1234,
      "unit": "count"
    }
  ],
  "deletedSamples": [
    {"id": "00000000-0000-0000-0000-000000000002", "type": "Steps"}
  ]
}
```

Samples may include `endTimestamp` and string-valued `metadata`. Heart and respiratory rates use count/min, HRV uses ms, temperature uses °C, energy uses kcal, and exercise uses min. Blood oxygen uses HealthKit's fraction (0.98 means 98%) with unit `%`. Sleep values retain HealthKit category codes and a `stage` string. Mindfulness and workouts use duration in minutes. Workout metadata includes the raw HealthKit `activityType` code, energy in kcal, and distance in meters. Summaries belong on the receiver; an incremental batch is not a complete day's data. Test samples carry `metadata.test = "true"` and have no HealthKit UUID.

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

The generated project is ignored; `project.yml` is the source of truth. Warnings are errors. Tests cover unit conversions, JSON, sleep metadata, ordering, anchors across relaunch, corrupt state, failed writes, Keychain operations, failed-upload replay, HRV baseline/rank calculations, and Slack status ownership, expiry, and retries. Network tests use an in-process URLProtocol and synthetic data, with no live webhook or Slack account calls.

GitHub Actions uses the [Xcode 27 runner](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md), selects an available iOS 27 iPhone, builds, tests, and uploads logs/results. Simulator CI needs no signing secrets.

## Device and TestFlight

Create **Config/Local.xcconfig** (gitignored) with your own `TEAM_ID` and `BUNDLE_ID`. The tracked configs contain only a placeholder bundle identifier and blank team. Never commit your signing identifiers, tokens, real webhook URLs, or Health data.

Select your team and automatic signing in Xcode. Register the matching app identifier with HealthKit and background delivery enabled. Use a paid Apple Developer membership and create the matching App Store Connect app for TestFlight. Archive for Any iOS Device in Release, then distribute through Organizer to App Store Connect. Complete the required privacy, encryption, and beta testing information there.

Before distributing, verify Health permission prompts, real sample and deletion delivery, background relaunch, locked-device recovery, the Shortcuts intent, live Slack authorization/status updates, VoiceOver, and haptics on your own iOS 27 iPhone. Simulator tests cannot prove device HealthKit background behavior or signing/upload readiness.

See [CONTRIBUTING](CONTRIBUTING.md), [SECURITY](.github/SECURITY.md), and [LICENSE](LICENSE).
