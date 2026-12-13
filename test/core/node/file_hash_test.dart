// D-22: files are hashed once, off the main isolate, so a transfer that is
// continued after breaks does not hash what came before again.
import 'dart:convert';
import 'dart:io';

import 'package:duo/src/core/node/file_hash.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/test_nodes.dart';

String _hex(List<int> bytes) => bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

void main() {
  late Directory directory;

  setUp(() async => directory = await Directory.systemTemp.createTemp('duo_hash_'));
  tearDown(() => deleteTempDirectory(directory));

  test('D-22: the hash of a file is its SHA-256', () async {
    final file = File('${directory.path}/abc.txt')..writeAsStringSync('abc');
    expect(
      _hex(await sha256OfFile(file.path)),
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      reason: 'the FIPS 180-2 test vector for "abc"',
    );
    final empty = File('${directory.path}/empty')..writeAsBytesSync([]);
    expect(_hex(await sha256OfFile(empty.path)), 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855');
  });

  test('D-22: an unchanged file is hashed once for all attempts; a changed one again', () async {
    final cache = FileHashCache();
    final file = File('${directory.path}/a.bin')..writeAsStringSync('first');
    final one = cache.of(file);
    final two = cache.of(file);
    expect(await one, await two);
    expect(identical(await cache.of(file), await one), isTrue, reason: 'the same result, not a new hash');

    file.writeAsStringSync('second, longer');
    expect(_hex(await cache.of(file)), isNot(_hex(await one)));

    cache.forget(file);
    expect(_hex(await cache.of(file)), _hex(await sha256OfFile(file.path)));
  });

  test('D-22: a file that cannot be read fails the hash and is tried again next time', () async {
    final cache = FileHashCache();
    final missing = File('${directory.path}/missing');
    await expectLater(cache.of(missing), throwsA(isA<FileSystemException>()));
    missing.writeAsBytesSync(utf8.encode('now here'));
    expect((await cache.of(missing)).length, 32);
  });
}
