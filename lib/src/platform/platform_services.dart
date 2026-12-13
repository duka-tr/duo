import 'dart:io';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../core/node/device_form.dart';

/// Everything that differs between operating systems, behind one interface
/// so the UI can be tested with a fake.
abstract interface class PlatformServices {
  /// A sensible default name for this device, such as its model or host name.
  Future<String> defaultDeviceName();

  /// Whether this is a phone, a tablet or a computer (see [DeviceForm]).
  String deviceForm();

  /// Private storage for keys, settings and history.
  Future<Directory> dataDirectory();

  /// Where received files are written while they arrive, and kept on
  /// desktop systems unless the person picks another folder.
  Future<Directory> defaultDownloadDirectory();

  /// Whether the person can choose the folder for received files. On
  /// Android files always go to Downloads/Duo.
  bool get canChooseDownloadFolder;

  /// Moves a received file where the person finds it. Returns its new
  /// location, or null to keep it where it is.
  Future<String?> publishReceivedFile(File file);

  /// Opens a received file with the default app. Returns false on failure.
  Future<bool> openFile(String location);

  /// Shows the file in the system file manager. Returns false on failure.
  Future<bool> showInFolder(String location);

  /// Whether [showInFolder] is available on this system.
  bool get canShowInFolder;

  /// Opens a web page in the browser, or an e-mail address in the mail app
  /// (see [isOpenableLink]).
  Future<bool> openWebPage(Uri uri);

  /// Lets the device receive multicast discovery beacons (Android drops
  /// them unless an app holds a multicast lock).
  Future<void> setMulticastEnabled(bool enabled);

  /// This device's IPv4 addresses on local networks, for manual connection.
  Future<List<String>> localAddresses();
}

/// Marks a received file on Windows the way browsers mark downloads (the
/// "Mark of the Web"), so Windows warns before running a received program.
Future<void> markAsDownloaded(File file) async {
  try {
    await File('${file.path}:Zone.Identifier').writeAsString('[ZoneTransfer]\r\nZoneId=3\r\n');
  } on FileSystemException {
    // Not NTFS (for example a FAT32 USB drive): nothing to mark.
  }
}

/// The real implementation, using `dart:io` on desktop and a small method
/// channel (see `MainActivity.kt`) on Android.
class IoPlatformServices implements PlatformServices {
  static const MethodChannel _channel = MethodChannel('tr.duka.duo/platform');

  @override
  Future<String> defaultDeviceName() async {
    if (Platform.isAndroid) {
      final name = await _channel.invokeMethod<String>('deviceName');
      if (name != null && name.trim().isNotEmpty) {
        return name.trim();
      }
    }
    final host = Platform.localHostname.trim();
    return host.isEmpty ? Platform.operatingSystem : host;
  }

  @override
  String deviceForm() {
    if (!Platform.isAndroid && !Platform.isIOS) {
      return DeviceForm.computer;
    }
    final displays = PlatformDispatcher.instance.displays;
    if (displays.isEmpty) {
      return DeviceForm.phone;
    }
    final display = displays.first;
    return formForScreen(display.size / display.devicePixelRatio);
  }

  @override
  Future<Directory> dataDirectory() async {
    if (Platform.isWindows) {
      final portable = portableDataDirectory(Platform.resolvedExecutable);
      if (portable != null) {
        final appData = Platform.environment['APPDATA'];
        if (appData != null) {
          // The folder an earlier, non-portable copy used (Runner.rc names
          // the company and product). Not created when missing.
          await moveDataInto(portable, from: Directory('$appData\\duka.tr\\Duo'));
        }
        return portable;
      }
    }
    return getApplicationSupportDirectory();
  }

  @override
  Future<Directory> defaultDownloadDirectory() async {
    if (Platform.isAndroid || Platform.isIOS) {
      // Incoming files land in app storage first; on Android they are then
      // published to Downloads/Duo.
      final base = await getApplicationSupportDirectory();
      return Directory('${base.path}${Platform.pathSeparator}incoming');
    }
    final downloads = await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();
    return Directory('${downloads.path}${Platform.pathSeparator}Duo');
  }

  @override
  bool get canChooseDownloadFolder => !Platform.isAndroid && !Platform.isIOS;

  @override
  Future<String?> publishReceivedFile(File file) async {
    if (Platform.isWindows) {
      await markAsDownloaded(file);
      return null;
    }
    if (!Platform.isAndroid) {
      return null;
    }
    final String? location;
    try {
      location = await _channel.invokeMethod<String>('publishToDownloads', {'path': file.path});
    } on PlatformException catch (error) {
      // Reported like any other failure to store the file.
      throw FileSystemException('could not copy to Downloads: ${error.message}', file.path);
    }
    if (location != null && await file.exists()) {
      await file.delete();
    }
    return location;
  }

