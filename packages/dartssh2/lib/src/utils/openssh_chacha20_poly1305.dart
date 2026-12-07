import 'dart:typed_data';

import 'package:dartssh2/src/utils/int.dart';
import 'package:pointycastle/export.dart';

/// The packet cipher defined by `chacha20-poly1305@openssh.com`.
///
/// This is not the RFC 8439 AEAD construction. OpenSSH uses two independent
/// ChaCha20 keys, encrypts the packet length separately, and authenticates the
/// raw encrypted length and body with Poly1305.
class OpenSSHChaCha20Poly1305 {
  static const keySize = 64;
  static const ivSize = 0;
  static const blockSize = 8;
  static const tagSize = 16;
  static const encryptedLengthSize = 4;

  static final Uint8List _zeroBlock = Uint8List(64);

  OpenSSHChaCha20Poly1305(Uint8List keyMaterial) {
    if (keyMaterial.length != keySize) {
      throw ArgumentError.value(
        keyMaterial.length,
        'keyMaterial.length',
        'OpenSSH ChaCha20-Poly1305 requires exactly $keySize bytes',
      );
    }

    // PROTOCOL.chacha20poly1305 names these K_2 and K_1 respectively.
    final payloadKey = Uint8List.fromList(keyMaterial.sublist(0, 32));
    final lengthKey = Uint8List.fromList(keyMaterial.sublist(32, 64));
    _payloadParams = ParametersWithIV(KeyParameter(payloadKey), _nonce);
    _lengthParams = ParametersWithIV(KeyParameter(lengthKey), _nonce);
  }

  final ChaCha20Engine _lengthCipher = ChaCha20Engine();
  final ChaCha20Engine _payloadCipher = ChaCha20Engine();
  final Poly1305 _poly1305 = Poly1305();

  final Uint8List _nonce = Uint8List(8);
  late final ByteData _nonceView = ByteData.sublistView(_nonce);
  final Uint8List _firstBlock = Uint8List(64);
  late final KeyParameter _polyKeyParam =
      KeyParameter(Uint8List.sublistView(_firstBlock, 0, 32));
  final Uint8List _lenBuf = Uint8List(encryptedLengthSize);
  late final ByteData _lenBufView = ByteData.sublistView(_lenBuf);
  final Uint8List _tagBuf = Uint8List(tagSize);

  late final ParametersWithIV<KeyParameter> _payloadParams;
  late final ParametersWithIV<KeyParameter> _lengthParams;

  /// Encrypts `packet_length || padding_length || payload || padding` directly
  /// into a single output buffer (`encrypted_length || encrypted_body || tag`).
  Uint8List encryptPacket(Uint8List packet, int sequenceNumber) {
    if (packet.length < encryptedLengthSize) {
      throw ArgumentError.value(
        packet,
        'packet',
        'Packet must include a four-byte length field',
      );
    }

    _writeNonce(sequenceNumber);

    final out = Uint8List(packet.length + tagSize);

    _lengthCipher.init(true, _lengthParams);
    _lengthCipher.processBytes(packet, 0, encryptedLengthSize, out, 0);

    _initPayloadAndPolyKey();
    final bodyLength = packet.length - encryptedLengthSize;
    if (bodyLength > 0) {
      _payloadCipher.processBytes(
        packet,
        encryptedLengthSize,
        bodyLength,
        out,
        encryptedLengthSize,
      );
    }

    _poly1305.init(_polyKeyParam);
    _poly1305.update(out, 0, packet.length);
    _poly1305.doFinal(out, packet.length);

    return out;
  }

