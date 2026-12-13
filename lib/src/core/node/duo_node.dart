import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../discovery/beacon.dart';
import '../discovery/discovery_service.dart';
import '../history/chat_entry.dart';
import '../history/history_store.dart';
import '../identity/device_identity.dart';
import '../pairing/pairing_code.dart';
import '../protocol/framing.dart';
import '../protocol/messages.dart';
import '../storage/trust_store.dart';
import '../transfer/file_names.dart';
import '../transport/secure_connection.dart';
import '../util/ids.dart';
import 'file_hash.dart';
import 'node_api.dart';
import 'peer.dart';

/// TCP port Duo prefers to listen on. Another free port is used when it is
/// taken; beacons always announce the actual port.
const int defaultTcpPort = 47411;

/// Timing settings. Tests shorten them.
class NodeTimings {
  const NodeTimings({
    this.pingInterval = const Duration(seconds: 15),
    this.idleTimeout = const Duration(seconds: 40),
    this.pairingTimeout = const Duration(minutes: 2),
    this.concurrentWindow = const Duration(seconds: 10),
    this.reconnectInterval = const Duration(seconds: 10),
    this.secondaryConnectDelay = const Duration(seconds: 2),
    this.maxBackoff = const Duration(seconds: 60),
    this.progressInterval = const Duration(milliseconds: 100),
    this.approvalHintDelay = const Duration(seconds: 1),
    this.partFileLifetime = const Duration(days: 7),
  });

  /// A ping is sent after this long without sending anything.
  final Duration pingInterval;

  /// The connection is dropped after this long without receiving anything.
  final Duration idleTimeout;

  /// How long the people have to compare and confirm the pairing code.
  final Duration pairingTimeout;

  /// Two connections to the same peer opened within this window are
  /// "simultaneous"; see `_adopt`.
  final Duration concurrentWindow;

  /// How often paired devices that are offline are retried at their last
  /// known address.
  final Duration reconnectInterval;

  /// When both devices discover each other at once, the one with the larger
  /// ID waits this long before connecting, so usually only one connects.
  final Duration secondaryConnectDelay;
  final Duration maxBackoff;

  /// Transfer progress is reported at most this often.
  final Duration progressInterval;

  /// An offered file not accepted within this time shows as waiting for
  /// the other device. Devices that accept by themselves answer sooner.
  final Duration approvalHintDelay;

  /// How long a partly received file is kept for the sender to continue it
  /// (decision D-22). Older ones are deleted when the node starts.
  final Duration partFileLifetime;
}

/// The heart of Duo: finds devices, keeps encrypted connections to paired
/// devices, runs pairing, and moves messages and files.
///
/// It is plain Dart (no Flutter), so all of it runs in unit tests. The app
/// listens to [changes] and reads the getters to draw the UI.
class DuoNode implements NodeApi {
  DuoNode({
    required this.identity,
    required this.dataDirectory,
    required this.downloadDirectory,
    required this._deviceName,
    required this.platform,
    this.form = '',
    required this.appVersion,
    bool Function()? acceptFilesWithoutAsking,
    this.tcpPort = defaultTcpPort,
    this.timings = const NodeTimings(),
    this.publishReceivedFile,
    this.log,
    DiscoveryService Function(Beacon Function() beacon)? discoveryFactory,
  }) : _discoveryFactory = discoveryFactory ?? ((beacon) => DiscoveryService(beacon: beacon)),
       _acceptFilesWithoutAsking = acceptFilesWithoutAsking ?? (() => true);

  final DeviceIdentity identity;

  /// Private app storage: trust store and history.
  final Directory dataDirectory;

  /// Where received files are saved. Called for every file, so a changed
  /// setting applies to the next one.
  final Future<Directory> Function() downloadDirectory;
  final String Function() _deviceName;

  /// Whether offered files are received right away. When false, each one
  /// waits until the person accepts or declines it (decision D-21).
  final bool Function() _acceptFilesWithoutAsking;
  final String platform;

  /// This device's form (see `DeviceForm`), told to other devices.
  final String form;
  final String appVersion;
  final int tcpPort;
  final NodeTimings timings;
  final DiscoveryService Function(Beacon Function() beacon) _discoveryFactory;

  /// Moves a completely received and verified file to where the person
  /// finds it, and returns its new location (a path or, on Android, a
  /// content URI). Null keeps the file in [downloadDirectory]. On Android
  /// the files go to the shared Downloads folder this way.
  final Future<String?> Function(File file)? publishReceivedFile;

  /// Diagnostics, such as why a connection ended. The app passes a printer
  /// in debug builds only; nothing is stored or sent anywhere.
  final void Function(String message)? log;

  final FileHashCache _fileHashes = FileHashCache();

  /// Received files being checked and stored, by id. This can outlast the
  /// connection they came on; an offer of the same file waits for it.
  final Map<String, Future<void>> _finishing = {};

  late final TrustStore trustStore = TrustStore(File('${dataDirectory.path}${Platform.pathSeparator}trusted.json'));
  late final HistoryStore history = HistoryStore(Directory('${dataDirectory.path}${Platform.pathSeparator}history'));

  ServerSocket? _server;
  DiscoveryService? _discovery;
  StreamSubscription<List<DiscoveredDevice>>? _discoverySubscription;
  Timer? _reconnectTimer;
  bool _running = false;

  final Map<String, _Session> _sessions = {};
  final Set<String> _connecting = {};

  /// Connections the person started (pairing). Only these show as
  /// "connecting": automatic retries to a device that is away would
  /// otherwise show it as connecting almost all the time.
  final Set<String> _manualConnecting = {};
  final Map<String, DateTime> _nextAttempt = {};
  final Map<String, int> _failures = {};
  final Map<String, TransferProgress> _progress = {};
  final Map<String, _OutgoingFileLane> _fileLanes = {};

  final StreamController<void> _changes = StreamController.broadcast();
  final StreamController<PairingRequest> _pairings = StreamController.broadcast();
  final StreamController<ChatEntry> _received = StreamController.broadcast();
  Timer? _changeTimer;

  @override
  String get id => identity.id;

  /// TCP port actually listened on, once started.
  @override
  int? get port => _server?.port;

  bool get isRunning => _running;

  /// Fires (throttled) whenever anything visible changed.
  @override
  Stream<void> get changes => _changes.stream;

  /// Every new pairing, and again each time its status changes.
  @override
  Stream<PairingRequest> get pairingUpdates => _pairings.stream;

  /// Every message or file that arrives, once it is stored.
  @override
  Stream<ChatEntry> get received => _received.stream;

  Hello get _hello => Hello(name: _deviceName(), platform: platform, form: form, appVersion: appVersion);

  Beacon _beacon() =>
      Beacon(id: id, name: _deviceName(), platform: platform, form: form, port: _server?.port ?? tcpPort);

  // -------------------------------------------------------------------------
  // Lifecycle

