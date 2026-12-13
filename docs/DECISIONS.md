# Decisions

Every design decision in Duo is listed here with the reason for it and the tests that keep it true. When a decision
changes, change its entry, its tests and the code in the same pull request.

`test/architecture_test.dart` checks that each entry names at least one test file, that the file exists, and that the
file mentions the decision's ID, so this list cannot drift away from the tests.

---

## D-01 Discovery with UDP beacons, and a manual fallback

**Decision.** Every device sends a small JSON beacon (ID, name, platform, TCP port) every 5 seconds to the multicast
group `239.255.77.68` and to the broadcast address `255.255.255.255`, on UDP port 47410. A device that hears an unknown
device answers it directly (unicast) at once, and every visible device also gets each beacon directly. Devices not
heard for 16 seconds disappear from the list. A socket that breaks is opened again on the same port, and the app
re-opens its listeners whenever it returns to the foreground. When discovery
does not work, a device can be reached by typing its address.

**Why.** Some networks block multicast, others block broadcast; sending both covers most home and office networks.
The direct answer makes two devices find each other within moments instead of waiting for the next beacon. Many
routers pass broadcasts from Wi-Fi to cable but not back (found with a phone on Wi-Fi and a PC on cable: the phone
lost the PC after 16 seconds); direct beacons keep both sides visible when one direction works. Android breaks the sockets of an app that was in the
background, sometimes without any error (found on a phone after the screen locked); re-opening them on resume fixes
that. mDNS
would need a library on every platform or extra platform code for little gain. Guest and hotel networks often isolate
devices completely, so a manual address is needed anyway.

**Guarded by.** `test/core/discovery/discovery_test.dart`, `test/core/node/duo_node_test.dart`

## D-02 A device is its key

**Decision.** On first start each device creates a Curve25519 key pair and keeps it in private app storage. The device
ID is the first 80 bits of SHA-256 of the public key, written as 16 base32 characters. A damaged key file is never
replaced silently; the person is asked first.

**Why.** An ID derived from the key cannot be claimed by another device: a handshake proves the key. Replacing a
damaged key without asking would silently break every pairing.

**Guarded by.** `test/core/identity/device_identity_test.dart`

## D-03 Encryption: Noise XX

**Decision.** Every connection starts with the Noise handshake `Noise_XX_25519_ChaChaPoly_SHA256` with the prologue
`duo/1`. Both sides prove their static keys; everything after the handshake is encrypted and authenticated.

**Why.** XX gives mutual authentication without certificates, which local devices cannot get. Self-signed TLS would
need certificate generation and pinning on every platform, and Dart's TLS API cannot check a client's self-signed
certificate. Noise is small enough to implement and verify against the official test vectors. The prologue makes
devices with different protocol versions fail the handshake cleanly.

**Guarded by.** `test/core/crypto/noise_test.dart`, `test/core/transport/secure_connection_test.dart`

## D-04 Length-prefixed frames on TCP

**Decision.** Every byte on a connection belongs to a frame: a 16-bit big-endian length followed by that many bytes
(at most 65535, the Noise message limit).

**Why.** TCP delivers a stream, not messages; the length prefix restores message boundaries. One frame equals one
Noise message, so no frame can be larger than Noise allows.

**Guarded by.** `test/core/protocol/framing_test.dart`, `test/core/transport/secure_connection_test.dart`

## D-05 Records: control messages and file chunks

**Decision.** The first byte of each decrypted frame says what it is: the last part of a JSON control message, a part
with more to follow, or a file chunk (16-byte transfer ID, then data). Control messages are limited to 1 MiB after
reassembly.

**Why.** Files move as raw bytes, without base64 overhead, while control messages stay readable JSON. Splitting long
messages lets a long pasted text through; the limit keeps a misbehaving peer from exhausting memory.

**Guarded by.** `test/core/protocol/framing_test.dart`

## D-06 Control messages are validated JSON; unknown types are ignored

**Decision.** Control messages are JSON objects with a type field `t`. Every field from a peer is type- and
range-checked before use. Messages of an unknown type are ignored.

**Why.** Everything from the network is untrusted. Ignoring unknown types lets newer versions add features without
breaking older ones.

