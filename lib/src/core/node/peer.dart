/// How this device is connected to a peer right now.
enum PeerLink {
  /// Not connected.
  offline,

  /// Opening a connection or running the handshake.
  connecting,

  /// Connected; the people on both devices are comparing pairing codes.
  pairing,

  /// Connected and paired; messages flow.
  online,
}

/// A device shown in the device list: paired, nearby, or both.
class PeerInfo {
  const PeerInfo({
    required this.id,
    required this.name,
    required this.platform,
    this.form = '',
    required this.paired,
    required this.nearby,
    required this.link,
  });

  final String id;
  final String name;

  /// Operating system name as reported by the device, for example `android`.
  final String platform;

  /// Phone, tablet or computer (see `DeviceForm`); empty when unknown.
  final String form;

  /// Whether this device is in the trust store.
  final bool paired;

  /// Whether the device's beacons are currently being received.
  final bool nearby;
  final PeerLink link;

  bool get isOnline => link == PeerLink.online;
}

/// Progress of a file transfer in either direction.
class TransferProgress {
  const TransferProgress(this.bytesDone, this.bytesTotal);

  final int bytesDone;
  final int bytesTotal;

  double get fraction => bytesTotal == 0 ? 1 : bytesDone / bytesTotal;
}

/// Where a pairing stands.
enum PairingStatus {
  /// Waiting for the people to compare and confirm the code.
  waiting,

  /// Both confirmed; the devices are now paired.
  succeeded,

  /// One side declined, the codes did not match, or the connection broke.
  failed,

  /// Nobody answered in time.
  timedOut,
}

/// A pairing in progress, shown to the person as a dialog with the code.
class PairingRequest {
  PairingRequest({
    required this.peerId,
    required this.peerName,
    required this.platform,
    required this.code,
    required this.incoming,
    required this._respond,
  });

  final String peerId;
  final String peerName;
  final String platform;

  /// Six digits; must be the same on both screens.
  final String code;

  /// Whether the other device started the pairing.
  final bool incoming;

  final void Function(bool accepted) _respond;

  PairingStatus status = PairingStatus.waiting;

  /// Whether the person on this device has confirmed.
  bool locallyAccepted = false;

  bool get isFinished => status != PairingStatus.waiting;

  /// The person confirmed that the codes match.
  void accept() {
    if (!isFinished && !locallyAccepted) {
      locallyAccepted = true;
      _respond(true);
    }
  }

  /// The person declined or the codes differ.
  void reject() {
    if (!isFinished) {
      _respond(false);
    }
  }
}