  Future<void> start() async {
    if (_running) {
      return;
    }
    await trustStore.load();
    await _removeStalePartFiles();
    await _listen(tcpPort);
    _running = true;
    final discovery = _discovery = _discoveryFactory(_beacon);
    _discoverySubscription = discovery.changes.listen((_) {
      _connectToNearbyPaired();
      _notify();
    });
    await discovery.start();
    _reconnectTimer = Timer.periodic(timings.reconnectInterval, (_) {
      if (_server == null) {
        unawaited(_listen(_listenPort ?? tcpPort).catchError((Object _) {}));
      }
      _retryLastKnownAddresses();
    });
    _retryLastKnownAddresses();
    _notify();
  }

  /// Deletes partial downloads that were not continued within
  /// [NodeTimings.partFileLifetime]. Younger ones stay, so the sender can
  /// continue them (decision D-22).
  Future<void> _removeStalePartFiles() async {
    try {
      final directory = await downloadDirectory();
      if (!await directory.exists()) {
        return;
      }
      await for (final entity in directory.list()) {
        final name = entity.uri.pathSegments.last;
        if (entity is File && name.startsWith('.duo-') && name.endsWith('.part')) {
          final age = DateTime.now().difference(await entity.lastModified());
          if (age > timings.partFileLifetime) {
            await entity.delete();
          }
        }
      }
    } on FileSystemException {
      // Not critical; tried again on the next start.
    }
  }

  Future<void> stop() async {
    if (!_running) {
      return;
    }
    _running = false;
    _reconnectTimer?.cancel();
    await _discoverySubscription?.cancel();
    await _discovery?.dispose();
    _discovery = null;
    final server = _server;
    _server = null;
    _listenPort = null;
    _listenGeneration++;
    await server?.close();
    for (final session in _sessions.values.toList()) {
      await session.close();
    }
    _sessions.clear();
    // Let running work finish against closed connections, so no file is
    // still open or half-written when the caller goes on.
    await Future.wait([for (final lane in _fileLanes.values) lane.idle, ..._finishing.values]);
    await history.flush();
    await trustStore.flush();
    _notify(immediately: true);
  }

  Future<void> dispose() async {
    await stop();
    _changeTimer?.cancel();
    await _changes.close();
    await _pairings.close();
    await _received.close();
  }

  int? _listenPort;

  /// Increased by stop(), so a listener still being opened knows it is late.
  int _listenGeneration = 0;

  /// Accepts connections on [preferredPort], or on any free port when it is
  /// taken. Android may close the listening socket of an app in the
  /// background; then [_server] is cleared and the reconnect timer opens a
  /// new one.
  Future<void> _listen(int preferredPort) async {
    final generation = _listenGeneration;
    ServerSocket server;
    try {
      server = await ServerSocket.bind(InternetAddress.anyIPv4, preferredPort);
    } on SocketException {
      server = await ServerSocket.bind(InternetAddress.anyIPv4, 0);
    }
    if (_server != null || generation != _listenGeneration) {
      // Another listener was opened meanwhile, or the node stopped.
      await server.close();
      return;
    }
    _server = server;
    _listenPort = server.port;
    server.listen(
      _onIncoming,
      onError: (Object _) {},
      onDone: () {
        if (identical(_server, server)) {
          _server = null;
        }
      },
    );
  }

  /// Sends a beacon now, for example after the device name changed.
  @override
  void announce() {
    _discovery?.announce();
    // Connected devices learn a new name over the encrypted connection, not
    // from beacons, which anyone on the network could fake (D-23).
    final name = _deviceName();
    if (name == _announcedName) {
      return;
    }
    _announcedName = name;
    for (final session in _sessions.values) {
      if (session.isReady) {
        unawaited(session.sendName(name));
      }
    }
  }

  /// The name the open connections know; the hello carried the one at the
  /// time each connection opened.
  String? _announcedName;

  /// Opens the network listeners again and looks for peers. Called when the
  /// app returns to the foreground: Android can leave the sockets of an app
  /// that was in the background silently broken. Running connections stay.
  @override
  Future<void> refreshNetwork() async {
    if (!_running) {
      return;
    }
    final old = _server;
    _server = null;
    await old?.close();
    try {
      await _listen(_listenPort ?? tcpPort);
    } on SocketException {
      // No network; the reconnect timer tries again.
    }
    await _discovery?.restart();
    _retryLastKnownAddresses();
    _notify();
  }

  void _notify({bool immediately = false}) {
    if (_changes.isClosed) {
      return;
    }
    if (immediately) {
      _changeTimer?.cancel();
      _changeTimer = null;
      _changes.add(null);
      return;
    }
    _changeTimer ??= Timer(const Duration(milliseconds: 16), () {
      _changeTimer = null;
      if (!_changes.isClosed) {
        _changes.add(null);
      }
    });
  }

  // -------------------------------------------------------------------------
  // What the UI reads

