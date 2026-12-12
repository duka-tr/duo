import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/generated/app_localizations.dart';
import '../core/history/chat_entry.dart';
import '../core/node/device_form.dart';
import '../core/node/peer.dart';
import '../core/protocol/messages.dart';

/// Formats a byte count with the locale's number format, e.g. `1,5 MB` in
/// Turkish. Unit symbols are the same in both languages.
String formatBytes(int bytes, String locale) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final pattern = unit == 0 || value >= 100 ? '#,##0' : '#,##0.#';
  return '${NumberFormat(pattern, locale).format(value)} ${units[unit]}';
}

/// Time of day for a message, in the locale's format.
String formatTime(DateTime time, String locale) => DateFormat.Hm(locale).format(time);

/// The label of the date separator above messages from [day].
String formatDay(DateTime day, DateTime now, AppLocalizations l10n, String locale) {
  final today = DateUtils.dateOnly(now);
  final date = DateUtils.dateOnly(day);
  if (date == today) {
    return l10n.today;
  }
  if (date == today.subtract(const Duration(days: 1))) {
    return l10n.yesterday;
  }
  return date.year == today.year ? DateFormat.MMMMd(locale).format(date) : DateFormat.yMMMMd(locale).format(date);
}

/// Icon for a device: by its form when it told us, otherwise guessed from its
/// operating system.
IconData deviceIcon(String form, String platform) => switch (form) {
  DeviceForm.tablet => Icons.tablet_android,
  DeviceForm.phone => Icons.smartphone,
  DeviceForm.computer => Icons.laptop,
  _ => switch (platform) {
    'android' || 'ios' => Icons.smartphone,
    'windows' || 'linux' || 'macos' => Icons.laptop,
    _ => Icons.devices_other,
  },
};

/// Text describing how a device is connected.
String linkLabel(PeerInfo peer, AppLocalizations l10n) {
  if (!peer.paired) {
    return l10n.statusNearby;
  }
  return switch (peer.link) {
    PeerLink.online => l10n.statusOnline,
    PeerLink.connecting => l10n.statusConnecting,
    PeerLink.pairing => l10n.statusPairing,
    PeerLink.offline => l10n.statusOffline,
  };
}

/// Text explaining why an entry failed.
String failureText(ChatEntry entry, AppLocalizations l10n) => switch (entry.failReason) {
  FailReason.checksum => l10n.failChecksum,
  FailReason.size => l10n.failSize,
  FailReason.storage => l10n.failStorage,
  FailReason.missing => l10n.failMissing,
  FailReason.connection => l10n.failConnection,
  FailReason.declined => l10n.failDeclined,
  _ => entry.outgoing ? l10n.entryFailed : l10n.fileReceiveFailed,
};

/// Short status text for an entry, or null when nothing needs saying.
String? statusText(ChatEntry entry, AppLocalizations l10n) => switch (entry.status) {
  EntryStatus.queued => l10n.entryQueued,
  EntryStatus.waiting => entry.outgoing ? l10n.fileAwaitingApproval : l10n.fileAskToReceive,
  EntryStatus.transferring => entry.outgoing ? l10n.fileSending : l10n.fileReceiving,
  EntryStatus.delivered => l10n.entryDelivered,
  EntryStatus.received => null,
  EntryStatus.failed => failureText(entry, l10n),
  EntryStatus.canceled => l10n.entryCanceled,
};
