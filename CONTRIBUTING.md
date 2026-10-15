# Contributing to Pulsewire

Thank you for your interest in contributing to Pulsewire! This document provides guidelines for contributing to the project.

## Code of Conduct

Be respectful and constructive. This is a small open-source health tracking tool built for personal use.

## Ways to Contribute

### Bug Reports

If you find a bug, please open an issue with:
- A clear description of the problem
- Steps to reproduce
- Expected vs actual behavior
- iOS version and device model
- Relevant logs or screenshots

### Feature Requests

Before requesting a feature, consider:
- Does it align with Pulsewire's goal of being minimal and privacy-first?
- Could it be implemented without adding third-party dependencies?
- Is it something others would find useful?

Open an issue with your proposal and we can discuss it.

### Pull Requests

1. **Fork the repository** and create a feature branch
2. **Follow the existing code style**:
   - SwiftUI native components only (no custom UI frameworks)
   - Swift 6 with strict concurrency
   - No third-party SDKs or analytics
   - Keep it minimal - no over-engineering
3. **Test your changes**:
   - Add unit tests for new functionality
   - Verify on a real iOS device (HealthKit requires physical hardware)
   - Test both light and dark mode
4. **Update documentation** if you change functionality
5. **Submit your PR** with a clear description of what changed and why

## Privacy First

Any contribution must maintain Pulsewire's privacy principles:
- ✅ No tracking, analytics, or telemetry
- ✅ No third-party SDKs (except Apple frameworks)
- ✅ No cloud services or intermediary servers
- ✅ All data flows directly from device to user's webhook
- ✅ No personal data in code, comments, or examples

## Development Setup

See the [README](README.md#getting-started) for build instructions.

Quick start:
```bash
git clone https://github.com/imranbarbhuiya/pulsewire.git
cd pulsewire
xcodegen generate
open Pulsewire.xcodeproj
```

Remember to configure your Bundle ID and Team ID in `Config/*.xcconfig` before building.

## Code Guidelines

- Use standard SwiftUI components (NavigationStack, Form, List, etc.)
- Follow iOS Human Interface Guidelines
- Support Dynamic Type and accessibility
- Keep functions small and focused
- Avoid duplication
- No fabricated types or unnecessary abstraction
- Write clear, self-documenting code (minimal comments)

## Health Metrics

When adding new HealthKit metrics:
1. Update `HealthMetric` enum with SF Symbol and sample type
2. Add proper unit handling in `SyncPayload.preferredUnit()`
3. Include in payload serialization tests
4. Document the metric in README

## Questions?

Open an issue for discussion. This is a small project, so expect a relaxed, collaborative approach.

## License

By contributing, you agree that your contributions will be licensed under the same MIT License that covers this project.