**Guarded by.** `test/core/protocol/messages_test.dart`

## D-07 Pairing by comparing a six-digit code

**Decision.** Devices that do not trust each other's key pair by comparing a code. The responder first sends a
commitment to a random nonce, the initiator sends its nonce, the responder reveals its nonce, and both compute a
six-digit code from the handshake hash and both nonces. Both people must confirm that the codes match; then each device
stores the other's key. Pairing times out after two minutes. Only one pairing runs at a time.

**Why.** The commitment stops a machine in the middle from trying many keys until the codes on both screens happen to
match: it has one chance in a million. This is the "numeric comparison" method of Bluetooth Secure Simple Pairing.
Binding the code to the handshake hash proves both people see the same encrypted session. Allowing one pairing at a
time keeps strangers from flooding the screen with dialogs.

**Guarded by.** `test/core/pairing/pairing_code_test.dart`, `test/core/node/duo_node_test.dart`, `test/ui/app_smoke_test.dart`

## D-08 Trusted devices and unpairing

**Decision.** Paired devices are kept in `trusted.json` with their public key and last known address. A connection
skips pairing only when both sides trust each other's key. Unpairing deletes the key; a device that is no longer
trusted is disconnected and its automatic reconnects are refused without showing a pairing dialog.

**Why.** Trust must be mutual: a device that was reset or that unpaired should not be let in by the other side alone.
Dialogs should appear only when a person asked for pairing.

**Guarded by.** `test/core/storage/storage_test.dart`, `test/core/node/duo_node_test.dart`

## D-09 Conversation history in append-only files

**Decision.** Each conversation is a JSON Lines file. Every change appends the entry's new state; the last state of an
ID wins. Damaged lines are skipped; a cut-off last line does not swallow the next entry. Files are compacted when they
are mostly old states. Writes to the history and to settings run one at a time, and a conversation is loaded only
once even when it is read and written at the same moment.

JSON files (paired devices, settings) are replaced atomically. When Windows briefly holds a file (an antivirus scan, a
read racing a rename), reads and renames try again for a moment. A paired-devices file that still cannot be read stops
the start with an error instead of loading as empty; settings fall back to defaults.

**Why.** Appending is fast and crash-safe, needs no database dependency and works the same on every platform. Reading
an unreadable list of paired devices as empty would erase every pairing on the next save.

**Guarded by.** `test/core/storage/storage_test.dart`, `test/app/settings_test.dart`

## D-10 Received file names are made safe and never overwrite

**Decision.** A received file name is reduced to its last path segment; characters invalid on any supported system are
replaced; Windows device names (`CON`, `NUL`…) are prefixed. The file is created exclusively, as `name (1).ext` when
the name is taken.

**Why.** The name comes from another device. Without these rules it could write outside the download folder
(`../../x`), fail on Windows, or replace an existing file.

**Guarded by.** `test/core/storage/storage_test.dart`

## D-11 Messages are queued until acknowledged

**Decision.** Every message and file gets a random 128-bit ID. Outgoing entries stay queued until the peer
acknowledges them; when the peer is offline they are sent on the next connection. The receiver ignores IDs it already
stored but acknowledges them again.

**Why.** The chat should behave like a chat: write now, delivered later. Acknowledging duplicates makes resending
safe when an acknowledgement was lost.

**Guarded by.** `test/core/node/duo_node_test.dart`

## D-12 One connection per pair of devices

**Decision.** When a second connection to the same device appears within 10 seconds of the first, both devices keep
the one opened by the device with the smaller ID. Otherwise the newer connection replaces the older one. The device
with the larger ID waits a moment before connecting after discovery, so usually only one connects.

**Why.** Both devices discover each other at the same moment and would otherwise each close the connection the other
one kept. A later connection means the peer lost the old one, so the old one is stale.

**Guarded by.** `test/core/node/duo_node_test.dart`

## D-13 Files: streamed, verified, one at a time

**Decision.** Files are sent one at a time per device, in chunks of up to 65,518 bytes, with SHA-256 over the whole
content checked at the end. Data is written to a hidden `.duo-<id>.part` file and renamed when complete. Either side can
cancel. An interrupted transfer continues on the next connection (D-22).

