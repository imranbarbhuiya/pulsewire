# Security

Report vulnerabilities privately through [GitHub Security Advisories](https://github.com/imranbarbhuiya/pulsewire/security/advisories/new). Do not include live tokens, personal endpoints, or Health data. Only the current version is maintained; response times depend on maintainer availability.

Pulsewire requests read-only HealthKit access for enabled metrics. Raw samples travel directly to your explicitly approved HTTPS webhook. If Slack is enabled, only an estimated stress and energy status, emoji, and expiration are sent directly to Slack. Redirects are rejected for both services. The iOS app has no analytics or third-party SDKs. Authenticate and secure your receiver, and deduplicate repeated deliveries.

The webhook URL, approval, metric preferences, Slack opt-in, and last published Slack status are stored in UserDefaults. Separate webhook and Slack tokens are stored in the device-only Keychain after first unlock. No additional raw HRV history is persisted for the Slack calculation; it is queried from HealthKit. Pending JSON and anchors are stored locally with file protection until first unlock and excluded from backup. Unsent data remains queued after network errors. Disabling a metric discards an incompatible queued batch on the next sync without acknowledging it. Adding any metric pauses webhook uploads until the new selection is approved. Disconnecting erases the saved connection, queued uploads and progress. Uninstalling removes local app data; manage Health access separately in Health.

Slack requires a user OAuth token with profile read/write permissions. The app preserves active statuses that it does not own; its statuses expire 90 minutes after the underlying measurement. Only enable Slack if you intend to share this derived health indicator with people who can see your Slack status.

Signing identifiers belong in ignored local configuration. Public reports and test fixtures must use synthetic data.

The optional `server/` receiver is a single-user Cloudflare Worker. Use separate high-entropy secrets for uploads, MCP and dispatch. SQLite in the Durable Object stores health history, notes, deletion tombstones and idempotency receipts. Disabling a metric or uninstalling the app leaves server history in place. Remove stored data and backups separately when retiring the service.

Connecting an assistant grants access to all retained uploads and server notes, including permission to add notes. The iPhone journal stays separate. The setup screen shares the public MCP endpoint and reads public discovery metadata. Check the authorization page and redirect host before approving OAuth. Never put tokens in messages, commands or setup URLs. Existing OAuth grants have their own lifetime, so changing the static MCP token alone does not revoke those grants.

Optional MCP Events require an explicit allowlist of trusted public HTTPS origins, signed callback verification, expiring subscriptions and a separate `EVENT_SECRET_KEY` to encrypt signing secrets. Treat the receiver and callback hosts as sensitive. Notifications can disclose timing, counts and metric names. They omit measurements, scores and notes. Use a separate Worker and secrets for testing. See the [assistant guide](../docs/assistants.md) for setup and expiry details.
