import 'dart:convert';
import 'dart:typed_data';

import '../node/device_form.dart';
import '../protocol/messages.dart';

/// Largest beacon accepted, in bytes. Beacons are small; anything bigger is
/// not from Duo.
const int maxBeaconLength = 1024;

/// A discovery announcement, sent over UDP in plain text.
///
/// Beacons are not authenticated: anyone on the network can send one with
/// any ID. They only tell Duo where a device might be. Identity is proven by
/// the encrypted handshake, which checks the ID against the peer's key.
class Beacon {
  const Beacon({
    required this.id,
    required this.name,
    required this.platform,
    required this.port,
    this.form = '',
    this.isReply = false,
  });

  /// Device ID (see `deviceIdForKey`).
  final String id;
  final String name;
  final String platform;

  /// See [DeviceForm]; empty when the device did not say.
  final String form;

  /// TCP port the device accepts connections on.
  final int port;

  /// Whether this beacon answers another device's beacon. Replies are not
  /// answered again, which keeps two devices from replying forever.
  final bool isReply;

  Beacon asReply() => Beacon(id: id, name: name, platform: platform, form: form, port: port, isReply: true);

  Uint8List encode() => Uint8List.fromList(
    utf8.encode(
      jsonEncode({
        'duo': protocolVersion,
        'id': id,
        'name': name,
        'platform': platform,
        if (form.isNotEmpty) 'form': form,
        'port': port,
        if (isReply) 'reply': true,
      }),
    ),
  );

  /// Decodes a datagram, or returns null when it is not a valid Duo beacon
  /// of this protocol version. Datagrams are never trusted, so this never
  /// throws.
  static Beacon? tryDecode(List<int> bytes) {
    if (bytes.length > maxBeaconLength) {
      return null;
    }
    try {
      final json = jsonDecode(utf8.decode(bytes));
      if (json is! Map<String, Object?> || json['duo'] != protocolVersion) {
        return null;
      }
      final id = json['id'];
      final name = json['name'];
      final platform = json['platform'];
      final port = json['port'];
      final reply = json['reply'] ?? false;
      if (id is! String || !_idPattern.hasMatch(id)) {
        return null;
      }
      if (name is! String || platform is! String || port is! int || reply is! bool) {
        return null;
      }
      if (port < 1 || port > 65535) {
        return null;
      }
      return Beacon(
        id: id,
        name: name.length > maxDeviceNameLength ? name.substring(0, maxDeviceNameLength) : name,
        platform: platform.length > 16 ? platform.substring(0, 16) : platform,
        form: DeviceForm.normalize(json['form']),
        port: port,
        isReply: reply,
      );
    } on FormatException {
      return null;
    }
  }

  static final RegExp _idPattern = RegExp(r'^[a-z2-7]{16}$');
}
