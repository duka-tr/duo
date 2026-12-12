// Decision D-02: a device is identified by its Curve25519 key; the ID is
// derived from the key and the key is created once and kept.
import 'dart:convert';
import 'dart:io';

import 'package:duo/src/core/identity/device_identity.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/test_nodes.dart';

void main() {
  late Directory temp;

  setUp(() async => temp = await Directory.systemTemp.createTemp('duo_identity_'));
  tearDown(() => deleteTempDirectory(temp));

  test('base32 matches RFC 4648 test vectors (lowercase, no padding)', () {
    const vectors = {
      '': '',
      'f': 'my',
      'fo': 'mzxq',
      'foo': 'mzxw6',
      'foob': 'mzxw6yq',
      'fooba': 'mzxw6ytb',
      'foobar': 'mzxw6ytboi',
    };
    vectors.forEach((input, expected) => expect(base32Encode(utf8.encode(input)), expected));
  });

  test('the device ID is 16 characters and stable for a key', () async {
    final identity = await DeviceIdentity.generate();
    expect(identity.id, matches(RegExp(r'^[a-z2-7]{16}$')));
    expect(await deviceIdForKey(identity.publicKey), identity.id);
    expect(formatDeviceId(identity.id), matches(RegExp(r'^[a-z2-7]{4}(-[a-z2-7]{4}){3}$')));
  });

  test('the identity is created once and loaded afterwards', () async {
    final file = File('${temp.path}/identity.json');
    final first = await DeviceIdentity.loadOrCreate(file);
    expect(await file.exists(), isTrue);
    final second = await DeviceIdentity.loadOrCreate(file);
    expect(second.id, first.id);
    expect(second.publicKey, first.publicKey);
  });

  test('saving replaces an existing file', () async {
    final file = File('${temp.path}/identity.json');
    final first = await DeviceIdentity.loadOrCreate(file);
    final other = await DeviceIdentity.generate();
    await other.save(file);
    final loaded = await DeviceIdentity.loadOrCreate(file);
    expect(loaded.id, other.id);
    expect(loaded.id, isNot(first.id));
  });

  test('a damaged identity file is reported, not silently replaced', () async {
    final file = File('${temp.path}/identity.json');
    await file.writeAsString('{"version":1}');
    await expectLater(DeviceIdentity.loadOrCreate(file), throwsFormatException);
    await file.writeAsString('garbage');
    await expectLater(DeviceIdentity.loadOrCreate(file), throwsFormatException);
    expect(await file.readAsString(), 'garbage');
  });
}
