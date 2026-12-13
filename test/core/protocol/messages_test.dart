// Decision D-06: control messages are JSON with a type field; everything a
// peer sends is validated, and unknown types are ignored.
import 'dart:convert';
import 'dart:typed_data';

import 'package:duo/src/core/protocol/framing.dart';
import 'package:duo/src/core/protocol/messages.dart';
import 'package:flutter_test/flutter_test.dart';

ControlMessage _roundTrip(ControlMessage message) => ControlMessage.decode(message.encode());

ControlMessage _decodeJson(Map<String, Object?> json) => ControlMessage.decode(utf8.encode(jsonEncode(json)));

const _id = '0123456789abcdef0123456789abcdef';

void main() {
  test('every message type survives encoding', () {
    final bytes32 = Uint8List.fromList(List.generate(32, (i) => i));
    final messages = <ControlMessage>[
      const AuthMessage(trusted: true),
      PairCommitMessage(bytes32),
      PairNonceMessage(bytes32),
      PairRevealMessage(bytes32),
      const PairConfirmMessage(accepted: false),
      const PairConfirmMessage(accepted: false, timedOut: true),
      const TextMessage(id: _id, sentAt: 1700000000000, text: 'Merhaba 👋'),
      const FileOfferMessage(id: _id, sentAt: 1, name: 'rapor.pdf', size: 1234),
      FileEndMessage(id: _id, sha256: bytes32),
      const FileCancelMessage(id: _id),
      const AckMessage(id: _id),
      const FailMessage(id: _id, reason: FailReason.checksum),
      const PingMessage(),
      const PongMessage(),
    ];
    for (final message in messages) {
      final decoded = _roundTrip(message);
      expect(decoded.runtimeType, message.runtimeType);
      expect(decoded.toJson(), message.toJson());
    }
  });

  test('unknown types decode to UnknownMessage instead of failing', () {
    final decoded = _decodeJson({'t': 'reaction', 'id': _id, 'emoji': '👍'});
    expect(decoded, isA<UnknownMessage>());
    expect(decoded.type, 'reaction');
  });

  test('malformed messages are protocol errors', () {
    final bad = <String>[
      'not json',
      '[1,2]',
      '{"no-type":1}',
      '{"t":"text","id":"$_id","ts":1}',
      '{"t":"text","id":"XYZ","ts":1,"text":"a"}',
      '{"t":"text","id":"$_id","ts":"1","text":"a"}',
      '{"t":"file","id":"$_id","ts":1,"name":"a","size":-1}',
      '{"t":"file-end","id":"$_id","sha256":"AAAA"}',
      '{"t":"file-end","id":"$_id","sha256":"%%%"}',
      '{"t":"auth","trusted":"yes"}',
      '{"t":"file-accept","id":"$_id","from":-5}',
      '{"t":"file-accept","id":"$_id","from":"5"}',
    ];
    for (final input in bad) {
      expect(() => ControlMessage.decode(utf8.encode(input)), throwsA(isA<ProtocolException>()), reason: input);
    }
    expect(() => ControlMessage.decode([0xC3, 0x28]), throwsA(isA<ProtocolException>()));
  });

  test('text above the limit is refused', () {
    final text = 'a' * (maxTextBytes + 1);
    expect(() => _decodeJson({'t': 'text', 'id': _id, 'ts': 1, 'text': text}), throwsA(isA<ProtocolException>()));
    expect(_decodeJson({'t': 'text', 'id': _id, 'ts': 1, 'text': 'a' * maxTextBytes}), isA<TextMessage>());
  });

  test('the largest text message fits into a control message', () {
    final message = TextMessage(id: _id, sentAt: 1, text: '"' * maxTextBytes);
    // Quotes are escaped in JSON, doubling their size: still within limits.
    expect(message.encode().length, lessThanOrEqualTo(maxControlMessageLength));
  });

  test('D-21: file-accept round-trips', () {
    final decoded = ControlMessage.decode(const FileAcceptMessage(id: 'abcdefabcdefabcdefabcdefabcdefab').encode());
    expect(decoded, isA<FileAcceptMessage>().having((m) => m.id, 'id', 'abcdefabcdefabcdefabcdefabcdefab'));
  });

  test('D-22: a resumable offer and an accept with an offset round-trip; older peers omit both', () {
    const offer = FileOfferMessage(id: _id, sentAt: 1, name: 'a', size: 10, resumable: true);
    expect(
      ControlMessage.decode(offer.encode()),
      isA<FileOfferMessage>().having((m) => m.resumable, 'resumable', isTrue).having((m) => m.size, 'size', 10),
    );
    expect(
      ControlMessage.decode(const FileAcceptMessage(id: _id, from: 7).encode()),
      isA<FileAcceptMessage>().having((m) => m.from, 'from', 7),
    );
    // What a 1.0.0 device sends: no "resume", no "from".
    final old = ControlMessage.decode(utf8.encode('{"t":"file","id":"$_id","ts":1,"name":"a","size":10}'));
    expect(old, isA<FileOfferMessage>().having((m) => m.resumable, 'resumable', isFalse));
    final oldAccept = ControlMessage.decode(utf8.encode('{"t":"file-accept","id":"$_id"}'));
    expect(oldAccept, isA<FileAcceptMessage>().having((m) => m.from, 'from', 0));
    // And what goes to it: the plain forms, unless resuming was offered.
    expect(const FileAcceptMessage(id: _id).toJson().containsKey('from'), isFalse);
    expect(const FileOfferMessage(id: _id, sentAt: 1, name: 'a', size: 10).toJson().containsKey('resume'), isFalse);
  });

  test('D-23: a name message round-trips and is clipped like the hello name', () {
    expect(
      ControlMessage.decode(const NameMessage('Ofis PC').encode()),
      isA<NameMessage>().having((m) => m.name, 'name', 'Ofis PC'),
    );
    final long = ControlMessage.decode(NameMessage('x' * 500).encode()) as NameMessage;
    expect(long.name.length, maxDeviceNameLength);
    expect(() => ControlMessage.decode(utf8.encode('{"t":"name"}')), throwsA(isA<ProtocolException>()));
  });

  group('Hello', () {
    test('round-trips and clips long names', () {
      final hello = Hello(name: 'x' * 500, platform: 'android', appVersion: '1.0.0');
      final decoded = Hello.decode(hello.encode());
      expect(decoded.name.length, maxDeviceNameLength);
      expect(decoded.platform, 'android');
      expect(decoded.protocol, protocolVersion);
    });

    test('rejects missing fields', () {
      expect(() => Hello.decode(utf8.encode('{"name":"a"}')), throwsA(isA<ProtocolException>()));
    });

    test('D-20: carries the device form; a missing or unknown form is empty', () {
      final hello = Hello(name: 'Pad', platform: 'android', form: 'tablet', appVersion: '1.0.0');
      expect(Hello.decode(hello.encode()).form, 'tablet');
      expect(Hello.decode(utf8.encode('{"name":"a","platform":"ios","app":"1","proto":1}')).form, '');
      expect(Hello.decode(utf8.encode('{"name":"a","platform":"ios","form":"toaster","app":"1","proto":1}')).form, '');
    });
  });

  test('the prologue names the protocol version', () {
    expect(utf8.decode(protocolPrologue), 'duo/$protocolVersion');
  });
}
