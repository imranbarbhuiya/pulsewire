# Security

Report vulnerabilities privately through [GitHub Security Advisories](https://github.com/imranbarbhuiya/pulsewire/security/advisories/new). Do not include live tokens, personal endpoints, or Health data. Only the current version is maintained; response times depend on maintainer availability.

Pulsewire requests read-only HealthKit access for enabled metrics. Raw samples travel directly to your configured HTTPS webhook. If Slack is enabled, only a derived HRV strain status, emoji, and expiration are sent directly to Slack. Redirects are rejected for both services. There are no analytics or third-party SDKs. Authenticate and secure your receiver, and deduplicate repeated deliveries.

The webhook URL, metric preferences, Slack opt-in, and last published Slack status/sample ID are stored in UserDefaults. Separate webhook and Slack tokens are stored in the device-only Keychain after first unlock. No additional raw HRV history is persisted for the Slack calculation; it is queried from HealthKit. Pending JSON and anchors are stored locally with file protection until first unlock and excluded from backup. Unsent data remains queued after network errors; disabling a metric discards an incompatible queued batch on the next sync without acknowledging it. Uninstalling removes local app data; manage Health access separately in Health.

Slack requires a user OAuth token with profile read/write permissions. The app preserves active statuses that it does not own; its statuses expire 90 minutes after the underlying measurement. Only enable Slack if you intend to share this derived health indicator with people who can see your Slack status.

Signing identifiers belong in ignored local configuration. Public reports and test fixtures must use synthetic data.
