import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../crypto/noise.dart';

/// Number of hash bytes that form a device ID (80 bits).
const int _deviceIdBytes = 10;

const String _base32Alphabet = 'abcdefghijklmnopqrstuvwxyz234567';

/// Encodes bytes as lowercase RFC 4648 base32 without padding.
String base32Encode(List<int> bytes) {
  final out = StringBuffer();
  var buffer = 0;
  var bits = 0;
  for (final byte in bytes) {
    buffer = (buffer << 8) | byte;
    bits += 8;
    while (bits >= 5) {
      bits -= 5;
      out.write(_base32Alphabet[(buffer >> bits) & 0x1F]);
    }
    buffer &= (1 << bits) - 1;
  }
  if (bits > 0) {
    out.write(_base32Alphabet[(buffer << (5 - bits)) & 0x1F]);
  }
  return out.toString();
}

/// Derives the device ID from a static public key: the first 80 bits of its
/// SHA-256 hash in base32 (16 characters).
///
/// The ID announced in discovery beacons is not trusted by itself; it only
/// becomes meaningful once a handshake proves the peer holds the key.
Future<String> deviceIdForKey(List<int> publicKey) async {
  final digest = await Sha256().hash(publicKey);
  return base32Encode(digest.bytes.sublist(0, _deviceIdBytes));
}

/// Formats a device ID for people to read, for example `abcd-efgh-ijkl-mnop`.
String formatDeviceId(String id) {
  final groups = <String>[];
  for (var i = 0; i < id.length; i += 4) {
    groups.add(id.substring(i, i + 4 > id.length ? id.length : i + 4));
  }
  return groups.join('-');
}

/// This device's long-term identity: a Curve25519 key pair, created on first
/// start and kept in the app's private storage.
class DeviceIdentity {
  DeviceIdentity._(this.keyPair, this.id);

  final NoiseKeyPair keyPair;

  /// Stable device ID derived from [keyPair]'s public key.
  final String id;

  static Future<DeviceIdentity> fromKeyPair(NoiseKeyPair keyPair) async {
    return DeviceIdentity._(keyPair, await deviceIdForKey(keyPair.publicKey));
  }

  static Future<DeviceIdentity> generate() async => fromKeyPair(await NoiseKeyPair.generate());

  /// Loads the identity from [file], creating it when the file is missing.
  ///
  /// A damaged file is not silently replaced: that would change the device ID
  /// and break every pairing. A [FormatException] is thrown instead, and the
  /// app offers to reset the identity.
  static Future<DeviceIdentity> loadOrCreate(File file) async {
    if (await file.exists()) {
      final json = jsonDecode(await file.readAsString());
      if (json is! Map<String, Object?> || json['version'] != 1 || json['privateKey'] is! String) {
        throw const FormatException('unrecognized identity file');
      }
      final privateKey = base64Decode(json['privateKey']! as String);
      return fromKeyPair(await NoiseKeyPair.fromPrivateKey(privateKey));
    }
    final identity = await generate();
    await identity.save(file);
    return identity;
  }

  /// Writes the identity atomically (temporary file, then rename).
  Future<void> save(File file) async {
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(jsonEncode({'version': 1, 'privateKey': base64Encode(keyPair.privateKey)}));
    await temp.rename(file.path);
  }

  Uint8List get publicKey => keyPair.publicKey;
}
