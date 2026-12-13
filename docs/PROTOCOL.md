# Duo protocol, version 1

This document specifies how Duo devices find each other and talk. It is enough to write a compatible implementation.
The reasons behind each choice are in [DECISIONS.md](DECISIONS.md).

All multi-byte integers are big-endian unless stated otherwise. All text is UTF-8. "Base64" is standard base64 with
padding.

## 1. Identity

Each device has a Curve25519 key pair (its *static key*). The **device ID** is:

```text
base32(SHA-256(public key)[0..10])      lowercase RFC 4648 alphabet, no padding → 16 characters
```

People see it grouped in fours: `abcd-efgh-ijkl-mnop`.

## 2. Discovery (UDP)

| | |
|---|---|
| UDP port | 47410 |
| Multicast group | 239.255.77.68 |
| Broadcast | 255.255.255.255 |
| Interval | every 5 s, and when the app comes to the foreground |
| Expiry | a device not heard for 16 s is gone |

A beacon is one datagram (at most 1024 bytes) holding a JSON object:

```json
{"duo": 1, "id": "abcdefghijklmnop", "name": "Office PC", "platform": "windows", "form": "computer", "port": 47411}
```

| Field | Meaning |
|---|---|
| `duo` | Protocol version. Beacons of other versions are ignored. |
| `id` | Device ID (section 1). |
| `name` | Name chosen by the person, at most 64 characters (longer is cut). |
| `platform` | `windows`, `android`, `linux`, `macos` or `ios`. |
| `form` | Optional: `phone`, `tablet` or `computer`. Missing or unknown values are ignored, not rejected. |
| `port` | TCP port the device accepts connections on (preferably 47411). |
| `reply` | Optional, `true` in answers (below). |

Beacons are sent from the socket that listens on port 47410. When a device hears a beacon from an ID it does not know
yet, and the beacon is not itself a reply, it sends its own beacon with `"reply": true` straight back to the sender's
address and port.

Every interval, a device also sends a beacon with `"reply": true` directly to each device it currently sees (to the
address and port its beacons came from). Many routers pass broadcasts from Wi-Fi to cable but not the other way; with
these direct beacons, two devices keep seeing each other as long as broadcasts get through in one direction.

Beacons are **not authenticated**. They only suggest where a device may be; the handshake proves who it is.

## 3. Connections (TCP)

A device listens on TCP port 47411, or on any free port when that one is taken (the beacon announces the real port).

### 3.1 Frames

Every byte on the connection is part of a frame:

```text
uint16  length          0 … 65535
byte[]  body            length bytes
```

The first three frames are the handshake messages; every later frame is one encrypted transport message.

### 3.2 Handshake

