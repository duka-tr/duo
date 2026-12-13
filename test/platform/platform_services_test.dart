// Decision D-18: received files are handled safely on each system.
import 'dart:io';

import 'package:duo/src/platform/platform_services.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/test_nodes.dart';

void main() {
  test('D-25: a copy with the portable marker keeps its data next to the program', () async {
    final folder = await Directory.systemTemp.createTemp('duo_portable_');
    addTearDown(() => deleteTempDirectory(folder));
    final exe = '${folder.path}${Platform.pathSeparator}duo.exe';
    expect(portableDataDirectory(exe), isNull, reason: 'installed copies use the system folder');

    File('${folder.path}${Platform.pathSeparator}$portableMarker').writeAsStringSync('');
    expect(portableDataDirectory(exe)!.path, '${folder.path}${Platform.pathSeparator}user-data');
  });

  test('D-25: a portable copy takes over the data an earlier copy kept in AppData, once', () async {
    final root = await Directory.systemTemp.createTemp('duo_move_');
    addTearDown(() => deleteTempDirectory(root));
    final company = Directory('${root.path}/duka.tr');
    final old = Directory('${company.path}/Duo');
    File('${old.path}/history/peer.jsonl')
      ..createSync(recursive: true)
      ..writeAsStringSync('{"id":"1"}\n');
    File('${old.path}/identity.json').writeAsStringSync('{"key":"k"}');
    final target = Directory('${root.path}/Duo/user-data');

    await moveDataInto(target, from: old);
    expect(File('${target.path}/identity.json').readAsStringSync(), '{"key":"k"}');
    expect(File('${target.path}/history/peer.jsonl').readAsStringSync(), '{"id":"1"}\n');
    expect(company.existsSync(), isFalse, reason: 'nothing left behind');

    // Later starts leave the portable data alone, even if AppData fills again.
    File('${old.path}/identity.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{"key":"other"}');
    await moveDataInto(target, from: old);
    expect(File('${target.path}/identity.json').readAsStringSync(), '{"key":"k"}');
    expect(File('${old.path}/identity.json').existsSync(), isTrue);
  });

  test('D-25: without earlier data nothing is moved or created', () async {
    final root = await Directory.systemTemp.createTemp('duo_move_');
    addTearDown(() => deleteTempDirectory(root));
    final target = Directory('${root.path}/user-data');
    await moveDataInto(target, from: Directory('${root.path}/missing/Duo'));
    expect(target.existsSync(), isFalse);
    expect(Directory('${root.path}/missing').existsSync(), isFalse);
  });

  test('D-25: the portable marker ships with Windows builds from CI and the packaging script', () {
    expect(File('windows/$portableMarker').existsSync(), isTrue);
    expect(File('.github/workflows/ci.yml').readAsStringSync(), contains('windows/$portableMarker'));
    expect(File('scripts/package-windows.ps1').readAsStringSync(), contains('windows/$portableMarker'));
  });

  test('D-18: files are never opened through a shell that interprets their names', () {
    final source = File('lib/src/platform/platform_services.dart').readAsStringSync();
    final code = source.split('\n').where((line) => !line.trimLeft().startsWith('//')).join('\n');
    expect(code, isNot(contains("Process.run('cmd'")));
    expect(code, isNot(contains('runInShell: true')));
  });

  test('D-18: received files carry the Mark of the Web on Windows', () async {
    if (!Platform.isWindows) {
      markTestSkipped('Windows only');
      return;
    }
    final temp = await Directory.systemTemp.createTemp('duo_motw_');
    addTearDown(() => deleteTempDirectory(temp));
    final file = File('${temp.path}/setup.exe');
    await file.writeAsBytes([0x4D, 0x5A]);
    await markAsDownloaded(file);
    final zone = await File('${file.path}:Zone.Identifier').readAsString();
    expect(zone, contains('ZoneId=3'));
    // The file itself is untouched.
    expect(await file.readAsBytes(), [0x4D, 0x5A]);
  });

  test('D-18: local addresses never include loopback', () async {
    final addresses = await IoPlatformServices().localAddresses();
    expect(addresses, isNot(contains('127.0.0.1')));
    for (final address in addresses) {
      expect(InternetAddress.tryParse(address), isNotNull);
    }
  });

  test('D-20: a screen whose shorter side is at least 600 dp is a tablet', () {
    expect(formForScreen(const Size(400, 888)), 'phone'); // HONOR 90
    expect(formForScreen(const Size(888, 400)), 'phone', reason: 'turned sideways');
    expect(formForScreen(const Size(1164, 777)), 'tablet'); // Xiaomi Pad 7
    expect(formForScreen(const Size(777, 1164)), 'tablet', reason: 'held upright');
    expect(formForScreen(const Size(600, 960)), 'tablet');
  });

  test('D-18: only web pages and e-mail addresses are handed to the system', () {
    expect(isOpenableLink(Uri.parse('https://duka.tr/duo/')), isTrue);
    expect(isOpenableLink(Uri.parse('mailto:support@duka.tr')), isTrue);
    for (final link in [
      'http://duka.tr',
      'file:///C:/Windows/System32/calc.exe',
      'ms-settings:',
      'mailto:',
      'calc.exe',
    ]) {
      expect(isOpenableLink(Uri.parse(link)), isFalse, reason: link);
    }
  });
}
