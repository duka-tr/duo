/// A minimal implementation of the Noise Protocol Framework, revision 34,
/// for exactly one protocol: `Noise_XX_25519_ChaChaPoly_SHA256`.
///
/// Only the pieces Duo needs are implemented. The implementation is checked
/// against the official cacophony test vector in `test/core/crypto/`.
///
/// Specification: https://noiseprotocol.org/noise.html
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// The full Noise protocol name. It is hashed into the handshake, so both
/// sides must use exactly this value.
const String noiseProtocolName = 'Noise_XX_25519_ChaChaPoly_SHA256';

/// Length of a ChaChaPoly authentication tag.
const int noiseTagLength = 16;

/// Largest Noise message on the wire, as fixed by the specification.
const int noiseMaxMessageLength = 65535;

/// Largest plaintext that fits into one transport message.
const int noiseMaxPlaintextLength = noiseMaxMessageLength - noiseTagLength;

const int _dhLength = 32;
const int _hashLength = 32;

final X25519 _x25519 = X25519();
final Cipher _aead = Chacha20.poly1305Aead();
final Sha256 _sha256 = Sha256();
final Hmac _hmac = Hmac.sha256();

/// Thrown when a handshake or transport message is malformed or fails
/// authentication. The session must be dropped when this happens.
class NoiseException implements Exception {
  NoiseException(this.message);

  final String message;

  @override
  String toString() => 'NoiseException: $message';
}

/// A Curve25519 key pair as raw bytes.
class NoiseKeyPair {
  NoiseKeyPair({required this.privateKey, required this.publicKey});

  final Uint8List privateKey;
  final Uint8List publicKey;

  /// Generates a new random key pair.
  static Future<NoiseKeyPair> generate() async {
    final pair = await _x25519.newKeyPair();
    return _fromSimple(pair);
  }

  /// Derives the key pair for a known 32-byte private key.
  static Future<NoiseKeyPair> fromPrivateKey(List<int> privateKey) async {
    if (privateKey.length != _dhLength) {
      throw ArgumentError.value(privateKey.length, 'privateKey', 'must be 32 bytes');
    }
    final pair = await _x25519.newKeyPairFromSeed(privateKey);
    return _fromSimple(pair);
  }

  static Future<NoiseKeyPair> _fromSimple(SimpleKeyPair pair) async {
    final private = await pair.extractPrivateKeyBytes();
    final public = await pair.extractPublicKey();
    return NoiseKeyPair(privateKey: Uint8List.fromList(private), publicKey: Uint8List.fromList(public.bytes));
  }
}

Future<Uint8List> _dh(NoiseKeyPair local, Uint8List remotePublic) async {
  final keyPair = SimpleKeyPairData(
    local.privateKey,
    publicKey: SimplePublicKey(local.publicKey, type: KeyPairType.x25519),
    type: KeyPairType.x25519,
  );
  final shared = await _x25519.sharedSecretKey(
    keyPair: keyPair,
    remotePublicKey: SimplePublicKey(remotePublic, type: KeyPairType.x25519),
  );
  return Uint8List.fromList(await shared.extractBytes());
}

Future<Uint8List> _hash(List<int> data) async {
  final digest = await _sha256.hash(data);
  return Uint8List.fromList(digest.bytes);
}

Future<Uint8List> _hmacSha256(List<int> key, List<int> data) async {
  final mac = await _hmac.calculateMac(data, secretKey: SecretKey(key));
  return Uint8List.fromList(mac.bytes);
}

/// HKDF as defined by the Noise specification (section 4.3), returning
/// two or three outputs of [_hashLength] bytes each.
Future<List<Uint8List>> _hkdf(List<int> chainingKey, List<int> inputKeyMaterial, int outputs) async {
  final tempKey = await _hmacSha256(chainingKey, inputKeyMaterial);
  final output1 = await _hmacSha256(tempKey, [0x01]);
  final output2 = await _hmacSha256(tempKey, [...output1, 0x02]);
  if (outputs == 2) {
    return [output1, output2];
  }
  final output3 = await _hmacSha256(tempKey, [...output2, 0x03]);
  return [output1, output2, output3];
}

/// Holds one direction's key and nonce once the handshake is complete.
class CipherState {
  CipherState._(this._key);

  CipherState._empty() : _key = null;

  final SecretKey? _key;
  int _nonce = 0;

  /// The nonce limit. The specification reserves 2^64-1; Dart integers on
  /// the web are 53-bit, so the limit is kept far below both.
  static const int _maxNonce = 1 << 52;

  bool get hasKey => _key != null;

