// Decision D-01: devices find each other with UDP beacons (multicast and
// broadcast), answer new devices directly, and drop silent ones.
import 'dart:convert';
import 'dart:io';

import 'package:duo/src/core/discovery/beacon.dart';
import 'package:duo/src/core/discovery/discovery_service.dart';
import 'package:flutter_test/flutter_test.dart';

const _idA = 'aaaaaaaaaaaaaaaa';
const _idB = 'bbbbbbbbbbbbbbbb';

Beacon _beacon(String id, {int port = 47411}) => Beacon(id: id, name: 'Device $id', platform: 'linux', port: port);

void main() {
  group('Beacon', () {
    test('round-trips', () {
      final decoded = Beacon.tryDecode(_beacon(_idA).encode())!;
      expect(decoded.id, _idA);
      expect(decoded.port, 47411);
      expect(decoded.isReply, isFalse);
      expect(Beacon.tryDecode(_beacon(_idA).asReply().encode())!.isReply, isTrue);
    });

    test('anything that is not a valid beacon is ignored without errors', () {
      final inputs = <List<int>>[
        utf8.encode('hello'),
        utf8.encode('{"duo":2,"id":"$_idA","name":"x","platform":"x","port":1}'),
        utf8.encode('{"duo":1,"id":"NOT-AN-ID","name":"x","platform":"x","port":1}'),
        utf8.encode('{"duo":1,"id":"$_idA","name":"x","platform":"x","port":70000}'),
        utf8.encode('{"duo":1,"id":"$_idA","name":5,"platform":"x","port":1}'),
        List.filled(2000, 32),
        [0xFF, 0xFE],
      ];
      for (final input in inputs) {
        expect(Beacon.tryDecode(input), isNull);
      }
    });

    test('long names are clipped', () {
      final beacon = Beacon(id: _idA, name: 'n' * 100, platform: 'p' * 40, port: 1);
      final decoded = Beacon.tryDecode(beacon.encode())!;
      expect(decoded.name.length, 64);
      expect(decoded.platform.length, 16);
    });

    test('D-20: the device form travels with the beacon; unknown forms are dropped, not fatal', () {
      final tablet = Beacon(id: _idA, name: 'Pad', platform: 'android', form: 'tablet', port: 1);
      expect(Beacon.tryDecode(tablet.encode())!.form, 'tablet');
      expect(Beacon.tryDecode(tablet.asReply().encode())!.form, 'tablet');
      // Devices that do not send a form, or one this version does not know.
      for (final form in ['', '"form":"watch",', '"form":5,']) {
        final decoded = Beacon.tryDecode(
          utf8.encode('{"duo":1,"id":"$_idA","name":"x","platform":"android",$form"port":1}'),
        );
        expect(decoded, isNotNull, reason: form);
        expect(decoded!.form, '', reason: form);
      }
    });
  });

  group('DiscoveryService', () {
    test('two services on loopback find each other through a direct reply', () async {
      final a = DiscoveryService(
        beacon: () => _beacon(_idA),
        port: 0,
        targets: [],
        joinMulticast: false,
        interval: const Duration(hours: 1),
      );
      final b = DiscoveryService(
        beacon: () => _beacon(_idB, port: 5000),
        port: 0,
        targets: [],
        joinMulticast: false,
        interval: const Duration(hours: 1),
      );
      await a.start();
      await b.start();
      addTearDown(a.dispose);
      addTearDown(b.dispose);

      // Only A knows where B is; B learns about A from A's beacon and
      // answers directly, so A learns about B without B announcing.
      final aSeesB = a.changes.firstWhere((devices) => devices.any((d) => d.id == _idB));
      a.targets.add(BeaconTarget(InternetAddress.loopbackIPv4, b.boundPort!));
      a.announce();
      final devices = await aSeesB.timeout(const Duration(seconds: 5));
      final seen = devices.singleWhere((d) => d.id == _idB);
      expect(seen.beacon.port, 5000);
      expect(seen.address, InternetAddress.loopbackIPv4);
      expect(b.devices.keys, [_idA]);
    });

    test('devices keep seeing each other when broadcasts get through in one direction only', () async {
      // Many routers pass broadcasts from Wi-Fi to cable but not back. Here
      // A's broadcasts never reach B; B's reach A. A answers B directly every
      // interval, so B keeps A in its list instead of losing it after the
      // first reply expires.
      final a = DiscoveryService(
        beacon: () => _beacon(_idA),
        port: 0,
        targets: [],
        joinMulticast: false,
        interval: const Duration(milliseconds: 100),
        expiry: const Duration(milliseconds: 400),
      );
      final b = DiscoveryService(
        beacon: () => _beacon(_idB),
        port: 0,
        targets: [],
        joinMulticast: false,
        interval: const Duration(milliseconds: 100),
        expiry: const Duration(milliseconds: 400),
      );
      await a.start();
      await b.start();
      addTearDown(a.dispose);
      addTearDown(b.dispose);
      b.targets.add(BeaconTarget(InternetAddress.loopbackIPv4, a.boundPort!));

      await Future<void>.delayed(const Duration(milliseconds: 1500));
      expect(a.devices.keys, [_idB]);
      expect(b.devices.keys, [_idA], reason: 'B must still see A long after the expiry time');

      // When B goes away, A stops hearing it and drops it.
      await b.stop();
      await Future<void>.delayed(const Duration(milliseconds: 800));
      expect(a.devices, isEmpty);
    });

    test('a socket broken in the background is replaced on the same port', () async {
      // Android closes the sockets of an app in the background.
      final a = DiscoveryService(
        beacon: () => _beacon(_idA),
        port: 0,
        targets: [],
        joinMulticast: false,
        interval: const Duration(milliseconds: 100),
      );
      final b = DiscoveryService(
        beacon: () => _beacon(_idB),
        port: 0,
        targets: [],
        joinMulticast: false,
        interval: const Duration(milliseconds: 100),
      );
      await a.start();
      await b.start();
      addTearDown(a.dispose);
      addTearDown(b.dispose);
      final port = a.boundPort;

      a.debugBreakSocket();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(a.boundPort, port);
      b.targets.add(BeaconTarget(InternetAddress.loopbackIPv4, port!));
      final aSeesB = a.changes.firstWhere((devices) => devices.any((d) => d.id == _idB));
      await aSeesB.timeout(const Duration(seconds: 5));
    });

    test('a restart keeps the port and the devices seen', () async {
      // Android can also leave a socket silently deaf; the app restarts
      // discovery when it returns to the foreground.
      final a = DiscoveryService(
        beacon: () => _beacon(_idA),
        port: 0,
        targets: [],
        joinMulticast: false,
        interval: const Duration(hours: 1),
      );
      await a.start();
      addTearDown(a.dispose);
      a.handleDatagram(_beacon(_idB).asReply().encode(), InternetAddress.loopbackIPv4, 1);
      final port = a.boundPort;

      await a.restart();
      expect(a.boundPort, port);
      expect(a.devices.keys, [_idB]);
      final probe = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(probe.close);
      final seen = a.changes.firstWhere((devices) => devices.any((d) => d.id == 'cccccccccccccccc'));
      probe.send(_beacon('cccccccccccccccc').asReply().encode(), InternetAddress.loopbackIPv4, port!);
      await seen.timeout(const Duration(seconds: 5));
    });

    test('own beacons are ignored and replies are not answered', () async {
      final service = DiscoveryService(
        beacon: () => _beacon(_idA),
        port: 0,
        targets: [],
        joinMulticast: false,
        interval: const Duration(hours: 1),
      );
      await service.start();
      addTearDown(service.dispose);
      service.handleDatagram(_beacon(_idA).encode(), InternetAddress.loopbackIPv4, 1);
      expect(service.devices, isEmpty);
      service.handleDatagram(_beacon(_idB).asReply().encode(), InternetAddress.loopbackIPv4, 1);
      expect(service.devices.keys, [_idB]);
    });

    test('devices disappear after the expiry time', () async {
      var now = DateTime(2026);
      final service = DiscoveryService(
        beacon: () => _beacon(_idA),
        port: 0,
        targets: [],
        joinMulticast: false,
        interval: const Duration(hours: 1),
        expiry: const Duration(seconds: 16),
        clock: () => now,
      );
      await service.start();
      addTearDown(service.dispose);
      service.handleDatagram(_beacon(_idB).encode(), InternetAddress.loopbackIPv4, 1);
      now = now.add(const Duration(seconds: 10));
      service.expireNow();
      expect(service.devices.keys, [_idB]);
      now = now.add(const Duration(seconds: 10));
      service.expireNow();
      expect(service.devices, isEmpty);
    });

    test('a changed address or port is reported', () async {
      final service = DiscoveryService(
        beacon: () => _beacon(_idA),
        port: 0,
        targets: [],
        joinMulticast: false,
        interval: const Duration(hours: 1),
      );
      await service.start();
      addTearDown(service.dispose);
      final events = <List<DiscoveredDevice>>[];
      final subscription = service.changes.listen(events.add);
      addTearDown(subscription.cancel);
      service.handleDatagram(_beacon(_idB, port: 1).encode(), InternetAddress.loopbackIPv4, 1);
      service.handleDatagram(_beacon(_idB, port: 1).encode(), InternetAddress.loopbackIPv4, 1);
      service.handleDatagram(_beacon(_idB, port: 2).encode(), InternetAddress.loopbackIPv4, 1);
      await Future<void>.delayed(Duration.zero);
      expect(events, hasLength(2));
      expect(service.devices[_idB]!.beacon.port, 2);
    });

    test('the standard setup binds the shared port and joins the group', () async {
      final service = DiscoveryService(beacon: () => _beacon(_idA), interval: const Duration(hours: 1));
      try {
        await service.start();
      } on SocketException catch (e) {
        markTestSkipped('discovery port unavailable here: $e');
        return;
      }
      addTearDown(service.dispose);
      expect(service.boundPort, defaultDiscoveryPort);
      expect(service.targets.map((t) => t.address.address), contains('239.255.77.68'));
      expect(service.targets.map((t) => t.address.address), contains('255.255.255.255'));
    });
  });
}
