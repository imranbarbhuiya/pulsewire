# Pulsewire privacy policy

Pulsewire is an iPhone wellness app. You can use it without an account. The developer does not operate a central health database or receive your measurements by default. Pulsewire has no advertising or analytics SDKs and does not sell your data or track you across apps.

## Apple Health and your report

Pulsewire requests read-only access to the Health categories you select. These can include sleep, heart signals, breathing, oxygen, wrist temperature, activity, workouts, fitness, daylight and mindfulness. It uses readings, times and source information to estimate scores, establish baselines and show trends. Sample data is fictional.

Reports are calculated on your iPhone. The optional daily recap uses Apple’s on-device model with selected report observations. It excludes journal entries. Local refresh checks for new readings when you open the app. You can turn it off under Settings → Privacy & Data.

## Storage on your iPhone

Pulsewire caches the latest report, including about two months of trends. Refreshing replaces it. The journal keeps moods, notes and habits until you delete them. Report, journal and sync files use iOS file protection and are excluded from device backups. The journal is unavailable while the phone is locked. Sync files can be read after the first unlock so background uploads can finish.

Settings store preferences, the webhook address and approval, and the last status Pulsewire published to Slack. Keep secrets out of URLs. Slack and webhook tokens use this device’s Keychain. Clear the Slack token and save to remove it. Disconnect Webhook removes the webhook address, token, queued uploads and upload progress. Sync Diagnostics retains up to 25 recent results until replaced or cleared.

## Optional sharing

External sharing is off by default and starts only after you choose a destination and approve its scope. At your direction, Pulsewire sends only the fields you select directly from this iPhone to that destination. The Pulsewire developer does not receive or keep a central copy of these transfers. Slack, webhook operators and assistant providers may process or retain what they receive under their own policies.

Widget & Watch sends today’s sleep, recovery, strain and refresh time to a shared widget file and your paired Watch. These can appear on the Lock Screen. Turn sharing off to clear the summary on the next widget refresh and Watch connection.

At your direction, Pulsewire sends only your estimated stress and energy to the Slack workspace you connect. With automatic updates enabled, Pulsewire checks your current status to preserve manual updates. It sends status text, a color emoji and an expiration time. It never sends raw readings to Slack or sends them to the Pulsewire developer. Anyone who can see your Slack status may see these estimates. Disable updates and save in Settings. Remove an existing status in Slack and revoke the token there if needed.

A custom webhook receives data only after you approve its HTTPS address and selected Health metrics in Settings → Custom Webhook. This is separate from granting Apple Health access. The first upload can include up to 30 days of heart rate, steps, exercise minutes and active energy, and up to 90 days of other selected metrics. Changing destinations or reconnecting can resend this history.

Uploads can include values, units, times, sample and deletion IDs, sources, motion and workout details, time zone, selected categories and score summaries. Summaries may include stress, energy, readiness, sleep, heart trends, training load and vital signs. Updates can run in the background. Send Test Payload uses a fictional step count, the time and time zone.

Adding a metric pauses uploads until you approve the new selection. Turning one off stops sharing it. Pause Uploads keeps your saved connection and pending uploads. Disconnect Webhook removes them. Neither can recall requests already sent or erase the recipient’s copies.

## Receivers and assistants

The optional Pulsewire receiver runs in a Cloudflare account controlled by its operator. Checking a server requests public setup information. Opening setup can share the server address with the selected service or copy it to the clipboard. Check the receiver and the assistant’s return address before approving.

On a receiver with permission controls, each connection has separate access. Choose specific current scores, trends, daily summaries, individual readings, receiver notes or notifications. Note reading and writing are separate. Summaries can include a daily value based on a single measurement. Individual readings include measurement IDs and times. Latest only can return an older reading. Full access includes all past and future uploads, sources, scores, sync details, reading and adding receiver notes, and enabled events. Older receivers may grant full access to every connection. No assistant can access the private iPhone journal through Pulsewire.

Choose one current-score request within ten minutes, seven days, thirty days or until revoked. The receiver records the connection name, identifier, approved permissions, creation and expiry, last use, and OAuth return host where applicable. It stores credential hashes. Receiver notes can identify the author by a pseudonymous connection label. A copied assistant key or sign-in code stays on this iPhone’s clipboard for up to a minute. Sign-in codes expire after five minutes or one approval.

Event callbacks include update times, identifiers, metric names and counts without measurement values or notes. Notifications require separate permission with selected data. An independently configured notification webhook can also receive these details across uploads, even with no active assistant connection.

Use only destinations you trust. The operator, hosting provider, assistant and any recipients may process data under their own policies. The receiver stores uploaded data without a general expiry. Its delivery logs can include the callback host, attempt number, duration and outcome. Hosting providers may keep operational logs and backups. Deleting a Health sample can propagate on a later sync. The receiver retains deletion IDs, types and known measurement times to prevent duplicates and filter change history. Copies, change records and notes may remain. Turning off sync does not revoke assistant access.

## Your choices and deletion

Manage Health permissions in Apple Health. Clear the cached report in Settings → Privacy & Data. A later refresh or sync creates a new report. Delete individual journal entries or erase the journal in Insights → Journal & Habits. Deleting the app removes its local files. It does not delete Apple Health data, remote copies or necessarily Keychain items.

On a supported receiver, use Manage Receiver with the owner’s management token to review, reduce or revoke each connection, clear event subscriptions or erase uploaded history. Approving another connection leaves earlier approvals in place. Reducing or revoking a connection clears its subscriptions and pending retries. Requests already sent can finish. The management token is held in memory during use. Erasing history leaves server notes, authorizations, subscriptions and the last event success and failure times intact. A later upload can add data again. Ask the receiver operator to remove other records, rotate shared credentials or delete the receiver. Contact each connected provider separately about retained copies and backups.

## Contact

For questions about this app or a deletion request, email imranbarbhuiya.fsd@gmail.com. Do not include Health readings, credentials or private server addresses. The developer cannot access or erase data on a receiver you or someone else operates.
