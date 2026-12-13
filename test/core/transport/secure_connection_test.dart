// Decisions D-03/D-04: every connection is a Noise XX session over TCP; the
// peer's ID comes from the key it proved, never from what it claims.
// D-13: backpressure keeps memory flat while files stream.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:duo/src/core/identity/device_identity.dart';
import 'package:duo/src/core/protocol/framing.dart';
import 'package:duo/src/core/protocol/messages.dart';
import 'package:duo/src/core/transport/secure_connection.dart';
import 'package:flutter_test/flutter_test.dart';

const _hello = Hello(name: 'Test', platform: 'linux', appVersion: '0.0.0');

Future<(SecureConnection, SecureConnection, DeviceIdentity, DeviceIdentity)> _connectPair() async {
  final serverIdentity = await DeviceIdentity.generate();
  final clientIdentity = await DeviceIdentity.generate();
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(server.close);
  final accepted = Completer<SecureConnection>();
  server.listen((socket) async {
    accepted.complete(await SecureConnection.accept(socket, identity: serverIdentity, hello: _hello));
  });
  final client = await SecureConnection.connect(
    address: InternetAddress.loopbackIPv4,
    port: server.port,
    identity: clientIdentity,
    hello: const Hello(name: 'Client', platform: 'android', appVersion: '0.0.0'),
  );
  final serverSide = await accepted.future;
  addTearDown(client.close);
  addTearDown(serverSide.close);
  return (client, serverSide, clientIdentity, serverIdentity);
}

