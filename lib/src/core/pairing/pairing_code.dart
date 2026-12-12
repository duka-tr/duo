import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Length of the pairing nonces in bytes.
const int pairingNonceLength = 32;

/// The commitment the responder sends before it learns the initiator's nonce.
Future<Uint8List> pairingCommitment(List<int> nonce) async {
  final digest = await Sha256().hash([...utf8.encode('duo-pair-commit'), ...nonce]);
  return Uint8List.fromList(digest.bytes);
}

/// The six-digit code both people compare.
///
/// It binds the Noise handshake hash (so both sides are on the same
/// encrypted session) to two nonces. The responder commits to its nonce
/// before it sees the initiator's, so a machine in the middle cannot pick
/// values that make the codes on both screens equal; its chance of an
/// undetected attack is one in a million per attempt. This is the
/// "numeric comparison" idea of Bluetooth Secure Simple Pairing.
Future<String> pairingCode({
  required List<int> handshakeHash,
  required List<int> initiatorNonce,
  required List<int> responderNonce,
}) async {
  final digest = await Sha256().hash([
    ...utf8.encode('duo-pair-code'),
    ...handshakeHash,
    ...initiatorNonce,
    ...responderNonce,
  ]);
  final value = ByteData.sublistView(Uint8List.fromList(digest.bytes)).getUint32(0) % 1000000;
  return value.toString().padLeft(6, '0');
}

/// Formats a pairing code for display, for example `123 456`.
String formatPairingCode(String code) => '${code.substring(0, 3)} ${code.substring(3)}';
