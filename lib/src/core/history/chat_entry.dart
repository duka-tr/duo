/// What a chat entry carries.
enum EntryKind { text, file }

/// Where an entry is in its life.
///
/// Outgoing: [queued] → (for files [waiting], [transferring]) → [delivered]
/// or [failed] / [canceled].
/// Incoming: (for files [waiting], [transferring]) → [received] or [failed] /
/// [canceled].
///
/// [waiting] means a file waits for the person on the receiving device to
/// accept it (only when that device asks before receiving).
enum EntryStatus { queued, waiting, transferring, delivered, received, failed, canceled }

/// One message or file in a conversation.
class ChatEntry {
  const ChatEntry({
    required this.id,
    required this.peerId,
    required this.outgoing,
    required this.kind,
    required this.timestamp,
    required this.status,
    this.text,
    this.fileName,
    this.fileSize,
    this.path,
    this.failReason,
  });

  /// Same ID on both devices (see `newMessageId`).
  final String id;
  final String peerId;
  final bool outgoing;
  final EntryKind kind;

  /// When the entry was created on the sending device.
  final DateTime timestamp;
  final EntryStatus status;
  final String? text;

  /// File name as shown in the chat.
  final String? fileName;
  final int? fileSize;

  /// Outgoing: the file to send. Incoming: where the file was saved.
  final String? path;

  /// Machine-readable reason when [status] is [EntryStatus.failed].
  final String? failReason;

  bool get isFinished =>
      status == EntryStatus.delivered ||
      status == EntryStatus.received ||
      status == EntryStatus.failed ||
      status == EntryStatus.canceled;

  ChatEntry copyWith({EntryStatus? status, String? path, String? failReason, String? fileName}) => ChatEntry(
    id: id,
    peerId: peerId,
    outgoing: outgoing,
    kind: kind,
    timestamp: timestamp,
    status: status ?? this.status,
    text: text,
    fileName: fileName ?? this.fileName,
    fileSize: fileSize,
    path: path ?? this.path,
    failReason: failReason ?? this.failReason,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'peer': peerId,
    'out': outgoing,
    'kind': kind.name,
    'ts': timestamp.millisecondsSinceEpoch,
    'status': status.name,
    if (text != null) 'text': text,
    if (fileName != null) 'fileName': fileName,
    if (fileSize != null) 'fileSize': fileSize,
    if (path != null) 'path': path,
    if (failReason != null) 'failReason': failReason,
  };

  /// Parses a stored entry, or returns null when it is damaged.
  static ChatEntry? fromJson(Object? json) {
    if (json is! Map<String, Object?>) {
      return null;
    }
    final id = json['id'];
    final peer = json['peer'];
    final out = json['out'];
    final kind = EntryKind.values.asNameMap()[json['kind']];
    final ts = json['ts'];
    final status = EntryStatus.values.asNameMap()[json['status']];
    if (id is! String || peer is! String || out is! bool || kind == null || ts is! int || status == null) {
      return null;
    }
    final text = json['text'];
    final fileName = json['fileName'];
    final fileSize = json['fileSize'];
    final path = json['path'];
    final failReason = json['failReason'];
    return ChatEntry(
      id: id,
      peerId: peer,
      outgoing: out,
      kind: kind,
      timestamp: DateTime.fromMillisecondsSinceEpoch(ts),
      status: status,
      text: text is String ? text : null,
      fileName: fileName is String ? fileName : null,
      fileSize: fileSize is int ? fileSize : null,
      path: path is String ? path : null,
      failReason: failReason is String ? failReason : null,
    );
  }
}
