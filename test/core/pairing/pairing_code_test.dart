// Decision D-07: pairing uses a committed six-digit comparison code bound
// to the handshake hash.
import 'dart:typed_data';

import 'package:duo/src/core/pairing/pairing_code.dart';
import 'package:duo/src/core/util/ids.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final hash = Uint8List.fromList(List.generate(32, (i) => i));
  final ni = Uint8List.fromList(List.filled(32, 1));
  final nr = Uint8List.fromList(List.filled(32, 2));

  test('the code is six digits and the same for the same inputs', () async {
    final a = await pairingCode(handshakeHash: hash, initiatorNonce: ni, responderNonce: nr);
    final b = await pairingCode(handshakeHash: hash, initiatorNonce: ni, responderNonce: nr);
    expect(a, matches(RegExp(r'^\d{6}$')));
    expect(a, b);
  });

  test('the code changes with the session and with each nonce', () async {
    final base = await pairingCode(handshakeHash: hash, initiatorNonce: ni, responderNonce: nr);
    final otherHash = Uint8List.fromList(hash)..[0] ^= 1;
    expect(await pairingCode(handshakeHash: otherHash, initiatorNonce: ni, responderNonce: nr), isNot(base));
    expect(await pairingCode(handshakeHash: hash, initiatorNonce: nr, responderNonce: ni), isNot(base));
  });

  test('codes spread over the whole range', () async {
    final seen = <String>{};
    for (var i = 0; i < 200; i++) {
      seen.add(
        await pairingCode(
          handshakeHash: randomBytes(32),
          initiatorNonce: randomBytes(32),
          responderNonce: randomBytes(32),
        ),
      );
    }
    expect(seen.length, greaterThan(195));
  });

  test('a commitment only matches its own nonce', () async {
    final nonce = randomBytes(pairingNonceLength);
    final commitment = await pairingCommitment(nonce);
    expect(constantTimeEquals(await pairingCommitment(nonce), commitment), isTrue);
    final other = Uint8List.fromList(nonce)..[31] ^= 1;
    expect(constantTimeEquals(await pairingCommitment(other), commitment), isFalse);
  });

  test('codes are shown in two groups of three', () {
    expect(formatPairingCode('042917'), '042 917');
  });

  group('ids', () {
    test('message IDs are 32 hex characters and convert to 16 bytes and back', () {
      final id = newMessageId();
      expect(id, matches(RegExp(r'^[0-9a-f]{32}$')));
      expect(messageIdFromBytes(messageIdBytes(id)), id);
      expect(newMessageId(), isNot(id));
    });

    test('constantTimeEquals handles different lengths', () {
      expect(constantTimeEquals([1, 2], [1, 2, 3]), isFalse);
      expect(constantTimeEquals(<int>[], <int>[]), isTrue);
    });
  });
}