The protocol is `Noise_XX_25519_ChaChaPoly_SHA256` ([Noise revision 34](https://noiseprotocol.org/noise.html))
with the prologue `duo/1` (ASCII). The device that opened the connection is the initiator.

```text
-> e                     payload: empty
<- e, ee, s, es          payload: responder hello
-> s, se                 payload: initiator hello
```

The hello payload is JSON:

```json
{"name": "Pixel 8", "platform": "android", "form": "phone", "app": "1.0.0", "proto": 1}
```

`form` is optional and means the same as in beacons. A device closes the connection when `proto` is not 1, when the handshake takes longer than 10 seconds, or when any
message fails to decrypt. After the handshake, the peer's device ID is computed from its proven static key.

### 3.3 Records

Each transport message decrypts to a *record*. Its first byte is its kind:

| Kind | Name | Rest of the record |
|---|---|---|
| `0x01` | control | the last (or only) part of a control message |
| `0x81` | control part | a part of a control message; more parts follow |
| `0x02` | file chunk | 16-byte transfer ID, then 0 … 65,518 bytes of file data |

A control message is the concatenation of its parts; it may be at most 1 MiB. A file chunk may not arrive between the
parts of a control message. Any other kind is a protocol error and closes the connection.

## 4. Control messages

A control message is a JSON object whose `t` field names its type. Unknown types are ignored. IDs are 32 lowercase
hex characters (128 random bits) and are the same on both devices. Timestamps are milliseconds since the Unix epoch on
the sender's clock.

### 4.1 Authentication

Right after the handshake, each side sends:

```json
{"t": "auth", "trusted": true}
```

`trusted` says whether the sender has the peer's static key in its list of paired devices. If both sides send
`true`, the connection is ready (section 4.3). Otherwise the devices pair (section 4.2). A device that opened the
connection automatically (not because the person asked to pair) closes it instead of pairing.

### 4.2 Pairing

```text
responder → {"t": "pair-commit", "c": base64(SHA-256("duo-pair-commit" ‖ Nr))}
initiator → {"t": "pair-nonce",  "n": base64(Ni)}
responder → {"t": "pair-reveal", "n": base64(Nr)}
```

`Ni` and `Nr` are 32 random bytes each. The initiator checks the commitment against `Nr` and closes the connection if
it does not match. Then both compute:

```text
code = uint32(SHA-256("duo-pair-code" ‖ h ‖ Ni ‖ Nr)[0..4]) mod 1 000 000      shown as six digits, "123 456"
```

where `h` is the final Noise handshake hash. Both devices show the code. When the person confirms or declines, the
device sends:

```json
{"t": "pair-confirm", "ok": true}
```

When both sent `ok: true`, each stores the other's static key and the connection is ready. On `ok: false` either side
closes the connection. A device whose two-minute pairing time runs out sends
`{"t": "pair-confirm", "ok": false, "timeout": true}` and closes.

Pairing messages outside pairing, and chat messages before the connection is ready, are protocol errors.

### 4.3 Chat

| Message | Direction | Meaning |
|---|---|---|
| `{"t": "text", "id", "ts", "text"}` | sender → receiver | A text message, at most 256 KiB of UTF-8. |
| `{"t": "file", "id", "ts", "name", "size", "resume"?}` | sender → receiver | Offers a file; its chunks follow once accepted. `resume: true`: the sender can start at an offset. |
| `{"t": "file-accept", "id", "from"?}` | receiver → sender | Send the data of this file now, starting at byte `from` (default 0). |
| `{"t": "file-end", "id", "sha256"}` | sender → receiver | All chunks sent; base64 SHA-256 of the whole file. |
| `{"t": "file-cancel", "id"}` | either | Stop this transfer; nobody acknowledges it. |
| `{"t": "ack", "id"}` | receiver → sender | Stored. |
| `{"t": "fail", "id", "reason"}` | receiver → sender | Not stored: `checksum`, `size`, `storage`, or `declined` by the person. |
| `{"t": "ping"}` / `{"t": "pong"}` | either | Keep-alive. |
| `{"t": "name", "name": "Office PC"}` | either | The sender's device name changed (D-23); only taken once paired. Clipped to 64 characters. |

Rules:

- A receiver that already stored an ID does not store it again but still answers `ack`.
- The receiver checks that the received size equals `size` and the hash matches before answering `ack`.
- `name` is a suggestion. The receiver keeps only its last path segment and makes it safe for its file system.
- After `file`, the sender waits for `file-accept`, `fail` or `file-cancel` before sending any chunk. A receiver that
  receives files without asking answers `file-accept` at once; otherwise it answers when the person accepts
  (`file-accept`) or declines (`fail` with `declined`). Other messages keep flowing meanwhile.
- Files are sent one at a time per connection. A transfer interrupted by a lost connection is offered again on the
  next connection, with the same ID.
- `from` may only be non-zero when the offer had `resume: true`, and must not exceed `size`. The receiver sets it to
  the bytes it kept from an interrupted transfer (or to `size` when it already stored the file); the sender then sends
  only the bytes after it. `sha256` in `file-end` still covers the whole file. A receiver that does not know `resume`
  answers without `from`, and the file is sent from the start.

### 4.4 Keep-alive

A device sends `ping` after 15 seconds without sending anything, and closes a connection on which nothing arrived for
40 seconds. "Arrived" means received from the network, even if the device has not processed it yet.

### 4.5 Two connections at once

When a device has two connections to the same peer, and the older one was opened less than 10 seconds before the newer,
it keeps the one opened by the device with the lexicographically smaller ID and closes the other. Otherwise it keeps
the newer one.

## 5. Versioning

The protocol version appears in the beacon (`duo`), the Noise prologue (`duo/1`) and the hello (`proto`). Compatible
additions (new message types, new optional fields) keep the version; peers ignore what they do not know. Incompatible
changes increase it, and devices with different versions then neither see nor connect to each other.