  /// Paired devices and nearby devices, paired ones first, then by name.
  @override
  List<PeerInfo> get peers {
    final nearby = _discovery?.devices ?? const {};
    final ids = {...trustStore.devices.map((d) => d.id), ...nearby.keys};
    final list = [for (final peerId in ids) peer(peerId)!];
    list.sort((a, b) {
      if (a.paired != b.paired) {
        return a.paired ? -1 : 1;
      }
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return list;
  }

  @override
  PeerInfo? peer(String peerId) {
    final trusted = trustStore[peerId];
    final seen = _discovery?.devices[peerId];
    final session = _sessions[peerId];
    if (trusted == null && seen == null && session == null) {
      return null;
    }
    return PeerInfo(
      id: peerId,
      name: session?.remoteName ?? trusted?.name ?? seen?.beacon.name ?? peerId,
      platform: session?.connection.remoteHello.platform ?? trusted?.platform ?? seen?.beacon.platform ?? '',
      form: session?.connection.remoteHello.form ?? trusted?.form ?? seen?.beacon.form ?? '',
      paired: trusted != null,
      nearby: seen != null,
      link: session?.link ?? (_manualConnecting.contains(peerId) ? PeerLink.connecting : PeerLink.offline),
    );
  }

  /// Progress of the transfer for entry [entryId], while it runs.
  @override
  TransferProgress? progressOf(String entryId) => _progress[entryId];

  @override
  Future<List<ChatEntry>> entries(String peerId) => history.entries(peerId);

  // -------------------------------------------------------------------------
  // Actions

  /// Connects to a nearby device to pair with it. The pairing code appears on
  /// [pairingUpdates] once the connection is up.
  @override
  Future<void> pair(String peerId) async {
    final seen = _discovery?.devices[peerId];
    if (seen == null) {
      throw StateError('device $peerId is not nearby');
    }
    await _connect(peerId, seen.address, seen.beacon.port, manual: true);
  }

  /// Connects directly to an address, for networks where discovery does not
  /// work. Any device found there can then be paired.
  @override
  Future<String?> connectToAddress(InternetAddress address, int port) async {
    return _connect(null, address, port, manual: true);
  }

  /// Whether [text] is short enough to send as a message. Longer text has to
  /// be sent as a file; the receiver would refuse it.
  static bool fitsInMessage(String text) => utf8.encode(text).length <= maxTextBytes;

  /// Queues a text message to a paired device and sends it when possible.
  /// Throws [ArgumentError] when the text does not [fitsInMessage].
  @override
  Future<ChatEntry> sendText(String peerId, String text) async {
    _requirePaired(peerId);
    if (!fitsInMessage(text)) {
      throw ArgumentError.value(text.length, 'text', 'too long for a message');
    }
    final entry = ChatEntry(
      id: newMessageId(),
      peerId: peerId,
      outgoing: true,
      kind: EntryKind.text,
      timestamp: DateTime.now(),
      status: EntryStatus.queued,
      text: text,
    );
    await history.put(entry);
    _notify();
    final session = _sessions[peerId];
    if (session != null && session.isReady) {
      unawaited(session.sendText(entry));
    }
    return entry;
  }

  /// Queues a file to a paired device. Files are sent one at a time, in order.
  @override
  Future<ChatEntry> sendFile(String peerId, File file) async {
    _requirePaired(peerId);
    final entry = ChatEntry(
      id: newMessageId(),
      peerId: peerId,
      outgoing: true,
      kind: EntryKind.file,
      timestamp: DateTime.now(),
      status: EntryStatus.queued,
      fileName: file.uri.pathSegments.isEmpty ? 'file' : file.uri.pathSegments.last,
      fileSize: await file.length(),
      path: file.path,
    );
    await history.put(entry);
    _notify();
    _lane(peerId).wake();
    return entry;
  }

  /// Cancels a queued or running file transfer in either direction.
  @override
  Future<void> cancelTransfer(String peerId, String entryId) async {
    final entry = await history.find(peerId, entryId);
    if (entry == null || entry.isFinished) {
      return;
    }
    if (entry.outgoing) {
      _lane(peerId).cancel(entryId);
      if (entry.status == EntryStatus.queued) {
        await _update(entry.copyWith(status: EntryStatus.canceled));
      }
      // A running transfer is marked by the lane when it stops.
    } else {
      await _sessions[peerId]?.cancelIncoming(entryId, notifyPeer: true);
    }
  }

  /// Starts receiving a file that waits for approval.
  @override
  Future<void> acceptFile(String peerId, String entryId) async {
    await _sessions[peerId]?.acceptPending(entryId);
  }

  /// Refuses a file that waits for approval; the sender sees it declined.
  @override
  Future<void> declineFile(String peerId, String entryId) async {
    final session = _sessions[peerId];
    if (session != null && await session.declinePending(entryId)) {
      return;
    }
    // Not connected: the offer is gone anyway, but the person's answer stands.
    final entry = await history.find(peerId, entryId);
    if (entry != null && !entry.outgoing && entry.status == EntryStatus.waiting) {
      await _update(entry.copyWith(status: EntryStatus.failed, failReason: FailReason.declined));
    }
  }

  /// Puts a failed outgoing message or file back in the queue and sends it.
  @override
  Future<void> retry(String peerId, String entryId) async {
    final entry = await history.find(peerId, entryId);
    if (entry == null || !entry.outgoing || entry.status != EntryStatus.failed) {
      return;
    }
    await _update(entry.copyWith(status: EntryStatus.queued));
    if (entry.kind == EntryKind.file) {
      _lane(peerId).wake();
    } else {
      final session = _sessions[peerId];
      if (session != null && session.isReady) {
        await session.sendText(entry);
      }
    }
  }

  /// Unpairs a device: forgets its key and closes the connection. The
  /// conversation is kept unless [clearHistory] is set.
  @override
  Future<void> forget(String peerId, {bool clearHistory = false}) async {
    await trustStore.remove(peerId);
    await _sessions[peerId]?.close();
    _fileLanes.remove(peerId)?.stop();
    if (clearHistory) {
      await history.clear(peerId);
    }
    _notify();
  }

  /// Deletes the conversation with [peerId] from this device.
  @override
  Future<void> clearHistory(String peerId) async {
    await history.clear(peerId);
    _notify();
  }

  void _requirePaired(String peerId) {
    if (trustStore[peerId] == null) {
      throw StateError('device $peerId is not paired');
    }
  }

  // -------------------------------------------------------------------------
  // Connections

  void _onIncoming(Socket socket) {
    unawaited(() async {
      try {
        final connection = await SecureConnection.accept(socket, identity: identity, hello: _hello);
        if (!_running) {
          await connection.close();
          return;
        }
        _adopt(connection, manual: false);
      } catch (_) {
        // Failed handshakes are expected (port scans, other software). The
        // socket is already closed by SecureConnection.
      }
    }());
  }

  /// Opens a connection. With [expectedId], the peer must prove that ID.
  /// Returns the connected peer's ID, or null when it failed.
  Future<String?> _connect(String? expectedId, InternetAddress address, int port, {required bool manual}) async {
    if (expectedId != null) {
      if (_sessions.containsKey(expectedId) || _connecting.contains(expectedId)) {
        return expectedId;
      }
      _connecting.add(expectedId);
      if (manual) {
        _manualConnecting.add(expectedId);
        _notify();
      }
    }
    try {
      final connection = await SecureConnection.connect(
        address: address,
        port: port,
        identity: identity,
        hello: _hello,
        expectedId: expectedId,
      );
      if (expectedId != null && connection.remoteId != expectedId) {
        // A different device answers at that address now.
        await connection.close();
        throw StateError('unexpected device at ${address.address}');
      }
      if (!_running) {
        await connection.close();
        return null;
      }
      _adopt(connection, manual: manual);
      if (expectedId != null) {
        _failures.remove(expectedId);
        _nextAttempt.remove(expectedId);
      }
      return connection.remoteId;
    } catch (_) {
      if (expectedId != null) {
        final failures = (_failures[expectedId] ?? 0) + 1;
        _failures[expectedId] = failures;
        final seconds = min(timings.maxBackoff.inSeconds, 2 << min(failures, 10));
        _nextAttempt[expectedId] = DateTime.now().add(Duration(seconds: seconds));
      }
      if (manual) {
        rethrow;
      }
      return null;
    } finally {
      if (expectedId != null) {
        _connecting.remove(expectedId);
        if (_manualConnecting.remove(expectedId)) {
          _notify();
        }
      }
    }
  }

  /// Takes over a connection whose handshake completed.
  ///
  /// When a connection to the same peer already exists, both devices must
  /// keep the same one, or each would close the other's choice. Two
  /// connections opened close together are "simultaneous": both sides keep
  /// the one opened by the device with the smaller ID. Otherwise the new
  /// connection wins: the peer only opens a new connection when it has lost
  /// the old one, so the old one is stale.
  void _adopt(SecureConnection connection, {required bool manual}) {
    final peerId = connection.remoteId;
    if (peerId == id) {
      unawaited(connection.close());
      return;
    }
    final existing = _sessions[peerId];
    if (existing != null) {
      final simultaneous = DateTime.now().difference(existing.openedAt) < timings.concurrentWindow;
      final keepNew =
          !simultaneous ||
          _openerId(connection).compareTo(_openerId(existing.connection)) < 0 ||
          _openerId(connection) == _openerId(existing.connection);
      if (!keepNew) {
        unawaited(connection.close());
        return;
      }
      _sessions.remove(peerId);
      unawaited(existing.close());
    }
    if (!trustStore.trusts(peerId, connection.remoteStaticKey) && _sessions.values.any((s) => s.isPairing)) {
      // Only one pairing at a time keeps strangers from flooding the screen
      // with dialogs.
      unawaited(connection.close());
      return;
    }
    final session = _Session(this, connection, manual: manual);
    _sessions[peerId] = session;
    unawaited(
      session.run().whenComplete(() {
        if (identical(_sessions[peerId], session)) {
          _sessions.remove(peerId);
          _fileLanes[peerId]?.connectionLost();
        }
        _notify();
      }),
    );
    _notify();
  }

  String _openerId(SecureConnection connection) => connection.isInitiator ? id : connection.remoteId;

  void _connectToNearbyPaired() {
    if (!_running) {
      return;
    }
    final now = DateTime.now();
    for (final device in _discovery?.devices.values ?? const <DiscoveredDevice>[]) {
      final trusted = trustStore[device.id];
      if (trusted == null || _sessions.containsKey(device.id) || _connecting.contains(device.id)) {
        continue;
      }
      final next = _nextAttempt[device.id];
      if (next != null && now.isBefore(next)) {
        continue;
      }
      final delay = id.compareTo(device.id) < 0 ? Duration.zero : timings.secondaryConnectDelay;
      Timer(delay, () {
        if (_running && !_sessions.containsKey(device.id)) {
          unawaited(_connect(device.id, device.address, device.beacon.port, manual: false));
        }
      });
    }
  }

  void _retryLastKnownAddresses() {
    if (!_running) {
      return;
    }
    _connectToNearbyPaired();
    final now = DateTime.now();
    for (final device in trustStore.devices) {
      final address = device.lastAddress;
      final port = device.lastPort;
      if (address == null || port == null) {
        continue;
      }
      if (_sessions.containsKey(device.id) || _connecting.contains(device.id)) {
        continue;
      }
      if (_discovery?.devices.containsKey(device.id) ?? false) {
        continue; // Handled through discovery.
      }
      final next = _nextAttempt[device.id];
      if (next != null && now.isBefore(next)) {
        continue;
      }
      final parsed = InternetAddress.tryParse(address);
      if (parsed != null) {
        unawaited(_connect(device.id, parsed, port, manual: false));
      }
    }
  }

  // -------------------------------------------------------------------------
  // Called by sessions

  Future<void> _update(ChatEntry entry) async {
    await history.put(entry);
    _notify();
  }

  void _setProgress(String entryId, TransferProgress? progress) {
    if (progress == null) {
      _progress.remove(entryId);
    } else {
      _progress[entryId] = progress;
    }
    _notify();
  }

  Future<void> _onPaired(_Session session) async {
    final connection = session.connection;
    await trustStore.put(
      TrustedDevice(
        id: connection.remoteId,
        publicKey: connection.remoteStaticKey,
        name: connection.remoteHello.name,
        platform: connection.remoteHello.platform,
        form: connection.remoteHello.form,
        pairedAt: DateTime.now(),
      ),
    );
  }

  Future<void> _onReady(_Session session) async {
    final connection = session.connection;
    final trusted = trustStore[connection.remoteId];
    if (trusted != null) {
      // Remember where the device was, and its current name.
      final seen = _discovery?.devices[connection.remoteId];
      await trustStore.put(
        trusted.copyWith(
          name: connection.remoteHello.name,
          platform: connection.remoteHello.platform,
          form: connection.remoteHello.form,
          lastAddress: connection.remoteAddress,
          // An incoming connection comes from a random port, so only a port
          // we connected to, or one from a beacon, is worth remembering.
          lastPort: seen?.beacon.port ?? (connection.isInitiator ? connection.remotePort : trusted.lastPort),
        ),
      );
    }
    _failures.remove(connection.remoteId);
    _nextAttempt.remove(connection.remoteId);
    // Send what was written while the device was away.
    for (final entry in await history.entries(connection.remoteId)) {
      if (entry.outgoing && entry.kind == EntryKind.text && entry.status == EntryStatus.queued) {
        await session.sendText(entry);
      }
    }
    _lane(connection.remoteId).wake();
    _notify();
  }

  void _emitPairing(PairingRequest request) {
    if (!_pairings.isClosed) {
      _pairings.add(request);
    }
    _notify();
  }

  void _emitReceived(ChatEntry entry) {
    if (!_received.isClosed) {
      _received.add(entry);
    }
  }

  _OutgoingFileLane _lane(String peerId) => _fileLanes.putIfAbsent(peerId, () => _OutgoingFileLane(this, peerId));
}

/// Pairing progress inside one session.
class _PairingState {
  Uint8List? ownNonce;
  Uint8List? peerCommitment;
  Uint8List? peerNonce;
  PairingRequest? request;
  bool? localAnswer;
  bool? remoteAnswer;
  Timer? timeout;
}

enum _Phase { auth, pairing, ready, closed }

/// One connection to one peer, from handshake to close.
class _Session {
  _Session(this.node, this.connection, {required this.manual}) : openedAt = DateTime.now();

  final DuoNode node;
  final SecureConnection connection;

  /// Whether the person on this device asked for this connection. Pairing
  /// is only offered on incoming connections or ones the person started.
  final bool manual;
  final DateTime openedAt;

  _Phase _phase = _Phase.auth;
  bool? _peerTrustsUs;
  late final bool _weTrustPeer = node.trustStore.trusts(connection.remoteId, connection.remoteStaticKey);
  final _PairingState _pairing = _PairingState();
  final Map<String, _IncomingFile> _incoming = {};

  /// Offers for files that were already received (the ack got lost). Their
  /// data is dropped and answered with a fresh ack.
  final Set<String> _duplicates = {};
  final Map<String, Completer<ControlMessage>> _awaitingAnswer = {};

  /// Offers waiting for the person on this device to accept them.
  final Map<String, (FileOfferMessage, ChatEntry)> _pending = {};

  /// Outgoing offers waiting for the peer's [FileAcceptMessage].
  final Map<String, Completer<ControlMessage>> _awaitingStart = {};
  DateTime _lastSent = DateTime.now();
  Timer? _keepAlive;

  /// The peer's name: from the hello, then from [NameMessage]s (D-23).
  late String remoteName = connection.remoteHello.name;

  String get peerId => connection.remoteId;
  bool get isReady => _phase == _Phase.ready;
  bool get isPairing => _phase == _Phase.pairing;

  PeerLink get link => switch (_phase) {
    _Phase.auth => PeerLink.connecting,
    _Phase.pairing => PeerLink.pairing,
    _Phase.ready => PeerLink.online,
    _Phase.closed => PeerLink.offline,
  };

  Future<void> run() async {
    _keepAlive = Timer.periodic(
      Duration(milliseconds: max(50, node.timings.pingInterval.inMilliseconds ~/ 3)),
      (_) => _checkAlive(),
    );
    try {
      await _send(AuthMessage(trusted: _weTrustPeer));
      await for (final record in connection.records) {
        switch (record) {
          case ControlRecord(:final message):
            await _handle(ControlMessage.decode(message));
          case ChunkRecord(:final transferId, :final data):
            await _handleChunk(transferId, data);
        }
        if (_phase == _Phase.closed) {
          break;
        }
      }
      if (_phase != _Phase.closed) {
        node.log?.call('connection to $peerId closed by the other side');
      }
    } catch (error) {
      // Protocol errors and broken connections end the session. Everything
      // in progress is cleaned up below; queued messages stay queued.
      node.log?.call('connection to $peerId ended: $error');
    } finally {
      await close();
    }
  }

  void _checkAlive() {
    // Measured where data arrives, not where it is handled: this side may be
    // busy for a while, for example waiting for the hash of a large file
    // (D-22).
    final silence = connection.silence;
    if (silence > node.timings.idleTimeout) {
      node.log?.call('connection to $peerId timed out after ${silence.inSeconds} s of silence');
      unawaited(close());
      return;
    }
    final now = DateTime.now();
    if (now.difference(_lastSent) >= node.timings.pingInterval) {
      unawaited(_send(const PingMessage()).catchError((Object _) {}));
    }
  }

  Future<void> _send(ControlMessage message) {
    _lastSent = DateTime.now();
    return connection.sendControl(message);
  }

  Future<void> _handle(ControlMessage message) async {
    switch (message) {
      case PingMessage():
        await _send(const PongMessage());
      case PongMessage():
      case UnknownMessage():
        break;
      case NameMessage(:final name):
        // Only a paired device's name is shown and stored; before that the
        // pairing dialog keeps the name it started with.
        if (_phase == _Phase.ready && name.trim().isNotEmpty) {
          remoteName = name;
          final trusted = node.trustStore[peerId];
          if (trusted != null) {
            await node.trustStore.put(trusted.copyWith(name: name));
          }
          node._notify();
        }
      case AuthMessage(:final trusted):
        if (_phase != _Phase.auth || _peerTrustsUs != null) {
          throw ProtocolException('unexpected auth');
        }
        _peerTrustsUs = trusted;
        if (trusted && _weTrustPeer) {
          await _becomeReady();
        } else {
          await _startPairing();
        }
      case PairCommitMessage():
      case PairNonceMessage():
      case PairRevealMessage():
      case PairConfirmMessage():
        if (_phase != _Phase.pairing) {
          throw ProtocolException('pairing message outside pairing');
        }
        await _handlePairing(message);
      case TextMessage():
      case FileOfferMessage():
      case FileAcceptMessage():
      case FileEndMessage():
      case FileCancelMessage():
      case AckMessage():
      case FailMessage():
        if (_phase != _Phase.ready) {
          throw ProtocolException('${message.type} before pairing completed');
        }
        await _handleChat(message);
    }
  }

  // ---- Pairing -------------------------------------------------------------

  Future<void> _startPairing() async {
    if (!manual && connection.isInitiator) {
      // An automatic reconnect found that the peer no longer trusts us (it
      // was reset or unpaired). Do not pop up a pairing dialog unasked, and
      // do not keep knocking: wait the longest backoff before trying again.
      node._nextAttempt[peerId] = DateTime.now().add(node.timings.maxBackoff);
      await close();
      return;
    }
    _phase = _Phase.pairing;
    _pairing.timeout = Timer(node.timings.pairingTimeout, () => unawaited(_timeOutPairing()));
    node._notify();
    if (!connection.isInitiator) {
      // Responder commits to its nonce first.
      final nonce = _pairing.ownNonce = randomBytes(pairingNonceLength);
      await _send(PairCommitMessage(await pairingCommitment(nonce)));
    }
  }

  Future<void> _timeOutPairing() async {
    if (_phase != _Phase.pairing) {
      return;
    }
    try {
      await _send(const PairConfirmMessage(accepted: false, timedOut: true));
    } catch (_) {
      // The connection broke; the outcome is the same.
    }
    await _finishPairing(PairingStatus.timedOut);
  }

  Future<void> _handlePairing(ControlMessage message) async {
    final state = _pairing;
    switch (message) {
      case PairConfirmMessage(timedOut: true):
        await _finishPairing(PairingStatus.timedOut);
      case PairCommitMessage(:final commitment) when connection.isInitiator && state.peerCommitment == null:
        state.peerCommitment = commitment;
        final nonce = state.ownNonce = randomBytes(pairingNonceLength);
        await _send(PairNonceMessage(nonce));
      case PairNonceMessage(:final nonce) when !connection.isInitiator && state.peerNonce == null:
        state.peerNonce = nonce;
        await _send(PairRevealMessage(state.ownNonce!));
        await _showCode(initiatorNonce: nonce, responderNonce: state.ownNonce!);
      case PairRevealMessage(:final nonce)
          when connection.isInitiator && state.peerCommitment != null && state.peerNonce == null:
        if (!constantTimeEquals(await pairingCommitment(nonce), state.peerCommitment!)) {
          throw ProtocolException('pairing commitment does not match');
        }
        state.peerNonce = nonce;
        await _showCode(initiatorNonce: state.ownNonce!, responderNonce: nonce);
      case PairConfirmMessage(:final accepted) when state.request != null && state.remoteAnswer == null:
        state.remoteAnswer = accepted;
        await _evaluatePairing();
      default:
        throw ProtocolException('unexpected ${message.type}');
    }
  }

  Future<void> _showCode({required List<int> initiatorNonce, required List<int> responderNonce}) async {
    final code = await pairingCode(
      handshakeHash: connection.handshakeHash,
      initiatorNonce: initiatorNonce,
      responderNonce: responderNonce,
    );
    _pairing.request = PairingRequest(
      peerId: peerId,
      peerName: connection.remoteHello.name,
      platform: connection.remoteHello.platform,
      code: code,
      incoming: !manual,
      respond: (accepted) => unawaited(_answer(accepted)),
    );
    node._emitPairing(_pairing.request!);
  }

  Future<void> _answer(bool accepted) async {
    if (_phase != _Phase.pairing || _pairing.localAnswer != null) {
      return;
    }
    _pairing.localAnswer = accepted;
    try {
      await _send(PairConfirmMessage(accepted: accepted));
    } catch (_) {
      // The connection broke; close() reports the failure.
    }
    await _evaluatePairing();
  }

  Future<void> _evaluatePairing() async {
    final local = _pairing.localAnswer;
    final remote = _pairing.remoteAnswer;
    if (local == false || remote == false) {
      await _finishPairing(PairingStatus.failed);
    } else if (local == true && remote == true) {
      await node._onPaired(this);
      await _finishPairing(PairingStatus.succeeded);
    } else {
      node._notify();
    }
  }

  Future<void> _finishPairing(PairingStatus status) async {
    _pairing.timeout?.cancel();
    final request = _pairing.request;
    if (request != null && !request.isFinished) {
      request.status = status;
      node._emitPairing(request);
    }
    if (status == PairingStatus.succeeded) {
      await _becomeReady();
    } else if (_phase != _Phase.closed) {
      await close();
    }
  }

  Future<void> _becomeReady() async {
    _phase = _Phase.ready;
    await node._onReady(this);
  }

  // ---- Chat ----------------------------------------------------------------

  Future<void> sendText(ChatEntry entry) async {
    try {
      await _send(TextMessage(id: entry.id, sentAt: entry.timestamp.millisecondsSinceEpoch, text: entry.text ?? ''));
    } catch (_) {
      // Stays queued and is sent again on the next connection.
    }
  }

  /// Waits for the peer's [FileAcceptMessage] for [entryId]. Completes with a
  /// [FileCancelMessage] when the transfer is canceled here meanwhile.
  Future<ControlMessage> awaitStart(String entryId) {
    final completer = _awaitingStart[entryId] = Completer<ControlMessage>();
    return completer.future;
  }

  void stopWaitingForStart(String entryId) => _awaitingStart.remove(entryId)?.complete(FileCancelMessage(id: entryId));

  /// Waits for the peer's [AckMessage] or [FailMessage] for [entryId].
  Future<ControlMessage> awaitAnswer(String entryId) {
    final completer = _awaitingAnswer[entryId] = Completer<ControlMessage>();
    return completer.future;
  }

  Future<void> sendFileMessage(ControlMessage message) => _send(message);

  /// Tells the peer this device's new name (D-23).
  Future<void> sendName(String name) async {
    try {
      await _send(NameMessage(name));
    } catch (_) {
      // Connection gone; the next one carries the name in its hello.
    }
  }

  Future<void> sendChunk(Uint8List transferId, List<int> data) {
    _lastSent = DateTime.now();
    return connection.sendChunk(transferId, data);
  }

  Future<void> _handleChat(ControlMessage message) async {
    switch (message) {
      case TextMessage(:final id, :final sentAt, :final text):
        final known = await node.history.find(peerId, id);
        if (known == null) {
          final entry = ChatEntry(
            id: id,
            peerId: peerId,
            outgoing: false,
            kind: EntryKind.text,
            timestamp: DateTime.fromMillisecondsSinceEpoch(sentAt),
            status: EntryStatus.received,
            text: text,
          );
          await node._update(entry);
          node._emitReceived(entry);
        }
        // Acknowledge duplicates too: the first ack may have been lost.
        await _send(AckMessage(id: id));
      case FileOfferMessage(:final id):
        final finishing = node._finishing[id];
        if (finishing == null) {
          await _startIncoming(message);
        } else {
          // The same file arrived on an earlier connection and is still
          // being checked: answer once that is done, as a duplicate.
          unawaited(finishing.then((_) => _startIncoming(message)).catchError((Object _) {}));
        }
      case FileAcceptMessage(:final id):
        _awaitingStart.remove(id)?.complete(message);
      case FileEndMessage(:final id):
        if (_duplicates.remove(id)) {
          await _send(AckMessage(id: id));
        } else if (_incoming.remove(id) case final incoming?) {
          // Hashing and storing a large file takes a while; meanwhile this
          // connection keeps answering, so it is not dropped as silent.
          final done = _finishIncoming(incoming, message).catchError((Object error) {
            node.log?.call('finishing $id: $error');
          });
          node._finishing[id] = done;
          unawaited(done.whenComplete(() => node._finishing.remove(id)));
        }
      case FileCancelMessage(:final id):
        final pending = _pending.remove(id);
        if (pending != null) {
          await node._update(pending.$2.copyWith(status: EntryStatus.canceled));
        } else if (_incoming.containsKey(id)) {
          await cancelIncoming(id, notifyPeer: false);
        } else {
          node._lane(peerId).cancel(id, byPeer: true);
          _awaitingAnswer.remove(id)?.complete(message);
        }
      case AckMessage(:final id):
        final waiter = _awaitingAnswer.remove(id);
        if (waiter != null) {
          waiter.complete(message);
        } else {
          final entry = await node.history.find(peerId, id);
          if (entry != null && entry.outgoing && entry.status == EntryStatus.queued) {
            await node._update(entry.copyWith(status: EntryStatus.delivered));
          }
        }
      case FailMessage(:final id):
        final waiter = _awaitingAnswer.remove(id);
        if (waiter != null) {
          waiter.complete(message);
        } else {
          final entry = await node.history.find(peerId, id);
          if (entry != null && entry.outgoing && !entry.isFinished) {
            await node._update(entry.copyWith(status: EntryStatus.failed, failReason: message.reason));
          }
        }
      default:
        break;
    }
  }

  // ---- Incoming files ------------------------------------------------------

  Future<void> _startIncoming(FileOfferMessage offer) async {
    final known = await node.history.find(peerId, offer.id);
    if (known != null && known.status == EntryStatus.received) {
      // Already have it (our ack was lost). A sender that can resume skips the
      // data; an older one sends it again, and it is ignored. Either way it
      // gets a fresh ack at the end.
      _duplicates.add(offer.id);
      await _send(FileAcceptMessage(id: offer.id, from: offer.resumable ? offer.size : 0));
      return;
    }
    final name = sanitizeFileName(offer.name);
    final entry = ChatEntry(
      id: offer.id,
      peerId: peerId,
      outgoing: false,
      kind: EntryKind.file,
      timestamp: DateTime.fromMillisecondsSinceEpoch(offer.sentAt),
      status: EntryStatus.transferring,
      fileName: name,
      fileSize: offer.size,
    );
    // A file whose first part already arrived was accepted before; it is not
    // asked about again.
    if (node._acceptFilesWithoutAsking() || (offer.resumable && await (await _partOf(offer.id)).exists())) {
      await _receive(offer, entry, announced: false);
      return;
    }
    final waiting = entry.copyWith(status: EntryStatus.waiting);
    _pending[offer.id] = (offer, waiting);
    await node._update(waiting);
    // Counts as unread, so the person notices that a file waits for them.
    node._emitReceived(waiting);
  }

  /// The person accepted a waiting file.
  Future<void> acceptPending(String id) async {
    final pending = _pending.remove(id);
    if (pending == null || _phase != _Phase.ready) {
      return;
    }
    final (offer, entry) = pending;
    await _receive(offer, entry.copyWith(status: EntryStatus.transferring), announced: true);
  }

  /// The person declined a waiting file. Returns false when it was not
  /// waiting on this connection.
  Future<bool> declinePending(String id) async {
    final pending = _pending.remove(id);
    if (pending == null) {
      return false;
    }
    await node._update(pending.$2.copyWith(status: EntryStatus.failed, failReason: FailReason.declined));
    try {
      await _send(FailMessage(id: id, reason: FailReason.declined));
    } catch (_) {
      // Connection already gone; the sender asks again next time.
    }
    return true;
  }

  /// Where the data of an incoming file is collected until it is complete.
  Future<File> _partOf(String id) async {
    final directory = await node.downloadDirectory();
    return File('${directory.path}${Platform.pathSeparator}.duo-$id.part');
  }

  /// Opens the partial file and tells the sender to start, or to continue
  /// after the bytes an interrupted transfer left (decision D-22).
  Future<void> _receive(FileOfferMessage offer, ChatEntry entry, {required bool announced}) async {
    var current = entry;
    try {
      final directory = await node.downloadDirectory();
      await directory.create(recursive: true);
      final part = await _partOf(offer.id);
      final kept = offer.resumable && await part.exists() ? await part.length() : 0;
      final from = kept <= offer.size ? kept : 0;
      final sink = await part.open(mode: from > 0 ? FileMode.append : FileMode.write);
      final incoming = _IncomingFile(offer, current, directory, part, sink)..announced = announced;
      if (from > 0) {
        incoming.received = from;
      }
      _incoming[offer.id] = incoming;
      await node._update(current);
      node._setProgress(offer.id, TransferProgress(from, offer.size));
      await _send(FileAcceptMessage(id: offer.id, from: from));
    } on FileSystemException {
      current = current.copyWith(status: EntryStatus.failed, failReason: FailReason.storage);
      await node._update(current);
      await _send(FailMessage(id: offer.id, reason: FailReason.storage));
    }
  }

  Future<void> _handleChunk(Uint8List transferId, Uint8List data) async {
    if (_phase != _Phase.ready) {
      throw ProtocolException('file data before pairing completed');
    }
    final id = messageIdFromBytes(transferId);
    final incoming = _incoming[id];
    if (incoming == null) {
      return; // A duplicate, canceled or unknown; the data is dropped.
    }
    incoming.received += data.length;
    if (incoming.received > incoming.offer.size) {
      await _failIncoming(incoming, FailReason.size);
      return;
    }
    try {
      await incoming.write(data);
    } on FileSystemException {
      await _failIncoming(incoming, FailReason.storage);
      return;
    }
    final now = DateTime.now();
    if (now.difference(incoming.lastProgress) >= node.timings.progressInterval) {
      incoming.lastProgress = now;
      node._setProgress(id, TransferProgress(incoming.received, incoming.offer.size));
    }
  }

  Future<void> _finishIncoming(_IncomingFile incoming, FileEndMessage end) async {
    final List<int> digest;
    try {
      await incoming.closeSink();
      // Hashed once, when complete, so a transfer continued after breaks
      // costs nothing extra (decision D-22).
      digest = await sha256OfFile(incoming.part.path);
    } on FileSystemException {
      await _failIncoming(incoming, FailReason.storage, alreadyRemoved: true);
      return;
    }
    if (incoming.received != incoming.offer.size) {
      await _failIncoming(incoming, FailReason.size, alreadyRemoved: true);
      return;
    }
    if (!constantTimeEquals(digest, end.sha256)) {
      await _failIncoming(incoming, FailReason.checksum, alreadyRemoved: true);
      return;
    }
    File? target;
    try {
      target = await createUniqueFile(incoming.directory, incoming.entry.fileName!);
      await incoming.part.rename(target.path);
      final published = await node.publishReceivedFile?.call(target);
      final entry = incoming.entry.copyWith(
        status: EntryStatus.received,
        path: published ?? target.path,
        fileName: target.uri.pathSegments.last,
      );
      node._setProgress(end.id, null);
      await node._update(entry);
      if (!incoming.announced) {
        node._emitReceived(entry);
      }
      await _send(AckMessage(id: end.id));
    } on FileSystemException {
      try {
        await target?.delete();
      } on FileSystemException {
        // Never created, or already gone.
      }
      await _failIncoming(incoming, FailReason.storage, alreadyRemoved: true);
    }
  }

  Future<void> _failIncoming(_IncomingFile incoming, String reason, {bool alreadyRemoved = false}) async {
    if (!alreadyRemoved) {
      _incoming.remove(incoming.offer.id);
    }
    await incoming.discard();
    node._setProgress(incoming.offer.id, null);
    await node._update(incoming.entry.copyWith(status: EntryStatus.failed, failReason: reason));
    await _send(FailMessage(id: incoming.offer.id, reason: reason));
  }

  Future<void> cancelIncoming(String entryId, {required bool notifyPeer}) async {
    if (_pending.containsKey(entryId)) {
      await declinePending(entryId);
      return;
    }
    _duplicates.remove(entryId);
    final incoming = _incoming.remove(entryId);
    if (incoming == null) {
      return;
    }
    await incoming.discard();
    node._setProgress(entryId, null);
    await node._update(incoming.entry.copyWith(status: EntryStatus.canceled));
    if (notifyPeer) {
      try {
        await _send(FileCancelMessage(id: entryId));
      } catch (_) {
        // Connection already gone.
      }
    }
  }

  // ---- Shutdown ------------------------------------------------------------

  Future<void>? _closing;

  /// Ends the session. Every caller waits for the same, complete shutdown,
  /// so partial files are closed when the node is stopped.
  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    final wasPairing = _phase == _Phase.pairing;
    _phase = _Phase.closed;
    _keepAlive?.cancel();
    _pairing.timeout?.cancel();
    if (wasPairing) {
      final request = _pairing.request;
      if (request != null && !request.isFinished) {
        request.status = PairingStatus.failed;
        node._emitPairing(request);
      }
    }
    for (final waiter in _awaitingAnswer.values) {
      waiter.completeError(const SocketException('connection closed'));
    }
    _awaitingAnswer.clear();
    for (final waiter in _awaitingStart.values) {
      waiter.completeError(const SocketException('connection closed'));
    }
    _awaitingStart.clear();
    for (final (_, entry) in _pending.values.toList()) {
      // The sender offers it again on the next connection, and the person is
      // asked again.
      await node._update(entry.copyWith(status: EntryStatus.failed, failReason: FailReason.connection));
    }
    _pending.clear();
    for (final incoming in _incoming.values.toList()) {
      // A sender that can resume continues where this stopped, so the data
      // stays (decision D-22); other senders start over and it is replaced.
      try {
        await incoming.closeSink();
      } on FileSystemException {
        // Already closed.
      }
      node._setProgress(incoming.offer.id, null);
      await node._update(incoming.entry.copyWith(status: EntryStatus.failed, failReason: FailReason.connection));
    }
    _incoming.clear();
    _duplicates.clear();
    await connection.close();
    node._notify();
  }
}

/// A file being received.
class _IncomingFile {
  _IncomingFile(this.offer, this.entry, this.directory, this.part, this.sink);

