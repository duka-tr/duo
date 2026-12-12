import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../l10n/generated/app_localizations.dart';
import '../app/app.dart';
import '../core/node/peer.dart';
import 'connect_dialog.dart';
import 'formatting.dart';
import 'logo.dart';
import 'settings_screen.dart';

/// Paired devices first, then nearby devices that can be paired.
class DeviceListPane extends StatelessWidget {
  const DeviceListPane({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = DuoScope.of(context).controller;
    // Listens itself: as a const widget it is not rebuilt with its parent.
    return ListenableBuilder(listenable: controller, builder: (context, _) => _build(context));
  }

  Widget _build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final controller = DuoScope.of(context).controller;
    final paired = controller.pairedPeers;
    final nearby = controller.nearbyPeers;
    return Column(
      children: [
        _Header(),
        Expanded(
          child: paired.isEmpty && nearby.isEmpty
              ? const _Searching()
              : ListView(
                  key: const Key('device-list'),
                  children: [
                    if (paired.isNotEmpty) ...[
                      _SectionTitle(l10n.pairedDevices),
                      for (final peer in paired) _PairedTile(peer: peer),
                    ],
                    if (nearby.isNotEmpty) ...[
                      _SectionTitle(l10n.nearbyDevices, subtitle: l10n.nearbyHint),
                      for (final peer in nearby) _NearbyTile(peer: peer),
                    ],
                  ],
                ),
        ),
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.all(8),
          child: TextButton.icon(
            key: const Key('connect-by-address'),
            onPressed: () => showConnectDialog(context),
            icon: const Icon(Icons.lan_outlined),
            label: Text(l10n.connectByAddress),
          ),
        ),
      ],
    );
  }
}

class _Header extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
      child: Row(
        children: [
          const DuoLogo(size: 32),
          const SizedBox(width: 12),
          Expanded(child: Text(l10n.appTitle, style: Theme.of(context).textTheme.titleLarge)),
          IconButton(
            key: const Key('open-settings'),
            tooltip: l10n.settings,
            icon: const Icon(Icons.settings_outlined),
            onPressed: () =>
                Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SettingsScreen())),
          ),
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title, {this.subtitle});

  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary)),
          if (subtitle != null)
            Text(subtitle!, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        ],
      ),
    );
  }
}

class _PairedTile extends StatelessWidget {
  const _PairedTile({required this.peer});

  final PeerInfo peer;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scope = DuoScope.of(context);
    final controller = scope.controller;
    final unread = controller.unreadCount(peer.id);
    final colors = Theme.of(context).colorScheme;
    return ListTile(
      key: Key('peer-${peer.id}'),
      selected: controller.selectedPeerId == peer.id,
      leading: Stack(
        clipBehavior: Clip.none,
        children: [
          Icon(deviceIcon(peer.form, peer.platform)),
          Positioned(
            right: -2,
            bottom: -2,
            child: Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: peer.isOnline ? Colors.green : colors.outline,
                border: Border.all(color: colors.surface, width: 1.5),
              ),
            ),
          ),
        ],
      ),
      title: Text(peer.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(linkLabel(peer, l10n)),
      trailing: unread == 0 ? null : Badge(label: Text('$unread')),
      onTap: () => controller.select(peer.id),
    );
  }
}

class _NearbyTile extends StatelessWidget {
  const _NearbyTile({required this.peer});

  final PeerInfo peer;

  Future<void> _pair(BuildContext context) async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await DuoScope.of(context).node.pair(peer.id);
    } catch (_) {
      messenger.showSnackBar(SnackBar(content: Text(l10n.pairingStartFailed(peer.name))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final busy = peer.link != PeerLink.offline;
    return ListTile(
      key: Key('nearby-${peer.id}'),
      leading: Icon(deviceIcon(peer.form, peer.platform)),
      title: Text(peer.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(busy ? linkLabel(peer, l10n) : l10n.statusNearby),
      trailing: busy
          ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
          : OutlinedButton(onPressed: () => unawaited(_pair(context)), child: Text(l10n.pairAction)),
      onTap: busy ? null : () => unawaited(_pair(context)),
    );
  }
}

class _Searching extends StatelessWidget {
  const _Searching();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox.square(dimension: 28, child: CircularProgressIndicator(strokeWidth: 2.5)),
            const SizedBox(height: 20),
            Text(l10n.searchingTitle, style: theme.textTheme.titleMedium, textAlign: TextAlign.center),
            const SizedBox(height: 8),
            Text(
              l10n.searchingHelp,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}
