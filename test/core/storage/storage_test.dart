// Decisions D-08 (trust store), D-09 (append-only history) and D-10 (safe
// file names for received files).
import 'dart:io';
import 'dart:typed_data';

import 'package:duo/src/core/history/chat_entry.dart';
import 'package:duo/src/core/history/history_store.dart';
import 'package:duo/src/core/protocol/messages.dart';
import 'package:duo/src/core/storage/json_file.dart';
import 'package:duo/src/core/storage/trust_store.dart';
import 'package:duo/src/core/transfer/file_names.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/test_nodes.dart';

ChatEntry _text(String id, {EntryStatus status = EntryStatus.queued, String peer = 'peer'}) => ChatEntry(
  id: id,
  peerId: peer,
  outgoing: true,
  kind: EntryKind.text,
  timestamp: DateTime.fromMillisecondsSinceEpoch(1000),
  status: status,
  text: 'text $id',
);

void main() {
  late Directory temp;

  setUp(() async => temp = await Directory.systemTemp.createTemp('duo_storage_'));
  tearDown(() => deleteTempDirectory(temp));

  group('TrustStore', () {
    TrustedDevice device(String id, List<int> key) => TrustedDevice(
      id: id,
      publicKey: Uint8List.fromList(key),
      name: 'Laptop',
      platform: 'windows',
      pairedAt: DateTime.fromMillisecondsSinceEpoch(5000),
    );

    test('persists devices and trusts only the exact key', () async {
      final file = File('${temp.path}/trusted.json');
      final store = TrustStore(file);
      await store.load();
      await store.put(device('aaaa', [1, 2, 3]));

      final reloaded = TrustStore(file);
      await reloaded.load();
      expect(reloaded['aaaa']!.name, 'Laptop');
      expect(reloaded.trusts('aaaa', [1, 2, 3]), isTrue);
      expect(reloaded.trusts('aaaa', [1, 2, 4]), isFalse);
      expect(reloaded.trusts('bbbb', [1, 2, 3]), isFalse);
    });

    test('remove forgets a device', () async {
      final store = TrustStore(File('${temp.path}/trusted.json'));
      await store.put(device('aaaa', [1]));
      await store.remove('aaaa');
      final reloaded = TrustStore(File('${temp.path}/trusted.json'));
      await reloaded.load();
      expect(reloaded.devices, isEmpty);
    });

    test('a damaged file loads as empty and damaged entries are skipped', () async {
      final file = File('${temp.path}/trusted.json');
      await file.writeAsString('{{{');
      final store = TrustStore(file);
      await store.load();
      expect(store.devices, isEmpty);

      await file.writeAsString(
        '{"devices":[{"id":"x"},{"id":"ok","publicKey":"AQI=","name":"n",'
        '"platform":"linux","pairedAt":1}]}',
      );
      await store.load();
      expect(store.devices.map((d) => d.id), ['ok']);
      expect(store['ok']!.form, '', reason: 'files from before D-20 have no form');
    });

    test('D-20: the device form is remembered', () async {
      final file = File('${temp.path}/trusted.json');
      final store = TrustStore(file);
      await store.put(device('aaaa', [1]).copyWith(form: 'tablet'));
      final reloaded = TrustStore(file);
      await reloaded.load();
      expect(reloaded['aaaa']!.form, 'tablet');
    });
    test('a file that cannot be read is an error, never an empty list', () async {
      // Loading it as empty would erase every pairing on the next save.
      await Directory('${temp.path}/trusted.json').create();
      final store = TrustStore(File('${temp.path}/trusted.json'));
      await expectLater(store.load(), throwsA(isA<FileSystemException>()));
    });

    test('reads running while the file is being replaced always see a whole file', () async {
      final file = File('${temp.path}/busy.json');
      await writeJsonAtomically(file, {'n': 0});
      var writing = true;
      final reads = () async {
        var count = 0;
        while (writing) {
          final json = await readJsonOrNull(file);
          expect(json, isA<Map<String, Object?>>(), reason: 'read $count');
          count++;
        }
        return count;
      }();
      for (var n = 1; n <= 150; n++) {
        await writeJsonAtomically(file, {'n': n, 'padding': 'x' * 4096});
      }
      writing = false;
      expect(await reads, greaterThan(0));
      expect(await readJsonOrNull(file), containsPair('n', 150));
    });
  });

  group('HistoryStore', () {
    test('an entry written while the conversation is being read is not lost', () async {
      // The chat view reads a conversation while a new message is stored.
      // Both used to load their own copy, and the reader's stale copy could
      // replace the writer's: the message vanished and a later compaction
      // could drop it from disk.
      final seed = HistoryStore(temp);
      for (var i = 0; i < 200; i++) {
        await seed.put(_text('old$i'));
      }
      for (var round = 0; round < 20; round++) {
        final store = HistoryStore(temp);
        final reading = store.entries('peer');
        await store.put(_text('new$round'));
        await reading;
        expect((await store.entries('peer')).map((e) => e.id), contains('new$round'), reason: 'round $round');
        final reloaded = HistoryStore(temp);
        expect((await reloaded.entries('peer')).map((e) => e.id), contains('new$round'));
      }
    });

    test('the last state of an entry wins and order is kept', () async {
      final store = HistoryStore(temp);
      await store.put(_text('1'));
      await store.put(_text('2'));
      await store.put(_text('1', status: EntryStatus.delivered));

      final reloaded = HistoryStore(temp);
      final entries = await reloaded.entries('peer');
      expect(entries.map((e) => e.id), ['1', '2']);
      expect(entries.first.status, EntryStatus.delivered);
    });

    test('damaged and cut-off lines are skipped', () async {
      final store = HistoryStore(temp);
      await store.put(_text('1'));
      final file = File('${temp.path}/peer.jsonl');
      await file.writeAsString('not json\n{"id":"half', mode: FileMode.append);
      final reloaded = HistoryStore(temp);
      expect((await reloaded.entries('peer')).map((e) => e.id), ['1']);
      // New lines are still appended after the damaged part.
      await reloaded.put(_text('2'));
      expect((await HistoryStore(temp).entries('peer')).map((e) => e.id), ['1', '2']);
    });

    test('the file is compacted when it holds mostly old states', () async {
      final store = HistoryStore(temp);
      for (var i = 0; i < 100; i++) {
        await store.put(_text('same', status: i.isEven ? EntryStatus.queued : EntryStatus.delivered));
      }
      expect(await store.lineCount('peer'), lessThan(100));
      final reloaded = HistoryStore(temp);
      final entries = await reloaded.entries('peer');
      expect(entries, hasLength(1));
      expect(entries.single.status, EntryStatus.delivered);
    });

    test('concurrent writes and compaction lose nothing', () async {
      const statuses = [EntryStatus.queued, EntryStatus.delivered, EntryStatus.failed];
      final store = HistoryStore(temp);
      await Future.wait([for (var i = 0; i < 200; i++) store.put(_text('${i % 20}', status: statuses[i % 3]))]);
      final entries = await HistoryStore(temp).entries('peer');
      expect(entries, hasLength(20));
      for (final entry in entries) {
        final last = 180 + int.parse(entry.id);
        expect(entry.status, statuses[last % 3], reason: entry.id);
      }
    });

    test('D-21: entries cut off by a stopped app are sent again, never stuck', () async {
      // Android ends apps in the background, in the middle of a transfer.
      final store = HistoryStore(temp);
      ChatEntry file(String id, {required bool outgoing, required EntryStatus status}) => ChatEntry(
        id: id,
        peerId: 'peer',
        outgoing: outgoing,
        kind: EntryKind.file,
        timestamp: DateTime(2026),
        status: status,
        fileName: 'a.bin',
      );
      await store.put(file('1', outgoing: true, status: EntryStatus.transferring));
      await store.put(file('2', outgoing: true, status: EntryStatus.waiting));
      await store.put(file('3', outgoing: false, status: EntryStatus.transferring));
      await store.put(file('4', outgoing: false, status: EntryStatus.waiting));
      await store.put(file('5', outgoing: true, status: EntryStatus.delivered));
      await store.flush();

      final reloaded = {for (final e in await HistoryStore(temp).entries('peer')) e.id: e};
      expect(reloaded['1']!.status, EntryStatus.queued, reason: 'sent again');
      expect(reloaded['2']!.status, EntryStatus.queued, reason: 'offered again');
      expect(reloaded['3']!.status, EntryStatus.failed, reason: 'the sender sends it again');
      expect(reloaded['3']!.failReason, FailReason.connection);
      expect(reloaded['4']!.status, EntryStatus.failed);
      expect(reloaded['5']!.status, EntryStatus.delivered);
    });

    test('entries of another peer in a file are ignored', () async {
      final store = HistoryStore(temp);
      await store.put(_text('1', peer: 'other'));
      await File('${temp.path}/other.jsonl').copy('${temp.path}/peer.jsonl');
      expect(await HistoryStore(temp).entries('peer'), isEmpty);
    });

    test('clear deletes the conversation', () async {
      final store = HistoryStore(temp);
      await store.put(_text('1'));
      await store.clear('peer');
      expect(await store.entries('peer'), isEmpty);
      expect(await HistoryStore(temp).entries('peer'), isEmpty);
    });

    test('ChatEntry survives JSON and rejects damaged input', () {
      final entry = ChatEntry(
        id: 'x',
        peerId: 'p',
        outgoing: false,
        kind: EntryKind.file,
        timestamp: DateTime.fromMillisecondsSinceEpoch(42),
        status: EntryStatus.failed,
        fileName: 'a.txt',
        fileSize: 3,
        path: '/tmp/a.txt',
        failReason: 'checksum',
      );
      expect(ChatEntry.fromJson(entry.toJson())!.toJson(), entry.toJson());
      expect(ChatEntry.fromJson({'id': 'x'}), isNull);
      expect(ChatEntry.fromJson({...entry.toJson(), 'status': 'exploded'}), isNull);
      expect(ChatEntry.fromJson('text'), isNull);
    });
  });

  group('file names', () {
    test('only the last path segment is kept', () {
      expect(sanitizeFileName('../../etc/passwd'), 'passwd');
      expect(sanitizeFileName(r'C:\Windows\System32\evil.dll'), 'evil.dll');
      expect(sanitizeFileName('/absolute/path/photo.jpg'), 'photo.jpg');
    });

    test('invalid characters and edge dots are removed', () {
      expect(sanitizeFileName('a<b>c:d"e|f?g*h.txt'), 'a_b_c_d_e_f_g_h.txt');
      expect(sanitizeFileName('bell\u0007.txt'), 'bell_.txt');
      expect(sanitizeFileName('..hidden.. '), 'hidden');
      expect(sanitizeFileName('   '), 'file');
      expect(sanitizeFileName('..'), 'file');
      expect(sanitizeFileName(''), 'file');
    });

    test('Windows device names are made harmless', () {
      expect(sanitizeFileName('CON'), '_CON');
      expect(sanitizeFileName('nul.txt'), '_nul.txt');
      expect(sanitizeFileName('com1.tar.gz'), '_com1.tar.gz');
      expect(sanitizeFileName('console.txt'), 'console.txt');
    });

    test('long names are shortened and keep their extension', () {
      final name = sanitizeFileName('${'a' * 400}.pdf');
      expect(name.length, 255);
      expect(name, endsWith('.pdf'));
    });

    test('Unicode names stay as they are', () {
      expect(sanitizeFileName('Çalışma Planı – şubat.docx'), 'Çalışma Planı – şubat.docx');
    });

    test('existing files are never overwritten', () async {
      final first = await createUniqueFile(temp, 'notes.txt');
      await first.writeAsString('keep me');
      final second = await createUniqueFile(temp, 'notes.txt');
      final third = await createUniqueFile(temp, 'notes.txt');
      expect(second.uri.pathSegments.last, 'notes (1).txt');
      expect(third.uri.pathSegments.last, 'notes (2).txt');
      expect(await first.readAsString(), 'keep me');
      final noExtension = await createUniqueFile(temp, 'README');
      expect(noExtension.uri.pathSegments.last, 'README');
      expect((await createUniqueFile(temp, 'README')).uri.pathSegments.last, 'README (1)');
    });

    test('simultaneous requests for one name get different files', () async {
      final files = await Future.wait([for (var i = 0; i < 10; i++) createUniqueFile(temp, 'same.bin')]);
      expect(files.map((f) => f.path).toSet(), hasLength(10));
    });

    test('a finished download replaces its empty placeholder', () async {
      final target = await createUniqueFile(temp, 'done.txt');
      final part = File('${temp.path}/.duo-x.part');
      await part.writeAsString('content');
      await part.rename(target.path);
      expect(await File(target.path).readAsString(), 'content');
    });
  });
}
