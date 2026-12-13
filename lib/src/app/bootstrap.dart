import 'dart:io';

import 'package:flutter/foundation.dart';

import '../core/identity/device_identity.dart';
import '../core/node/duo_node.dart';
import '../platform/platform_services.dart';
import 'app_info.dart';
import 'duo_controller.dart';
import 'settings.dart';

/// Everything the running app is made of.
class DuoServices {
  DuoServices({
    required this.platform,
    required this.settings,
    required this.identity,
    required this.node,
    required this.controller,
  });

  final PlatformServices platform;
  final AppSettings settings;
  final DeviceIdentity identity;
  final DuoNode node;
  final DuoController controller;

  Future<void> dispose() async {
    controller.dispose();
    await node.dispose();
    await platform.setMulticastEnabled(false);
  }
}

/// The identity file exists but cannot be read. The person decides whether
/// to create a new identity (see the startup error screen).
class DamagedIdentityException implements Exception {
  DamagedIdentityException(this.file);

  final File file;
}

File identityFile(Directory dataDirectory) => File('${dataDirectory.path}${Platform.pathSeparator}identity.json');

/// Loads settings and identity, and starts the node.
Future<DuoServices> startDuo(PlatformServices platform) async {
  final dataDirectory = await platform.dataDirectory();
  await dataDirectory.create(recursive: true);
  final settings = await AppSettings.load(
    File('${dataDirectory.path}${Platform.pathSeparator}settings.json'),
    defaultDeviceName: await platform.defaultDeviceName(),
  );
  final file = identityFile(dataDirectory);
  final DeviceIdentity identity;
  try {
    identity = await DeviceIdentity.loadOrCreate(file);
  } on FormatException {
    throw DamagedIdentityException(file);
  }
  final node = DuoNode(
    identity: identity,
    dataDirectory: dataDirectory,
    downloadDirectory: () async {
      final chosen = settings.downloadFolder;
      return chosen != null ? Directory(chosen) : platform.defaultDownloadDirectory();
    },
    deviceName: () => settings.deviceName,
    acceptFilesWithoutAsking: () => settings.acceptFiles,
    platform: Platform.operatingSystem,
    form: platform.deviceForm(),
    appVersion: appVersion,
    publishReceivedFile: platform.publishReceivedFile,
    log: kDebugMode ? (message) => debugPrint('duo: $message') : null,
  );
  await platform.setMulticastEnabled(true);
  await node.start();
  // A new name reaches other devices with the next beacon right away.
  settings.addListener(node.announce);
  return DuoServices(
    platform: platform,
    settings: settings,
    identity: identity,
    node: node,
    controller: DuoController(node: node, settings: settings),
  );
}

/// Replaces a damaged identity with a new one. Other devices then have to
/// pair with this one again.
Future<void> resetIdentity(File file) async {
  final identity = await DeviceIdentity.generate();
  await identity.save(file);
}
