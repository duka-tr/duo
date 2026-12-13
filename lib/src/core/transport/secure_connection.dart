import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import '../crypto/noise.dart';
import '../identity/device_identity.dart';
import '../protocol/framing.dart';
import '../protocol/messages.dart';

/// How long the three handshake messages may take in total.
const Duration handshakeTimeout = Duration(seconds: 10);

/// An encrypted, mutually authenticated connection to another device.
///
/// It turns a TCP [Socket] into an ordered stream of [Record]s and offers
/// [sendControl] and [sendChunk]. Sending is serialized: Noise nonces must
/// be used in the order the bytes go out. Receiving is serialized for the
/// same reason, and the socket is paused while too many frames wait for
/// decryption, so a fast sender cannot exhaust memory.
class SecureConnection {
  SecureConnection._(
    this._socket,
    this._session,
    this.isInitiator,
    this.remoteHello,
    this.remoteId,
    this.remoteAddress,
    this.remotePort,
  );

  final Socket _socket;
  final NoiseSession _session;

  /// Whether this side opened the connection.
  final bool isInitiator;

  /// What the peer said about itself during the handshake.
  final Hello remoteHello;

  /// Device ID derived from the peer's authenticated static key.
  final String remoteId;

  final StreamController<Record> _records = StreamController<Record>();
  final RecordDecoder _recordDecoder = RecordDecoder();
  final Completer<void> _done = Completer<void>();
  Future<void> _sendChain = Future.value();
  Future<void> _receiveChain = Future.value();
  int _pendingFrames = 0;
  late final StreamSubscription<Uint8List> _subscription;
  bool _closed = false;
  DateTime _lastData = DateTime.now();

  static const int _pauseAbove = 64;
  static const int _resumeBelow = 16;

  /// The peer's long-term public key, proven during the handshake.
  Uint8List get remoteStaticKey => _session.remoteStaticKey;

  /// The final Noise handshake hash, used to derive the pairing code.
  Uint8List get handshakeHash => _session.handshakeHash;

  /// Records in the order they arrived. Closes when the connection ends.
  Stream<Record> get records => _records.stream;

  /// How long nothing arrived from the peer. Zero while reading is paused
  /// because this side has not caught up with what already arrived: the
  /// peer is evidently alive then, however long this side is busy.
  Duration get silence => _subscription.isPaused ? Duration.zero : DateTime.now().difference(_lastData);

  /// Completes when the connection has ended, for whatever reason.
  Future<void> get done => _done.future;

  bool get isClosed => _closed;

  /// The peer's address and port, as they were when the connection opened.
  final String remoteAddress;

  final int remotePort;

  /// Opens a connection to [address]:[port] and runs the handshake as initiator.
  static Future<SecureConnection> connect({
    required InternetAddress address,
    required int port,
    required DeviceIdentity identity,
    required Hello hello,
    String? expectedId,
    Duration timeout = handshakeTimeout,
  }) async {
    final socket = await Socket.connect(address, port, timeout: timeout);
    return _handshake(
      socket,
      identity: identity,
      hello: hello,
      initiator: true,
      expectedId: expectedId,
      timeout: timeout,
    );
  }

  /// Runs the handshake as responder on a socket a server accepted.
  static Future<SecureConnection> accept(
    Socket socket, {
    required DeviceIdentity identity,
    required Hello hello,
    Duration timeout = handshakeTimeout,
  }) => _handshake(socket, identity: identity, hello: hello, initiator: false, timeout: timeout);

