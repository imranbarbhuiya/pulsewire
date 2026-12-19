# Sharing and sync

## Optional Slack status

Everything runs on your iPhone. An Apple Watch or other Health source supplies the HRV readings. Slack works without a webhook or server.

1. Reuse your existing Slack app's **User OAuth Token** (`xoxp-`), or create a personal Slack app with the user scopes `users.profile:read` and `users.profile:write`. A bot token cannot update a user's status. Reinstall the Slack app in your workspace if you add scopes. [Slack API requirements](https://docs.slack.dev/reference/methods/users.profile.set/).
2. Enter the token privately in Pulsewire Settings, enable Update Slack Automatically, then Save Slack Settings. With no webhook this selects the core sleep, heart, HRV and activity metrics. With a webhook it preserves the existing selection. Review the read-only Health request. The token stays in the device-only Keychain.
3. Disconnect any competing status integration and clear its existing status. Pulsewire preserves an active status that it did not publish.
4. Tap Sync Now. Existing Health history can populate the baseline immediately; otherwise Today shows calibration progress. Enable sleep, heart rate, resting heart rate, HRV and activity/workout metrics for both estimates. Review Health Access after updating; existing installations keep their metric selections.

The only health information shared with Slack is your estimated **stress and energy**. A status looks like `Stress ~62 · Energy ~48 (est.)`. Unavailable scores display `—`. The update includes a color emoji and expires at the earliest expiry of the displayed scores. Pulsewire checks your existing status to preserve manual updates. Anyone who can see your status can see these estimates.

## Webhook sync and delivery

1. In **Settings → Health Metrics**, select only the categories you want to send. Review Health access. Granting read access alone never enables a webhook.
2. In **Settings → Custom Webhook**, enter the exact HTTPS address and optional authentication token. Do not embed secrets in the address. A saved token can be reused only for the same address.
3. Tap **Review Sharing**. Verify the full destination, token choice, metrics, history, summary and background delivery. **Cancel** leaves the current connection unchanged. **Allow Webhook Uploads** authorizes automatic delivery as well as manual sync and Shortcuts.
4. Optionally use **Send Test Payload** to send synthetic steps, time and time zone to the approved address. Tap **Sync Now** to upload actual changes.

Existing connections from versions without explicit approval start paused. Adding a metric, including one you previously removed, pauses webhook uploads until the new selection is approved. Removing a metric stops sharing it. Slack can continue independently.

**Pause Uploads** stops new uploads and retains the connection and queue. **Disconnect Webhook** removes the address, token, outbox and progress. Connecting again can resend history. Neither action recalls an in-flight request, deletes remote data or revokes assistants.

Initial webhook sync reads up to 30 days of heart rate, steps, exercise minutes and active energy, and 90 days of other selected metrics. Subsequent anchored queries read additions and deletions in batches of up to 500 changes per metric. Background delivery uses HealthKit observer queries, restored at launch. iOS controls background timing; force-quitting, locked Health data, or system restrictions can delay sync.

Before upload, the app atomically persists the JSON body, request ID, destination, and proposed anchors. Only a 2xx response advances anchors and removes that batch. A failed request stops the sync; the same batch retries on the next manual sync, Health update, app activation, or protected-data unlock notification. There is no guaranteed retry interval or continuous background process.

Requests include `Content-Type: application/json`, `Idempotency-Key`, and an optional `X-Pulsewire-Token`. Redirects are rejected. Receivers should deduplicate both request IDs and sample UUIDs: if the server accepts a request but its response is lost, delivery can repeat. Changing the destination resets anchors and the outbox so available history is exported to the new receiver. Upgrading from the older destination-independent anchor format also restarts history once. Disabling a metric discards an incompatible unsent batch without advancing its anchors.

The final batch includes the estimate snapshot, `enabledMetrics` and the device sync timestamp even when there are no new samples. This is retried through the same outbox. A recent heartbeat does not imply recent Watch measurements or prove that HealthKit read access was granted.

The webhook URL, approval, selection, Slack opt-in and last published Slack status live in UserDefaults. Tokens use the device-only Keychain, accessible after first unlock. The webhook token and its destination are saved together. The outbox and anchors live in Application Support, excluded from backup and protected until first unlock. They contain sensitive Health data until delivery or disconnection. Neither tokens nor server response bodies are logged. Raw Health samples go only to the webhook you approve.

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

For the optional hosted receiver, see [Connect an assistant](assistants.md).
