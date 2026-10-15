# Security

Report vulnerabilities privately through [GitHub Security Advisories](https://github.com/imranbarbhuiya/pulsewire/security/advisories/new). Do not include live tokens, personal endpoints, or Health data. Only the current version is maintained; response times depend on maintainer availability.

Pulsewire requests read-only HealthKit access for enabled metrics. Data travels directly to your configured HTTPS webhook; redirects are rejected. There are no analytics or third-party SDKs. Authenticate and secure your receiver, and deduplicate repeated deliveries.

The webhook URL and metric preferences are stored in UserDefaults. The token is stored in the device-only Keychain after first unlock. Pending JSON and anchors are stored locally with file protection until first unlock and excluded from backup. Unsent data remains queued after network errors; disabling a metric discards an incompatible queued batch on the next sync without acknowledging it. Uninstalling removes local app data; manage Health access separately in Health.

Signing identifiers belong in ignored local configuration. Public reports and test fixtures must use synthetic data.
