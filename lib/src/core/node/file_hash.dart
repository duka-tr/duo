import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// SHA-256 of a whole file, computed on another isolate.
///
/// Hashing gigabytes takes a while, on a phone tens of seconds. Off the main
/// isolate the connection keeps flowing meanwhile, and a transfer that is
/// continued (decision D-22) does not need the hash of what came before: the
/// file is hashed once, when it is complete.
Future<Uint8List> sha256OfFile(String path) => Isolate.run(() async {
  final sink = Sha256().newHashSink();
  await for (final chunk in File(path).openRead()) {
    sink.add(chunk);
  }
  sink.close();
  return Uint8List.fromList((await sink.hash()).bytes);
});

/// Remembers the hashes of files being sent, so a transfer that is continued
/// after a break does not hash its file again. An entry is used only while
/// the file's size and modification time are unchanged.
class FileHashCache {
  final Map<String, (int, DateTime, Future<Uint8List>)> _hashes = {};

  Future<Uint8List> of(File file) async {
    final stat = await file.stat();
    final known = _hashes[file.path];
    if (known != null && known.$1 == stat.size && known.$2 == stat.modified) {
      return known.$3;
    }
    final hash = sha256OfFile(file.path);
    _hashes[file.path] = (stat.size, stat.modified, hash);
    // A failed hash is not kept; the next attempt tries again.
    hash.ignore();
    unawaited(hash.then((_) {}, onError: (Object _) => _hashes.remove(file.path)));
    return hash;
  }

  void forget(File file) => _hashes.remove(file.path);
}
