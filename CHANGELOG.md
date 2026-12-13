# Changelog

All notable changes to Duo are listed here. The format follows [Keep a Changelog](https://keepachangelog.com/), and
versions follow [Semantic Versioning](https://semver.org/).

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

[1.0.0]: https://github.com/duka-tr/duo/releases/tag/v1.0.0
