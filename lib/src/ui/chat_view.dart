import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../l10n/generated/app_localizations.dart';
import '../app/app.dart';
import '../core/history/chat_entry.dart';
import '../core/node/peer.dart';
import 'composer.dart';
import 'formatting.dart';
import 'message_bubble.dart';

/// One conversation: header, messages and the composer.
class ChatView extends StatelessWidget {
  const ChatView({super.key, required this.peerId, required this.showBackButton});

  final String peerId;
  final bool showBackButton;

  @override
  Widget build(BuildContext context) {
    final controller = DuoScope.of(context).controller;
    return ListenableBuilder(listenable: controller, builder: (context, _) => _build(context));
  }

  Widget _build(BuildContext context) {
    final controller = DuoScope.of(context).controller;
    final peer = controller.selectedPeer;
    if (peer == null) {
      return const SizedBox.shrink();
    }
    final l10n = AppLocalizations.of(context);
    return Column(
      children: [
        _ChatHeader(peer: peer, showBackButton: showBackButton),
        const Divider(height: 1),
        if (peer.link == PeerLink.offline)
          MaterialBanner(
            key: const Key('offline-banner'),
            content: Text(l10n.offlineNotice(peer.name)),
            leading: const Icon(Icons.cloud_off_outlined),
            actions: const [SizedBox.shrink()],
          ),
        Expanded(child: _MessageList(entries: controller.entries)),
        const Divider(height: 1),
        Composer(peerId: peerId),
      ],
    );
  }
}

enum _MenuAction { unpair, clearHistory }

class _ChatHeader extends StatelessWidget {
  const _ChatHeader({required this.peer, required this.showBackButton});

  final PeerInfo peer;
  final bool showBackButton;

  Future<void> _onMenu(BuildContext context, _MenuAction action) async {
    final l10n = AppLocalizations.of(context);
    final scope = DuoScope.of(context);
    final (title, body, confirm) = switch (action) {
      _MenuAction.unpair => (l10n.unpairTitle(peer.name), l10n.unpairBody, l10n.unpair),
      _MenuAction.clearHistory => (l10n.clearHistoryTitle(peer.name), l10n.clearHistoryBody, l10n.delete),
    };
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: Text(l10n.cancel)),
          FilledButton(onPressed: () => Navigator.of(context).pop(true), child: Text(confirm)),
        ],
      ),
    );
    if (confirmed != true) {
      return;
    }
    switch (action) {
      case _MenuAction.unpair:
        await scope.node.forget(peer.id);
        await scope.controller.select(null);
      case _MenuAction.clearHistory:
        await scope.node.clearHistory(peer.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
      child: Row(
        children: [
          if (showBackButton)
            IconButton(
              tooltip: l10n.back,
              icon: const Icon(Icons.arrow_back),
              onPressed: () => DuoScope.of(context).controller.select(null),
            )
          else
            const SizedBox(width: 12),
          Icon(deviceIcon(peer.form, peer.platform)),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(peer.name, style: theme.textTheme.titleMedium, maxLines: 1, overflow: TextOverflow.ellipsis),
                Text(
                  linkLabel(peer, l10n),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: peer.isOnline ? Colors.green.shade700 : theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          PopupMenuButton<_MenuAction>(
            key: const Key('device-menu'),
            tooltip: l10n.deviceMenu,
            onSelected: (action) => unawaited(_onMenu(context, action)),
            itemBuilder: (context) => [
              PopupMenuItem(value: _MenuAction.clearHistory, child: Text(l10n.clearHistory)),
              PopupMenuItem(value: _MenuAction.unpair, child: Text(l10n.unpair)),
            ],
          ),
        ],
      ),
    );
  }
}

class _MessageList extends StatelessWidget {
  const _MessageList({required this.entries});

  final List<ChatEntry> entries;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    if (entries.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            l10n.emptyConversation,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ),
      );
    }
    final locale = Localizations.localeOf(context).toLanguageTag();
    final now = DateTime.now();
    // Newest at the bottom; the list is reversed so it starts there.
    return ListView.builder(
      key: const Key('message-list'),
      reverse: true,
      padding: const EdgeInsets.symmetric(vertical: 12),
      itemCount: entries.length,
      itemBuilder: (context, index) {
        final entry = entries[entries.length - 1 - index];
        final previous = index == entries.length - 1 ? null : entries[entries.length - 2 - index];
        final newDay = previous == null || !DateUtils.isSameDay(previous.timestamp, entry.timestamp);
        return Column(
          children: [
            if (newDay)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  formatDay(entry.timestamp, now, l10n, locale),
                  style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ),
            MessageBubble(key: ValueKey(entry.id), entry: entry),
          ],
        );
      },
    );
  }
}
