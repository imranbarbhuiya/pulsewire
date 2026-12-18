# Contributing

Use Xcode 27, iOS 27, and XcodeGen; see [Build and test](docs/building.md). Keep signing identifiers in the ignored `Config/Local.xcconfig`.

Keep the app small: plain Swift, SwiftUI system components, Observation, and Apple frameworks only. Preserve Dynamic Type, Dark Mode, and VoiceOver. Use Swift 6 strict concurrency and fix all warnings.

Build and run the unit tests before submitting changes. Cover payload, persistence, and delivery changes with synthetic data and in-process network stubs. Verify HealthKit/background behavior on a physical iPhone when possible, and state what you could not verify. Keep the README consistent with actual behavior.

For the optional Cloudflare receiver, run `bun install --frozen-lockfile --ignore-scripts`, `bun run check` and `bun test` in `server/`. Tests use in-memory SQLite, synthetic data and mocked callbacks. Keep secrets in ignored local configuration or Worker secrets.

Never include secrets, real health data, signing identifiers, or personal webhook URLs in code, logs, screenshots, or issues. Report vulnerabilities privately through [GitHub Security Advisories](https://github.com/imranbarbhuiya/pulsewire/security/advisories/new). Use issues for reproducible bugs and keep discussion respectful.

Contributions are licensed under the project's MIT license.
