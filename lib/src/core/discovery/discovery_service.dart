import 'dart:async';
import 'dart:io';

import 'beacon.dart';

/// UDP port Duo devices listen on for beacons.
const int defaultDiscoveryPort = 47410;

/// Multicast group Duo beacons are sent to (organization-local scope).
final InternetAddress discoveryMulticastGroup = InternetAddress('239.255.77.68');

/// A place beacons are sent to.
class BeaconTarget {
  const BeaconTarget(this.address, this.port);

  final InternetAddress address;
  final int port;

  @override
  String toString() => '${address.address}:$port';
}

/// A device seen on the network, with the address its beacon came from.
class DiscoveredDevice {
  const DiscoveredDevice({
    required this.beacon,
    required this.address,
    required this.lastSeen,
    this.discoveryPort = defaultDiscoveryPort,
  });

  final Beacon beacon;
  final InternetAddress address;
  final DateTime lastSeen;

  /// The UDP port its beacons came from, where it listens for beacons.
  final int discoveryPort;

  String get id => beacon.id;
}

/// Announces this device and keeps a list of devices announcing themselves.
///
/// Beacons go to a multicast group and to the broadcast address, because
/// some networks block one or the other. When an unknown device is heard,
/// a unicast reply is sent to it straight away, so two devices find each
/// other within moments instead of waiting for the next interval.
///
/// Every interval, each visible device also gets a beacon directly. Many
/// routers pass broadcasts from Wi-Fi to cable but not the other way; as
/// long as one direction works, both devices keep seeing each other.
class DiscoveryService {
  DiscoveryService({
    required this._beacon,
    this.port = defaultDiscoveryPort,
    List<BeaconTarget>? targets,
    this.interval = const Duration(seconds: 5),
    this.expiry = const Duration(seconds: 16),
    this.joinMulticast = true,
    DateTime Function()? clock,
  }) : targets =
           targets ??
           [BeaconTarget(discoveryMulticastGroup, port), BeaconTarget(InternetAddress('255.255.255.255'), port)],
       _clock = clock ?? DateTime.now;

  final Beacon Function() _beacon;

  /// UDP port to listen on. Zero picks a free port (tests).
  final int port;

  /// Where periodic beacons are sent.
  final List<BeaconTarget> targets;
  final Duration interval;

  /// A device disappears from [devices] when no beacon arrived for this long.
  final Duration expiry;

  /// Whether to join [discoveryMulticastGroup]. Tests on loopback turn it off.
  final bool joinMulticast;
  final DateTime Function() _clock;

  RawDatagramSocket? _socket;
  Timer? _timer;
  final Map<String, DiscoveredDevice> _devices = {};
  final StreamController<List<DiscoveredDevice>> _changes = StreamController.broadcast();

  /// Devices currently visible, keyed by device ID.
  Map<String, DiscoveredDevice> get devices => Map.unmodifiable(_devices);

  /// Emits the visible devices whenever one appears, changes or disappears.
  Stream<List<DiscoveredDevice>> get changes => _changes.stream;

  /// The UDP port actually bound, once started.
  int? get boundPort => _socket?.port ?? _boundPort;

  bool get isRunning => _running;

  bool _running = false;
  int? _boundPort;

  /// Increased by stop(), so a bind still in progress knows it is too late.
  int _generation = 0;

  Future<void> start() async {
    if (_running) {
      return;
    }
    await _bind();
    _running = true;
    announce();
    _timer = Timer.periodic(interval, (_) => unawaited(_tick()));
  }

  Future<void> _tick() async {
    _expire();
    if (_socket == null) {
      // The socket died (see _bind); open a new one.
      try {
        await _bind();
      } on SocketException {
        return; // No network yet; the next tick tries again.
      }
    }
    announce();
  }

