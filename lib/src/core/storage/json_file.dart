import 'dart:async';
import 'dart:convert';
import 'dart:io';

final Map<String, Future<void>> _pendingWrites = {};

/// Writes [value] as JSON atomically: to a temporary file first, then renamed
/// over [file], so a crash never leaves a half-written file behind.
///
/// Writes to the same path run one after another; two at once would share
/// the temporary file and fail on Windows.
Future<void> writeJsonAtomically(File file, Object? value) {
  final key = file.absolute.path;
  final previous = _pendingWrites[key] ?? Future<void>.value();
  final write = previous.then((_) async {
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(const JsonEncoder.withIndent('  ').convert(value), flush: true);
    await _whileBusy(() => temp.rename(file.path));
  });
  final settled = write.then<void>((_) {}, onError: (Object _) {});
  _pendingWrites[key] = settled;
  unawaited(
    settled.then((_) {
      if (identical(_pendingWrites[key], settled)) {
        final removed = _pendingWrites.remove(key);
        assert(identical(removed, settled));
      }
    }),
  );
  return write;
}

/// Completes when every pending [writeJsonAtomically] to [file] is done.
Future<void> flushJsonWrites(File file) => _pendingWrites[file.absolute.path] ?? Future<void>.value();

/// Reads a JSON file. Returns null when it does not exist or is not valid
/// JSON, so callers can fall back to defaults.
///
/// Any other error is thrown: treating an unreadable file as empty would
/// overwrite it with defaults on the next save.
Future<Object?> readJsonOrNull(File file) async {
  final String text;
  try {
    text = await _whileBusy(file.readAsString);
  } on PathNotFoundException {
    return null;
  }
  try {
    return jsonDecode(text);
  } on FormatException {
    return null;
  }
}

/// Windows refuses to open or replace a file for a moment while another
/// process (or this one) has it open: an antivirus scan, the search indexer,
/// or a read racing a rename. Such errors pass within milliseconds.
Future<T> _whileBusy<T>(Future<T> Function() action) async {
  // A virus scan of a file just written can take a few seconds on a busy
  // machine.
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  for (var attempt = 1; ; attempt++) {
    try {
      return await action();
    } on FileSystemException catch (e) {
      if (!_isBusy(e) || DateTime.now().isAfter(deadline)) {
        rethrow;
      }
      await Future<void>.delayed(Duration(milliseconds: attempt < 10 ? 10 * attempt : 100));
    }
  }
}

/// ERROR_ACCESS_DENIED (5, also returned while a rename is pending),
/// ERROR_SHARING_VIOLATION (32) and ERROR_LOCK_VIOLATION (33).
bool _isBusy(FileSystemException e) => Platform.isWindows && const {5, 32, 33}.contains(e.osError?.errorCode);