  final FileOfferMessage offer;
  final ChatEntry entry;
  final Directory directory;

  /// Data is written to a hidden `.part` file and renamed when complete.
  final File part;
  final RandomAccessFile sink;
  int received = 0;
  DateTime lastProgress = DateTime.fromMillisecondsSinceEpoch(0);

  /// Whether the app was already told about this file while it waited for
  /// approval, so it is not counted as unread twice.
  bool announced = false;
  bool _sinkClosed = false;

  /// File operations run one after another. A cancel from the UI can arrive
  /// while a chunk is being written, and Windows refuses to close or delete
  /// a file with an operation still pending.
  Future<void> _operations = Future.value();

  Future<void> _serialized(Future<void> Function() operation) {
    final result = _operations.then((_) => operation());
    _operations = result.catchError((Object _) {});
    return result;
  }

  Future<void> write(List<int> data) => _serialized(() async {
    if (!_sinkClosed) {
      await sink.writeFrom(data);
    }
  });

  Future<void> closeSink() => _serialized(() async {
    if (!_sinkClosed) {
      _sinkClosed = true;
      await sink.close();
    }
  });

  /// Closes and deletes the partial file.
  Future<void> discard() async {
    try {
      await closeSink();
    } on FileSystemException {
      // Already closed.
    }
    await _serialized(() async {
      try {
        if (await part.exists()) {
          await part.delete();
        }
      } on FileSystemException {
        // Left behind; the next start removes `.duo-*.part` files.
      }
    });
  }
}

/// Sends a peer's queued files one at a time, whenever it is online.
class _OutgoingFileLane {
  _OutgoingFileLane(this.node, this.peerId);

