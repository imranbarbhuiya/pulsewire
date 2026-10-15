# Security Policy

## Privacy & Security

Pulsewire is designed with privacy as the top priority:

- **No data collection**: Pulsewire does not collect, store, or transmit any data except to your configured webhook
- **No third-party services**: No analytics, crash reporting, or external SDKs
- **Local storage only**: All configuration stored locally on your device (UserDefaults + Keychain)
- **HTTPS enforcement**: Only secure HTTPS webhooks are accepted
- **Open source**: All code is public and auditable

## Reporting Security Issues

If you discover a security vulnerability in Pulsewire, please report it by:

1. **Opening a GitHub Security Advisory** (preferred)
2. **Opening a private issue** with details
3. **Not disclosing publicly** until a fix is available

## What to Report

- Security vulnerabilities in the code
- Potential data leaks
- Authentication/authorization issues
- Dependency vulnerabilities

## What Not to Report

- Issues with your personal webhook endpoint (that's your infrastructure)
- Apple HealthKit framework issues (report to Apple)
- General bugs or feature requests (use regular issues)

## Response Time

As this is a personal open-source project, response times may vary. Security issues will be prioritized, but please be patient.

## Supported Versions

Only the latest version is supported. Keep your installation up to date by pulling the latest code from the main branch.

## Security Best Practices

When using Pulsewire:

1. ✅ Use HTTPS webhook URLs only
2. ✅ Keep your auth token secure (stored in Keychain)
3. ✅ Regularly update to the latest version
4. ✅ Review the code before building (it's open source!)
5. ✅ Use a strong, unique auth token for your webhook
6. ✅ Implement proper authentication on your webhook endpoint
7. ✅ Don't share your personal build with untrusted parties

## Privacy Notice

Pulsewire does not:
- ❌ Send data to any server except your configured webhook
- ❌ Use analytics or tracking
- ❌ Include ads or monetization
- ❌ Collect personal information
- ❌ Transmit data through intermediary servers

Your health data flows directly from your iPhone to your webhook endpoint.
