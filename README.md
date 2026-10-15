# Pulsewire

A minimal, privacy-first iPhone app that syncs selected Apple Health (HealthKit) data to your own webhook endpoint.

**No accounts. No analytics. No ads. No third-party SDKs. Your data goes directly to your webhook.**

Built for personal use and self-hosted health tracking. Designed for TestFlight distribution among friends and family, not for public App Store release.

## What It Does

Pulsewire reads selected HealthKit metrics from your iPhone and POSTs them as JSON to a webhook URL you configure. Perfect for:

- Personal health dashboards
- Self-hosted health tracking
- Integration with home automation
- Custom health analytics

## Supported Metrics

Toggle any combination of these metrics:

- **Sleep Analysis** (stages: deep, REM, core, awake)
- **Heart Rate** (real-time)
- **Resting Heart Rate**
- **Heart Rate Variability (SDNN)**
- **Walking Heart Rate Average**
- **Blood Oxygen**
- **Sleeping Wrist Temperature**
- **Respiratory Rate**
- **Steps**
- **Active Energy**
- **Exercise Minutes**
- **Workouts** (with activity type, duration, calories, distance)
- **Mindful Minutes**

## Sync Features

- **Incremental sync** via HKAnchoredObjectQuery (no duplicate data)
- **Background delivery** via HKObserverQuery + BGTaskScheduler
- **Manual sync** button in the app
- **App Intent** for Shortcuts ("Sync Health Now" - works with Action Button!)
- **Protected data handling** (queues when locked, retries after unlock)
- **HTTPS-only** webhook URLs

## Payload Schema

```json
{
  "version": 1,
  "deviceTimezone": "America/Los_Angeles",
  "syncTimestamp": "2024-01-15T10:30:45Z",
  "dailySummaries": [
    {
      "date": "2024-01-15",
      "metrics": {
        "Heart Rate": {
          "type": "Heart Rate",
          "min": 58.0,
          "max": 142.0,
          "avg": 72.5,
          "sum": 8700.0,
          "count": 120
        }
      }
    }
  ],
  "samples": [
    {
      "type": "Heart Rate",
      "timestamp": "2024-01-15T08:00:00Z",
      "value": 72.0,
      "unit": "count/min"
    },
    {
      "type": "Sleep Analysis",
      "timestamp": "2024-01-15T22:00:00Z",
      "endTimestamp": "2024-01-15T23:30:00Z",
      "value": 4.0,
      "metadata": {
        "stage": "deep"
      }
    },
    {
      "type": "Workouts",
      "timestamp": "2024-01-15T07:00:00Z",
      "endTimestamp": "2024-01-15T07:30:00Z",
      "value": 30.0,
      "unit": "minutes",
      "metadata": {
        "activityType": "running",
        "totalEnergyBurned": "285",
        "totalDistance": "5000.00"
      }
    }
  ]
}
```

The app sends:
- `X-Pulsewire-Token` header with your auth token (if configured)
- `Content-Type: application/json`
- POST request to your webhook URL

## Getting Started

### Prerequisites

- **macOS** with Xcode 16+ and iOS 18 SDK
- **Apple Developer account** (free tier works for personal testing, paid account needed for TestFlight distribution)
- **iOS 18+ device** for testing (HealthKit requires physical hardware)

### Building from Source

1. **Clone the repository**
   ```bash
   git clone https://github.com/imranbarbhuiya/pulsewire.git
   cd pulsewire
   ```

2. **Install XcodeGen** (if not already installed)
   ```bash
   brew install xcodegen
   ```

