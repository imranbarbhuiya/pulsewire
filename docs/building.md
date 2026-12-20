# Build and test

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

Update the receiver before releasing the iPhone build. Older receivers reject v4. The updated receiver accepts queued v1–v3 uploads as well as v4. The trends tool retains daily history across versions and limits summary averages and elevated-vitals counts to the latest version in the window. See `summary.algorithm` and `summary.daysInAverages`.


Create **Config/Local.xcconfig** (gitignored) with your own `TEAM_ID` and `BUNDLE_ID`. The tracked configs contain only a placeholder bundle identifier and blank team. Never commit your signing identifiers, tokens, real webhook URLs, or Health data.

Select your team and automatic signing in Xcode. Register the app identifier with HealthKit and background delivery enabled. Also provision the widget (append `.widget`) and Watch app (append `.watchkitapp`). Enable the same App Group, `group.$(BUNDLE_ID)` with your bundle ID substituted, for the iPhone and widget targets. Use a paid Apple Developer membership and create the matching App Store Connect app for TestFlight. Archive for Any iOS Device in Release, then distribute through Organizer to App Store Connect. Complete the required privacy, encryption, and beta testing information there.

Before exposing a receiver publicly, configure edge rate limits for `POST /oauth/register`,
`POST /oauth/authorize`, `POST /oauth/token`, `POST /api/mcp`, and `POST /api/health`.
Keep the limits separate by route, allow normal assistant pagination and delivery retries,
and alert on sustained 4xx or 5xx responses. The receiver has scoped authorization, but
dynamic client registration and token endpoints are public by design and still need edge
abuse protection.

Before distributing, verify Health permission prompts, real sample and deletion delivery, background relaunch, locked-device recovery, the Shortcuts intent, live Slack authorization/status updates, VoiceOver, and haptics on your own iOS 27 iPhone. Test the widget and paired Watch with sharing on and off, confirm reminder delivery, and check the optional recap with Apple Intelligence available and unavailable. Simulator tests cannot prove device HealthKit background behavior or signing/upload readiness.
