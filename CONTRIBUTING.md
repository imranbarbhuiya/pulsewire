# Contributing

Use Xcode 27, iOS 27, and XcodeGen; see [README](README.md#build-and-test). Keep signing identifiers in the ignored `Config/Local.xcconfig`.

Keep the app small: plain Swift, SwiftUI system components, Observation, and Apple frameworks only. Preserve Dynamic Type, Dark Mode, and VoiceOver. Use Swift 6 strict concurrency and fix all warnings.

Build and run the unit tests before submitting changes. Cover payload, persistence, and delivery changes with synthetic data and in-process network stubs. Verify HealthKit/background behavior on a physical iPhone when possible, and state what you could not verify. Keep the README consistent with actual behavior.

For the optional Vercel receiver, use Node 24: run `npm ci --ignore-scripts`, `npm run check`, and `npm test` in `server/`. Tests run PostgreSQL migrations and delivery logic locally with PGlite and mocked callbacks; no cloud credentials are needed. Keep receiver changes scoped to enabled health metrics and read-only MCP tools. Store secrets only in ignored local configuration or the deployment platform.

Never include secrets, real health data, signing identifiers, or personal webhook URLs in code, logs, screenshots, or issues. Report vulnerabilities privately through [GitHub Security Advisories](https://github.com/imranbarbhuiya/pulsewire/security/advisories/new). Use issues for reproducible bugs and keep discussion respectful.

Contributions are licensed under the project's MIT license.