  /// Opens the socket on the port bound before, so other devices that know
  /// this device keep reaching it.
  Future<void> _bind() async {
    final generation = _generation;
    final socket = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      _boundPort ?? port,
      reuseAddress: true,
      // SO_REUSEPORT does not exist on Windows.
      reusePort: !Platform.isWindows && port != 0,
    );
    if (generation != _generation) {
      socket.close();
      return;
    }
    socket.broadcastEnabled = true;
    if (joinMulticast) {
      try {
        socket.joinMulticast(discoveryMulticastGroup);
      } on SocketException {
        // No multicast-capable interface (e.g. offline). Broadcast and the
        // periodic retry still work once a network comes up.
      }
    }
    void lost() {
      // Android closes or breaks the sockets of an app in the background.
      // Drop this one; the next tick binds a new one.
      if (identical(_socket, socket)) {
        _socket = null;
        socket.close();
      }
    }

    socket.listen(
      (event) {
        if (event == RawSocketEvent.read) {
          _readAll(socket);
        } else if (event == RawSocketEvent.closed) {
          lost();
        }
      },
      onError: (Object _) => lost(),
      onDone: lost,
    );
    _socket = socket;
    _boundPort = socket.port;
  }

  /// Replaces the socket with a new one on the same port. Android can leave
  /// the socket of an app that was in the background silently deaf, without
  /// any error; the app calls this when it comes back to the foreground.
  Future<void> restart() async {
    if (!_running) {
      return;
    }
    final old = _socket;
    _socket = null;
    old?.close();
    try {
      await _bind();
    } on SocketException {
      // No network; the periodic tick tries again.
    }
    announce();
  }

  /// Closes the socket as Android does to apps in the background. For tests.
  void debugBreakSocket() => _socket?.close();

  void _readAll(RawDatagramSocket socket) {
    Datagram? datagram;
    while ((datagram = socket.receive()) != null) {
      handleDatagram(datagram!.data, datagram.address, datagram.port);
    }
  }

  /// Processes one received datagram. Public for tests.
  ///
  /// Beacons are sent from the socket that also listens, so [fromPort] is
  /// the sender's discovery port and the reply goes straight back to it.
  void handleDatagram(List<int> data, InternetAddress from, int fromPort) {
    final beacon = Beacon.tryDecode(data);
    final own = _beacon();
    if (beacon == null || beacon.id == own.id) {
      return;
    }
    final known = _devices[beacon.id];
    _devices[beacon.id] = DiscoveredDevice(beacon: beacon, address: from, lastSeen: _clock(), discoveryPort: fromPort);
    final changed =
        known == null || known.address != from || known.beacon.port != beacon.port || known.beacon.name != beacon.name;
    if (known == null && !beacon.isReply) {
      _send(own.asReply(), BeaconTarget(from, fromPort));
    }
    if (changed) {
      _emit();
    }
  }

  /// Sends a beacon to every target, and directly to every visible device.
  void announce() {
    final beacon = _beacon();
    for (final target in targets) {
      _send(beacon, target);
    }
    // Marked as replies: a device that does not know us yet adds us without
    // answering, since we already know it.
    final reply = beacon.asReply();
    for (final device in _devices.values) {
      _send(reply, BeaconTarget(device.address, device.discoveryPort));
    }
  }

  void _send(Beacon beacon, BeaconTarget target) {
    final socket = _socket;
    if (socket == null) {
      return;
    }
    try {
      socket.send(beacon.encode(), target.address, target.port);
    } on SocketException {
      // Network unreachable (no Wi-Fi, airplane mode). The next interval
      // tries again.
    }
  }

  void _expire() {
    final now = _clock();
    final before = _devices.length;
    _devices.removeWhere((_, device) => now.difference(device.lastSeen) > expiry);
    if (_devices.length != before) {
      _emit();
    }
  }

  /// Removes stale devices now. Public for tests.
  void expireNow() => _expire();

  void _emit() {
    if (!_changes.isClosed) {
      _changes.add(_devices.values.toList());
    }
  }

  Future<void> stop() async {
    _running = false;
    _generation++;
    _timer?.cancel();
    _timer = null;
    final socket = _socket;
    _socket = null;
    socket?.close();
    _boundPort = null;
    if (_devices.isNotEmpty) {
      _devices.clear();
      _emit();
    }
  }

  Future<void> dispose() async {
    await stop();
    await _changes.close();
  }
}
