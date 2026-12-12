import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../l10n/generated/app_localizations.dart';
import '../app/app.dart';
import '../core/node/peer.dart';
import 'chat_view.dart';
import 'device_list.dart';
import 'logo.dart';

/// Screens at least this wide show the device list and the conversation
/// side by side.
const double wideLayoutBreakpoint = 720;

/// The device list and the selected conversation: side by side on wide
/// screens, as two pages on phones.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    DuoScope.of(context).controller.onAutoCopied = (PeerInfo peer) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(AppLocalizations.of(context).copiedFrom(peer.name))));
      }
    };
  }

  @override
  Widget build(BuildContext context) {
    final controller = DuoScope.of(context).controller;
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= wideLayoutBreakpoint;
        return ListenableBuilder(
          listenable: controller,
          builder: (context, _) {
            final selected = controller.selectedPeer;
            if (wide) {
              return Scaffold(
                body: SafeArea(
                  child: Row(
                    children: [
                      const SizedBox(width: 320, child: DeviceListPane()),
                      const VerticalDivider(width: 1),
                      Expanded(
                        child: selected == null || !selected.paired
                            ? const _NothingSelected()
                            : ChatView(key: ValueKey(selected.id), peerId: selected.id, showBackButton: false),
                      ),
                    ],
                  ),
                ),
              );
            }
            return PopScope(
              canPop: selected == null,
              onPopInvokedWithResult: (didPop, _) {
                if (!didPop) {
                  unawaited(controller.select(null));
                }
              },
              child: Scaffold(
                body: SafeArea(
                  child: selected == null || !selected.paired
                      ? const DeviceListPane()
                      : ChatView(key: ValueKey(selected.id), peerId: selected.id, showBackButton: true),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _NothingSelected extends StatelessWidget {
  const _NothingSelected();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Opacity(opacity: 0.85, child: DuoLogo(size: 72)),
          const SizedBox(height: 16),
          Text(
            AppLocalizations.of(context).selectDevice,
            style: theme.textTheme.bodyLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
