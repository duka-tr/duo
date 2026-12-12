import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../core/protocol/messages.dart';
import '../core/storage/json_file.dart';

/// Languages the app offers. `null` in [AppSettings.languageCode] means the
/// system language (falling back to English).
const List<String> supportedLanguageCodes = ['en', 'tr'];

/// Names for the language picker, each written in its own language.
const Map<String, String> languageNames = {'en': 'English', 'tr': 'Türkçe'};

/// The person's preferences, stored in `settings.json`.
class AppSettings extends ChangeNotifier {
  AppSettings._(this._file, this._deviceName);

  final File _file;
  String _deviceName;
  String? _languageCode;
  ThemeMode _themeMode = ThemeMode.system;
  String? _downloadFolder;
  bool _autoCopy = false;
  bool _acceptFiles = true;

  /// Loads the settings, using [defaultDeviceName] when none is stored.
  /// Damaged or unknown values fall back to defaults.
  static Future<AppSettings> load(File file, {required String defaultDeviceName}) async {
    final settings = AppSettings._(file, _cleanName(defaultDeviceName) ?? 'Duo');
    Object? json;
    try {
      json = await readJsonOrNull(file);
    } on FileSystemException {
      // Preferences only: starting with defaults is better than not starting.
    }
    if (json is Map<String, Object?>) {
      settings._deviceName = _cleanName(json['deviceName']) ?? settings._deviceName;
      final language = json['language'];
      settings._languageCode = supportedLanguageCodes.contains(language) ? language as String : null;
      settings._themeMode = ThemeMode.values.asNameMap()[json['theme']] ?? ThemeMode.system;
      final folder = json['downloadFolder'];
      settings._downloadFolder = folder is String && folder.isNotEmpty ? folder : null;
      settings._autoCopy = json['autoCopy'] == true;
      // On unless the person turned it off.
      settings._acceptFiles = json['acceptFiles'] != false;
    }
    return settings;
  }

  static String? _cleanName(Object? value) {
    if (value is! String) {
      return null;
    }
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    return trimmed.length > maxDeviceNameLength ? trimmed.substring(0, maxDeviceNameLength) : trimmed;
  }

  /// Name shown on other devices.
  String get deviceName => _deviceName;

  /// `en`, `tr`, or null for the system language.
  String? get languageCode => _languageCode;
  ThemeMode get themeMode => _themeMode;

  /// Folder chosen for received files, or null for the default.
  String? get downloadFolder => _downloadFolder;

  /// Whether received text is copied to the clipboard automatically.
  bool get autoCopy => _autoCopy;

  /// Whether files from paired devices are received without asking. When
  /// off, each file waits until the person accepts it.
  bool get acceptFiles => _acceptFiles;

  Future<void> setDeviceName(String value) async {
    final name = _cleanName(value);
    if (name == null || name == _deviceName) {
      return;
    }
    _deviceName = name;
    await _save();
  }

  Future<void> setLanguageCode(String? value) async {
    _languageCode = supportedLanguageCodes.contains(value) ? value : null;
    await _save();
  }

  Future<void> setThemeMode(ThemeMode value) async {
    _themeMode = value;
    await _save();
  }

  Future<void> setDownloadFolder(String? value) async {
    _downloadFolder = value;
    await _save();
  }

  Future<void> setAutoCopy(bool value) async {
    _autoCopy = value;
    await _save();
  }

  Future<void> setAcceptFiles(bool value) async {
    _acceptFiles = value;
    await _save();
  }

  Future<void> _save() async {
    notifyListeners();
    await writeJsonAtomically(_file, {
      'version': 1,
      'deviceName': _deviceName,
      'language': _languageCode,
      'theme': _themeMode.name,
      'downloadFolder': _downloadFolder,
      'autoCopy': _autoCopy,
      'acceptFiles': _acceptFiles,
    });
  }
}
