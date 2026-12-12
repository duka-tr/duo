// Decision: the channel is Noise_XX_25519_ChaChaPoly_SHA256 (docs/DECISIONS.md, D-03).
// The vector comes from the cacophony suite as distributed with the `snow` project.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:duo/src/core/crypto/noise.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _hex(String value) =>
    Uint8List.fromList([for (var i = 0; i < value.length; i += 2) int.parse(value.substring(i, i + 2), radix: 16)]);

String _toHex(List<int> bytes) => bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

Future<(NoiseXXHandshake, NoiseXXHandshake)> _pair({List<int> prologue = const []}) async {
  final a = await NoiseXXHandshake.create(
    initiator: true,
    staticKey: await NoiseKeyPair.generate(),
    prologue: prologue,
  );
  final b = await NoiseXXHandshake.create(
    initiator: false,
    staticKey: await NoiseKeyPair.generate(),
    prologue: prologue,
  );
  return (a, b);
}

void main() {
  test('matches the cacophony test vector byte for byte', () async {
    final vector = jsonDecode(
      File('test/fixtures/noise_xx_25519_chachapoly_sha256.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final initiator = await NoiseXXHandshake.create(
      initiator: true,
      staticKey: await NoiseKeyPair.fromPrivateKey(_hex(vector['init_static'] as String)),
      ephemeralKey: await NoiseKeyPair.fromPrivateKey(_hex(vector['init_ephemeral'] as String)),
      prologue: _hex(vector['init_prologue'] as String),
    );
    final responder = await NoiseXXHandshake.create(
      initiator: false,
      staticKey: await NoiseKeyPair.fromPrivateKey(_hex(vector['resp_static'] as String)),
      ephemeralKey: await NoiseKeyPair.fromPrivateKey(_hex(vector['resp_ephemeral'] as String)),
      prologue: _hex(vector['resp_prologue'] as String),
    );
    final messages = (vector['messages'] as List).cast<Map<String, dynamic>>();

    NoiseSession? initiatorSession;
    NoiseSession? responderSession;
    for (var i = 0; i < messages.length; i++) {
      final payload = _hex(messages[i]['payload'] as String);
      final expected = messages[i]['ciphertext'] as String;
      final initiatorSends = i.isEven;
      if (i < 3) {
        final writer = initiatorSends ? initiator : responder;
        final reader = initiatorSends ? responder : initiator;
        final ciphertext = await writer.writeMessage(payload);
        expect(_toHex(ciphertext), expected, reason: 'handshake message $i');
        expect(await reader.readMessage(ciphertext), payload);
        if (i == 2) {
          initiatorSession = await initiator.finish();
          responderSession = await responder.finish();
          expect(_toHex(initiatorSession.handshakeHash), vector['handshake_hash']);
          expect(responderSession.handshakeHash, initiatorSession.handshakeHash);
        }
      } else {
        final sender = initiatorSends ? initiatorSession! : responderSession!;
        final receiver = initiatorSends ? responderSession! : initiatorSession!;
        final ciphertext = await sender.send.encrypt(payload);
        expect(_toHex(ciphertext), expected, reason: 'transport message $i');
        expect(await receiver.receive.decrypt(ciphertext), payload);
      }
    }
  });

  test('both sides learn each other\'s static key', () async {
    final (a, b) = await _pair();
    await b.readMessage(await a.writeMessage(const []));
    await a.readMessage(await b.writeMessage(const []));
    await b.readMessage(await a.writeMessage(const []));
    final sa = await a.finish();
    final sb = await b.finish();
    expect(sa.remoteStaticKey, b.staticPublicKey);
    expect(sb.remoteStaticKey, a.staticPublicKey);
  });

  test('a different prologue makes the handshake fail', () async {
    final a = await NoiseXXHandshake.create(
      initiator: true,
      staticKey: await NoiseKeyPair.generate(),
      prologue: utf8.encode('duo/1'),
    );
    final b = await NoiseXXHandshake.create(
      initiator: false,
      staticKey: await NoiseKeyPair.generate(),
      prologue: utf8.encode('duo/2'),
    );
    await b.readMessage(await a.writeMessage(const []));
    final second = await b.writeMessage(const []);
    expect(() => a.readMessage(second), throwsA(isA<NoiseException>()));
  });

  test('a tampered handshake message is rejected', () async {
    final (a, b) = await _pair();
    await b.readMessage(await a.writeMessage(const []));
    final second = await b.writeMessage(utf8.encode('hello'));
    second[40] ^= 0x01;
    expect(() => a.readMessage(second), throwsA(isA<NoiseException>()));
  });

  test('a truncated handshake message is rejected', () async {
    final (a, b) = await _pair();
    final first = await a.writeMessage(const []);
    expect(() => b.readMessage(first.sublist(0, 10)), throwsA(isA<NoiseException>()));
  });

  test('a tampered or replayed transport message is rejected', () async {
    final (a, b) = await _pair();
    await b.readMessage(await a.writeMessage(const []));
    await a.readMessage(await b.writeMessage(const []));
    await b.readMessage(await a.writeMessage(const []));
    final sa = await a.finish();
    final sb = await b.finish();

    final ciphertext = await sa.send.encrypt(utf8.encode('secret'));
    final tampered = Uint8List.fromList(ciphertext)..[0] ^= 0x80;
    expect(() => sb.receive.decrypt(tampered), throwsA(isA<NoiseException>()));

    // The failed attempt did not advance the nonce, so the original still decrypts.
    expect(utf8.decode(await sb.receive.decrypt(ciphertext)), 'secret');
    // Replaying it uses the next nonce and fails.
    expect(() => sb.receive.decrypt(ciphertext), throwsA(isA<NoiseException>()));
  });

  test('writing out of turn is a programming error', () async {
    final (a, b) = await _pair();
    expect(() => b.writeMessage(const []), throwsStateError);
    expect(() => a.readMessage(Uint8List(32)), throwsStateError);
  });
}
