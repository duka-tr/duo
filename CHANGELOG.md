# Changelog

All notable changes to Duo are listed here. The format follows [Keep a Changelog](https://keepachangelog.com/), and
versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [1.0.1] - 2026-12-13

### Added

- The Windows zip is portable: it keeps its data in a `user-data` folder next to `duo.exe` and leaves nothing in
  AppData. Data from 1.0.0 is moved there on first start, so pairings and history stay.

### Changed

- Duo is described as file and message sharing between your devices; in the app a conversation is now called the
  history ("Delete history").
- An interrupted file transfer continues where it stopped instead of starting over. A partly received file is kept
  for a week.

### Fixed

- On Android, storing a large received file no longer freezes the app.
- A device's new name shows on the other device at once, not only after reconnecting.
- Pairing a device at an address another paired device had before could fail on the first try.

### Removed

- The button that sent the clipboard text: pasting into the message field does the same.

## [1.0.0] - 2026-12-13

First release.

### Added

- Devices on the same network find each other automatically; connecting by address when they cannot.
- End-to-end encrypted connections (Noise XX) and pairing confirmed with a six-digit code on both screens.
- Sharing files of any size and text messages with each paired device, kept in one timeline per device.
- Delivery confirmations; messages and files written while the other device is away are sent when it is back.
- Canceling and retrying file transfers from either side; received files are checked against their SHA-256 hash.
- A setting that copies received text to the clipboard (off by default).
- Files from paired devices arrive without asking by default; a setting asks before each file instead.
- Desktop (side by side) and phone layouts, light and dark theme.
- Phones, tablets and computers each have their own icon in the device list.
- English and Turkish.
- Windows and Android apps; Linux and macOS build from source.

[Unreleased]: https://github.com/duka-tr/duo/compare/v1.0.1...HEAD
[1.0.1]: https://github.com/duka-tr/duo/compare/v1.0.0...v1.0.1
[1.0.0]: https://github.com/duka-tr/duo/releases/tag/v1.0.0
