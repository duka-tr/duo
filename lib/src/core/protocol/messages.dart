import 'dart:convert';
import 'dart:typed_data';

import '../node/device_form.dart';
import 'framing.dart';

/// Version of the Duo protocol. Sent in the handshake hello; peers with a
/// different major version refuse to connect.
const int protocolVersion = 1;

/// Prologue mixed into every Noise handshake. Changing it makes old and new
/// versions fail the handshake instead of misreading each other.
final Uint8List protocolPrologue = Uint8List.fromList(utf8.encode('duo/$protocolVersion'));

/// Longest device name accepted from a peer, in UTF-16 code units.
const int maxDeviceNameLength = 64;

/// Longest file name accepted from a peer, in UTF-16 code units.
const int maxFileNameLength = 255;

/// Longest text message, in UTF-8 bytes. Leaves room for the JSON envelope
/// within [maxControlMessageLength]; longer text is sent as a file.
const int maxTextBytes = 256 * 1024;

/// Information each side sends inside the handshake.
class Hello {
  const Hello({
    required this.name,
    required this.platform,
    required this.appVersion,
    this.form = '',
    this.protocol = protocolVersion,
  });

  final String name;
  final String platform;

  /// See [DeviceForm]; empty when the device did not say.
  final String form;
  final String appVersion;
  final int protocol;

  Map<String, Object?> toJson() => {
    'name': name,
    'platform': platform,
    if (form.isNotEmpty) 'form': form,
    'app': appVersion,
    'proto': protocol,
  };

  Uint8List encode() => Uint8List.fromList(utf8.encode(jsonEncode(toJson())));

  static Hello decode(List<int> bytes) {
    final json = _decodeObject(bytes);
    return Hello(
      name: _clip(_string(json, 'name'), maxDeviceNameLength),
      platform: _clip(_string(json, 'platform'), 16),
      form: DeviceForm.normalize(json['form']),
      appVersion: _clip(_string(json, 'app'), 32),
      protocol: _int(json, 'proto'),
    );
  }
}

/// Every control message exchanged after the handshake.
///
/// On the wire each is a JSON object whose `t` field names the type.
/// Unknown types decode to [UnknownMessage] and are ignored, so newer
/// versions can add messages without breaking older ones.
sealed class ControlMessage {
  const ControlMessage();

  String get type;

  Map<String, Object?> fields();

  Map<String, Object?> toJson() => {'t': type, ...fields()};

  Uint8List encode() => Uint8List.fromList(utf8.encode(jsonEncode(toJson())));

  static ControlMessage decode(List<int> bytes) {
    final json = _decodeObject(bytes);
    final type = _string(json, 't');
    return switch (type) {
      AuthMessage.typeName => AuthMessage(trusted: _bool(json, 'trusted')),
      PairCommitMessage.typeName => PairCommitMessage(_bytes(json, 'c', 32)),
      PairNonceMessage.typeName => PairNonceMessage(_bytes(json, 'n', 32)),
      PairRevealMessage.typeName => PairRevealMessage(_bytes(json, 'n', 32)),
      PairConfirmMessage.typeName => PairConfirmMessage(accepted: _bool(json, 'ok'), timedOut: json['timeout'] == true),
      TextMessage.typeName => TextMessage(id: _id(json), sentAt: _int(json, 'ts'), text: _text(json)),
      FileOfferMessage.typeName => FileOfferMessage(
        id: _id(json),
        sentAt: _int(json, 'ts'),
        name: _string(json, 'name'),
        size: _nonNegative(json, 'size'),
        resumable: json['resume'] == true,
      ),
      FileAcceptMessage.typeName => FileAcceptMessage(
        id: _id(json),
        from: json.containsKey('from') ? _nonNegative(json, 'from') : 0,
      ),
      FileEndMessage.typeName => FileEndMessage(id: _id(json), sha256: _bytes(json, 'sha256', 32)),
      FileCancelMessage.typeName => FileCancelMessage(id: _id(json)),
      AckMessage.typeName => AckMessage(id: _id(json)),
      FailMessage.typeName => FailMessage(id: _id(json), reason: _clip(_string(json, 'reason'), 64)),
      PingMessage.typeName => const PingMessage(),
      PongMessage.typeName => const PongMessage(),
      NameMessage.typeName => NameMessage(_clip(_string(json, 'name'), maxDeviceNameLength)),
      _ => UnknownMessage(type),
    };
  }
}

