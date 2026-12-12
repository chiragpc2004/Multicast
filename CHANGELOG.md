# Changelog

All notable changes to MultiCast are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[Semantic Versioning](https://semver.org/).

## [1.0.0] — 2026-12-12

### Added
- Menu-bar app that plays system audio on two or more output devices at once.
- Primary capture via a Core Audio process tap (macOS 14.2+) that silences audio at the source;
  ScreenCaptureKit and system Multi-Output device fallbacks.
- Real-time C engine: lock-free per-device ring buffers, Catmull-Rom resampler and a
  timestamp-driven PI clock-drift controller.
- Per-device volume and ±200 ms delay, remembered by device UID; automatic compensation for
  reported device latency.
- Presets, test tone, master volume, launch at login.
- Auto-reconnect with back-off, stall detection, clear "device disconnected" messages.
- Sleep/wake handling and crash-safe restoration of the previous default output.
- C unit tests (ASan/UBSan/TSan clean), a 20-minute two-clock simulation harness, XCTest suite.
