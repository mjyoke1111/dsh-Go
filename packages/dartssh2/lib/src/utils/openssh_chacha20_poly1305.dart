import 'dart:typed_data';

import 'package:dartssh2/src/utils/int.dart';
import 'package:meta/meta.dart';
import 'package:pointycastle/export.dart';

import 'native_crypto.dart';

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

  OpenSSHChaCha20Poly1305(
    Uint8List keyMaterial, {
    @visibleForTesting bool forcePureDart = false,
  }) {
    if (keyMaterial.length != keySize) {
      throw ArgumentError.value(
        keyMaterial.length,
        'keyMaterial.length',
        'OpenSSH ChaCha20-Poly1305 requires exactly $keySize bytes',
      );
    }

    if (!forcePureDart) {
      _native = NativeSshCrypto.createChaCha20Poly1305(keyMaterial);
    } else {
      _native = null;
    }

    if (_native == null) {
      // PROTOCOL.chacha20poly1305 names these K_2 and K_1 respectively.
      final payloadKey = Uint8List.fromList(keyMaterial.sublist(0, 32));
      final lengthKey = Uint8List.fromList(keyMaterial.sublist(32, 64));
      _lengthCipher = ChaCha20Engine();
      _payloadCipher = ChaCha20Engine();
      _poly1305 = Poly1305();
      _payloadParams = ParametersWithIV(KeyParameter(payloadKey), _nonce);
      _lengthParams = ParametersWithIV(KeyParameter(lengthKey), _nonce);
    } else {
      _lengthCipher = null;
      _payloadCipher = null;
      _poly1305 = null;
      _payloadParams = null;
      _lengthParams = null;
    }
  }

  late final NativeChaChaHandle? _native;
  late final ChaCha20Engine? _lengthCipher;
  late final ChaCha20Engine? _payloadCipher;
  late final Poly1305? _poly1305;

  late final Uint8List _nonce = Uint8List(8);
  late final ByteData _nonceView = ByteData.sublistView(_nonce);
  late final Uint8List _firstBlock = Uint8List(64);
  late final KeyParameter _polyKeyParam =
      KeyParameter(Uint8List.sublistView(_firstBlock, 0, 32));
  late final Uint8List _lenBuf = Uint8List(encryptedLengthSize);
  late final ByteData _lenBufView = ByteData.sublistView(_lenBuf);
  late final Uint8List _tagBuf = Uint8List(tagSize);

  late final ParametersWithIV<KeyParameter>? _payloadParams;
  late final ParametersWithIV<KeyParameter>? _lengthParams;

  /// Whether this cipher instance is backed by native SIMD FFI.
  bool get isNative => _native != null;

  /// Securely wipes and releases any native key slab. Idempotent.
  void dispose() {
    _native?.dispose();
  }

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
    _validateSequenceNumber(sequenceNumber);

    final native = _native;
    if (native != null) {
      return native.encryptPacket(packet, sequenceNumber);
    }

    _writeNonce(sequenceNumber);

    final out = Uint8List(packet.length + tagSize);

    final lengthCipher = _lengthCipher!;
    final payloadCipher = _payloadCipher!;
    final poly1305 = _poly1305!;

    lengthCipher.init(true, _lengthParams!);
    lengthCipher.processBytes(packet, 0, encryptedLengthSize, out, 0);

    _initPayloadAndPolyKey();
    final bodyLength = packet.length - encryptedLengthSize;
    if (bodyLength > 0) {
      payloadCipher.processBytes(
        packet,
        encryptedLengthSize,
        bodyLength,
        out,
        encryptedLengthSize,
      );
    }

    poly1305.init(_polyKeyParam);
    poly1305.update(out, 0, packet.length);
    poly1305.doFinal(out, packet.length);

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
    _validateSequenceNumber(sequenceNumber);

    final native = _native;
    if (native != null) {
      native.encryptPacketInPlace(buffer, plaintextLength, sequenceNumber);
      return;
    }

    _writeNonce(sequenceNumber);

    final lengthCipher = _lengthCipher!;
    final payloadCipher = _payloadCipher!;
    final poly1305 = _poly1305!;

    lengthCipher.init(true, _lengthParams!);
    lengthCipher.processBytes(buffer, 0, encryptedLengthSize, buffer, 0);

    _initPayloadAndPolyKey();
    final bodyLength = plaintextLength - encryptedLengthSize;
    if (bodyLength > 0) {
      payloadCipher.processBytes(
        buffer,
        encryptedLengthSize,
        bodyLength,
        buffer,
        encryptedLengthSize,
      );
    }

    poly1305.init(_polyKeyParam);
    poly1305.update(buffer, 0, plaintextLength);
    poly1305.doFinal(buffer, plaintextLength);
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
    _validateSequenceNumber(sequenceNumber);

    final native = _native;
    if (native != null) {
      return native.decryptPacketLength(encryptedLength, sequenceNumber);
    }

    _writeNonce(sequenceNumber);
    final lengthCipher = _lengthCipher!;
    lengthCipher.init(true, _lengthParams!);
    lengthCipher.processBytes(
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
    _validateSequenceNumber(sequenceNumber);

    final native = _native;
    if (native != null) {
      return native.decryptPacket(packet, sequenceNumber);
    }

    final ciphertextLength = packet.length - tagSize;

    _writeNonce(sequenceNumber);
    _initPayloadAndPolyKey();

    final poly1305 = _poly1305!;
    poly1305.init(_polyKeyParam);
    poly1305.update(packet, 0, ciphertextLength);
    poly1305.doFinal(_tagBuf, 0);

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
    final lengthCipher = _lengthCipher!;
    final payloadCipher = _payloadCipher!;
    lengthCipher.init(true, _lengthParams!);
    lengthCipher.processBytes(packet, 0, encryptedLengthSize, out, 0);

    final bodyLength = ciphertextLength - encryptedLengthSize;
    if (bodyLength > 0) {
      payloadCipher.processBytes(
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
    final payloadCipher = _payloadCipher!;
    payloadCipher.init(true, _payloadParams!);
    payloadCipher.processBytes(_zeroBlock, 0, 64, _firstBlock, 0);
  }

  static void _validateSequenceNumber(int sequenceNumber) {
    if (sequenceNumber < 0 || sequenceNumber > 0xffffffff) {
      throw RangeError.range(
        sequenceNumber,
        0,
        0xffffffff,
        'sequenceNumber',
      );
    }
  }

  void _writeNonce(int sequenceNumber) {
    // Two 32-bit writes rather than setUint64, which throws when compiled
    // to JavaScript: see utils/int.dart. sequenceNumber is checked above to
    // fit in 32 bits, so this is always exact.
    _nonceView.setUint64Split(0, sequenceNumber);
  }
}