  static Future<SecureConnection> _handshake(
    Socket socket, {
    required DeviceIdentity identity,
    required Hello hello,
    required bool initiator,
    String? expectedId,
    required Duration timeout,
  }) async {
    // Read before anything can close the socket: a closed socket throws when
    // asked for its address.
    final remoteAddress = socket.remoteAddress.address;
    final remotePort = socket.remotePort;
    socket.setOption(SocketOption.tcpNoDelay, true);
    final decoder = FrameDecoder();
    final frames = Queue<Uint8List>();
    Completer<void>? frameWaiter;
    Object? streamError;
    var streamClosed = false;

    final subscription = socket.listen(
      (data) {
        frames.addAll(decoder.add(data));
        frameWaiter?.complete();
        frameWaiter = null;
      },
      onError: (Object error) {
        streamError = error;
        frameWaiter?.complete();
        frameWaiter = null;
      },
      onDone: () {
        streamClosed = true;
        frameWaiter?.complete();
        frameWaiter = null;
      },
    );

    Future<Uint8List> nextFrame() async {
      while (frames.isEmpty) {
        if (streamError != null) {
          throw ProtocolException('connection error during handshake: $streamError');
        }
        if (streamClosed) {
          throw ProtocolException('connection closed during handshake');
        }
        final waiter = frameWaiter = Completer<void>();
        await waiter.future;
      }
      return frames.removeFirst();
    }

    Future<void> sendFrame(List<int> body) async {
      socket.add(encodeFrame(body));
      await socket.flush();
    }

    Future<SecureConnection> run() async {
      final handshake = await NoiseXXHandshake.create(
        initiator: initiator,
        staticKey: identity.keyPair,
        prologue: protocolPrologue,
      );
      final Hello remoteHello;
      if (initiator) {
        await sendFrame(await handshake.writeMessage(const []));
        remoteHello = Hello.decode(await handshake.readMessage(await nextFrame()));
        // Another device may now have the address an expected one had. Stop
        // before the last message: the other device then never completes a
        // connection to this one, and does not learn who knocked.
        if (expectedId != null && await deviceIdForKey(handshake.remoteStaticKey!) != expectedId) {
          throw UnexpectedPeerException(expectedId);
        }
        await sendFrame(await handshake.writeMessage(hello.encode()));
      } else {
        await handshake.readMessage(await nextFrame());
        await sendFrame(await handshake.writeMessage(hello.encode()));
        remoteHello = Hello.decode(await handshake.readMessage(await nextFrame()));
      }
      if (remoteHello.protocol != protocolVersion) {
        throw ProtocolException('unsupported protocol version ${remoteHello.protocol}');
      }
      final session = await handshake.finish();
      final remoteId = await deviceIdForKey(session.remoteStaticKey);
      return SecureConnection._(socket, session, initiator, remoteHello, remoteId, remoteAddress, remotePort);
    }

    try {
      final connection = await run().timeout(timeout);
      subscription.pause();
      connection._attach(subscription, decoder, List.of(frames));
      return connection;
    } catch (_) {
      await subscription.cancel();
      socket.destroy();
      rethrow;
    }
  }

  void _attach(StreamSubscription<Uint8List> subscription, FrameDecoder decoder, List<Uint8List> early) {
    _subscription = subscription;
    subscription.onData((data) {
      _lastData = DateTime.now();
      for (final frame in decoder.add(data)) {
        _enqueue(frame);
      }
    });
    subscription.onError(_fail);
    subscription.onDone(_shutdown);
    early.forEach(_enqueue);
    subscription.resume();
  }

  void _enqueue(Uint8List frame) {
    _pendingFrames++;
    if (_pendingFrames > _pauseAbove && !_subscription.isPaused) {
      _subscription.pause();
    }
    _receiveChain = _receiveChain.then((_) async {
      try {
        if (_closed) {
          return;
        }
        final plaintext = await _session.receive.decrypt(frame);
        final record = _recordDecoder.add(plaintext);
        if (record != null && !_records.isClosed) {
          _records.add(record);
        }
      } catch (error) {
        _fail(error);
      } finally {
        _pendingFrames--;
        if (_pendingFrames < _resumeBelow && _subscription.isPaused && !_closed) {
          _subscription.resume();
        }
      }
    });
  }

  Future<void> _sendRecord(Uint8List plaintext) {
    final result = _sendChain.then((_) async {
      if (_closed) {
        throw const SocketException('connection closed');
      }
      final ciphertext = await _session.send.encrypt(plaintext);
      _socket.add(encodeFrame(ciphertext));
      await _socket.flush();
    });
    // Keep the chain alive after a failure; the caller still sees the error.
    _sendChain = result.catchError((Object _) {});
    return result;
  }

  /// Sends a control message, split into several records when it is large.
  Future<void> sendControl(ControlMessage message) async {
    for (final record in encodeControlRecords(message.encode())) {
      await _sendRecord(record);
    }
  }

  /// Sends one slice of file data. Completes once the bytes are handed to
  /// the operating system, which gives natural backpressure.
  Future<void> sendChunk(Uint8List transferId, List<int> data) => _sendRecord(encodeChunkRecord(transferId, data));

  void _fail(Object error) {
    if (!_records.isClosed) {
      _records.addError(error);
    }
    _shutdown();
  }

  void _shutdown() {
    if (_closed) {
      return;
    }
    _closed = true;
    _socket.destroy();
    unawaited(_subscription.cancel());
    unawaited(_records.close());
    if (!_done.isCompleted) {
      _done.complete();
    }
  }

  /// Closes the connection. Pending sends fail.
  Future<void> close() async {
    _shutdown();
  }
}

/// The device at an address is not the one that was expected there.
class UnexpectedPeerException implements Exception {
  UnexpectedPeerException(this.expectedId);

  final String expectedId;

  @override
  String toString() => 'UnexpectedPeerException: $expectedId is no longer at this address';
}