  @override
  Future<bool> openFile(String location) async {
    try {
      if (Platform.isAndroid) {
        return await _channel.invokeMethod<bool>('openFile', {'location': location}) ?? false;
      }
      if (Platform.isWindows) {
        // Never through `cmd`: it would interpret characters such as `&` in
        // a file name the peer chose. Explorer opens the file with its
        // default app; its exit code is meaningless.
        await Process.run('explorer.exe', [location]);
        return true;
      }
      final result = await Process.run(Platform.isMacOS ? 'open' : 'xdg-open', [location]);
      return result.exitCode == 0;
    } on Exception {
      return false;
    }
  }

  @override
  bool get canShowInFolder => Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  @override
  Future<bool> showInFolder(String location) async {
    try {
      if (Platform.isWindows) {
        // Explorer returns 1 even on success, so the exit code is not checked.
        await Process.run('explorer.exe', ['/select,', location]);
        return true;
      }
      if (Platform.isMacOS) {
        return (await Process.run('open', ['-R', location])).exitCode == 0;
      }
      if (Platform.isLinux) {
        return (await Process.run('xdg-open', [File(location).parent.path])).exitCode == 0;
      }
      return false;
    } on Exception {
      return false;
    }
  }

  @override
  Future<bool> openWebPage(Uri uri) async {
    if (!isOpenableLink(uri)) {
      return false;
    }
    try {
      if (Platform.isAndroid) {
        return await _channel.invokeMethod<bool>('openUrl', {'url': uri.toString()}) ?? false;
      }
      if (Platform.isWindows) {
        return (await Process.run('rundll32', ['url.dll,FileProtocolHandler', uri.toString()])).exitCode == 0;
      }
      return (await Process.run(Platform.isMacOS ? 'open' : 'xdg-open', [uri.toString()])).exitCode == 0;
    } on Exception {
      return false;
    }
  }

  @override
  Future<void> setMulticastEnabled(bool enabled) async {
    if (Platform.isAndroid) {
      await _channel.invokeMethod<void>('setMulticastLock', {'enabled': enabled});
    }
  }

  @override
  Future<List<String>> localAddresses() async {
    try {
      final interfaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
      return [
        for (final interface in interfaces)
          for (final address in interface.addresses)
            if (!address.isLoopback && !address.isLinkLocal) address.address,
      ];
    } on SocketException {
      return const [];
    }
  }
}

/// The form of a phone or tablet whose whole screen is [logicalSize].
///
/// Android calls a device a tablet when the shorter side of its screen is at
/// least 600 dp; the same rule fits iPads. The whole display is used, not the
/// window, so split screen does not turn a tablet into a phone.
String formForScreen(Size logicalSize) => logicalSize.shortestSide >= 600 ? DeviceForm.tablet : DeviceForm.phone;

/// Only web pages and e-mail addresses are handed to the system; anything
/// else (a file path, a custom scheme) could start a program.
bool isOpenableLink(Uri uri) => uri.scheme == 'https' || (uri.scheme == 'mailto' && uri.path.contains('@'));

/// The marker that makes a copy of Duo portable (decision D-25). The zip on
/// GitHub carries it; an installed copy does not.
const portableMarker = 'portable.txt';

/// Where a portable copy keeps its keys, settings and history: in a
/// `user-data` folder next to [executable] (Flutter's own files are in
/// `data`), when [portableMarker] lies there too.
/// Returns null for a normal, installed copy.
Directory? portableDataDirectory(String executable) {
  final folder = File(executable).parent.path;
  if (!File('$folder${Platform.pathSeparator}$portableMarker').existsSync()) {
    return null;
  }
  return Directory('$folder${Platform.pathSeparator}user-data');
}

/// Moves the data an earlier copy kept in [from] into a portable copy's
/// [target], so updating to a portable copy keeps the device's identity,
/// pairings and history and leaves nothing behind (D-25). Does nothing when
/// [target] exists already or [from] holds no identity. If copying fails,
/// [from] stays as it was.
Future<void> moveDataInto(Directory target, {required Directory from}) async {
  if (await target.exists() || !await File('${from.path}${Platform.pathSeparator}identity.json').exists()) {
    return;
  }
  final staging = Directory('${target.path}.moving');
  try {
    if (await staging.exists()) {
      await staging.delete(recursive: true);
    }
    await _copyTree(from, staging);
    await staging.rename(target.path);
  } on FileSystemException {
    try {
      await staging.delete(recursive: true);
    } on FileSystemException {
      // Nothing to clean up.
    }
    return;
  }
  try {
    await from.delete(recursive: true);
    final company = from.parent;
    if (await company.list().isEmpty) {
      await company.delete();
    }
  } on FileSystemException {
    // The copy is complete; an old folder that cannot be removed is harmless.
  }
}

Future<void> _copyTree(Directory from, Directory to) async {
  await to.create(recursive: true);
  await for (final entity in from.list(followLinks: false)) {
    final name = entity.uri.pathSegments.lastWhere((segment) => segment.isNotEmpty);
    final destination = '${to.path}${Platform.pathSeparator}$name';
    if (entity is Directory) {
      await _copyTree(entity, Directory(destination));
    } else if (entity is File) {
      await entity.copy(destination);
    }
  }
}