  final DuoNode node;
  final String peerId;
  bool _running = false;
  bool _stopped = false;
  Future<void> _current = Future.value();
  final Set<String> _canceled = {};
  final Set<String> _canceledByPeer = {};

  void wake() {
    if (_running || _stopped) {
      return;
    }
    _running = true;
    _current = _run().whenComplete(() => _running = false);
  }

  /// Completes when no file is being sent.
  Future<void> get idle => _current.catchError((Object _) {});

  void stop() => _stopped = true;

  void cancel(String entryId, {bool byPeer = false}) {
    _canceled.add(entryId);
    if (byPeer) {
      _canceledByPeer.add(entryId);
    }
    node._sessions[peerId]?.stopWaitingForStart(entryId);
  }

  void connectionLost() {
    // Nothing to do: the running transfer fails on its next send and the
    // entry goes back to the queue.
  }

  Future<void> _run() async {
    while (!_stopped) {
      final session = node._sessions[peerId];
      if (session == null || !session.isReady) {
        return;
      }
      final entries = await node.history.entries(peerId);
      ChatEntry? next;
      for (final entry in entries) {
        if (entry.outgoing && entry.kind == EntryKind.file && entry.status == EntryStatus.queued) {
          next = entry;
          break;
        }
      }
      if (next == null) {
        return;
      }
      if (_canceled.remove(next.id)) {
        await node._update(next.copyWith(status: EntryStatus.canceled));
        continue;
      }
      if (!await _send(session, next)) {
        return; // Woken again by the next connection.
      }
    }
  }