**Why.** Streaming keeps memory flat for any file size. The hash catches damage the transport cannot (for example a
file that changed while it was sent).

**Guarded by.** `test/core/node/duo_node_test.dart`, `test/core/transport/secure_connection_test.dart`

## D-14 The core is plain Dart

**Decision.** Everything under `lib/src/core` (protocol, crypto, discovery, storage, node) uses only Dart and the
`cryptography` package, never Flutter. The UI talks to it through `NodeApi`.

**Why.** All of the networking runs in fast unit tests with real sockets, and the UI can be tested with a fake node.

**Guarded by.** `test/architecture_test.dart`

## D-15 English and Turkish everywhere

**Decision.** All visible text lives in `lib/l10n/app_en.arb` (with a description for translators) and
`lib/l10n/app_tr.arb`. The app follows the system language and can be switched in settings.

**Why.** duka.tr apps are bilingual. Keeping text out of the code makes adding a language a matter of adding one file.

**Guarded by.** `test/architecture_test.dart`, `test/ui/app_smoke_test.dart`

## D-16 Few dependencies

**Decision.** Runtime dependencies are limited to the Flutter SDK, `material_ui`, `cryptography`, `path_provider`,
`file_selector` and `intl`. Each is justified in [ARCHITECTURE.md](ARCHITECTURE.md#dependencies).

**Why.** Every dependency is code that runs on people's devices with access to their files and network.

**Guarded by.** `test/architecture_test.dart`

## D-17 One Flutter app for every platform

**Decision.** Duo is a single Flutter app for Windows, Android, Linux, macOS and iOS. Screens at least 720 px wide show
the device list and the conversation side by side; narrower screens show them as two pages.

**Why.** One code base keeps the behaviour identical everywhere and suits a small project. Windows and Android come
first; the others build from the same code.

**Guarded by.** `test/ui/app_smoke_test.dart`

## D-18 Received files are handled carefully

**Decision.** Files are opened with the system's default app without going through a command shell. On Windows,
received files get the "Mark of the Web" like browser downloads. On Android they are published to Downloads/Duo
through MediaStore.

**Why.** A file name chosen by another device must never be interpreted as a command (`a&calc.exe`). The mark makes
Windows warn before running a received program. MediaStore needs no storage permission.

**Guarded by.** `test/platform/platform_services_test.dart`

## D-19 Local network only

**Decision.** Duo connects only to devices on the local network. It has no accounts, servers, analytics or update
checks.

**Why.** Privacy is the point of the app, in line with duka.tr's principles.

**Guarded by.** `test/architecture_test.dart`

## D-20 Devices say whether they are a phone, a tablet or a computer

**Decision.** Beacons and hellos carry an optional `form`: `phone`, `tablet` or `computer`. Phones and tablets are told
apart by the shorter side of the whole screen, tablets from 600 dp, the rule Android itself uses. The form is kept with
the pairing, and the device list shows an icon for it. A missing or unknown form is not an error; the icon then
follows the operating system.

**Why.** The operating system alone shows every Android tablet as a phone. Leaving the field optional keeps devices
of different versions working together.

**Guarded by.** `test/core/discovery/discovery_test.dart`, `test/core/protocol/messages_test.dart`,
`test/core/storage/storage_test.dart`, `test/core/node/duo_node_test.dart`, `test/platform/platform_services_test.dart`,
`test/ui/app_smoke_test.dart`

## D-21 Files are received without asking, unless the person turns that off

**Decision.** A paired device's files start downloading at once. The setting "Receive files without asking" is on by
default; when it is off, each file waits in the conversation with Accept and Decline, and the sender sees "Waiting for
approval". No data is sent before the receiver accepts. A file still waiting when the connection breaks is offered,
and asked about, again on the next connection. Entries cut off when the app stopped go back to the queue when the
history is loaded.

**Why.** Pairing already says "I trust this device", and sending to your own devices should be one step. People who
share a device with others, or are short on space, can still choose each file. Waiting for the answer before sending
saves the network from carrying files nobody wanted.

**Guarded by.** `test/core/node/duo_node_test.dart`, `test/core/protocol/messages_test.dart`,
`test/core/storage/storage_test.dart`, `test/app/settings_test.dart`, `test/ui/app_smoke_test.dart`

## D-22 Interrupted transfers continue where they stopped

**Decision.** A sender offers files as resumable (`"resume": true`). When the connection breaks, the receiver keeps
the partial `.duo-<id>.part` file; when the same file is offered again, it answers `file-accept` with `from`, the
number of bytes it has, and the sender continues from there. The SHA-256 still covers the whole file, so the kept
bytes are checked like the rest; both sides compute it on another isolate, the receiver once the file is complete and
the sender once per file, remembered across attempts. A file that already arrived is answered with `from` equal to
its size, so no data is sent again. A partly received file is not asked about again, because the person already accepted it. Partial files are
kept for 7 days and removed when the app starts after that. Whether a connection is silent is measured when bytes
arrive, not when they are handled, so a device that is busy for a while does not drop a living connection.
Checking and storing a complete file runs beside the connection, not in its way, and may outlast it; if the same file
is offered again meanwhile, the answer waits until it is stored, and is then that it already arrived. On Android the
copy into Downloads runs off the UI thread.

**Why.** Found with a 2.8 GB video sent from a PC to a phone: the connection broke after 20 to 95 seconds, every
time, and each retry started from zero, so the file never arrived. The same file went through on a PC on its own, so
the cause lies in the phone or the Wi-Fi, which Duo cannot control; continuing makes any break cost only the bytes in
flight. A first version hashed the kept bytes again on every continuation; on the phone that took 30 seconds at
1.6 GB with breaks every minute, so the hash moved to the end. The next run showed that storing 3 GB also took long
enough for the connection to break: the file was offered again, taken for a new one, and the copy that had arrived
was marked as failed. Peers without these fields (1.0.0) still start over,
as before.

**Guarded by.** `test/core/node/duo_node_test.dart`, `test/core/node/file_hash_test.dart`,
`test/core/protocol/messages_test.dart`, `test/core/transport/secure_connection_test.dart`

## D-23 A new device name reaches connected devices at once

**Decision.** When the name changes in Settings, every open connection to a paired device gets a `name` message; the
peer shows the new name and stores it. The name in the hello is still what a new connection starts with. Beacons are
not used for this: anyone on the network could send one.

**Why.** Seen on the phone: the PC was renamed and the phone kept the old name until the connection happened to break.
A name message is only taken from a paired device, so the pairing dialog keeps the name it showed.

**Guarded by.** `test/core/node/duo_node_test.dart`, `test/core/protocol/messages_test.dart`

## D-24 Reconnecting to a stored address stops if another device is there

**Decision.** When Duo reconnects to a paired device at its last address, the handshake checks the key the other side
sends in the second message. If it is not the expected device, Duo stops before the third message, so the other
device never gets a connection and does not learn which device knocked.

**Why.** Seen while pairing the phone after reinstalling Duo: the PC still kept the old phone, which had the same
address, and kept reconnecting to it. Those connections reached the new phone as an unknown device knocking, next
to the pairing in progress; the first pairing failed, most likely because of them. Before, the PC found the mismatch
only after the handshake was complete, when the phone already had a connection.

**Guarded by.** `test/core/transport/secure_connection_test.dart`

## D-25 The Windows zip is portable

**Decision.** When a file named `portable.txt` lies next to `duo.exe`, Duo keeps its keys, settings, paired devices and
history in `user-data` next to it, not in `%APPDATA%\duka.tr\Duo`. The release zip (`scripts/package-windows.ps1`)
and the CI build carry the file; it explains itself in English and Turkish. Received files still go to `Downloads\Duo`
or the chosen folder, where people look for them. Without the file, as in an installed package later (MSIX for the
Microsoft Store), Duo uses the system folder. On its first start a portable copy moves the data an earlier copy kept
in AppData into `user-data` and removes the old folder, so an update keeps the device's identity, pairings and history.

**Why.** The zip installs nothing, so people expect it to leave nothing behind; before, its data stayed in AppData
after the folder was deleted. A marker file, rather than "always next to the program", keeps the same build usable in
an installer, where the program folder cannot be written to. Flutter's own files are in `data`, hence `user-data`.

**Guarded by.** `test/platform/platform_services_test.dart`
