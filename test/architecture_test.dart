// Guards for project-wide decisions. Each test names the decision in
// docs/DECISIONS.md it keeps true.
import 'dart:convert';
import 'dart:io';

import 'package:duo/l10n/generated/app_localizations.dart';
import 'package:duo/src/app/app_info.dart';
import 'package:duo/src/app/settings.dart';
import 'package:flutter_test/flutter_test.dart';

Iterable<File> _dartFiles(String directory) =>
    Directory(directory).listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'));

Map<String, Object?> _arb(String locale) =>
    jsonDecode(File('lib/l10n/app_$locale.arb').readAsStringSync()) as Map<String, Object?>;

Set<String> _placeholders(String text) => RegExp(r'\{(\w+)\}').allMatches(text).map((m) => m.group(1)!).toSet();

void main() {
  test('D-14: the core is plain Dart, so all of it runs in unit tests', () {
    for (final file in _dartFiles('lib/src/core')) {
      final source = file.readAsStringSync();
      expect(source, isNot(contains('package:flutter')), reason: file.path);
      expect(source, isNot(contains('package:material_ui')), reason: file.path);
      expect(source, isNot(contains("import '../../app")), reason: file.path);
      expect(source, isNot(contains("import '../../ui")), reason: file.path);
    }
  });

  test('D-15: user-facing text comes from the localization files', () {
    // String literals passed to widgets that show text. Interpolated values
    // (numbers, names) are allowed; words are not.
    final pattern = RegExp(
      r'''(?:Text|SelectableText|Tooltip)\(\s*'([^']*)'|(?:tooltip|labelText|hintText|helperText|semanticLabel|title|label):\s*'([^']*)'(?!\))''',
    );
    final letters = RegExp(r'[A-Za-zÇĞİÖŞÜçğıöşü]');
    final offenders = <String>[];
    for (final file in [..._dartFiles('lib/src/ui'), ..._dartFiles('lib/src/app')]) {
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        for (final match in pattern.allMatches(lines[i])) {
          final literal = (match.group(1) ?? match.group(2) ?? '')
              .replaceAll(RegExp(r'\$\{[^}]*\}'), '')
              .replaceAll(RegExp(r'\$\w+'), '');
          if (letters.hasMatch(literal)) {
            offenders.add('${file.path}:${i + 1}: ${lines[i].trim()}');
          }
        }
      }
    }
    expect(offenders, isEmpty);
  });

  test('D-15: English and Turkish have the same messages and placeholders', () {
    final en = _arb('en');
    final tr = _arb('tr');
    final enKeys = en.keys.where((k) => !k.startsWith('@')).toSet();
    final trKeys = tr.keys.where((k) => !k.startsWith('@')).toSet();
    expect(trKeys.difference(enKeys), isEmpty, reason: 'keys only in Turkish');
    expect(enKeys.difference(trKeys), isEmpty, reason: 'keys missing in Turkish');
    for (final key in enKeys) {
      final english = en[key]! as String;
      final turkish = tr[key]! as String;
      expect(english.trim(), isNotEmpty, reason: key);
      expect(turkish.trim(), isNotEmpty, reason: key);
      expect(_placeholders(turkish), _placeholders(english), reason: key);
      expect(en['@$key'], isA<Map<String, Object?>>(), reason: '$key needs a description for translators');
      expect((en['@$key']! as Map)['description'], isA<String>(), reason: key);
    }
  });

  test('D-15: every language file can be chosen in Settings, and only those', () {
    final files = Directory('lib/l10n')
        .listSync()
        .whereType<File>()
        .map((f) => RegExp(r'app_(\w+)\.arb$').firstMatch(f.uri.pathSegments.last)?.group(1))
        .whereType<String>()
        .toSet();
    expect(supportedLanguageCodes.toSet(), files);
    expect(languageNames.keys.toSet(), files);
    expect(AppLocalizations.supportedLocales.map((l) => l.languageCode).toSet(), files);
  });

  test('D-16: dependencies are the reviewed list', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final section = RegExp(r'^dependencies:\n((?:  .*\n|\n)*)', multiLine: true).firstMatch(pubspec)!.group(1)!;
    final names = RegExp(r'^  (\w+):', multiLine: true).allMatches(section).map((m) => m.group(1)).toSet();
    // Adding a dependency needs a reason in docs/ARCHITECTURE.md and an
    // update here.
    expect(names, {
      'flutter',
      'flutter_localizations',
      'material_ui',
      'cryptography',
      'path_provider',
      'file_selector',
      'intl',
    });
  });

  test('D-19: the app talks only to devices on the local network', () {
    for (final file in _dartFiles('lib').where((f) => !f.path.contains('generated'))) {
      // Code only: comments may link to specifications.
      final source = file.readAsLinesSync().where((line) => !line.trimLeft().startsWith('//')).join('\n');
      expect(source, isNot(contains('HttpClient')), reason: file.path);
      expect(source, isNot(contains('http://')), reason: file.path);
      if (!file.path.endsWith('app_info.dart')) {
        // The only links (source code, website, privacy policy, support) are in app_info.dart.
        expect(source, isNot(contains('https://')), reason: file.path);
      }
    }
  });

  test('the version shown in the app matches pubspec.yaml', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final version = RegExp(r'^version: (\d+\.\d+\.\d+)\+\d+$', multiLine: true).firstMatch(pubspec)!.group(1);
    expect(appVersion, version);
  });

  test('every decision is guarded by tests that exist', () {
    final decisions = File('docs/DECISIONS.md').readAsStringSync();
    final headings = RegExp(r'^## (D-\d+)', multiLine: true).allMatches(decisions).map((m) => m.group(1)!).toList();
    expect(headings, isNotEmpty);
    final sections = decisions.split(RegExp(r'^## ', multiLine: true)).skip(1);
    for (final section in sections) {
      final id = section.split(' ').first;
      final guards = RegExp(r'`(test/[^`]+\.dart)`').allMatches(section).map((m) => m.group(1)!).toList();
      expect(guards, isNotEmpty, reason: '$id names no smoke test');
      for (final path in guards) {
        expect(File(path).existsSync(), isTrue, reason: '$id: $path does not exist');
        expect(File(path).readAsStringSync(), contains(id), reason: '$path should mention $id');
      }
    }
  });
}