  /// Sends one file. Returns false when the connection broke and the file
  /// went back to the queue.
  Future<bool> _send(_Session session, ChatEntry entry) async {
    final file = File(entry.path!);
    if (!await file.exists()) {
      await node._update(entry.copyWith(status: EntryStatus.failed, failReason: FailReason.missing));
      return true;
    }
    final size = await file.length();
    final transferId = messageIdBytes(entry.id);
    var current = entry.copyWith(status: EntryStatus.transferring);
    await node._update(current);
    final answer = session.awaitAnswer(entry.id);
    final start = session.awaitStart(entry.id);
    // Mark a possible error as handled now; it is still seen by the awaits
    // below when the transfer gets that far.
    answer.ignore();
    start.ignore();
    RandomAccessFile? reader;
    Timer? hint;
    try {
      await session.sendFileMessage(
        FileOfferMessage(
          id: entry.id,
          sentAt: entry.timestamp.millisecondsSinceEpoch,
          name: entry.fileName ?? 'file',
          size: size,
          resumable: true,
        ),
      );
      // The data follows only once the receiver accepts (D-21).
      var waiting = false;
      hint = Timer(node.timings.approvalHintDelay, () {
        waiting = true;
        unawaited(node._update(current.copyWith(status: EntryStatus.waiting)));
      });
      final go = await Future.any([start, answer]);
      hint.cancel();
      session._awaitingStart.remove(entry.id);
      final from = go is FileAcceptMessage ? go.from : 0;
      if (from > size) {
        // Only a broken receiver asks for that; nothing sensible can follow.
        await session.close();
        throw ProtocolException('file-accept beyond the end of the file');
      }
      if (go is FileAcceptMessage) {
        // Progress shows only once data flows, not while the receiver decides.
        node._setProgress(entry.id, TransferProgress(from, size));
        if (waiting) {
          await node._update(current);
        }
      }
      // Hashed on another isolate while the data goes out, and only once for
      // all attempts at this file (decision D-22).
      final digest = go is FileAcceptMessage ? node._fileHashes.of(file) : null;
      reader = await file.open();
      // The receiver kept the first bytes of an interrupted transfer; they are
      // not sent again.
      await reader.setPosition(from);
      var sent = from;
      var lastProgress = DateTime.now();
      while (go is FileAcceptMessage && sent < size) {
        if (_canceled.contains(entry.id)) {
          break;
        }
        final chunk = await reader.read(min(maxChunkDataLength, size - sent));
        if (chunk.isEmpty) {
          break; // The file shrank while being sent; the receiver reports it.
        }
        await session.sendChunk(transferId, chunk);
        sent += chunk.length;
        final now = DateTime.now();
        if (now.difference(lastProgress) >= node.timings.progressInterval) {
          lastProgress = now;
          node._setProgress(entry.id, TransferProgress(sent, size));
        }
      }
      if (_canceled.remove(entry.id)) {
        if (!_canceledByPeer.remove(entry.id)) {
          await session.sendFileMessage(FileCancelMessage(id: entry.id));
        }
        session._awaitingAnswer.remove(entry.id);
        current = current.copyWith(status: EntryStatus.canceled);
      } else if (go is! FileAcceptMessage) {
        // Declined, or the receiver could not store it.
        current = switch (go) {
          FailMessage(:final reason) => current.copyWith(status: EntryStatus.failed, failReason: reason),
          _ => current.copyWith(status: EntryStatus.canceled),
        };
      } else {
        await session.sendFileMessage(FileEndMessage(id: entry.id, sha256: await digest!));
        final reply = await answer;
        current = switch (reply) {
          AckMessage() => current.copyWith(status: EntryStatus.delivered),
          FailMessage(:final reason) => current.copyWith(status: EntryStatus.failed, failReason: reason),
          FileCancelMessage() => current.copyWith(status: EntryStatus.canceled),
          _ => current.copyWith(status: EntryStatus.failed),
        };
      }
    } catch (error) {
      // Connection lost: back to the queue, continued on the next connection
      // (decision D-22). A transfer canceled meanwhile stays canceled.
      node.log?.call('sending ${entry.id} stopped: $error');
      current = _canceled.remove(entry.id)
          ? current.copyWith(status: EntryStatus.canceled)
          : current.copyWith(status: EntryStatus.queued);
    } finally {
      hint?.cancel();
      session._awaitingStart.remove(entry.id);
      await reader?.close();
      node._setProgress(entry.id, null);
    }
    if (current.status != EntryStatus.queued) {
      node._fileHashes.forget(file);
    }
    await node._update(current);
    return current.status != EntryStatus.queued;
  }
}