  /// Number of messages processed so far in this direction.
  int get nonce => _nonce;

  List<int> _nonceBytes() {
    final bytes = Uint8List(12);
    final view = ByteData.sublistView(bytes);
    // 32 bits of zeros followed by the little-endian 64-bit counter.
    view.setUint32(4, _nonce & 0xFFFFFFFF, Endian.little);
    view.setUint32(8, _nonce >> 32, Endian.little);
    return bytes;
  }

  void _advance() {
    if (_nonce >= _maxNonce) {
      throw NoiseException('nonce exhausted');
    }
    _nonce++;
  }

  Future<Uint8List> encryptWithAd(List<int> ad, List<int> plaintext) async {
    final key = _key;
    if (key == null) {
      return Uint8List.fromList(plaintext);
    }
    final box = await _aead.encrypt(plaintext, secretKey: key, nonce: _nonceBytes(), aad: ad);
    _advance();
    final out = Uint8List(box.cipherText.length + noiseTagLength)
      ..setRange(0, box.cipherText.length, box.cipherText)
      ..setRange(box.cipherText.length, box.cipherText.length + noiseTagLength, box.mac.bytes);
    return out;
  }

  Future<Uint8List> decryptWithAd(List<int> ad, List<int> ciphertext) async {
    final key = _key;
    if (key == null) {
      return Uint8List.fromList(ciphertext);
    }
    if (ciphertext.length < noiseTagLength) {
      throw NoiseException('ciphertext shorter than the authentication tag');
    }
    final split = ciphertext.length - noiseTagLength;
    final box = SecretBox(ciphertext.sublist(0, split), nonce: _nonceBytes(), mac: Mac(ciphertext.sublist(split)));
    try {
      final plain = await _aead.decrypt(box, secretKey: key, aad: ad);
      _advance();
      return Uint8List.fromList(plain);
    } on SecretBoxAuthenticationError {
      throw NoiseException('authentication failed');
    }
  }

  /// Encrypts a transport message (no associated data).
  Future<Uint8List> encrypt(List<int> plaintext) => encryptWithAd(const [], plaintext);

  /// Decrypts a transport message (no associated data).
  Future<Uint8List> decrypt(List<int> ciphertext) => decryptWithAd(const [], ciphertext);
}

class _SymmetricState {
  _SymmetricState(this._h, this._ck);

  Uint8List _h;
  Uint8List _ck;
  CipherState _cipher = CipherState._empty();

  static Future<_SymmetricState> initialize(String protocolName) async {
    final name = utf8.encode(protocolName);
    final Uint8List h;
    if (name.length <= _hashLength) {
      h = Uint8List(_hashLength)..setRange(0, name.length, name);
    } else {
      h = await _hash(name);
    }
    return _SymmetricState(h, Uint8List.fromList(h));
  }

  Future<void> mixKey(List<int> inputKeyMaterial) async {
    final out = await _hkdf(_ck, inputKeyMaterial, 2);
    _ck = out[0];
    _cipher = CipherState._(SecretKey(out[1]));
  }

  Future<void> mixHash(List<int> data) async {
    _h = await _hash([..._h, ...data]);
  }

  Future<Uint8List> encryptAndHash(List<int> plaintext) async {
    final ciphertext = await _cipher.encryptWithAd(_h, plaintext);
    await mixHash(ciphertext);
    return ciphertext;
  }

  Future<Uint8List> decryptAndHash(List<int> ciphertext) async {
    final plaintext = await _cipher.decryptWithAd(_h, ciphertext);
    await mixHash(ciphertext);
    return plaintext;
  }

  Future<(CipherState, CipherState)> split() async {
    final out = await _hkdf(_ck, const [], 2);
    return (CipherState._(SecretKey(out[0])), CipherState._(SecretKey(out[1])));
  }
}

/// The result of a completed handshake.
class NoiseSession {
  NoiseSession({required this.send, required this.receive, required this.handshakeHash, required this.remoteStaticKey});

  /// Encrypts messages this side sends.
  final CipherState send;

  /// Decrypts messages this side receives.
  final CipherState receive;

  /// The final handshake hash `h`. Both sides hold the same value; Duo
  /// derives the pairing code from it (channel binding).
  final Uint8List handshakeHash;

  /// The peer's authenticated long-term public key.
  final Uint8List remoteStaticKey;
}

