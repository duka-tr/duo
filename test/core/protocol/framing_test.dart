// Decisions D-04 (length-prefixed frames) and D-05 (records: control
// messages split into parts, file chunks tagged with a transfer ID).
import 'dart:typed_data';

import 'package:duo/src/core/protocol/framing.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('FrameDecoder', () {
    test('reassembles frames split across reads', () {
      final decoder = FrameDecoder();
      final wire = [
        ...encodeFrame([1, 2, 3]),
        ...encodeFrame([4, 5]),
      ];
      final frames = <Uint8List>[];
      for (final byte in wire) {
        frames.addAll(decoder.add([byte]));
      }
      expect(frames, [
        [1, 2, 3],
        [4, 5],
      ]);
      expect(decoder.pendingLength, 0);
    });

    test('returns several frames from one read and keeps the remainder', () {
      final decoder = FrameDecoder();
      final wire = [
        ...encodeFrame([9]),
        ...encodeFrame([]),
        ...encodeFrame([7, 7, 7]),
      ];
      final frames = decoder.add(wire.sublist(0, wire.length - 1));
      expect(frames, [
        [9],
        <int>[],
      ]);
      expect(decoder.pendingLength, 4);
      expect(decoder.add(wire.sublist(wire.length - 1)), [
        [7, 7, 7],
      ]);
    });

    test('a frame body longer than a Noise message is refused', () {
      expect(() => encodeFrame(Uint8List(65536)), throwsArgumentError);
      expect(encodeFrame(Uint8List(65535)).length, 65537);
    });
  });

  group('records', () {
    test('a small control message is one final record', () {
      final records = encodeControlRecords([1, 2, 3]);
      expect(records, hasLength(1));
      expect(records.single.first, RecordKind.control);
    });

    test('a large control message is split and reassembled', () {
      final message = Uint8List.fromList(List.generate(200000, (i) => i % 251));
      final records = encodeControlRecords(message);
      expect(records.length, greaterThan(1));
      expect(records.every((r) => r.length <= maxRecordLength), isTrue);
      expect(records.last.first, RecordKind.control);
      expect(records.take(records.length - 1).every((r) => r.first == RecordKind.controlPart), isTrue);

      final decoder = RecordDecoder();
      Record? result;
      for (final record in records) {
        result = decoder.add(record);
        if (record != records.last) {
          expect(result, isNull);
        }
      }
      expect((result! as ControlRecord).message, message);
    });

    test('control messages above the limit are refused on both sides', () {
      expect(() => encodeControlRecords(Uint8List(maxControlMessageLength + 1)), throwsArgumentError);

      final decoder = RecordDecoder();
      final part = Uint8List(maxRecordLength)..[0] = RecordKind.controlPart;
      expect(() {
        for (var i = 0; i < maxControlMessageLength ~/ (maxRecordLength - 1) + 2; i++) {
          decoder.add(part);
        }
      }, throwsA(isA<ProtocolException>()));
    });

    test('file chunks carry their transfer ID', () {
      final id = Uint8List.fromList(List.generate(16, (i) => i));
      final record = encodeChunkRecord(id, [42, 43]);
      final decoded = RecordDecoder().add(record)! as ChunkRecord;
      expect(decoded.transferId, id);
      expect(decoded.data, [42, 43]);
    });

    test('the largest chunk fits into one Noise message', () {
      final record = encodeChunkRecord(Uint8List(16), Uint8List(maxChunkDataLength));
      expect(record.length, maxRecordLength);
      expect(() => encodeChunkRecord(Uint8List(16), Uint8List(maxChunkDataLength + 1)), throwsArgumentError);
      expect(() => encodeChunkRecord(Uint8List(15), const []), throwsArgumentError);
    });

    test('malformed records are protocol errors', () {
      expect(() => RecordDecoder().add(Uint8List(0)), throwsA(isA<ProtocolException>()));
      expect(() => RecordDecoder().add(Uint8List.fromList([0x7F])), throwsA(isA<ProtocolException>()));
      expect(
        () => RecordDecoder().add(Uint8List.fromList([RecordKind.fileChunk, 1, 2])),
        throwsA(isA<ProtocolException>()),
      );
    });

    test('a file chunk cannot interrupt a control message', () {
      final decoder = RecordDecoder()..add(Uint8List.fromList([RecordKind.controlPart, 1]));
      expect(() => decoder.add(encodeChunkRecord(Uint8List(16), const [1])), throwsA(isA<ProtocolException>()));
    });
  });
}