  /// Encrypts `buffer[0 .. plaintextLength)` in place and appends the 16-byte
  /// Poly1305 tag into `buffer[plaintextLength .. plaintextLength + 16)`.
  ///
  /// Avoids allocating an intermediate plaintext buffer on the SSH send path.
  void encryptPacketInPlace(
    Uint8List buffer,
    int plaintextLength,
    int sequenceNumber,
  ) {
    if (plaintextLength < encryptedLengthSize ||
        buffer.length < plaintextLength + tagSize) {
      throw ArgumentError.value(
        plaintextLength,
        'plaintextLength',
        'Buffer must hold at least four length bytes plus the 16-byte tag',
      );
    }

    _writeNonce(sequenceNumber);

    _lengthCipher.init(true, _lengthParams);
    _lengthCipher.processBytes(buffer, 0, encryptedLengthSize, buffer, 0);

    _initPayloadAndPolyKey();
    final bodyLength = plaintextLength - encryptedLengthSize;
    if (bodyLength > 0) {
      _payloadCipher.processBytes(
        buffer,
        encryptedLengthSize,
        bodyLength,
        buffer,
        encryptedLengthSize,
      );
    }

    _poly1305.init(_polyKeyParam);
    _poly1305.update(buffer, 0, plaintextLength);
    _poly1305.doFinal(buffer, plaintextLength);
  }

  /// Decrypts the encrypted four-byte packet length without authenticating it.
  ///
  /// SSH needs this value to determine how many bytes belong to the packet.
  /// Call [decryptPacket] before using any packet contents.
  int decryptPacketLength(Uint8List encryptedLength, int sequenceNumber) {
    if (encryptedLength.length < encryptedLengthSize) {
      throw ArgumentError.value(
        encryptedLength,
        'encryptedLength',
        'Encrypted packet length must contain at least four bytes',
      );
    }

    _writeNonce(sequenceNumber);
    _lengthCipher.init(true, _lengthParams);
    _lengthCipher.processBytes(
      encryptedLength,
      0,
      encryptedLengthSize,
      _lenBuf,
      0,
    );
    return _lenBufView.getUint32(0);
  }

  /// Authenticates and decrypts a complete OpenSSH ChaCha20-Poly1305 packet.
  ///
  /// The returned bytes include the decrypted four-byte packet length. No
  /// plaintext is returned unless the Poly1305 tag is valid.
  Uint8List decryptPacket(Uint8List packet, int sequenceNumber) {
    const minimumPacketSize = encryptedLengthSize + tagSize;
    if (packet.length < minimumPacketSize) {
      throw ArgumentError.value(
        packet,
        'packet',
        'Encrypted packet is too short',
      );
    }

    final ciphertextLength = packet.length - tagSize;

    _writeNonce(sequenceNumber);
    _initPayloadAndPolyKey();

    _poly1305.init(_polyKeyParam);
    _poly1305.update(packet, 0, ciphertextLength);
    _poly1305.doFinal(_tagBuf, 0);

    var difference = 0;
    for (var i = 0; i < tagSize; i++) {
      difference |= _tagBuf[i] ^ packet[ciphertextLength + i];
    }
    if (difference != 0) {
      throw InvalidCipherTextException(
        'OpenSSH ChaCha20-Poly1305 authentication failed',
      );
    }

    final out = Uint8List(ciphertextLength);
    _lengthCipher.init(true, _lengthParams);
    _lengthCipher.processBytes(packet, 0, encryptedLengthSize, out, 0);

    final bodyLength = ciphertextLength - encryptedLengthSize;
    if (bodyLength > 0) {
      _payloadCipher.processBytes(
        packet,
        encryptedLengthSize,
        bodyLength,
        out,
        encryptedLengthSize,
      );
    }

    return out;
  }

  void _initPayloadAndPolyKey() {
    // OpenSSH generates 32 Poly1305 key bytes at counter zero, then explicitly
    // seeks to counter one for the packet body. Processing a full 64-byte zero
    // block leaves PointyCastle at exactly the same counter-one position.
    _payloadCipher.init(true, _payloadParams);
    _payloadCipher.processBytes(_zeroBlock, 0, 64, _firstBlock, 0);
  }

  void _writeNonce(int sequenceNumber) {
    if (sequenceNumber < 0 || sequenceNumber > 0xffffffff) {
      throw RangeError.range(
        sequenceNumber,
        0,
        0xffffffff,
        'sequenceNumber',
      );
    }

    // Two 32-bit writes rather than setUint64, which throws when compiled
    // to JavaScript: see utils/int.dart. sequenceNumber is checked above to
    // fit in 32 bits, so this is always exact.
    _nonceView.setUint64Split(0, sequenceNumber);
  }
}