/// Tells the peer whether this side already trusts its key. Pairing is
/// skipped only when both sides send `trusted: true`.
class AuthMessage extends ControlMessage {
  const AuthMessage({required this.trusted});

  static const typeName = 'auth';
  final bool trusted;

  @override
  String get type => typeName;

  @override
  Map<String, Object?> fields() => {'trusted': trusted};
}

/// Pairing step 1 (responder): commitment `SHA-256(nonce)`.
class PairCommitMessage extends ControlMessage {
  const PairCommitMessage(this.commitment);

  static const typeName = 'pair-commit';
  final Uint8List commitment;

  @override
  String get type => typeName;

  @override
  Map<String, Object?> fields() => {'c': base64Encode(commitment)};
}

/// Pairing step 2 (initiator): the initiator's nonce.
class PairNonceMessage extends ControlMessage {
  const PairNonceMessage(this.nonce);

  static const typeName = 'pair-nonce';
  final Uint8List nonce;

  @override
  String get type => typeName;

  @override
  Map<String, Object?> fields() => {'n': base64Encode(nonce)};
}

/// Pairing step 3 (responder): reveals the committed nonce.
class PairRevealMessage extends ControlMessage {
  const PairRevealMessage(this.nonce);

  static const typeName = 'pair-reveal';
  final Uint8List nonce;

  @override
  String get type => typeName;

  @override
  Map<String, Object?> fields() => {'n': base64Encode(nonce)};
}

/// Pairing step 4 (both): whether the person confirmed the codes match.
///
/// [timedOut] tells the peer that nobody answered in time, so both devices
/// can show the same reason. It is optional on the wire.
class PairConfirmMessage extends ControlMessage {
  const PairConfirmMessage({required this.accepted, this.timedOut = false});

  static const typeName = 'pair-confirm';
  final bool accepted;
  final bool timedOut;

  @override
  String get type => typeName;

  @override
  Map<String, Object?> fields() => {'ok': accepted, if (timedOut) 'timeout': true};
}

/// A chat message.
class TextMessage extends ControlMessage {
  const TextMessage({required this.id, required this.sentAt, required this.text});

  static const typeName = 'text';
  final String id;

  /// Sender's clock, in milliseconds since the epoch.
  final int sentAt;
  final String text;

  @override
  String get type => typeName;

  @override
  Map<String, Object?> fields() => {'id': id, 'ts': sentAt, 'text': text};
}

/// Announces a file. Chunks with the same ID follow, then [FileEndMessage].
class FileOfferMessage extends ControlMessage {
  const FileOfferMessage({
    required this.id,
    required this.sentAt,
    required this.name,
    required this.size,
    this.resumable = false,
  });

  static const typeName = 'file';
  final String id;
  final int sentAt;

  /// The sender's file name. Never used as a path without
  /// `sanitizeFileName`.
  final String name;
  final int size;

  /// Whether the sender can start in the middle of the file, at the offset
  /// the receiver names in [FileAcceptMessage.from] (decision D-22).
  final bool resumable;

  @override
  String get type => typeName;

  @override
  Map<String, Object?> fields() => {'id': id, 'ts': sentAt, 'name': name, 'size': size, if (resumable) 'resume': true};
}

/// Ends a file: the receiver checks the size and this hash, then answers
/// with [AckMessage] or [FailMessage].
class FileEndMessage extends ControlMessage {
  const FileEndMessage({required this.id, required this.sha256});

  static const typeName = 'file-end';
  final String id;
  final Uint8List sha256;

  @override
  String get type => typeName;

  @override
  Map<String, Object?> fields() => {'id': id, 'sha256': base64Encode(sha256)};
}

/// The receiver wants the offered file: the sender may send its data.
class FileAcceptMessage extends ControlMessage {
  const FileAcceptMessage({required this.id, this.from = 0});

  static const typeName = 'file-accept';
  final String id;

  /// How many bytes from the start the receiver already has, from an
  /// earlier, interrupted transfer. Only non-zero when the offer was
  /// [FileOfferMessage.resumable]; the sender continues from there.
  final int from;

  @override
  String get type => typeName;

  @override
  Map<String, Object?> fields() => {'id': id, if (from > 0) 'from': from};
}

