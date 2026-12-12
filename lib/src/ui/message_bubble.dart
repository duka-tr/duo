import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/generated/app_localizations.dart';
import '../app/app.dart';
import '../core/history/chat_entry.dart';
import 'formatting.dart';

/// A text message or a file, aligned right when sent from this device.
class MessageBubble extends StatelessWidget {
  const MessageBubble({super.key, required this.entry});

  final ChatEntry entry;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final outgoing = entry.outgoing;
    final background = outgoing ? colors.primaryContainer : colors.surfaceContainerHighest;
    final foreground = outgoing ? colors.onPrimaryContainer : colors.onSurface;
    return Align(
      alignment: outgoing ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: min(560, MediaQuery.sizeOf(context).width * 0.75)),
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 6),
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(16),
              topRight: const Radius.circular(16),
              bottomLeft: Radius.circular(outgoing ? 16 : 4),
              bottomRight: Radius.circular(outgoing ? 4 : 16),
            ),
          ),
          child: DefaultTextStyle.merge(
            style: TextStyle(color: foreground),
            child: entry.kind == EntryKind.text ? _TextContent(entry: entry) : _FileContent(entry: entry),
          ),
        ),
      ),
    );
  }
}

class _TextContent extends StatelessWidget {
  const _TextContent({required this.entry});

  final ChatEntry entry;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SelectableText(entry.text ?? ''),
        _Footer(
          entry: entry,
          actions: [
            _SmallAction(
              key: Key('copy-${entry.id}'),
              icon: Icons.copy_rounded,
              tooltip: l10n.copy,
              onPressed: () {
                unawaited(Clipboard.setData(ClipboardData(text: entry.text ?? '')));
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l10n.copied)));
              },
            ),
            if (entry.status == EntryStatus.failed) _RetryAction(entry: entry),
          ],
        ),
      ],
    );
  }
}

class _FileContent extends StatelessWidget {
  const _FileContent({required this.entry});

  final ChatEntry entry;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scope = DuoScope.of(context);
    final locale = Localizations.localeOf(context).toLanguageTag();
    final progress = scope.controller.progressOf(entry.id);
    final running =
        entry.status == EntryStatus.transferring ||
        (entry.outgoing && (entry.status == EntryStatus.queued || entry.status == EntryStatus.waiting));
    final asking = !entry.outgoing && entry.status == EntryStatus.waiting;
    final available = entry.status == EntryStatus.received || (entry.outgoing && entry.path != null);
    final size = entry.fileSize == null ? '' : formatBytes(entry.fileSize!, locale);

    Future<void> run(Future<bool> Function(String location) action) async {
      final messenger = ScaffoldMessenger.of(context);
      if (!await action(entry.path!)) {
        messenger.showSnackBar(SnackBar(content: Text(l10n.openFailed)));
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.insert_drive_file_outlined, size: 32),
            const SizedBox(width: 8),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(entry.fileName ?? '', maxLines: 2, overflow: TextOverflow.ellipsis),
                  Text(
                    progress == null
                        ? size
                        : '${formatBytes(progress.bytesDone, locale)} / ${formatBytes(progress.bytesTotal, locale)}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ],
        ),
        if (progress != null) ...[const SizedBox(height: 6), LinearProgressIndicator(value: progress.fraction)],
        _Footer(
          entry: entry,
          actions: [
            if (available && entry.status != EntryStatus.transferring) ...[
              _SmallAction(
                key: Key('open-${entry.id}'),
                icon: Icons.open_in_new_rounded,
                tooltip: l10n.openFile,
                onPressed: () => unawaited(run(scope.platform.openFile)),
              ),
              if (scope.platform.canShowInFolder)
                _SmallAction(
                  icon: Icons.folder_open_outlined,
                  tooltip: l10n.showInFolder,
                  onPressed: () => unawaited(run(scope.platform.showInFolder)),
                ),
            ],
            if (running)
              _SmallAction(
                key: Key('cancel-${entry.id}'),
                icon: Icons.close_rounded,
                tooltip: l10n.cancel,
                onPressed: () => unawaited(scope.node.cancelTransfer(entry.peerId, entry.id)),
              ),
            if (entry.outgoing && entry.status == EntryStatus.failed) _RetryAction(entry: entry),
          ],
        ),
        if (asking)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                FilledButton.tonal(
                  key: Key('accept-${entry.id}'),
                  onPressed: () => unawaited(scope.node.acceptFile(entry.peerId, entry.id)),
                  child: Text(l10n.acceptFile),
                ),
                TextButton(
                  key: Key('decline-${entry.id}'),
                  onPressed: () => unawaited(scope.node.declineFile(entry.peerId, entry.id)),
                  child: Text(l10n.declineFile),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _RetryAction extends StatelessWidget {
  const _RetryAction({required this.entry});

  final ChatEntry entry;

  @override
  Widget build(BuildContext context) => _SmallAction(
    key: Key('retry-${entry.id}'),
    icon: Icons.refresh_rounded,
    tooltip: AppLocalizations.of(context).retry,
    onPressed: () => unawaited(DuoScope.of(context).node.retry(entry.peerId, entry.id)),
  );
}

/// Time, status and actions under a message.
class _Footer extends StatelessWidget {
  const _Footer({required this.entry, required this.actions});

  final ChatEntry entry;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final locale = Localizations.localeOf(context).toLanguageTag();
    final status = statusText(entry, l10n);
    final failed = entry.status == EntryStatus.failed;
    final small = theme.textTheme.labelSmall?.copyWith(
      color: failed ? theme.colorScheme.error : DefaultTextStyle.of(context).style.color?.withValues(alpha: 0.7),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 4,
        children: [
          Text(formatTime(entry.timestamp, locale), style: small),
          if (entry.outgoing) Icon(_statusIcon(entry.status), size: 14, color: small?.color),
          if (status != null && entry.status != EntryStatus.delivered) Text(status, style: small),
          ...actions,
        ],
      ),
    );
  }

  static IconData _statusIcon(EntryStatus status) => switch (status) {
    EntryStatus.queued => Icons.schedule_rounded,
    EntryStatus.waiting => Icons.hourglass_empty_rounded,
    EntryStatus.transferring => Icons.upload_rounded,
    EntryStatus.delivered || EntryStatus.received => Icons.done_all_rounded,
    EntryStatus.failed => Icons.error_outline_rounded,
    EntryStatus.canceled => Icons.block_rounded,
  };
}

class _SmallAction extends StatelessWidget {
  const _SmallAction({super.key, required this.icon, required this.tooltip, required this.onPressed});

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    icon: Icon(icon, size: 18),
    tooltip: tooltip,
    visualDensity: VisualDensity.compact,
    padding: EdgeInsets.zero,
    constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
    onPressed: onPressed,
  );
}
