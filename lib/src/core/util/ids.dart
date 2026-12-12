import 'dart:math';
import 'dart:typed_data';

final Random _random = Random.secure();

/// Returns [length] cryptographically secure random bytes.
Uint8List randomBytes(int length) => Uint8List.fromList(List.generate(length, (_) => _random.nextInt(256)));

/// Creates a new random ID for a message or transfer: 32 lowercase hex
/// characters (128 bits), so IDs never collide in practice.
String newMessageId() => messageIdFromBytes(randomBytes(16));

/// Converts an ID created by [newMessageId] back to its 16 bytes.
Uint8List messageIdBytes(String id) =>
    Uint8List.fromList([for (var i = 0; i < id.length; i += 2) int.parse(id.substring(i, i + 2), radix: 16)]);

/// Converts 16 bytes to an ID string.
String messageIdFromBytes(List<int> bytes) => bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

/// Compares two byte lists in constant time.
bool constantTimeEquals(List<int> a, List<int> b) {
  if (a.length != b.length) {
    return false;
  }
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}