void main() {
  test(
    'D-24: a connection to an address the expected device no longer has stops before the other side completes it',
    () async {
      final serverIdentity = await DeviceIdentity.generate();
      final clientIdentity = await DeviceIdentity.generate();
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final accepted = Completer<Object>();
      server.listen((socket) async {
        try {
          accepted.complete(await SecureConnection.accept(socket, identity: serverIdentity, hello: _hello));
        } catch (error) {
          accepted.complete(error);
        }
      });

      await expectLater(
        SecureConnection.connect(
          address: InternetAddress.loopbackIPv4,
          port: server.port,
          identity: clientIdentity,
          hello: const Hello(name: 'Client', platform: 'android', appVersion: '0.0.0'),
          expectedId: 'someone-else',
        ),
        throwsA(isA<UnexpectedPeerException>()),
      );
      expect(await accepted.future, isNot(isA<SecureConnection>()), reason: 'the other device never gets a connection');
    },
  );

  test('D-24: the expected device connects as before', () async {
    final serverIdentity = await DeviceIdentity.generate();
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    server.listen(
      (socket) =>
          SecureConnection.accept(socket, identity: serverIdentity, hello: _hello).then((c) => addTearDown(c.close)),
    );
    final client = await SecureConnection.connect(
      address: InternetAddress.loopbackIPv4,
      port: server.port,
      identity: await DeviceIdentity.generate(),
      hello: const Hello(name: 'Client', platform: 'android', appVersion: '0.0.0'),
      expectedId: serverIdentity.id,
    );
    addTearDown(client.close);
    expect(client.remoteId, serverIdentity.id);
  });

  test('both sides learn the authenticated ID and hello of the other', () async {
    final (client, server, clientIdentity, serverIdentity) = await _connectPair();
    expect(client.remoteId, serverIdentity.id);
    expect(server.remoteId, clientIdentity.id);
    expect(server.remoteHello.name, 'Client');
    expect(server.remoteHello.platform, 'android');
    expect(client.isInitiator, isTrue);
    expect(server.isInitiator, isFalse);
    expect(client.handshakeHash, server.handshakeHash);
  });

  test('the peer address stays readable after the connection closed', () async {
    // A pairing can finish just as the network drops; the node then still
    // records where the peer was.
    final (client, server, _, _) = await _connectPair();
    await client.close();
    await server.done.timeout(const Duration(seconds: 5));
    expect(server.isClosed, isTrue);
    expect(server.remoteAddress, InternetAddress.loopbackIPv4.address);
    expect(client.remotePort, greaterThan(0));
  });

  test('control messages and chunks arrive in order, including large ones', () async {
    final (client, server, _, _) = await _connectPair();
    final received = <Record>[];
    final done = Completer<void>();
    server.records.listen((record) {
      received.add(record);
      if (received.length == 4) {
        done.complete();
      }
    });
    final big = 'ş' * 120000; // 240 KB of UTF-8: several records.
    await client.sendControl(const PingMessage());
    await client.sendControl(TextMessage(id: '0' * 32, sentAt: 1, text: big));
    await client.sendChunk(Uint8List(16), Uint8List(maxChunkDataLength));
    await client.sendControl(const PongMessage());
    await done.future.timeout(const Duration(seconds: 10));
    expect(ControlMessage.decode((received[0] as ControlRecord).message), isA<PingMessage>());
    expect((ControlMessage.decode((received[1] as ControlRecord).message) as TextMessage).text, big);
    expect((received[2] as ChunkRecord).data.length, maxChunkDataLength);
    expect(ControlMessage.decode((received[3] as ControlRecord).message), isA<PongMessage>());
  });

  test('a slow reader does not lose data (backpressure)', () async {
    final (client, server, _, _) = await _connectPair();
    const count = 300; // ~19 MB
    var total = 0;
    final done = Completer<void>();
    final subscription = server.records.listen(null);
    addTearDown(subscription.cancel);
    subscription.onData((record) async {
      subscription.pause();
      await Future<void>.delayed(const Duration(milliseconds: 1));
      total += (record as ChunkRecord).data.length;
      subscription.resume();
      if (total == count * maxChunkDataLength) {
        done.complete();
      }
    });
    for (var i = 0; i < count; i++) {
      await client.sendChunk(Uint8List(16), Uint8List(maxChunkDataLength));
    }
    await done.future.timeout(const Duration(seconds: 60));
    expect(total, count * maxChunkDataLength);
  });

  test('D-22: silence counts from when data arrived, not from when it was handled', () async {
    final (client, server, _, _) = await _connectPair();
    // Nobody reads the server's records, as when its node is busy hashing a
    // file it continues. The bytes still prove the peer is alive.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(server.silence, greaterThanOrEqualTo(const Duration(milliseconds: 250)));
    await client.sendControl(const PingMessage());
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(server.silence, lessThan(const Duration(milliseconds: 100)));
  });

  test('closing one side ends the other side\'s record stream', () async {
    final (client, server, _, _) = await _connectPair();
    final ended = server.records.toList();
    await client.close();
    await ended.timeout(const Duration(seconds: 5));
    await server.done.timeout(const Duration(seconds: 5));
    expect(server.isClosed, isTrue);
    await expectLater(client.sendControl(const PingMessage()), throwsA(isA<SocketException>()));
  });

  test('a peer that sends garbage instead of a handshake is dropped', () async {
    final identity = await DeviceIdentity.generate();
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final result = Completer<Object>();
    server.listen((socket) async {
      try {
        await SecureConnection.accept(socket, identity: identity, hello: _hello);
        result.complete('accepted');
      } catch (e) {
        result.complete(e);
      }
    });
    final raw = await Socket.connect(InternetAddress.loopbackIPv4, server.port);
    raw.add(encodeFrame(Uint8List(5)));
    await raw.flush();
    expect(await result.future.timeout(const Duration(seconds: 5)), isA<Exception>());
    raw.destroy();
  });

  test('a silent peer times out during the handshake', () async {
    final identity = await DeviceIdentity.generate();
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final result = Completer<Object>();
    server.listen((socket) async {
      try {
        await SecureConnection.accept(
          socket,
          identity: identity,
          hello: _hello,
          timeout: const Duration(milliseconds: 300),
        );
        result.complete('accepted');
      } catch (e) {
        result.complete(e);
      }
    });
    final raw = await Socket.connect(InternetAddress.loopbackIPv4, server.port);
    addTearDown(raw.destroy);
    expect(await result.future.timeout(const Duration(seconds: 5)), isA<TimeoutException>());
  });

  test('a peer speaking another protocol version is refused', () async {
    final identity = await DeviceIdentity.generate();
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    server.listen((socket) {
      unawaited(
        SecureConnection.accept(
          socket,
          identity: identity,
          hello: const Hello(name: 'Future', platform: 'linux', appVersion: '9.0.0', protocol: 99),
        ).then((c) => c.close(), onError: (Object _) {}),
      );
    });
    await expectLater(
      SecureConnection.connect(
        address: InternetAddress.loopbackIPv4,
        port: server.port,
        identity: await DeviceIdentity.generate(),
        hello: _hello,
      ),
      throwsA(isA<ProtocolException>()),
    );
  });
}