/// Either side stops a transfer that is in progress.
class FileCancelMessage extends ControlMessage {
  const FileCancelMessage({required this.id});

  static const typeName = 'file-cancel';
  final String id;

  @override
  String get type => typeName;

  @override
  Map<String, Object?> fields() => {'id': id};
}

/// The message or file with this ID was received and stored.
class AckMessage extends ControlMessage {
  const AckMessage({required this.id});

  static const typeName = 'ack';
  final String id;

  @override
  String get type => typeName;

  @override
  Map<String, Object?> fields() => {'id': id};
}

/// Reasons sent in [FailMessage], and the local-only reasons stored with
/// failed entries.
abstract final class FailReason {
  static const checksum = 'checksum';
  static const size = 'size';
  static const storage = 'storage';

  /// The person on the receiving device did not want the file.
  static const declined = 'declined';

  /// Local only: the file to send no longer exists.
  static const missing = 'missing';

  /// Local only: the connection dropped during a transfer.
  static const connection = 'connection';
}

/// The message or file with this ID could not be stored.
class FailMessage extends ControlMessage {
  const FailMessage({required this.id, required this.reason});

  static const typeName = 'fail';
  final String id;
  final String reason;

  @override
  String get type => typeName;

  @override
  Map<String, Object?> fields() => {'id': id, 'reason': reason};
}

/// Keep-alive request.
class PingMessage extends ControlMessage {
  const PingMessage();

  static const typeName = 'ping';

  @override
  String get type => typeName;

  @override
  Map<String, Object?> fields() => const {};
}

/// The sender's device name changed while connected (decision D-23). The
/// name in the hello is only sent when a connection opens.
class NameMessage extends ControlMessage {
  const NameMessage(this.name);

  static const typeName = 'name';
  final String name;

  @override
  String get type => typeName;

  @override
  Map<String, Object?> fields() => {'name': name};
}

/// Keep-alive answer.
class PongMessage extends ControlMessage {
  const PongMessage();

  static const typeName = 'pong';

  @override
  String get type => typeName;

  @override
  Map<String, Object?> fields() => const {};
}

/// A message type this version does not know. Ignored.
class UnknownMessage extends ControlMessage {
  const UnknownMessage(this.type);

  @override
  final String type;

  @override
  Map<String, Object?> fields() => const {};
}

// ---------------------------------------------------------------------------
// Validation helpers. Everything coming from a peer is checked here, so the
// rest of the code can rely on well-formed values.

Map<String, Object?> _decodeObject(List<int> bytes) {
  final Object? json;
  try {
    json = jsonDecode(utf8.decode(bytes));
  } on FormatException catch (e) {
    throw ProtocolException('invalid JSON: ${e.message}');
  }
  if (json is! Map<String, Object?>) {
    throw ProtocolException('expected a JSON object');
  }
  return json;
}

String _string(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is! String) {
    throw ProtocolException('"$key" must be a string');
  }
  return value;
}

int _int(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is! int) {
    throw ProtocolException('"$key" must be an integer');
  }
  return value;
}

int _nonNegative(Map<String, Object?> json, String key) {
  final value = _int(json, key);
  if (value < 0) {
    throw ProtocolException('"$key" must not be negative');
  }
  return value;
}

bool _bool(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is! bool) {
    throw ProtocolException('"$key" must be a boolean');
  }
  return value;
}

Uint8List _bytes(Map<String, Object?> json, String key, int length) {
  final Uint8List value;
  try {
    value = base64Decode(_string(json, key));
  } on FormatException {
    throw ProtocolException('"$key" must be base64');
  }
  if (value.length != length) {
    throw ProtocolException('"$key" must be $length bytes');
  }
  return value;
}

final RegExp _idPattern = RegExp(r'^[0-9a-f]{32}$');

String _id(Map<String, Object?> json) {
  final id = _string(json, 'id');
  if (!_idPattern.hasMatch(id)) {
    throw ProtocolException('"id" must be 32 lowercase hex characters');
  }
  return id;
}

String _text(Map<String, Object?> json) {
  final text = _string(json, 'text');
  if (utf8.encode(text).length > maxTextBytes) {
    throw ProtocolException('text too long');
  }
  return text;
}

String _clip(String value, int length) => value.length <= length ? value : value.substring(0, length);
