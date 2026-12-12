import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../node/device_form.dart';
import 'json_file.dart';

/// A device this one has paired with.
class TrustedDevice {
  const TrustedDevice({
    required this.id,
    required this.publicKey,
    required this.name,
    required this.platform,
    required this.pairedAt,
    this.form = '',
    this.lastAddress,
    this.lastPort,
  });

  final String id;

  /// The peer's static key. A connection is trusted only if the handshake
  /// proves exactly this key.
  final Uint8List publicKey;
  final String name;
  final String platform;

  /// See [DeviceForm]; empty when the device did not say.
  final String form;
  final DateTime pairedAt;

  /// Where the device was last reached; used to reconnect when its
  /// beacons do not get through (for example, on networks that block
  /// broadcast).
  final String? lastAddress;
  final int? lastPort;

  TrustedDevice copyWith({String? name, String? platform, String? form, String? lastAddress, int? lastPort}) =>
      TrustedDevice(
        id: id,
        publicKey: publicKey,
        name: name ?? this.name,
        platform: platform ?? this.platform,
        form: form ?? this.form,
        pairedAt: pairedAt,
        lastAddress: lastAddress ?? this.lastAddress,
        lastPort: lastPort ?? this.lastPort,
      );

  Map<String, Object?> toJson() => {
    'id': id,
    'publicKey': base64Encode(publicKey),
    'name': name,
    'platform': platform,
    if (form.isNotEmpty) 'form': form,
    'pairedAt': pairedAt.millisecondsSinceEpoch,
    if (lastAddress != null) 'lastAddress': lastAddress,
    if (lastPort != null) 'lastPort': lastPort,
  };

  static TrustedDevice? fromJson(Object? json) {
    if (json is! Map<String, Object?>) {
      return null;
    }
    final id = json['id'];
    final key = json['publicKey'];
    final name = json['name'];
    final platform = json['platform'];
    final pairedAt = json['pairedAt'];
    if (id is! String || key is! String || name is! String || platform is! String || pairedAt is! int) {
      return null;
    }
    final lastAddress = json['lastAddress'];
    final lastPort = json['lastPort'];
    try {
      return TrustedDevice(
        id: id,
        publicKey: base64Decode(key),
        name: name,
        platform: platform,
        form: DeviceForm.normalize(json['form']),
        pairedAt: DateTime.fromMillisecondsSinceEpoch(pairedAt),
        lastAddress: lastAddress is String ? lastAddress : null,
        lastPort: lastPort is int ? lastPort : null,
      );
    } on FormatException {
      return null;
    }
  }
}

/// The list of paired devices, kept in `trusted.json`.
class TrustStore {
  TrustStore(this._file);

  final File _file;
  final Map<String, TrustedDevice> _devices = {};

  Future<void> load() async {
    _devices.clear();
    final json = await readJsonOrNull(_file);
    if (json is Map<String, Object?> && json['devices'] is List) {
      for (final entry in json['devices']! as List) {
        final device = TrustedDevice.fromJson(entry);
        if (device != null) {
          _devices[device.id] = device;
        }
      }
    }
  }

  Iterable<TrustedDevice> get devices => _devices.values;

  TrustedDevice? operator [](String id) => _devices[id];

  /// Whether [publicKey] is the key paired under [id].
  bool trusts(String id, List<int> publicKey) {
    final device = _devices[id];
    if (device == null || device.publicKey.length != publicKey.length) {
      return false;
    }
    for (var i = 0; i < publicKey.length; i++) {
      if (device.publicKey[i] != publicKey[i]) {
        return false;
      }
    }
    return true;
  }

  Future<void> put(TrustedDevice device) async {
    _devices[device.id] = device;
    await _save();
  }

  Future<void> remove(String id) async {
    if (_devices.remove(id) != null) {
      await _save();
    }
  }

  /// Completes when all changes are on disk.
  Future<void> flush() => flushJsonWrites(_file);

  Future<void> _save() => writeJsonAtomically(_file, {
    'version': 1,
    'devices': [for (final device in _devices.values) device.toJson()],
  });
}