/// Runs the XX handshake pattern:
///
/// ```text
///   -> e
///   <- e, ee, s, es
///   -> s, se
/// ```
///
/// The initiator calls [writeMessage], [readMessage], [writeMessage];
/// the responder calls [readMessage], [writeMessage], [readMessage].
/// After the third message, [finish] returns the transport session.
class NoiseXXHandshake {
  NoiseXXHandshake._({required this.initiator, required NoiseKeyPair staticKey, NoiseKeyPair? ephemeralKey})
    : _s = staticKey,
      _fixedEphemeral = ephemeralKey;

  /// Creates a handshake. [prologue] must be identical on both sides.
  /// [ephemeralKey] is for test vectors only; leave it out in real use.
  static Future<NoiseXXHandshake> create({
    required bool initiator,
    required NoiseKeyPair staticKey,
    List<int> prologue = const [],
    NoiseKeyPair? ephemeralKey,
  }) async {
    final handshake = NoiseXXHandshake._(initiator: initiator, staticKey: staticKey, ephemeralKey: ephemeralKey);
    handshake._state = await _SymmetricState.initialize(noiseProtocolName);
    await handshake._state.mixHash(prologue);
    return handshake;
  }

  final bool initiator;
  final NoiseKeyPair _s;
  final NoiseKeyPair? _fixedEphemeral;
  late _SymmetricState _state;
  NoiseKeyPair? _e;
  Uint8List? _rs;
  Uint8List? _re;
  int _step = 0;

  /// This side's long-term public key.
  Uint8List get staticPublicKey => _s.publicKey;

  /// The peer's long-term public key, once a message carried it: for the
  /// initiator after the second message, before it reveals its own.
  Uint8List? get remoteStaticKey => _rs;

  /// Whether all three handshake messages have been processed.
  bool get isComplete => _step == 3;

  /// Whether it is this side's turn to write.
  bool get isMyTurn => isComplete ? false : (_step.isEven == initiator);

  Future<NoiseKeyPair> _newEphemeral() async => _fixedEphemeral ?? await NoiseKeyPair.generate();

  /// Produces the next handshake message carrying [payload].
  Future<Uint8List> writeMessage(List<int> payload) async {
    if (!isMyTurn) {
      throw StateError('not this side\'s turn to write');
    }
    final out = BytesBuilder(copy: false);
    switch (_step) {
      case 0: // -> e
        final e = _e = await _newEphemeral();
        out.add(e.publicKey);
        await _state.mixHash(e.publicKey);
      case 1: // <- e, ee, s, es
        final e = _e = await _newEphemeral();
        out.add(e.publicKey);
        await _state.mixHash(e.publicKey);
        await _state.mixKey(await _dh(e, _re!));
        out.add(await _state.encryptAndHash(_s.publicKey));
        await _state.mixKey(await _dh(_s, _re!));
      case 2: // -> s, se
        out.add(await _state.encryptAndHash(_s.publicKey));
        await _state.mixKey(await _dh(_s, _re!));
    }
    out.add(await _state.encryptAndHash(payload));
    _step++;
    final message = out.takeBytes();
    if (message.length > noiseMaxMessageLength) {
      throw NoiseException('handshake message too long');
    }
    return message;
  }

  /// Consumes the peer's next handshake message and returns its payload.
  Future<Uint8List> readMessage(List<int> message) async {
    if (isComplete || isMyTurn) {
      throw StateError('not this side\'s turn to read');
    }
    var offset = 0;
    Uint8List take(int length) {
      if (message.length - offset < length) {
        throw NoiseException('handshake message truncated');
      }
      final part = Uint8List.fromList(message.sublist(offset, offset + length));
      offset += length;
      return part;
    }

    switch (_step) {
      case 0: // -> e
        final re = _re = take(_dhLength);
        await _state.mixHash(re);
      case 1: // <- e, ee, s, es
        final re = _re = take(_dhLength);
        await _state.mixHash(re);
        await _state.mixKey(await _dh(_e!, re));
        _rs = await _state.decryptAndHash(take(_dhLength + noiseTagLength));
        await _state.mixKey(await _dh(_e!, _rs!));
      case 2: // -> s, se
        _rs = await _state.decryptAndHash(take(_dhLength + noiseTagLength));
        await _state.mixKey(await _dh(_e!, _rs!));
    }
    final payload = await _state.decryptAndHash(message.sublist(offset));
    _step++;
    return payload;
  }

  /// Splits the handshake into the two transport cipher states.
  Future<NoiseSession> finish() async {
    if (!isComplete) {
      throw StateError('handshake is not complete');
    }
    final (c1, c2) = await _state.split();
    return NoiseSession(
      send: initiator ? c1 : c2,
      receive: initiator ? c2 : c1,
      handshakeHash: Uint8List.fromList(_state._h),
      remoteStaticKey: _rs!,
    );
  }
}
