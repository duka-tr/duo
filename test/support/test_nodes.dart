import 'dart:async';
import 'dart:io';

import 'package:duo/src/core/discovery/discovery_service.dart';
import 'package:duo/src/core/identity/device_identity.dart';
import 'package:duo/src/core/node/duo_node.dart';
import 'package:duo/src/core/node/peer.dart';
import 'package:flutter_test/flutter_test.dart';

/// Short timings so the scenarios run in seconds.
const testTimings = NodeTimings(
  pingInterval: Duration(milliseconds: 300),
  idleTimeout: Duration(seconds: 3),
  pairingTimeout: Duration(seconds: 3),
  reconnectInterval: Duration(milliseconds: 300),
  secondaryConnectDelay: Duration(milliseconds: 100),
  maxBackoff: Duration(seconds: 1),
  progressInterval: Duration(milliseconds: 10),
);

/// A node with its own temporary directories, discovering only over
/// loopback (no multicast), so tests do not see real devices.
class TestNode {
  TestNode._(this.name, this.root, this.node, this.discovery);

  /// The node's "receive files without asking" setting (D-21).
  static final Map<DuoNode, bool> _acceptFiles = {};
  bool get acceptFiles => _acceptFiles[node] ?? true;
  set acceptFiles(bool value) => _acceptFiles[node] = value;

  /// The node's device name, as set in Settings.
  static final Map<DuoNode, String> _names = {};
  set deviceName(String value) => _names[node] = value;

  final String name;
  final Directory root;
  final DuoNode node;
  final DiscoveryService Function() discovery;

  Directory get downloads => Directory('${root.path}/downloads');

  static Future<TestNode> create(
    String name, {
    DeviceIdentity? identity,
    Directory? root,
    String form = '',
    Future<String?> Function(File file)? publishReceivedFile,
  }) async {
    final directory = root ?? await Directory.systemTemp.createTemp('duo_node_');
    DiscoveryService? service;
    late final DuoNode node;
    node = DuoNode(
      identity: identity ?? await DeviceIdentity.loadOrCreate(File('${directory.path}/identity.json')),
      dataDirectory: Directory('${directory.path}/data'),
      downloadDirectory: () async => Directory('${directory.path}/downloads'),
      deviceName: () => TestNode._names[node] ?? name,
      platform: 'test',
      form: form,
      appVersion: '0.0.0',
      acceptFilesWithoutAsking: () => TestNode._acceptFiles[node] ?? true,
      tcpPort: 0,
      timings: testTimings,
      publishReceivedFile: publishReceivedFile,
      discoveryFactory: (beacon) => service = DiscoveryService(
        beacon: beacon,
        port: 0,
        targets: [],
        joinMulticast: false,
        interval: const Duration(milliseconds: 200),
        expiry: const Duration(seconds: 2),
      ),
    );
    return TestNode._(name, directory, node, () => service!);
  }

  /// Makes this node send its beacons to [other]'s discovery socket.
  void announceTo(TestNode other) {
    discovery().targets.add(BeaconTarget(InternetAddress.loopbackIPv4, other.discovery().boundPort!));
    discovery().announce();
  }

  /// Stops the node but keeps its directories, so it can be restarted.
  Future<void> shutdown() => node.dispose();

  Future<void> destroy() async {
    await node.dispose();
    await deleteTempDirectory(root);
  }
}

/// Deletes a test directory. On Windows a virus scanner may hold a file that
/// was just written for a moment; a handle left open by Duo itself would never
/// close, so a leak still fails after the deadline.
Future<void> deleteTempDirectory(Directory directory) async {
  final deadline = DateTime.now().add(const Duration(seconds: 3));
  while (await directory.exists()) {
    try {
      await directory.delete(recursive: true);
    } on FileSystemException {
      if (!Platform.isWindows || DateTime.now().isAfter(deadline)) {
        rethrow;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }
}

/// Waits until [condition] holds, re-checking whenever the node changes.
Future<void> waitFor(
  DuoNode node,
  FutureOr<bool> Function() condition, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!await condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('condition not met within $timeout');
    }
    await Future.any([node.changes.first, Future<void>.delayed(const Duration(milliseconds: 50))]);
  }
}

/// Starts two nodes that can see each other.
Future<(TestNode, TestNode)> startPair({String formA = '', String formB = ''}) async {
  final a = await TestNode.create('Alpha', form: formA);
  final b = await TestNode.create('Beta', form: formB);
  addTearDown(a.destroy);
  addTearDown(b.destroy);
  await a.node.start();
  await b.node.start();
  a.announceTo(b);
  b.announceTo(a);
  await waitFor(a.node, () => a.node.peer(b.node.id)?.nearby ?? false);
  await waitFor(b.node, () => b.node.peer(a.node.id)?.nearby ?? false);
  return (a, b);
}

/// Pairs [a] with [b], both people confirming the code.
Future<void> pairNodes(TestNode a, TestNode b) async {
  final aRequest = a.node.pairingUpdates.first;
  final bRequest = b.node.pairingUpdates.first;
  await a.node.pair(b.node.id);
  final ra = await aRequest.timeout(const Duration(seconds: 5));
  final rb = await bRequest.timeout(const Duration(seconds: 5));
  expect(ra.code, rb.code, reason: 'both screens show the same code');
  expect(ra.incoming, isFalse);
  expect(rb.incoming, isTrue);
  ra.accept();
  rb.accept();
  await waitFor(a.node, () => a.node.peer(b.node.id)?.link == PeerLink.online);
  await waitFor(b.node, () => b.node.peer(a.node.id)?.link == PeerLink.online);
}
