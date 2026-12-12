// Settings are stored as JSON next to the history (decision D-09 applies
// the same "damaged data falls back, never crashes" rule).
import 'dart:io';

import 'package:duo/src/app/settings.dart';
import 'package:duo/src/core/protocol/messages.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/test_nodes.dart';

void main() {
  late Directory temp;
  late File file;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('duo_settings_');
    file = File('${temp.path}/settings.json');
  });
  tearDown(() => deleteTempDirectory(temp));

  test('defaults: system language and theme, default name, no auto copy', () async {
    final settings = await AppSettings.load(file, defaultDeviceName: '  Ofis-PC  ');
    expect(settings.deviceName, 'Ofis-PC');
    expect(settings.languageCode, isNull);
    expect(settings.themeMode, ThemeMode.system);
    expect(settings.downloadFolder, isNull);
    expect(settings.autoCopy, isFalse);
    expect(settings.acceptFiles, isTrue, reason: 'D-21: files are received without asking by default');
  });

  test('changes are saved and loaded again', () async {
    final settings = await AppSettings.load(file, defaultDeviceName: 'PC');
    await settings.setDeviceName('Telefon');
    await settings.setLanguageCode('tr');
    await settings.setThemeMode(ThemeMode.dark);
    await settings.setDownloadFolder('/data/in');
    await settings.setAutoCopy(true);
    await settings.setAcceptFiles(false);

    final loaded = await AppSettings.load(file, defaultDeviceName: 'PC');
    expect(loaded.deviceName, 'Telefon');
    expect(loaded.languageCode, 'tr');
    expect(loaded.themeMode, ThemeMode.dark);
    expect(loaded.downloadFolder, '/data/in');
    expect(loaded.autoCopy, isTrue);
    expect(loaded.acceptFiles, isFalse);
  });

  test('listeners hear about changes', () async {
    final settings = await AppSettings.load(file, defaultDeviceName: 'PC');
    var calls = 0;
    settings.addListener(() => calls++);
    await settings.setAutoCopy(true);
    expect(calls, 1);
  });

  test('empty and overlong names are refused or clipped', () async {
    final settings = await AppSettings.load(file, defaultDeviceName: 'PC');
    await settings.setDeviceName('   ');
    expect(settings.deviceName, 'PC');
    await settings.setDeviceName('n' * 100);
    expect(settings.deviceName.length, maxDeviceNameLength);
  });

  test('unknown or damaged values fall back to defaults', () async {
    await file.writeAsString('{"language":"de","theme":"neon","deviceName":42,"autoCopy":"yes","acceptFiles":"no"}');
    final settings = await AppSettings.load(file, defaultDeviceName: 'PC');
    expect(settings.languageCode, isNull);
    expect(settings.themeMode, ThemeMode.system);
    expect(settings.deviceName, 'PC');
    expect(settings.autoCopy, isFalse);
    expect(settings.acceptFiles, isTrue, reason: 'only an explicit false turns asking on');

    await file.writeAsString('not json');
    expect((await AppSettings.load(file, defaultDeviceName: 'PC')).deviceName, 'PC');
  });
}
