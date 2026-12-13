// End-to-end smoke tests: two real nodes on loopback, real sockets, real
// files. Each test names the decision it guards (docs/DECISIONS.md).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:duo/src/core/history/chat_entry.dart';
import 'package:duo/src/core/node/duo_node.dart';
import 'package:duo/src/core/node/peer.dart';
import 'package:duo/src/core/protocol/messages.dart';
import 'package:duo/src/core/storage/json_file.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/test_nodes.dart';

Future<ChatEntry> _entry(TestNode node, String peerId, String id) async =>
    (await node.node.entries(peerId)).singleWhere((e) => e.id == id);

Future<File> _randomFile(Directory directory, String name, int size) async {
  final random = Random(42);
  final file = File('${directory.path}/$name');
  await file.parent.create(recursive: true);
  await file.writeAsBytes(Uint8List.fromList(List.generate(size, (_) => random.nextInt(256))));
  return file;
}

/// A large file made fast: one random megabyte, repeated. The hash still
/// catches a byte in the wrong place, because the blocks differ by position.
Future<File> _largeFile(Directory directory, String name, int megabytes) async {
  final random = Random(7);
  final block = Uint8List.fromList(List.generate(1024 * 1024, (_) => random.nextInt(256)));
  final file = File('${directory.path}/$name');
  await file.parent.create(recursive: true);
  final sink = file.openWrite();
  for (var i = 0; i < megabytes; i++) {
    block[0] = i & 0xff;
    block[1] = i >> 8;
    sink.add(block);
  }
  await sink.close();
  return file;
}

/// The next file that waits for the person on [b] to accept it (D-21).
Future<ChatEntry> offered(TestNode b) =>
    b.node.received.firstWhere((e) => e.status == EntryStatus.waiting).timeout(const Duration(seconds: 10));

