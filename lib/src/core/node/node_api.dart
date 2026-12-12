import 'dart:io';

import '../history/chat_entry.dart';
import 'peer.dart';

/// What the app needs from the node. [DuoNode] implements it; widget tests
/// use a fake, so the UI can be tested without sockets or timers.
abstract interface class NodeApi {
  /// This device's ID.
  String get id;

  /// TCP port this device accepts connections on, once started.
  int? get port;

  /// Fires whenever anything visible changed.
  Stream<void> get changes;

  /// Every new pairing, and again each time its status changes.
  Stream<PairingRequest> get pairingUpdates;

  /// Every message or file that arrives, once it is stored.
  Stream<ChatEntry> get received;

  /// Paired and nearby devices.
  List<PeerInfo> get peers;

  PeerInfo? peer(String peerId);

  TransferProgress? progressOf(String entryId);

  Future<List<ChatEntry>> entries(String peerId);

  Future<void> pair(String peerId);

  Future<String?> connectToAddress(InternetAddress address, int port);

  Future<ChatEntry> sendText(String peerId, String text);

  Future<ChatEntry> sendFile(String peerId, File file);

  Future<void> cancelTransfer(String peerId, String entryId);

  Future<void> retry(String peerId, String entryId);

  /// Receives a file that waits for approval.
  Future<void> acceptFile(String peerId, String entryId);

  /// Refuses a file that waits for approval.
  Future<void> declineFile(String peerId, String entryId);

  Future<void> forget(String peerId, {bool clearHistory = false});

  Future<void> clearHistory(String peerId);

  /// Sends a discovery beacon now.
  void announce();

  /// Re-opens the network listeners after the app was in the background.
  Future<void> refreshNetwork();
}