3. **Configure your Bundle ID and Team ID**
   
   Edit both `Config/Debug.xcconfig` and `Config/Release.xcconfig`:
   
   ```
   BUNDLE_ID = com.yourname.pulsewire
   TEAM_ID = ABC123XYZ0
   ```
   
   - **Bundle ID**: Choose a unique identifier (e.g., `com.yourname.pulsewire`)
   - **Team ID**: Find yours at [Apple Developer Portal](https://developer.apple.com/account) → Membership → Team ID

4. **Generate Xcode project**
   ```bash
   xcodegen generate
   ```

5. **Open in Xcode**
   ```bash
   open Pulsewire.xcodeproj
   ```

6. **Generate app icon** (optional - required for distribution)
   
   The source SVG is at `Design/AppIcon.svg`. Generate the PNG:
   
   ```bash
   # Using ImageMagick
   magick Design/AppIcon.svg -resize 1024x1024 \
     Pulsewire/Assets.xcassets/AppIcon.appiconset/icon-1024.png
   
   # Or export manually from any design tool at 1024x1024px
   ```
   
   Xcode will automatically generate all required icon sizes from the 1024x1024 image.

7. **Build and run**
   - In Xcode, select your development team in "Signing & Capabilities"
   - Connect your iOS device
   - Press Cmd+R to build and run
   - Grant HealthKit permissions when prompted

## TestFlight Distribution

1. **Archive the app:**
   - Product → Archive in Xcode
   - Ensure Release configuration is selected

2. **Upload to App Store Connect:**
   - Window → Organizer → Archives
   - Select your archive
   - Click "Distribute App" → "App Store Connect"
   - Follow the wizard (automatic signing recommended)

3. **Create TestFlight build:**
   - Log in to [App Store Connect](https://appstoreconnect.apple.com)
   - Select your app
   - Go to TestFlight tab
   - Add internal testers (up to 100, no review required)
   - Or add external testers (up to 10,000, requires Apple review)

4. **Install on devices:**
   - Testers download TestFlight from the App Store
   - Accept your invitation email/link
   - Install Pulsewire from TestFlight

## Usage

### First Time Setup

1. Open Pulsewire
2. Tap the gear icon (Settings)
3. Enter your webhook URL (must be HTTPS)
4. Optional: Add an auth token for the `X-Pulsewire-Token` header
5. Enable the health metrics you want to sync
6. Grant HealthKit permissions when prompted
7. Tap "Send Test Payload" to verify your webhook works

### Syncing

**Manual:**
- Open the app and tap "Sync Now"

**Automatic:**
- Background sync runs when new health data is available
- System-scheduled syncs via BGTaskScheduler (hourly when conditions allow)

**Shortcuts:**
- Add "Sync Health Now" action to any shortcut
- Assign to Action Button (Settings → Action Button → Shortcut → Sync Health)
- Use Siri: "Sync my health data in Pulsewire"

### Example Webhook

Simple Node.js receiver:

```javascript
const express = require('express');
const app = express();

app.use(express.json());

app.post('/health', (req, res) => {
  const token = req.headers['x-pulsewire-token'];
  
  if (token !== process.env.AUTH_TOKEN) {
    return res.status(401).send('Unauthorized');
  }
  
  console.log('Received health data:');
  console.log(`- Timezone: ${req.body.deviceTimezone}`);
  console.log(`- Samples: ${req.body.samples.length}`);
  
  // Store in database, send to analytics, etc.
  
  res.status(200).send('OK');
});

app.listen(3000);
```

## Privacy

- **No tracking:** Zero analytics, no crash reporting, no third-party SDKs
- **No cloud storage:** All data stays on your device until sent to YOUR webhook
- **Local storage only:** Webhook URL in UserDefaults, auth token in Keychain
- **HTTPS required:** Plaintext HTTP is blocked for webhook URLs
- **No personal data in repo:** All examples use fake data

See `PrivacyInfo.xcprivacy` for Apple's Privacy Manifest details.

## GitHub Actions CI

The included workflow (`.github/workflows/build.yml`) runs on every push:

- Generates Xcode project via XcodeGen
- Builds for iOS 18+ with Swift 6
- Runs unit tests
- Validates code signing configuration

Note: Requires macOS runner and Apple Developer secrets for full builds.

## Development

### Project Structure

```
Pulsewire/
├── Models/
│   ├── HealthMetric.swift       # Enum of all supported metrics
│   ├── SyncPayload.swift        # JSON payload builder
│   └── AppSettings.swift        # UserDefaults + Keychain wrapper
├── Managers/
│   ├── HealthKitManager.swift   # HK queries, anchors, observers
│   ├── SyncManager.swift        # Upload logic, retry, outbox
│   └── BackgroundTaskManager.swift  # BGTaskScheduler registration
├── Views/
│   ├── ContentView.swift        # App entry
│   ├── HomeView.swift          # Main screen
│   └── SettingsView.swift      # Configuration screen
├── Intents/
│   └── SyncHealthIntent.swift  # App Intent for Shortcuts
└── Utilities/
    └── KeychainHelper.swift    # Keychain wrapper

PulsewireTests/
├── SyncPayloadTests.swift      # JSON serialization tests
└── KeychainHelperTests.swift   # Keychain storage tests
```

### Tech Stack

- **SwiftUI** (iOS 18+)
- **Swift 6** strict concurrency
- **HealthKit** read-only
- **Combine** for reactive state
- **App Intents** for Shortcuts
- **Background Tasks** for scheduling
- **Keychain Services** for secure storage

### Run Tests

```bash
xcodebuild test \
  -project Pulsewire.xcodeproj \
  -scheme Pulsewire \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro'
```

Or Cmd+U in Xcode.

## Limitations

- **iOS 18+ only** (uses latest HealthKit APIs)
- **iPhone only** (not optimized for iPad)
- **TestFlight distribution only** (not App Store approved)
- **Personal use** (designed for small friend/family groups)
- **No data persistence** (relies on HealthKit as source of truth)

## Troubleshooting

**Background sync not working?**
- Ensure Low Power Mode is off
- Check Settings → Pulsewire → Background App Refresh (enabled)
- Background delivery is opportunistic; iOS decides when to run

**HealthKit permissions denied?**
- Go to Settings → Privacy & Security → Health → Pulsewire
- Enable the metrics you want

**Webhook failing?**
- Verify URL is HTTPS
- Test with "Send Test Payload" in Settings
- Check your server logs for errors
- Confirm auth token matches on both sides

**App won't build?**
- Update Bundle ID in `Config/*.xcconfig`
- Set Team ID to your Apple Developer team
- Ensure Xcode 16+ and iOS 18 SDK installed

## License

MIT License - see [LICENSE](LICENSE) file for details.

Copyright (c) 2024 imranbarbhuiya

This software is provided "as is", without warranty of any kind. Use at your own risk.

## Contributing

Contributions are welcome! See [CONTRIBUTING.md](CONTRIBUTING.md) for guidelines.

This project is open source under the MIT License. Feel free to fork and modify for your own use.

---

**Pulsewire**: Your health data, your rules.
