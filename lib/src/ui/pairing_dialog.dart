import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../l10n/generated/app_localizations.dart';
import '../app/app.dart';
import '../core/node/peer.dart';
import '../core/pairing/pairing_code.dart';

/// Shows a dialog for every pairing, wherever the person is in the app, and
/// a short message when it ends.
class PairingCoordinator extends StatefulWidget {
  const PairingCoordinator({super.key, required this.child});

  final Widget child;

  @override
  State<PairingCoordinator> createState() => _PairingCoordinatorState();
}

class _PairingCoordinatorState extends State<PairingCoordinator> {
  StreamSubscription<PairingRequest>? _subscription;
  final Map<PairingRequest, StreamController<PairingRequest>> _open = {};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _subscription ??= DuoScope.of(context).node.pairingUpdates.listen(_onUpdate);
  }

  void _onUpdate(PairingRequest request) {
    final updates = _open[request];
    if (updates != null) {
      updates.add(request);
      if (request.isFinished) {
        _open.remove(request);
        unawaited(updates.close());
      }
      return;
    }
    if (request.isFinished) {
      // Finished before a dialog was shown (for example, the connection
      // dropped while the code was being computed).
      _showResult(request);
      return;
    }
    // Closed when the pairing finishes (above) or in dispose().
    // ignore: close_sinks
    final controller = StreamController<PairingRequest>.broadcast();
    _open[request] = controller;
    unawaited(_showDialog(request, controller.stream));
  }

  Future<void> _showDialog(PairingRequest request, Stream<PairingRequest> updates) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => PairingDialog(request: request, updates: updates),
    );
    if (!request.isFinished) {
      request.reject();
    }
    if (mounted) {
      _showResult(request);
    }
  }

  void _showResult(PairingRequest request) {
    final l10n = AppLocalizations.of(context);
    final text = switch (request.status) {
      PairingStatus.succeeded => l10n.pairingSucceeded(request.peerName),
      PairingStatus.timedOut => l10n.pairingTimedOut(request.peerName),
      PairingStatus.failed || PairingStatus.waiting => l10n.pairingFailed(request.peerName),
    };
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(text)));
    if (request.status == PairingStatus.succeeded) {
      unawaited(DuoScope.of(context).controller.select(request.peerId));
    }
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    for (final controller in _open.values) {
      unawaited(controller.close());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Shows the six-digit code and asks the person to compare it with the
/// other device. Closes itself when the pairing ends.
class PairingDialog extends StatefulWidget {
  const PairingDialog({super.key, required this.request, required this.updates});

  final PairingRequest request;
  final Stream<PairingRequest> updates;

  @override
  State<PairingDialog> createState() => _PairingDialogState();
}

class _PairingDialogState extends State<PairingDialog> {
  late final StreamSubscription<PairingRequest> _subscription;
  bool _closed = false;

  @override
  void initState() {
    super.initState();
    _subscription = widget.updates.listen((request) {
      if (!mounted) {
        return;
      }
      if (request.isFinished) {
        _close();
      } else {
        setState(() {});
      }
    });
  }

  /// Pops this dialog exactly once. Canceling pops it and then the pairing
  /// reports its end; a second pop would close the screen underneath.
  void _close() {
    if (_closed) {
      return;
    }
    _closed = true;
    Navigator.of(context).pop();
  }

  @override
  void dispose() {
    unawaited(_subscription.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final request = widget.request;
    return AlertDialog(
      title: Text(l10n.pairingTitle(request.peerName)),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (request.incoming) ...[Text(l10n.pairingIncoming(request.peerName)), const SizedBox(height: 12)],
            Text(l10n.pairingCompare(request.peerName)),
            const SizedBox(height: 16),
            Center(
              child: SelectableText(
                formatPairingCode(request.code),
                key: const Key('pairing-code'),
                style: theme.textTheme.displaySmall?.copyWith(
                  fontWeight: FontWeight.w600,
                  letterSpacing: 4,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(l10n.pairingSecurityNote, style: theme.textTheme.bodySmall),
            if (request.locallyAccepted) ...[
              const SizedBox(height: 16),
              Row(
                children: [
                  const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                  const SizedBox(width: 12),
                  Expanded(child: Text(l10n.pairingWaiting(request.peerName))),
                ],
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            _close();
            request.reject();
          },
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: request.locallyAccepted
              ? null
              : () {
                  request.accept();
                  setState(() {});
                },
          child: Text(l10n.pairingMatch),
        ),
      ],
    );
  }
}
