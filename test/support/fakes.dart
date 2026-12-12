import 'dart:async';
import 'dart:io';

import 'package:duo/src/core/history/chat_entry.dart';
import 'package:duo/src/core/node/node_api.dart';
import 'package:duo/src/core/node/peer.dart';
import 'package:duo/src/platform/platform_services.dart';

/// A node without sockets, driven by the test.
class FakeNode implements NodeApi {
  final List<PeerInfo> peerList = [];
  final Map<String, List<ChatEntry>> conversations = {};
  final Map<String, TransferProgress> progress = {};
  final List<String> pairCalls = [];
  final List<(String, String)> sentTexts = [];
  final List<(String, String)> sentFiles = [];
  final List<String> canceled = [];
  final List<String> forgotten = [];
  final List<(InternetAddress, int)> connectCalls = [];
  bool failPair = false;
  bool failConnect = false;
  int announces = 0;

  final StreamController<void> _changes = StreamController.broadcast();
  final StreamController<PairingRequest> _pairings = StreamController.broadcast();
  final StreamController<ChatEntry> _received = StreamController.broadcast();

  void notify() => _changes.add(null);

  void emitPairing(PairingRequest request) => _pairings.add(request);

  void receive(ChatEntry entry) {
    conversations.putIfAbsent(entry.peerId, () => []).add(entry);
    _received.add(entry);
    notify();
  }

  @override
  String get id => 'aaaaaaaaaaaaaaaa';

  @override
  int? get port => 47411;

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Stream<PairingRequest> get pairingUpdates => _pairings.stream;

  @override
  Stream<ChatEntry> get received => _received.stream;

  @override
  List<PeerInfo> get peers => List.unmodifiable(peerList);

  @override
  PeerInfo? peer(String peerId) {
    for (final peer in peerList) {
      if (peer.id == peerId) {
        return peer;
      }
    }
    return null;
  }

  @override
  TransferProgress? progressOf(String entryId) => progress[entryId];

  @override
  Future<List<ChatEntry>> entries(String peerId) async => List.of(conversations[peerId] ?? const []);

  @override
  Future<void> pair(String peerId) async {
    pairCalls.add(peerId);
    if (failPair) {
      throw const SocketException('unreachable');
    }
  }

  @override
  Future<String?> connectToAddress(InternetAddress address, int port) async {
    connectCalls.add((address, port));
    if (failConnect) {
      throw const SocketException('unreachable');
    }
    return 'bbbbbbbbbbbbbbbb';
  }

  @override
  Future<ChatEntry> sendText(String peerId, String text) async {
    sentTexts.add((peerId, text));
    final entry = ChatEntry(
      id: 'text${sentTexts.length}'.padRight(32, '0'),
      peerId: peerId,
      outgoing: true,
      kind: EntryKind.text,
      timestamp: DateTime(2026, 12, 12, 10, 30),
      status: EntryStatus.queued,
      text: text,
    );
    conversations.putIfAbsent(peerId, () => []).add(entry);
    notify();
    return entry;
  }

  @override
  Future<ChatEntry> sendFile(String peerId, File file) async {
    sentFiles.add((peerId, file.path));
    throw UnimplementedError();
  }

  @override
  Future<void> cancelTransfer(String peerId, String entryId) async => canceled.add(entryId);

  @override
  Future<void> retry(String peerId, String entryId) async {}

  final List<String> accepted = [];
  final List<String> declined = [];

  @override
  Future<void> acceptFile(String peerId, String entryId) async => accepted.add(entryId);

  @override
  Future<void> declineFile(String peerId, String entryId) async => declined.add(entryId);

  @override
  Future<void> forget(String peerId, {bool clearHistory = false}) async {
    forgotten.add(peerId);
    peerList.removeWhere((p) => p.id == peerId);
    notify();
  }

  @override
  Future<void> clearHistory(String peerId) async {
    conversations.remove(peerId);
    notify();
  }

  @override
  void announce() => announces++;

  int refreshes = 0;

  @override
  Future<void> refreshNetwork() async => refreshes++;
}

/// Platform services that record calls instead of touching the system.
class FakePlatformServices implements PlatformServices {
  FakePlatformServices(this.root);

  final Directory root;
  final List<String> opened = [];
  final List<String> shownInFolder = [];
  final List<Uri> webPages = [];

  @override
  bool get canChooseDownloadFolder => true;

  @override
  bool get canShowInFolder => true;

  @override
  Future<Directory> dataDirectory() async => root;

  @override
  Future<String> defaultDeviceName() async => 'Test PC';

  @override
  String deviceForm() => 'computer';

  @override
  Future<Directory> defaultDownloadDirectory() async => Directory('${root.path}/downloads');

  @override
  Future<List<String>> localAddresses() async => ['192.168.1.20'];

  @override
  Future<bool> openFile(String location) async {
    opened.add(location);
    return true;
  }

  @override
  Future<bool> openWebPage(Uri uri) async {
    webPages.add(uri);
    return true;
  }

  @override
  Future<String?> publishReceivedFile(File file) async => null;

  @override
  Future<void> setMulticastEnabled(bool enabled) async {}

  @override
  Future<bool> showInFolder(String location) async {
    shownInFolder.add(location);
    return true;
  }
}

PeerInfo pairedPeer({
  String id = 'bbbbbbbbbbbbbbbb',
  String name = 'Pixel',
  PeerLink link = PeerLink.online,
  String form = '',
}) => PeerInfo(id: id, name: name, platform: 'android', form: form, paired: true, nearby: true, link: link);

PeerInfo nearbyPeer({String id = 'cccccccccccccccc', String name = 'Laptop'}) =>
    PeerInfo(id: id, name: name, platform: 'windows', paired: false, nearby: true, link: PeerLink.offline);
