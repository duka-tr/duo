# Architecture

This document describes how the code is organized and the conventions it follows. The wire format is specified in
[PROTOCOL.md](PROTOCOL.md); the reasons behind the design are in [DECISIONS.md](DECISIONS.md).

## Overview

Duo is one Flutter app for Windows, Android, Linux, macOS and iOS. It has two layers:

```text
┌───────────────────────────── Flutter (lib/src/app, lib/src/ui, lib/src/platform) ─────────────────────────────┐
│  DuoApp ── HomeScreen ── DeviceListPane / ChatView / SettingsScreen        PairingCoordinator (dialogs)        │
│     │                                                                                                         │
│  DuoController (ChangeNotifier) ── AppSettings ── PlatformServices (open files, Downloads, multicast lock)    │
└─────┼─────────────────────────────────────────────────────────────────────────────────────────────────────────┘
      │ NodeApi
┌─────▼──────────────────────────────── Core, plain Dart (lib/src/core) ────────────────────────────────────────┐
│  DuoNode                                                                                                      │
│   ├─ DiscoveryService ── Beacon                 UDP 47410: who is on the network                              │
│   ├─ ServerSocket / SecureConnection            TCP 47411: Noise XX, frames, records                          │
│   ├─ _Session (one per connection)              auth → pairing → ready; chat messages; incoming files         │
│   ├─ _OutgoingFileLane (one per peer)           queued files, one at a time                                   │
│   ├─ TrustStore                                 trusted.json                                                  │
│   └─ HistoryStore                               history/<peer>.jsonl                                          │
└───────────────────────────────────────────────────────────────────────────────────────────────────────────────┘
```

The core never imports Flutter, so everything that touches the network runs in plain unit tests with real sockets.
The UI depends only on the `NodeApi` interface; widget tests use a fake node.

## Core

| Path | Responsibility |
|---|---|
| `crypto/noise.dart` | `Noise_XX_25519_ChaChaPoly_SHA256`: handshake and transport cipher states. Verified against the cacophony test vector. |
| `identity/` | `DeviceIdentity`: the device's key pair and ID; base32. |
| `protocol/framing.dart` | Length-prefixed frames on TCP; records (control parts, file chunks); size limits. |
| `protocol/messages.dart` | `Hello` and every `ControlMessage`, with strict validation of peer input. |
| `transport/secure_connection.dart` | Runs the handshake on a `Socket`; serializes encryption and decryption; pauses the socket when the reader falls behind. |
| `discovery/` | Beacons and `DiscoveryService` (multicast + broadcast, unicast replies, expiry). |
| `pairing/pairing_code.dart` | Commitment and six-digit code. |
| `storage/` | `TrustStore`; atomic, serialized JSON file writes. |
| `history/` | `ChatEntry` and the append-only `HistoryStore`. |
| `transfer/file_names.dart` | Making received names safe; creating files without overwriting. |
| `node/` | `DuoNode` (implements `NodeApi`), sessions, file lanes, `PeerInfo`, `PairingRequest`, file hashing on another isolate. |

### Life of a connection

1. **Open.** Discovery reports a paired device, or the person taps a nearby device, or another device connects. The
   device with the larger ID waits a moment before connecting automatically (decision D-12).
2. **Handshake.** `SecureConnection` runs Noise XX and exchanges hellos. The peer's ID now comes from its key.
3. **Adopt.** `DuoNode._adopt` resolves duplicate connections and creates a `_Session`.
4. **Auth.** Both sides send `auth`. Both trusted → ready. Otherwise pairing, which shows a `PairingRequest` on both
   devices through `pairingUpdates`.
5. **Ready.** Queued texts are sent, the file lane wakes up, keep-alive runs.
6. **Close.** On any error, timeout or close, the session ends: partial downloads are deleted, outgoing transfers
   go back to the queue, and the device shows as offline. Automatic reconnect attempts run quietly: the device
   stays offline in the list until a connection is ready. Only a connection the person started shows as connecting.

### Concurrency rules

- Sending on a connection is serialized (Noise nonces must be used in order); so is decryption.
- `HistoryStore` and `writeJsonAtomically` run writes one after another, so an append never meets a compaction and two
  saves never share a temporary file.
- Operations on a file being received (write, close, delete) run one after another, because a cancel from the UI can
  arrive while a chunk is being written.
- `DuoNode.stop` waits for running transfers and pending writes, so nothing is left open.

## App and UI

| Path | Responsibility |
|---|---|
| `lib/main.dart` | Starts the services, shows `StartupErrorApp` when that fails, handles app lifecycle. |
| `app/bootstrap.dart` | Creates settings, identity and node (`startDuo`). |
| `app/settings.dart` | `AppSettings`: name, language, theme, download folder, auto copy. |
| `app/duo_controller.dart` | Selected conversation, unread counts, auto copy to the clipboard. |
| `app/app.dart` | `DuoApp` (theme, localization) and `DuoScope` (dependency access). |
| `ui/home_screen.dart` | Side by side from 720 px, otherwise two pages. |
| `ui/device_list.dart` | Paired and nearby devices, search state, connect by address. |
| `ui/chat_view.dart`, `message_bubble.dart`, `composer.dart` | The conversation. |
| `ui/pairing_dialog.dart` | `PairingCoordinator` shows a dialog for every pairing, wherever the person is. |
| `ui/settings_screen.dart` | Settings and About. |
| `ui/logo.dart` | The logo drawn in code (same geometry as `docs/images/logo.svg`). |
| `platform/platform_services.dart` | Everything that differs per operating system. |

Android-specific code is in `android/app/src/main/kotlin/tr/duka/duo/MainActivity.kt`: the multicast lock, the device
name, publishing to Downloads/Duo through MediaStore, and opening files and links.

## Dependencies

| Package | Why |
|---|---|
| `material_ui`, `flutter_localizations`, `intl` | Flutter's Material widgets and localization (part of the SDK family). |
| `cryptography` | X25519, ChaCha20-Poly1305 and SHA-256 in pure Dart, identical on every platform. |
| `path_provider` | Locating the app's private storage and the Downloads folder. |
| `file_selector` | The system file picker (choosing files to send, choosing the download folder). |

Everything else is written in the project: discovery, the protocol, storage. Adding a dependency needs a reason here
and an update to the list in `test/architecture_test.dart`.

## Tests

```text
test/
├── architecture_test.dart    project rules: no Flutter in core, no hard-coded text, ARB parity, dependency list,
│                             no web access, every decision in DECISIONS.md has a test
├── core/                     unit tests per module, real sockets and files on loopback
│   └── node/duo_node_test.dart   end-to-end: two nodes pair, chat, send files, cancel, continue, reconnect, unpair
├── app/                      settings
├── platform/                 platform services (Mark of the Web on Windows)
├── ui/app_smoke_test.dart    the whole app with a fake node, in English and Turkish, phone and desktop sizes
├── support/                  test nodes on loopback and fakes
└── fixtures/                 the Noise test vector
```

Tests on loopback never join the multicast group, so they do not see or disturb real devices.

## Conventions

- **No hard-coded user-facing text.** Strings live in `lib/l10n/app_en.arb` (with a description) and `app_tr.arb`;
  `flutter gen-l10n` (run automatically by `flutter pub get`) generates `lib/l10n/generated/`.
- **Code and comments in English.** Comments explain why, not what.
- **Every decision has a test.** See [DECISIONS.md](DECISIONS.md).
- **Formatting:** `dart format --line-length 120`; see `.editorconfig`.
