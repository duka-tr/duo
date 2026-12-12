import 'dart:typed_data';

import '../crypto/noise.dart';

/// Thrown when the peer sends something that breaks the protocol. The
/// connection is closed when this happens; nothing is retried.
class ProtocolException implements Exception {
  ProtocolException(this.message);

  final String message;

  @override
  String toString() => 'ProtocolException: $message';
}

/// Encodes one wire frame: a big-endian 16-bit length followed by the bytes.
///
/// Every byte on a Duo TCP connection is part of such a frame: first the three
/// handshake messages, then encrypted records.
Uint8List encodeFrame(List<int> body) {
  if (body.length > noiseMaxMessageLength) {
    throw ArgumentError.value(body.length, 'body', 'frame too long');
  }
  final out = Uint8List(2 + body.length);
  ByteData.sublistView(out).setUint16(0, body.length);
  out.setRange(2, out.length, body);
  return out;
}

/// Splits an incoming TCP byte stream into frames. TCP delivers arbitrary
/// slices, so a frame may arrive in pieces or several frames at once.
class FrameDecoder {
  final BytesBuilder _buffer = BytesBuilder(copy: false);
  Uint8List _pending = Uint8List(0);

  /// Adds received bytes and returns every frame that is now complete.
  List<Uint8List> add(List<int> data) {
    if (_pending.isNotEmpty) {
      _buffer.add(_pending);
    }
    _buffer.add(data);
    final bytes = _buffer.takeBytes();
    final frames = <Uint8List>[];
    var offset = 0;
    while (bytes.length - offset >= 2) {
      final length = (bytes[offset] << 8) | bytes[offset + 1];
      if (bytes.length - offset - 2 < length) {
        break;
      }
      frames.add(Uint8List.sublistView(bytes, offset + 2, offset + 2 + length));
      offset += 2 + length;
    }
    _pending = offset == bytes.length ? Uint8List(0) : Uint8List.fromList(bytes.sublist(offset));
    return frames;
  }

  /// Bytes received that do not yet form a complete frame.
  int get pendingLength => _pending.length;
}

/// Kinds of decrypted records. The first byte of every record's plaintext.
abstract final class RecordKind {
  /// The last (or only) part of a JSON control message.
  static const int control = 0x01;

  /// A part of a JSON control message; more parts follow.
  static const int controlPart = 0x81;

  /// A slice of file data: a 16-byte transfer ID, then the data.
  static const int fileChunk = 0x02;
}

/// Length of the transfer ID that prefixes every file chunk.
const int transferIdLength = 16;

/// Largest record plaintext, including the kind byte.
const int maxRecordLength = noiseMaxPlaintextLength;

/// Largest file data carried by one chunk record.
const int maxChunkDataLength = maxRecordLength - 1 - transferIdLength;

/// Largest control message after reassembly. Larger text has to be sent as a
/// file; this keeps a misbehaving peer from exhausting memory.
const int maxControlMessageLength = 1024 * 1024;

/// Splits a control message into record plaintexts.
List<Uint8List> encodeControlRecords(List<int> message) {
  if (message.length > maxControlMessageLength) {
    throw ArgumentError.value(message.length, 'message', 'control message too long');
  }
  const partLength = maxRecordLength - 1;
  final records = <Uint8List>[];
  var offset = 0;
  do {
    final end = offset + partLength < message.length ? offset + partLength : message.length;
    final last = end == message.length;
    final record = Uint8List(1 + end - offset)
      ..[0] = last ? RecordKind.control : RecordKind.controlPart
      ..setRange(1, 1 + end - offset, message, offset);
    records.add(record);
    offset = end;
  } while (offset < message.length);
  return records;
}

/// Builds the record plaintext for one slice of file data.
Uint8List encodeChunkRecord(List<int> transferId, List<int> data) {
  if (transferId.length != transferIdLength) {
    throw ArgumentError.value(transferId.length, 'transferId', 'must be $transferIdLength bytes');
  }
  if (data.length > maxChunkDataLength) {
    throw ArgumentError.value(data.length, 'data', 'chunk too long');
  }
  return Uint8List(1 + transferIdLength + data.length)
    ..[0] = RecordKind.fileChunk
    ..setRange(1, 1 + transferIdLength, transferId)
    ..setRange(1 + transferIdLength, 1 + transferIdLength + data.length, data);
}

/// A decoded record: either a complete control message or a file chunk.
sealed class Record {}

class ControlRecord extends Record {
  ControlRecord(this.message);

  final Uint8List message;
}

class ChunkRecord extends Record {
  ChunkRecord(this.transferId, this.data);

  final Uint8List transferId;
  final Uint8List data;
}

/// Reassembles record plaintexts into [Record]s.
class RecordDecoder {
  final BytesBuilder _control = BytesBuilder(copy: false);

  /// Returns a record when [plaintext] completes one, otherwise null.
  Record? add(Uint8List plaintext) {
    if (plaintext.isEmpty) {
      throw ProtocolException('empty record');
    }
    final kind = plaintext[0];
    switch (kind) {
      case RecordKind.control:
      case RecordKind.controlPart:
        if (_control.length + plaintext.length - 1 > maxControlMessageLength) {
          throw ProtocolException('control message too long');
        }
        _control.add(Uint8List.sublistView(plaintext, 1));
        if (kind == RecordKind.controlPart) {
          return null;
        }
        return ControlRecord(_control.takeBytes());
      case RecordKind.fileChunk:
        if (_control.isNotEmpty) {
          throw ProtocolException('file chunk inside a control message');
        }
        if (plaintext.length < 1 + transferIdLength) {
          throw ProtocolException('file chunk too short');
        }
        return ChunkRecord(
          Uint8List.sublistView(plaintext, 1, 1 + transferIdLength),
          Uint8List.sublistView(plaintext, 1 + transferIdLength),
        );
      default:
        throw ProtocolException('unknown record kind $kind');
    }
  }
}