void main() {
  group('pairing (D-07)', () {
    test('both people confirm the same code and the devices become paired', () async {
      final (a, b) = await startPair();
      final aUpdates = <PairingStatus>[];
      final subscription = a.node.pairingUpdates.listen((r) => aUpdates.add(r.status));
      addTearDown(subscription.cancel);

      await pairNodes(a, b);

      expect(a.node.peer(b.node.id)!.paired, isTrue);
      expect(b.node.peer(a.node.id)!.paired, isTrue);
      expect(a.node.peer(b.node.id)!.name, 'Beta');
      await waitFor(a.node, () => aUpdates.contains(PairingStatus.succeeded));
      // The pairing is stored on disk.
      final trusted = File('${a.root.path}/data/trusted.json');
      await flushJsonWrites(trusted);
      expect(jsonEncode(await readJsonOrNull(trusted)), contains(b.node.id));
    });

    test('declining on one device pairs neither', () async {
      final (a, b) = await startPair();
      final aRequest = a.node.pairingUpdates.first;
      final bRequest = b.node.pairingUpdates.first;
      final aFinal = a.node.pairingUpdates.firstWhere((r) => r.isFinished);
      await a.node.pair(b.node.id);
      (await aRequest).accept();
      (await bRequest).reject();
      expect((await aFinal.timeout(const Duration(seconds: 5))).status, PairingStatus.failed);
      await waitFor(a.node, () => a.node.peer(b.node.id)!.link == PeerLink.offline);
      expect(a.node.peer(b.node.id)!.paired, isFalse);
      expect(b.node.peer(a.node.id)!.paired, isFalse);
    });

    test('an unanswered pairing times out', () async {
      final (a, b) = await startPair();
      final aFinal = a.node.pairingUpdates.firstWhere((r) => r.isFinished);
      await a.node.pair(b.node.id);
      final result = await aFinal.timeout(const Duration(seconds: 10));
      expect(result.status, PairingStatus.timedOut);
      expect(a.node.peer(b.node.id)!.paired, isFalse);
    });

    test('messages cannot be sent to an unpaired device', () async {
      final (a, b) = await startPair();
      expect(() => a.node.sendText(b.node.id, 'hi'), throwsStateError);
    });
  });

  group('messages (D-11)', () {
    test('a text message is delivered and acknowledged', () async {
      final (a, b) = await startPair();
      await pairNodes(a, b);
      final arrived = b.node.received.first;

      final sent = await a.node.sendText(b.node.id, 'Merhaba, dünya! 👋');
      final received = await arrived.timeout(const Duration(seconds: 5));

      expect(received.text, 'Merhaba, dünya! 👋');
      expect(received.id, sent.id);
      expect(received.outgoing, isFalse);
      await waitFor(a.node, () async => (await _entry(a, b.node.id, sent.id)).status == EntryStatus.delivered);
      // Both directions work.
      final back = a.node.received.first;
      await b.node.sendText(a.node.id, 'Selam');
      expect((await back.timeout(const Duration(seconds: 5))).text, 'Selam');
    });

    test('text over the size limit is refused before it is queued', () async {
      final (a, b) = await startPair();
      await pairNodes(a, b);
      final tooLong = 'x' * (maxTextBytes + 1);
      expect(DuoNode.fitsInMessage(tooLong), isFalse);
      expect(() => a.node.sendText(b.node.id, tooLong), throwsArgumentError);
      expect(await a.node.entries(b.node.id), isEmpty);
    });

    test('messages written while the peer is away are sent when it returns, without pairing again', () async {
      final (a, b) = await startPair();
      await pairNodes(a, b);
      final bRoot = b.root;
      final bId = b.node.id;
      await b.shutdown();
      await waitFor(a.node, () => a.node.peer(bId)!.link == PeerLink.offline);

      final queued = await a.node.sendText(bId, 'while you were away');
      expect((await _entry(a, bId, queued.id)).status, EntryStatus.queued);

      final pairings = <PairingRequest>[];
      final b2 = await TestNode.create('Beta', root: bRoot);
      addTearDown(b2.destroy);
      final subscription = b2.node.pairingUpdates.listen(pairings.add);
      addTearDown(subscription.cancel);
      final arrived = b2.node.received.first;
      await b2.node.start();
      expect(b2.node.id, bId, reason: 'the identity survives a restart');
      b2.announceTo(a);
      a.announceTo(b2);

      expect((await arrived.timeout(const Duration(seconds: 10))).text, 'while you were away');
      await waitFor(a.node, () async => (await _entry(a, bId, queued.id)).status == EntryStatus.delivered);
      expect(pairings, isEmpty, reason: 'paired devices reconnect silently');
      expect(await b2.node.entries(a.node.id), hasLength(1), reason: 'history survives a restart');
    });

    test('when both devices connect at once they agree on one connection (D-12)', () async {
      final (a, b) = await startPair();
      await pairNodes(a, b);
      final aRoot = a.root;
      final bRoot = b.root;
      await a.shutdown();
      await b.shutdown();

      final a2 = await TestNode.create('Alpha', root: aRoot);
      final b2 = await TestNode.create('Beta', root: bRoot);
      addTearDown(a2.destroy);
      addTearDown(b2.destroy);
      await a2.node.start();
      await b2.node.start();
      // Announce at the same moment, so both try to connect.
      a2.announceTo(b2);
      b2.announceTo(a2);
      await waitFor(a2.node, () => a2.node.peer(b2.node.id)!.isOnline);
      await waitFor(b2.node, () => b2.node.peer(a2.node.id)!.isOnline);
      // Stays stable and usable.
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(a2.node.peer(b2.node.id)!.isOnline, isTrue);
      final arrived = b2.node.received.first;
      await a2.node.sendText(b2.node.id, 'still here');
      expect((await arrived.timeout(const Duration(seconds: 5))).text, 'still here');
    });
  });

  group('files (D-13)', () {
    test('a file arrives complete, verified, under its own name', () async {
      final (a, b) = await startPair();
      await pairNodes(a, b);
      final source = await _randomFile(a.root, 'rapor şubat.bin', 3 * 1024 * 1024 + 17);
      final arrived = b.node.received.first;
      var sawProgress = false;

      final sent = await a.node.sendFile(b.node.id, source);
      final progressWatch = a.node.changes.listen((_) {
        if (a.node.progressOf(sent.id) != null) {
          sawProgress = true;
        }
      });
      addTearDown(progressWatch.cancel);
      final received = await arrived.timeout(const Duration(seconds: 30));

      expect(received.kind, EntryKind.file);
      expect(received.fileName, 'rapor şubat.bin');
      expect(received.fileSize, await source.length());
      expect(await File(received.path!).readAsBytes(), await source.readAsBytes());
      await waitFor(a.node, () async => (await _entry(a, b.node.id, sent.id)).status == EntryStatus.delivered);
      expect(sawProgress, isTrue);
      // No temporary files are left behind.
      final leftovers = b.downloads.listSync().where((f) => f.path.endsWith('.part'));
      expect(leftovers, isEmpty);
    });

    test('a second file with the same name does not overwrite the first', () async {
      final (a, b) = await startPair();
      await pairNodes(a, b);
      final source = await _randomFile(a.root, 'same.txt', 10);
      final first = b.node.received.first;
      await a.node.sendFile(b.node.id, source);
      final one = await first.timeout(const Duration(seconds: 10));
      final second = b.node.received.first;
      await a.node.sendFile(b.node.id, source);
      final two = await second.timeout(const Duration(seconds: 10));
      expect(one.fileName, 'same.txt');
      expect(two.fileName, 'same (1).txt');
      expect(File(one.path!).existsSync() && File(two.path!).existsSync(), isTrue);
    });

    test('an empty file is transferred', () async {
      final (a, b) = await startPair();
      await pairNodes(a, b);
      final source = await _randomFile(a.root, 'empty.txt', 0);
      final arrived = b.node.received.first;
      await a.node.sendFile(b.node.id, source);
      final received = await arrived.timeout(const Duration(seconds: 10));
      expect(await File(received.path!).length(), 0);
    });

    test('canceling a running transfer stops it on both sides and leaves no partial file', () async {
      final (a, b) = await startPair();
      await pairNodes(a, b);
      final source = await _randomFile(a.root, 'big.bin', 64 * 1024 * 1024);
      final sent = await a.node.sendFile(b.node.id, source);
      await waitFor(a.node, () => (a.node.progressOf(sent.id)?.bytesDone ?? 0) > 0);

      await a.node.cancelTransfer(b.node.id, sent.id);

      await waitFor(a.node, () async => (await _entry(a, b.node.id, sent.id)).status == EntryStatus.canceled);
      await waitFor(b.node, () async => (await _entry(b, a.node.id, sent.id)).status == EntryStatus.canceled);
      expect(b.downloads.listSync(), isEmpty);
      // The connection is still usable.
      final arrived = b.node.received.first;
      await a.node.sendText(b.node.id, 'after cancel');
      expect((await arrived.timeout(const Duration(seconds: 5))).text, 'after cancel');
    });

    test('the receiver can cancel too', () async {
      final (a, b) = await startPair();
      await pairNodes(a, b);
      final source = await _randomFile(a.root, 'big.bin', 64 * 1024 * 1024);
      final sent = await a.node.sendFile(b.node.id, source);
      await waitFor(b.node, () => (b.node.progressOf(sent.id)?.bytesDone ?? 0) > 0);

      await b.node.cancelTransfer(a.node.id, sent.id);

      await waitFor(a.node, () async => (await _entry(a, b.node.id, sent.id)).status == EntryStatus.canceled);
      expect((await _entry(b, a.node.id, sent.id)).status, EntryStatus.canceled);
    });

    test('a queued file is sent once the peer is back', () async {
      final (a, b) = await startPair();
      await pairNodes(a, b);
      final bRoot = b.root;
      final bId = b.node.id;
      await b.shutdown();
      await waitFor(a.node, () => a.node.peer(bId)!.link == PeerLink.offline);
      final source = await _randomFile(a.root, 'later.bin', 100000);
      final sent = await a.node.sendFile(bId, source);
      expect((await _entry(a, bId, sent.id)).status, EntryStatus.queued);

      final b2 = await TestNode.create('Beta', root: bRoot);
      addTearDown(b2.destroy);
      final arrived = b2.node.received.first;
      await b2.node.start();
      b2.announceTo(a);
      a.announceTo(b2);
      final received = await arrived.timeout(const Duration(seconds: 15));
      expect(await File(received.path!).readAsBytes(), await source.readAsBytes());
    });
  });

  group('asking before receiving (D-21)', () {
    test('nothing is downloaded until the person accepts; then the file arrives whole', () async {
      final (a, b) = await startPair();
      await pairNodes(a, b);
      b.acceptFiles = false;
      final source = await _randomFile(a.root, 'soru.bin', 300000);
      final waiting = offered(b);
      final sent = await a.node.sendFile(b.node.id, source);
      final asked = await waiting;
      expect(asked.fileName, 'soru.bin');
      await waitFor(a.node, () async => (await _entry(a, b.node.id, sent.id)).status == EntryStatus.waiting);
      expect(a.node.progressOf(sent.id), isNull, reason: 'no progress bar while the receiver decides');
      expect(b.downloads.existsSync() ? b.downloads.listSync() : const [], isEmpty, reason: 'no data before accepting');
      // Text still flows while a file waits.
      final text = b.node.received.first;
      await a.node.sendText(b.node.id, 'still talking');
      expect((await text.timeout(const Duration(seconds: 5))).text, 'still talking');

      await b.node.acceptFile(a.node.id, sent.id);
      await waitFor(b.node, () async => (await _entry(b, a.node.id, sent.id)).status == EntryStatus.received);
      final received = await _entry(b, a.node.id, sent.id);
      expect(await File(received.path!).readAsBytes(), await source.readAsBytes());
      await waitFor(a.node, () async => (await _entry(a, b.node.id, sent.id)).status == EntryStatus.delivered);
    });

    test('a declined file is never sent and shows as declined on both sides', () async {
      final (a, b) = await startPair();
      await pairNodes(a, b);
      b.acceptFiles = false;
      final waiting = offered(b);
      final sent = await a.node.sendFile(b.node.id, await _randomFile(a.root, 'no.bin', 1000));
      await waiting;
      await b.node.declineFile(a.node.id, sent.id);
      await waitFor(a.node, () async => (await _entry(a, b.node.id, sent.id)).status == EntryStatus.failed);
      expect((await _entry(a, b.node.id, sent.id)).failReason, FailReason.declined);
      expect((await _entry(b, a.node.id, sent.id)).failReason, FailReason.declined);
      expect(b.downloads.existsSync() ? b.downloads.listSync() : const [], isEmpty);

      // The next file is offered as usual: one decline does not block the queue.
      final next = offered(b);
      await a.node.sendFile(b.node.id, await _randomFile(a.root, 'next.bin', 10));
      expect((await next).fileName, 'next.bin');
    });

    test('the sender can cancel while the file waits', () async {
      final (a, b) = await startPair();
      await pairNodes(a, b);
      b.acceptFiles = false;
      final waiting = offered(b);
      final sent = await a.node.sendFile(b.node.id, await _randomFile(a.root, 'x.bin', 1000));
      await waiting;
      await a.node.cancelTransfer(b.node.id, sent.id);
      await waitFor(a.node, () async => (await _entry(a, b.node.id, sent.id)).status == EntryStatus.canceled);
      await waitFor(b.node, () async => (await _entry(b, a.node.id, sent.id)).status == EntryStatus.canceled);
    });

    test('a file that waited when the connection broke is asked about again', () async {
      final (a, b) = await startPair();
      await pairNodes(a, b);
      b.acceptFiles = false;
      final first = offered(b);
      final sent = await a.node.sendFile(b.node.id, await _randomFile(a.root, 'again.bin', 1000));
      await first;
      final aRoot = a.root;
      final aId = a.node.id;
      await a.shutdown();
      await waitFor(b.node, () async => (await _entry(b, aId, sent.id)).status == EntryStatus.failed);

      final a2 = await TestNode.create('Alpha', root: aRoot);
      addTearDown(a2.destroy);
      final second = offered(b);
      await a2.node.start();
      a2.announceTo(b);
      b.announceTo(a2);
      expect((await second).id, sent.id, reason: 'same entry, asked again');
      await b.node.acceptFile(aId, sent.id);
      await waitFor(b.node, () async => (await _entry(b, aId, sent.id)).status == EntryStatus.received);
    });

    test('by default files arrive without a question', () async {
      final (a, b) = await startPair();
      await pairNodes(a, b);
      final statuses = <EntryStatus>[];
      final watch = b.node.received.listen((e) => statuses.add(e.status));
      addTearDown(watch.cancel);
      final arrived = b.node.received.first;
      await a.node.sendFile(b.node.id, await _randomFile(a.root, 'auto.bin', 1000));
      await arrived.timeout(const Duration(seconds: 10));
      expect(statuses, [EntryStatus.received]);
    });
  });

  group('continuing interrupted transfers (D-22)', () {
    test('a transfer cut off midway continues where it stopped, is not asked about again, and arrives whole', () async {
      final (a, b) = await startPair();
      await pairNodes(a, b);
      b.acceptFiles = false;
      final asked = offered(b);
      final source = await _largeFile(a.root, 'film.bin', 256);
      final sent = await a.node.sendFile(b.node.id, source);
      await asked;
      await b.node.acceptFile(a.node.id, sent.id);
      await waitFor(b.node, () => (b.node.progressOf(sent.id)?.bytesDone ?? 0) > 32 * 1024 * 1024);

      // The receiver goes away in the middle, as when a phone drops off the
      // network; its partial file stays.
      final bRoot = b.root;
      final bId = b.node.id;
      await b.shutdown();
      final kept = b.downloads.listSync().whereType<File>().singleWhere((f) => f.path.endsWith('.part'));
      final keptBytes = await kept.length();
      expect(keptBytes, greaterThan(0));
      await waitFor(a.node, () async => (await _entry(a, bId, sent.id)).status == EntryStatus.queued);

      final b2 = await TestNode.create('Beta', root: bRoot);
      addTearDown(b2.destroy);
      b2.acceptFiles = false;
      // The receiver reports where it continues as its first progress. Change
      // notifications are batched, so the first one seen may already include
      // a chunk or two; starting over would show a few kilobytes instead.
      var firstProgress = -1;
      final watch = b2.node.changes.listen((_) {
        final progress = b2.node.progressOf(sent.id);
        if (firstProgress < 0 && progress != null) {
          firstProgress = progress.bytesDone;
        }
      });
      addTearDown(watch.cancel);
      await b2.node.start();
      b2.announceTo(a);
      a.announceTo(b2);

      await waitFor(
        b2.node,
        () async => (await _entry(b2, a.node.id, sent.id)).status == EntryStatus.received,
        timeout: const Duration(seconds: 60),
      );
      expect(
        firstProgress,
        inInclusiveRange(keptBytes, keptBytes + 1024 * 1024),
        reason: 'continued, not started over',
      );
      final received = await _entry(b2, a.node.id, sent.id);
      expect(await _sameContent(File(received.path!), source), isTrue);
      await waitFor(a.node, () async => (await _entry(a, bId, sent.id)).status == EntryStatus.delivered);
      expect(b2.downloads.listSync().where((f) => f.path.endsWith('.part')), isEmpty);
    });

    test('a file offered again while the first copy is still being stored is stored once', () async {
      // Seen on a phone: storing a 3 GB file took long enough for the
      // connection to break and the sender to offer the file again.
      final storing = Completer<void>();
      final published = Completer<void>();
      final a = await TestNode.create('Alpha');
      addTearDown(a.destroy);
      await a.node.start();
      final b = await TestNode.create(
        'Beta',
        publishReceivedFile: (file) async {
          if (!published.isCompleted) {
            published.complete();
          }
          await storing.future;
          return null;
        },
      );
      addTearDown(b.destroy);
      await b.node.start();
      a.announceTo(b);
      b.announceTo(a);
      await waitFor(a.node, () => a.node.peer(b.node.id)?.nearby ?? false);
      await pairNodes(a, b);
      final source = await _randomFile(a.root, 'big.bin', 200 * 1024);
      final sent = await a.node.sendFile(b.node.id, source);
      await published.future.timeout(const Duration(seconds: 10));

      // The sender loses the connection before its acknowledgement arrives.
      final aRoot = a.root;
      final aId = a.node.id;
      await a.shutdown();
      final a2 = await TestNode.create('Alpha', root: aRoot);
      addTearDown(a2.destroy);
      await a2.node.start();
      a2.announceTo(b);
      b.announceTo(a2);
      await waitFor(a2.node, () => a2.node.peer(b.node.id)?.link == PeerLink.online);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      storing.complete();

      await waitFor(a2.node, () async => (await _entry(a2, b.node.id, sent.id)).status == EntryStatus.delivered);
      expect((await _entry(b, aId, sent.id)).status, EntryStatus.received);
      final files = b.downloads.listSync().whereType<File>().toList();
      expect(files.map((f) => f.uri.pathSegments.last), ['big.bin'], reason: 'one copy, no partial file');
      expect(await _sameContent(files.single, source), isTrue);
    });

    test('partial files are kept for a week, then removed when the app starts', () async {
      final node = await TestNode.create('Gamma');
      addTearDown(node.destroy);
      await node.downloads.create(recursive: true);
      final fresh = File('${node.downloads.path}/.duo-0123456789abcdef0123456789abcdef.part')..writeAsBytesSync([1]);
      final old = File('${node.downloads.path}/.duo-fedcba9876543210fedcba9876543210.part')..writeAsBytesSync([2]);
      old.setLastModifiedSync(DateTime.now().subtract(const Duration(days: 8)));
      final unrelated = File('${node.downloads.path}/photo.part')..writeAsBytesSync([3]);
      unrelated.setLastModifiedSync(DateTime.now().subtract(const Duration(days: 30)));

      await node.node.start();
      await waitFor(node.node, () => !old.existsSync());
      expect(fresh.existsSync(), isTrue);
      expect(unrelated.existsSync(), isTrue, reason: 'only Duo\'s own partial files are touched');
    });
  });

  test('D-23: a new name reaches connected devices at once, and is remembered', () async {
    final (a, b) = await startPair();
    await pairNodes(a, b);
    expect(b.node.peer(a.node.id)!.name, 'Alpha');

    a.deviceName = 'Office PC';
    a.node.announce();

    await waitFor(b.node, () => b.node.peer(a.node.id)!.name == 'Office PC');
    expect(b.node.trustStore[a.node.id]!.name, 'Office PC', reason: 'shown so while offline too');
    expect(b.node.peer(a.node.id)!.link, PeerLink.online, reason: 'without reconnecting');
  });

  group('unpairing (D-08)', () {
    test('a forgotten device cannot reconnect without pairing again', () async {
      final (a, b) = await startPair();
      await pairNodes(a, b);
      final pairingsOnA = <PairingRequest>[];
      final subscription = a.node.pairingUpdates.listen(pairingsOnA.add);
      addTearDown(subscription.cancel);

      await a.node.forget(b.node.id);

      expect(a.node.peer(b.node.id)!.paired, isFalse);
      await waitFor(b.node, () => b.node.peer(a.node.id)!.link != PeerLink.online);
      // B still trusts A and tries to reconnect; A must neither accept it
      // nor show a pairing dialog nobody asked for.
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(b.node.peer(a.node.id)!.isOnline, isFalse);
      expect(pairingsOnA, isEmpty);
      expect(() => a.node.sendText(b.node.id, 'x'), throwsStateError);
    });

    test('a device that went away is shown offline', () async {
      final (a, b) = await startPair();
      await pairNodes(a, b);
      final bId = b.node.id;
      await b.shutdown();
      await waitFor(a.node, () => a.node.peer(bId)!.link == PeerLink.offline);
      expect(a.node.peer(bId)!.paired, isTrue);
    });

    test('D-20: a device is shown as the form it reports, before pairing, while online and after', () async {
      final (a, b) = await startPair(formA: 'computer', formB: 'tablet');
      final bId = b.node.id;
      expect(a.node.peer(bId)!.form, 'tablet', reason: 'from the beacon');
      expect(b.node.peer(a.node.id)!.form, 'computer');
      await pairNodes(a, b);
      expect(a.node.peer(bId)!.form, 'tablet', reason: 'from the handshake');
      await b.shutdown();
      await waitFor(a.node, () => !a.node.peer(bId)!.nearby && a.node.peer(bId)!.link == PeerLink.offline);
      expect(a.node.peer(bId)!.form, 'tablet', reason: 'from the trust store');
    });

    test('automatic retries to a silent device show it offline, not connecting', () async {
      // Android freezes Duo in the background: its port still accepts
      // connections but nothing answers. The other device retries quietly;
      // "connecting" is only for connections the person started.
      final (a, b) = await startPair();
      await pairNodes(a, b);
      final bId = b.node.id;
      final bPort = b.node.port!;
      await b.shutdown();
      await waitFor(a.node, () => a.node.peer(bId)!.link == PeerLink.offline);

      final silent = await ServerSocket.bind(InternetAddress.anyIPv4, bPort);
      final accepted = <Socket>[];
      silent.listen(accepted.add);
      addTearDown(() async {
        await silent.close();
        for (final socket in accepted) {
          socket.destroy();
        }
      });
      final deadline = DateTime.now().add(const Duration(milliseconds: 1500));
      while (DateTime.now().isBefore(deadline)) {
        expect(a.node.peer(bId)!.link, PeerLink.offline);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(accepted, isNotEmpty, reason: 'the node did retry in the background');
    });
  });

  test('returning from the background re-opens the network without dropping the chat (D-01)', () async {
    // Android can leave the sockets of an app in the background broken; the
    // app re-opens them when it comes back.
    final (a, b) = await startPair();
    await pairNodes(a, b);
    final port = a.node.port;

    await a.node.refreshNetwork();
    expect(a.node.port, port, reason: 'other devices know this port');
    expect(a.node.peer(b.node.id)!.isOnline, isTrue, reason: 'the running connection stays');
    final arrived = a.node.received.first;
    await b.node.sendText(a.node.id, 'still here');
    expect((await arrived.timeout(const Duration(seconds: 5))).text, 'still here');

    // New connections reach the re-opened listener, and discovery still works.
    final c = await TestNode.create('Gamma');
    addTearDown(c.destroy);
    await c.node.start();
    final cRequest = c.node.pairingUpdates.first;
    expect(await c.node.connectToAddress(InternetAddress.loopbackIPv4, port!), a.node.id);
    (await cRequest.timeout(const Duration(seconds: 5))).reject();
    c.announceTo(a);
    await waitFor(a.node, () => a.node.peer(c.node.id)?.nearby ?? false);
  });

  test('a device can be reached by address when discovery is blocked (D-01)', () async {
    final a = await TestNode.create('Alpha');
    final b = await TestNode.create('Beta');
    addTearDown(a.destroy);
    addTearDown(b.destroy);
    await a.node.start();
    await b.node.start();
    final bRequest = b.node.pairingUpdates.first;
    final aRequest = a.node.pairingUpdates.first;
    final id = await a.node.connectToAddress(InternetAddress.loopbackIPv4, b.node.port!);
    expect(id, b.node.id);
    (await aRequest.timeout(const Duration(seconds: 5))).accept();
    (await bRequest.timeout(const Duration(seconds: 5))).accept();
    await waitFor(a.node, () => a.node.peer(b.node.id)?.isOnline ?? false);
  });
}

/// Compares two files without loading either into memory at once.
Future<bool> _sameContent(File a, File b) async {
  if (await a.length() != await b.length()) {
    return false;
  }
  final ra = await a.open();
  final rb = await b.open();
  try {
    while (true) {
      final x = await ra.read(1 << 20);
      final y = await rb.read(1 << 20);
      if (x.isEmpty) {
        return y.isEmpty;
      }
      if (x.length != y.length) {
        return false;
      }
      for (var i = 0; i < x.length; i++) {
        if (x[i] != y[i]) {
          return false;
        }
      }
    }
  } finally {
    await ra.close();
    await rb.close();
  }
}
