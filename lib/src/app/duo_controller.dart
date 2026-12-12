import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/history/chat_entry.dart';
import '../core/node/node_api.dart';
import '../core/node/peer.dart';
import 'settings.dart';

/// Connects the node to the widgets: keeps the selected conversation loaded,
/// counts unread messages and copies incoming text when asked to.
class DuoController extends ChangeNotifier {
  DuoController({required this.node, required this.settings}) {
    _subscriptions = [node.changes.listen((_) => unawaited(_refresh())), node.received.listen(_onReceived)];
  }

  final NodeApi node;
  final AppSettings settings;
  late final List<StreamSubscription<Object?>> _subscriptions;

  String? _selectedPeerId;
  List<ChatEntry> _entries = const [];
  final Map<String, int> _unread = {};
  bool _disposed = false;
  int _loadGeneration = 0;

  /// Called with the sender when received text was copied to the clipboard.
  void Function(PeerInfo peer)? onAutoCopied;

  List<PeerInfo> get peers => node.peers;
  List<PeerInfo> get pairedPeers => [
    for (final p in node.peers)
      if (p.paired) p,
  ];
  List<PeerInfo> get nearbyPeers => [
    for (final p in node.peers)
      if (!p.paired) p,
  ];

  String? get selectedPeerId => _selectedPeerId;
  PeerInfo? get selectedPeer => _selectedPeerId == null ? null : node.peer(_selectedPeerId!);

  /// The selected conversation, oldest first.
  List<ChatEntry> get entries => _entries;

  int unreadCount(String peerId) => _unread[peerId] ?? 0;

  TransferProgress? progressOf(String entryId) => node.progressOf(entryId);

  Future<void> select(String? peerId) async {
    _selectedPeerId = peerId;
    _entries = const [];
    if (peerId != null) {
      _unread.remove(peerId);
    }
    _notify();
    await _refresh();
  }

  Future<void> _refresh() async {
    final peerId = _selectedPeerId;
    if (peerId != null) {
      final generation = ++_loadGeneration;
      final loaded = await node.entries(peerId);
      // A newer refresh or another selection may have finished first.
      if (generation != _loadGeneration || peerId != _selectedPeerId) {
        return;
      }
      _entries = loaded;
    }
    _notify();
  }

  void _onReceived(ChatEntry entry) {
    if (entry.peerId != _selectedPeerId) {
      _unread[entry.peerId] = (_unread[entry.peerId] ?? 0) + 1;
    }
    if (settings.autoCopy && entry.kind == EntryKind.text && entry.text != null) {
      unawaited(Clipboard.setData(ClipboardData(text: entry.text!)));
      final peer = node.peer(entry.peerId);
      if (peer != null) {
        onAutoCopied?.call(peer);
      }
    }
    _notify();
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    super.dispose();
  }
}
