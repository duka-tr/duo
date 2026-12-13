<div align="center">

<img src="docs/images/logo.svg" width="96" height="96" alt="Duo logo">

# Duo

**File and message sharing between your devices on the same network.**

Pair your computer and your phone once. From then on, whenever they are on the same network, send each other files
and text as easily as writing a message. No accounts, no servers, no cloud.

[![ci](https://github.com/duka-tr/duo/actions/workflows/ci.yml/badge.svg)](https://github.com/duka-tr/duo/actions/workflows/ci.yml)
&nbsp;·&nbsp; [Download](https://github.com/duka-tr/duo/releases/latest) &nbsp;·&nbsp; [Website](https://duka.tr/duo/)
&nbsp;·&nbsp; [Changelog](CHANGELOG.md) &nbsp;·&nbsp; [Privacy](https://duka.tr/duo/privacy/) &nbsp;·&nbsp; [Türkçe](#türkçe)

<img src="docs/images/screenshots/desktop-dark-en.png" width="560" alt="Duo on Windows: the device list and the files and messages shared with a phone, with a transfer in progress">
&nbsp;
<img src="docs/images/screenshots/phone-chat-en.png" width="166" alt="Duo on Android: the same history on the phone">

</div>

> **Status:** first release. Windows and Android come first; Linux and macOS build from source, iOS is planned.
> See the [roadmap](#roadmap).

---

## Features

- **Files of any size**: large files stream in chunks with a progress bar, can be canceled from either side and are
  checked when they arrive.
- **Text as easily**: a note, a link or a code snippet, written like a message. Everything you share with a device
  stays in one timeline, kept on both devices.
- **Finds your devices by itself**: devices on the same network appear on their own. When the network blocks that,
  connect by address.
- **Works offline, picks up later**: messages and files written while the other device is away are sent as soon as
  it is back.
- **Secure pairing**: both screens show the same six-digit code; you confirm it once. After that, only that device
  can talk to yours.
- **You decide what arrives**: files from paired devices download right away, or, if you prefer, each one waits for
  you to accept it.
- **Phones, tablets and computers**: desktop and phone layouts, light and dark theme, English and Turkish.

## Privacy

Duo has no servers and no accounts, and collects nothing: no analytics, no crash reports. Messages and files go
directly from one of your devices to the other over the local network, encrypted end to end, and are stored only on
those two devices. Your device's name and a random device ID are visible to other Duo apps on the same network. The
app never connects to the internet by itself; the only web addresses in it are the links under **Settings → About**
(this repository, the Duo page on duka.tr, the privacy policy and the support address), opened in your browser or
mail app only when you tap them. The full policy: [duka.tr/duo/privacy](https://duka.tr/duo/privacy/).

## Install

Download the latest version from [Releases](https://github.com/duka-tr/duo/releases/latest):

| System | File | How |
|---|---|---|
| **Windows** 10/11, 64-bit | `duo-<version>-windows-x64.zip` | Unzip anywhere and run `duo.exe`; nothing is installed. When Windows Firewall asks, allow access on **private networks**. |
| **Android** 7.0 or newer | `duo-<version>-android.apk` | Open the APK on your phone and allow installing from your browser or file manager when asked. |

**Portable on Windows.** The Windows copy keeps its keys, settings, paired devices and history in the `user-data`
folder next to `duo.exe`, so it can live on a USB stick and deleting the folder removes everything. Received files go
to `Downloads\Duo` or the folder chosen in Settings. This comes from the `portable.txt` file in the folder; without it,
Duo uses `%APPDATA%\duka.tr\Duo`. The only other trace is the firewall rule Windows adds when you allow access.

Then open Duo on both devices, tap the other device under **Nearby**, check that both screens show the same code and
confirm. That's all: from now on the two devices connect by themselves.

**Checking the download.** Every release lists the SHA-256 of its files in `SHA256SUMS.txt`. The APK is signed by
duka.tr; the certificate fingerprint is given in the release notes, and Android refuses an update signed with another
key. The Windows build is not code-signed yet, so Windows SmartScreen may say it does not recognize the app: choose
**More info → Run anyway** after checking the checksum.

## How it works

```text
  Find  ──────────▶  Connect  ─────────────▶  Pair (once)  ─────────▶  Share
  UDP beacons        TCP + Noise XX           six-digit code           messages, files,
  on the LAN         (end-to-end encrypted)   on both screens          acknowledgements
```

1. **Find**: each device announces itself on the local network a few times a minute (multicast and broadcast).
   An announcement holds only a device ID, a name and a port.
2. **Connect**: devices talk over TCP. Every connection starts with a
   [Noise](https://noiseprotocol.org/) `XX` handshake (Curve25519, ChaCha20-Poly1305, SHA-256), so everything after
   it is encrypted and each side proves which device it is.
3. **Pair**: the first time, both devices derive a six-digit code from the handshake and show it. If the codes match,
   no one is in between; each device stores the other's key.
4. **Share**: files, texts and acknowledgements travel over the encrypted connection. A file is checked against its
   SHA-256 hash before it is accepted.

See [docs/PROTOCOL.md](docs/PROTOCOL.md) for the protocol, [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the code
and [docs/DECISIONS.md](docs/DECISIONS.md) for the reasons behind the design.

## Requirements

- Both devices on the same local network (Wi-Fi or cable; a phone's hotspot also works).
- **Windows** 10 or newer, 64-bit.
- **Android** 7.0 (API 24) or newer.
- **Linux** (GTK 3) and **macOS** 10.15 or newer: build from source for now.
- Network ports: UDP 47410 (finding devices) and TCP 47411 (connections), inside the local network only.

> Some networks (guest Wi-Fi, many office and hotel networks) keep devices apart. Then devices cannot find or reach
> each other; use a home network or a hotspot.

Received files go to **Downloads/Duo** (on desktop you can choose another folder in Settings). Files from paired
devices arrive without asking; turn off **Receive files without asking** in Settings to accept each one yourself.

## Troubleshooting

| Problem | What to do |
|---|---|
| The other device does not appear under **Nearby** | Check that both are on the same network and Duo is open on both. On Windows, allow Duo in the firewall for private networks (Windows Settings → Network → set the network to *Private*, or allow `duo.exe` in Windows Defender Firewall). Guest and office networks often keep devices apart; use **Connect by address** with the address shown in Settings, or a phone's hotspot. |
| A paired device stays **Offline** | Open Duo on it. Android pauses apps in the background, so a phone receives only while Duo is open (background receiving is on the [roadmap](#roadmap)). |
| The codes on the two screens differ | Cancel. Another device may be trying to listen in; try again on a network you trust. |
| A file failed | Tap retry under it. Files are checked against their SHA-256 hash, so a damaged file is never kept. |

## Building

1. Install [Flutter](https://docs.flutter.dev/get-started/install) (stable channel, Dart 3.14 or newer) and the
   tools for your target: Visual Studio with "Desktop development with C++" for Windows, Android Studio for Android.
2. Clone the repository and get the dependencies:

```bash
flutter pub get                 # also generates the localization code
flutter test                    # run all tests
dart analyze                    # static checks
flutter run -d windows          # or: -d android, -d linux, -d macos
```

Release builds:

```bash
flutter build windows --release   # the portable release zip: pwsh scripts/package-windows.ps1
flutter build apk --release
flutter build linux --release
flutter build macos --release
```

The Android debug build installs side by side with release builds (`.debug` application ID suffix). Release builds
are signed with a key described in `android/keystore.properties` (not part of the repository):

```properties
storeFile=/path/to/release.jks
storePassword=…
keyAlias=…
keyPassword=…
```

App icons are generated from `docs/images/logo.svg` with
`python tools/icons/generate_icons.py --browser <path to Edge or Chrome>`. The screenshots in `docs/images/screenshots`
are drawn from the real widgets with sample conversations: `flutter test --update-goldens tools/screenshots`.

## Project structure

```text
lib/
├── main.dart                   Entry point: starts the services, handles errors and app lifecycle
├── l10n/                       app_en.arb (with descriptions) and app_tr.arb
└── src/
    ├── core/                   Plain Dart, no Flutter: everything that touches the network or disk
    │   ├── crypto/             Noise XX handshake and transport encryption
    │   ├── discovery/          UDP beacons and the list of nearby devices
    │   ├── history/            Conversation history (append-only JSON Lines)
    │   ├── identity/           The device's key pair and ID
    │   ├── node/               DuoNode: connections, pairing, messages, file transfers
    │   ├── pairing/            Pairing code
    │   ├── protocol/           Frames, records and messages
    │   ├── storage/            Paired devices, atomic JSON files
    │   ├── transfer/           Safe names for received files
    │   └── transport/          Encrypted connection over TCP
    ├── app/                    Settings, controller, theme, app setup
    ├── platform/               What differs per system (opening files, Downloads, multicast lock)
    └── ui/                     Screens and widgets
android/ windows/ linux/ macos/ ios/   Platform runners (Android code: MainActivity.kt)
test/                           Unit, end-to-end, widget and architecture tests
docs/                           Protocol, architecture, decisions; logo (SVG master)
tools/icons/                    Generates app icons from the logo
tools/screenshots/              Renders the screenshots in English and Turkish
```

## Localization

All user-facing text is in `lib/l10n/app_en.arb` (every entry has a description for translators) and
`lib/l10n/app_tr.arb`. A test fails when text is hard-coded in the UI or when a language misses an entry.

To add a language:

1. Copy `lib/l10n/app_en.arb` to `lib/l10n/app_<language code>.arb` (for example `app_de.arb`), set `@@locale`,
   translate the values and remove the `@…` description entries.
2. Add the language code to `supportedLanguageCodes` and its name, written in that language, to `languageNames`, both
   in `lib/src/app/settings.dart`.
3. Run `flutter pub get` and `flutter test`.

Translations are welcome as pull requests.

## Roadmap

- [x] Discovery, encrypted connections, pairing with a code
- [x] Text and files; offline queue; cancel and retry
- [x] Windows and Android apps; Linux and macOS from source
- [ ] Release builds for Linux and macOS
- [ ] Share to Duo from other Android apps (share sheet)
- [ ] Drag and drop files onto the window on desktop
- [ ] Notifications for new messages; tray icon
- [ ] Receiving in the background on Android
- [ ] Resuming interrupted transfers
- [ ] iOS

## Security

The protocol and its threat model are described in [docs/PROTOCOL.md](docs/PROTOCOL.md). Please report
vulnerabilities privately, as described in the duka.tr
[security policy](https://github.com/duka-tr/.github/blob/main/SECURITY.md), and not in a public issue.

## Support and contact

- Report problems and ideas in [Issues](https://github.com/duka-tr/duo/issues).
- Questions: [support@duka.tr](mailto:support@duka.tr)
- Website: [duka.tr/duo](https://duka.tr/duo/)
- Starring the repository helps others find the project.

## Contributing

Pull requests are welcome, including translations. Please read the duka.tr
[contributing guidelines](https://github.com/duka-tr/.github/blob/main/CONTRIBUTING.md) first, and report security
issues privately as described in the [security policy](https://github.com/duka-tr/.github/blob/main/SECURITY.md).

Specific to this project:

- Every design decision is listed in [docs/DECISIONS.md](docs/DECISIONS.md) together with the tests that guard it.
  A change to a decision updates the entry and its tests; a new decision gets an entry and a test.
- Every user-facing text goes into the ARB files in English and Turkish.
- `lib/src/core` stays free of Flutter so it can be tested with real sockets and files.
- No network access beyond the local network, and no new dependency without a reason in
  [ARCHITECTURE.md](docs/ARCHITECTURE.md#dependencies).
- Run `dart format --line-length 120 .`, `dart analyze` and `flutter test` before opening a pull request.

## License

Duo is made by [duka.tr](https://duka.tr) and licensed under the [Apache License 2.0](LICENSE). Copyright 2026 duka.tr. See [NOTICE](NOTICE) for third-party
components.

### Third-party components

- **Flutter**, **material_ui**, **flutter_localizations**, **path_provider**, **file_selector** © The Flutter
  Authors — BSD 3-Clause License.
- **cryptography** © Gohilla Ltd and contributors — Apache License 2.0.
- **intl** © the Dart project authors — BSD 3-Clause License.
- **AndroidX Core** — Apache License 2.0.
- The Noise test vector used by the tests comes from the
  [cacophony](https://github.com/haskell-cryptography/cacophony) test suite.

---

<a id="türkçe"></a>

## Türkçe

**Duo: Aynı ağdaki cihazlarınız arasında dosya ve mesaj paylaşımı.** Bilgisayarınızla telefonunuzu bir kez eşleştirin; aynı ağda
oldukları her an birbirlerine mesaj yazar gibi kolayca dosya ve metin gönderin. Hesap, sunucu ya da
bulut yok; her bağlantı uçtan uca şifreli.

- **İndir:** [Sürümler](https://github.com/duka-tr/duo/releases/latest) sayfasından Windows için `.zip`, Android için
  `.apk` dosyasını indirin.
- **Windows'ta taşınabilir:** Kurulum yok. Zip'i istediğiniz yere açıp `duo.exe`'yi çalıştırın. Duo tüm verilerini
  `duo.exe`'nin yanındaki `user-data` klasöründe tutar; klasörü silmek her şeyi siler. Gelen dosyalar
  `İndirilenler\Duo` klasörüne gider.
- **Kullan:** Duo'yu iki cihazda açın, **Yakındakiler** altındaki cihaza dokunun, iki ekranda aynı kodu görünce
  onaylayın.
- **Gizlilik:** Hiçbir veri toplanmaz; her şey yerel ağınızda kalır.
  [duka.tr/duo/privacy](https://duka.tr/duo/privacy/)
- **Destek:** [support@duka.tr](mailto:support@duka.tr) · [Sorun bildir](https://github.com/duka-tr/duo/issues)

Uygulama Türkçe ve İngilizce kullanılabilir. Duo, [duka.tr](https://duka.tr) tarafından geliştirilir ve Apache 2.0
lisansıyla açık kaynaktır.

---

<p align="center">Made by <a href="https://duka.tr">duka.tr</a> · <a href="mailto:support@duka.tr">support@duka.tr</a></p>
