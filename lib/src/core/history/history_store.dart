import 'dart:convert';
import 'dart:io';

import '../protocol/messages.dart';
import 'chat_entry.dart';

/// Keeps each conversation in its own append-only JSON Lines file.
///
/// Every change appends the entry's full new state; on load the last line
/// for an ID wins. Appending is cheap and crash-safe: at worst the last
/// line is cut off, and damaged lines are skipped. When a file holds more
/// than twice as many lines as entries, it is rewritten (compacted).
class HistoryStore {
  HistoryStore(this._directory);

  final Directory _directory;

  /// One load per conversation: everybody who asks while it is loading gets
  /// the same copy, so no stale copy can replace a newer one.
  final Map<String, Future<_Conversation>> _conversations = {};

  /// Writes run one after another: an append must never interleave with a
  /// compaction that rewrites the same file.
  Future<void> _writes = Future.value();

  Future<T> _serialized<T>(Future<T> Function() action) {
    final result = _writes.then((_) => action());
    _writes = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  File _fileFor(String peerId) => File('${_directory.path}${Platform.pathSeparator}$peerId.jsonl');

  /// Entries of the conversation with [peerId], oldest first.
  Future<List<ChatEntry>> entries(String peerId) async => (await _load(peerId)).ordered;

  Future<_Conversation> _load(String peerId) {
    final loading = _conversations[peerId] ??= _read(peerId);
    // A failed read is not cached, so the next call tries again.
    loading.ignore();
    return loading.catchError((Object error, StackTrace stack) {
      if (identical(_conversations[peerId], loading)) {
        final removed = _conversations.remove(peerId);
        assert(identical(removed, loading));
      }
      return Future<_Conversation>.error(error, stack);
    });
  }

  Future<_Conversation> _read(String peerId) async {
    final conversation = _Conversation();
    final file = _fileFor(peerId);
    if (await file.exists()) {
      final content = await file.readAsString();
      // A crash can leave the last line cut off. The next append must start
      // on a new line, or it would be glued to the damaged one and lost.
      conversation.needsNewline = content.isNotEmpty && !content.endsWith('\n');
      final lines = const LineSplitter().convert(content);
      for (final line in lines) {
        if (line.trim().isEmpty) {
          continue;
        }
        ChatEntry? entry;
        try {
          entry = ChatEntry.fromJson(jsonDecode(line));
        } on FormatException {
          entry = null;
        }
        if (entry != null && entry.peerId == peerId) {
          conversation.put(_afterRestart(entry));
        }
        conversation.lines++;
      }
    }
    return conversation;
  }

  /// A conversation is read once, before anything is sent or received, so
  /// an entry still on its way was interrupted when the app last stopped
  /// (Android ends apps in the background). Outgoing ones go back to the
  /// queue; incoming ones are sent again by the other device.
  static ChatEntry _afterRestart(ChatEntry entry) {
    if (entry.status != EntryStatus.transferring && entry.status != EntryStatus.waiting) {
      return entry;
    }
    return entry.outgoing
        ? entry.copyWith(status: EntryStatus.queued)
        : entry.copyWith(status: EntryStatus.failed, failReason: FailReason.connection);
  }

  /// Stores a new entry or a new state of an existing one.
  Future<void> put(ChatEntry entry) => _serialized(() => _put(entry));

  Future<void> _put(ChatEntry entry) async {
    final conversation = await _load(entry.peerId);
    conversation.put(entry);
    await _directory.create(recursive: true);
    final file = _fileFor(entry.peerId);
    final prefix = conversation.needsNewline ? '\n' : '';
    await file.writeAsString('$prefix${jsonEncode(entry.toJson())}\n', mode: FileMode.append, flush: true);
    conversation.needsNewline = false;
    conversation.lines++;
    if (conversation.lines > 64 && conversation.lines > conversation.byId.length * 2) {
      await _compact(entry.peerId, conversation);
    }
  }

  /// Returns the entry with [id] in the conversation with [peerId].
  Future<ChatEntry?> find(String peerId, String id) async => (await _load(peerId)).byId[id];

  Future<void> _compact(String peerId, _Conversation conversation) async {
    final file = _fileFor(peerId);
    final temp = File('${file.path}.tmp');
    final buffer = StringBuffer();
    for (final entry in conversation.ordered) {
      buffer.writeln(jsonEncode(entry.toJson()));
    }
    await temp.writeAsString(buffer.toString(), flush: true);
    await temp.rename(file.path);
    conversation.lines = conversation.byId.length;
    conversation.needsNewline = false;
  }

  /// Deletes the whole conversation with [peerId]. Received files stay on disk.
  Future<void> clear(String peerId) => _serialized(() => _clear(peerId));

  Future<void> _clear(String peerId) async {
    // Whoever is still loading the old copy gets it; later calls start fresh.
    _conversations.remove(peerId)?.ignore();
    final file = _fileFor(peerId);
    if (await file.exists()) {
      await file.delete();
    }
  }

  /// Completes when all writes started so far are on disk.
  Future<void> flush() => _writes;

  /// Number of lines currently in [peerId]'s file. For tests.
  Future<int> lineCount(String peerId) async => (await _load(peerId)).lines;
}

class _Conversation {
  final Map<String, ChatEntry> byId = {};
  final List<String> order = [];
  int lines = 0;
  bool needsNewline = false;

  void put(ChatEntry entry) {
    if (!byId.containsKey(entry.id)) {
      order.add(entry.id);
    }
    byId[entry.id] = entry;
  }

  List<ChatEntry> get ordered => [for (final id in order) byId[id]!];
}
