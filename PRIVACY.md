# Pulsewire privacy policy

Pulsewire is an iPhone wellness app. You can use it without an account. The developer does not operate a central health database or receive your measurements by default. Pulsewire has no advertising or analytics SDKs and does not sell your data or track you across apps.

## Apple Health and your report

Pulsewire requests read-only access to the Health categories you select. These can include sleep, heart signals, breathing, oxygen, wrist temperature, activity, workouts, fitness, daylight and mindfulness. It uses readings, times and source information to estimate scores, establish baselines and show trends. Sample data is fictional.

Reports are calculated on your iPhone. The optional daily recap uses Apple’s on-device model with selected report observations. It excludes journal entries. Local refresh checks for new readings when you open the app. You can turn it off under Settings → Privacy & Data.

## Storage on your iPhone

Pulsewire caches the latest report, including about two months of trends. Refreshing replaces it. The journal keeps moods, notes and habits until you delete them. Report, journal and sync files use iOS file protection and are excluded from device backups. The journal is unavailable while the phone is locked. Sync files can be read after the first unlock so background uploads can finish.

Settings store preferences, the webhook address and approval, and the last status Pulsewire published to Slack. Keep secrets out of URLs. Slack and webhook tokens use this device’s Keychain. Clear the Slack token and save to remove it. Disconnect Webhook removes the webhook address, token, queued uploads and upload progress. Sync Diagnostics retains up to 25 recent results until replaced or cleared.

## Optional sharing

Widget & Watch sends today’s sleep, recovery, strain and refresh time to a shared widget file and your paired Watch. These can appear on the Lock Screen. Turn sharing off to clear the summary on the next widget refresh and Watch connection.

The only health information Pulsewire shares with Slack is your estimated stress and energy. With automatic updates enabled, Pulsewire checks your current status to preserve manual updates. It sends status text, a color emoji and an expiration time. It never sends raw readings to Slack. Anyone who can see your Slack status may see these estimates. Disable updates and save in Settings. Remove an existing status in Slack and revoke the token there if needed.

A custom webhook receives data only after you approve its HTTPS address and selected Health metrics in Settings → Custom Webhook. This is separate from granting Apple Health access. The first upload can include up to 30 days of heart rate, steps, exercise minutes and active energy, and up to 90 days of other selected metrics. Changing destinations or reconnecting can resend this history.

Uploads can include values, units, times, sample and deletion IDs, sources, motion and workout details, time zone, selected categories and score summaries. Summaries may include stress, energy, readiness, sleep, heart trends, training load and vital signs. Updates can run in the background. Send Test Payload uses a fictional step count, the time and time zone.

Adding a metric pauses uploads until you approve the new selection. Turning one off stops sharing it. Pause Uploads keeps your saved connection and pending uploads. Disconnect Webhook removes them. Neither can recall requests already sent or erase the recipient’s copies.

## Receivers and assistants

The optional Pulsewire receiver runs in a Cloudflare account controlled by its operator. An authorized assistant can read retained uploads and estimates, read and write receiver notes and subscribe to enabled events. Event callbacks include update metadata such as metric names and counts. They omit measurement values. A separately configured notification webhook may also receive update alerts. Checking an assistant server requests public setup information. Opening setup can share the server address with the selected service or copy it to the clipboard.

Use only destinations you trust. The operator, hosting provider, assistant and any recipients may process data under their own policies. The receiver stores uploaded data without a general expiry. Its delivery logs can include the callback host, attempt number, duration and outcome. Hosting providers may keep operational logs and backups. Deleting a Health sample can propagate on a later sync. Copies, change records and notes may remain. Turning off sync does not revoke assistant access.

## Your choices and deletion

Manage Health permissions in Apple Health. Clear the cached report in Settings → Privacy & Data. A later refresh or sync creates a new report. Delete individual journal entries or erase the journal in Insights → Journal & Habits. Deleting the app removes its local files. It does not delete Apple Health data, remote copies or necessarily Keychain items.

On a supported receiver, use Manage Receiver with the owner’s management token to revoke an OAuth client, clear event subscriptions or erase uploaded history. The management token is held in memory during use. Erasing history leaves server notes, authorizations, subscriptions and the last event success and failure times intact. A later upload can add data again. Ask the receiver operator to remove other records, rotate shared credentials or delete the receiver. Contact each connected provider separately about retained copies and backups.

## Contact

For questions about this app or a deletion request, email imranbarbhuiya.fsd@gmail.com. Do not include Health readings, credentials or private server addresses. The developer cannot access or erase data on a receiver you or someone else operates.
