import 'dart:typed_data';

import 'package:pointycastle/export.dart';

/// Thrown when an X25519 peer supplies a small-order public key whose shared
/// secret reduces to all zeroes (RFC 7748 §6.1 / RFC 8731 §3).
final class NativeX25519LowOrderError extends StateError {
  NativeX25519LowOrderError([
    super.message =
        'Native X25519 shared secret is all-zero (low-order peer public key)',
  ]);
}

/// Runtime bridge to the optional native C11 hardware-accelerated SSH crypto
/// library (`libfeather_extract` / `libfeather_crypto`).
///
/// On Web and platforms without `dart:ffi`, this stub reports native crypto as
/// unavailable and all ciphers fall back transparently to pure Dart.
final class NativeSshCrypto {
  NativeSshCrypto._();

  static const int capArmAes = 1 << 0;
  static const int capArmPmull = 1 << 1;
  static const int capArmSha2 = 1 << 2;
  static const int capArmNeon = 1 << 3;
  static const int capX86Aesni = 1 << 4;
  static const int capX86Pclmul = 1 << 5;
  static const int capX86Ssse3 = 1 << 6;
  static const int capX86Avx2 = 1 << 7;
  static const int capX86Sha = 1 << 8;
  static const int capX86Sse2 = 1 << 9;

  static bool get isAvailable => false;

  static int get capabilitiesBitmask => 0;

  static String get capabilitySummary => 'Pure Dart';

  static bool get hasX25519 => false;

  static bool get hasSha256 => false;

  static bool get hasSha512 => false;

  static bool get hasHmacSha512 => false;

  static bool get hasPrekeyedCtr => false;

  static bool get hasPrekeyedHmac => false;

  static bool get hasFusedEtm => false;

  static bool get hasWipeableAllocator => false;

  static NativeAesGcmHandle? createAesGcm(Uint8List key) => null;

  static NativeChaChaHandle? createChaCha20Poly1305(Uint8List keyMaterial) =>
      null;

  static NativeAesCtrCipher? createAesCtrCipher(Uint8List key, Uint8List iv) =>
      null;

  static NativeHmacSha256? createHmacSha256(Uint8List key) => null;

  static NativeHmacSha512? createHmacSha512(Uint8List key) => null;

  static NativeSha256Digest? createSha256Digest() => null;

  static NativeSha512Digest? createSha512Digest() => null;

  static Uint8List? sha256(Uint8List data) => null;

  static Uint8List? sha512(Uint8List data) => null;

  static Uint8List? x25519PublicKey(Uint8List privateKey) => null;

  static Uint8List? x25519SharedSecret(
    Uint8List privateKey,
    Uint8List peerPublicKey,
  ) =>
      null;

  static void disposeIfNative(Object? object) {}
}

final class NativeAesGcmHandle {
  NativeAesGcmHandle._();

  int encryptInto({
    required Uint8List nonce,
    required Uint8List input,
    required Uint8List output,
    required int inputOffset,
    required int inputLength,
    required int outputOffset,
    Uint8List? aad,
    required int aadOffset,
    required int aadLength,
  }) =>
      throw UnsupportedError('Native crypto requires dart:ffi');

  int decryptInto({
    required Uint8List nonce,
    required Uint8List input,
    required Uint8List output,
    required int inputOffset,
    required int inputLength,
    required int outputOffset,
    Uint8List? aad,
    required int aadOffset,
    required int aadLength,
  }) =>
      throw UnsupportedError('Native crypto requires dart:ffi');

  Uint8List encryptSshPacket({
    required Uint8List nonce,
    required Uint8List payload,
    required int paddingLength,
    required void Function(Uint8List buffer, int offset, int length)
        fillPadding,
  }) =>
      throw UnsupportedError('Native crypto requires dart:ffi');

  Uint8List decryptSshPacket({
    required Uint8List nonce,
    required Uint8List aad,
    required Uint8List encryptedInput,
  }) =>
      throw UnsupportedError('Native crypto requires dart:ffi');

  void dispose() {}
}

final class NativeChaChaHandle {
  NativeChaChaHandle._();

  Uint8List encryptPacket(Uint8List packet, int sequenceNumber) =>
      throw UnsupportedError('Native crypto requires dart:ffi');

  void encryptPacketInPlace(
    Uint8List buffer,
    int plaintextLength,
    int sequenceNumber,
  ) =>
      throw UnsupportedError('Native crypto requires dart:ffi');

  Uint8List encryptSshPacket({
    required Uint8List payload,
    required int paddingLength,
    required int sequenceNumber,
    required void Function(Uint8List buffer, int offset, int length)
        fillPadding,
  }) =>
      throw UnsupportedError('Native crypto requires dart:ffi');

  int decryptPacketLength(Uint8List encryptedLength, int sequenceNumber) =>
      throw UnsupportedError('Native crypto requires dart:ffi');

  Uint8List decryptPacket(Uint8List packet, int sequenceNumber) =>
      throw UnsupportedError('Native crypto requires dart:ffi');

  void dispose() {}
}

final class NativeAesCtrCipher implements BlockCipher {
  NativeAesCtrCipher._();

  @override
  String get algorithmName => 'AES/CTR-Native';

  @override
  int get blockSize => 16;

  @override
  void init(bool forEncryption, CipherParameters? params) =>
      throw UnsupportedError('Native crypto requires dart:ffi');

  @override
  void reset() {}

  @override
  Uint8List process(Uint8List data) =>
      throw UnsupportedError('Native crypto requires dart:ffi');

  @override
  int processBlock(Uint8List inp, int inpOff, Uint8List out, int outOff) =>
      throw UnsupportedError('Native crypto requires dart:ffi');

  Uint8List processBytes(Uint8List data) =>
      throw UnsupportedError('Native crypto requires dart:ffi');

  bool canFuseEtmWith(Mac mac) => false;

  Uint8List encryptSshEtmPacket({
    required Mac mac,
    required int sequenceNumber,
    required Uint8List payload,
    required int paddingLength,
    required void Function(Uint8List buffer, int offset, int length)
        fillPadding,
  }) =>
      throw UnsupportedError('Native crypto requires dart:ffi');

  void encryptEtmInPlace({
    required Mac mac,
    required int sequenceNumber,
    required Uint8List packet,
    required int packetLength,
  }) =>
      throw UnsupportedError('Native crypto requires dart:ffi');

  Uint8List decryptEtm({
    required Mac mac,
    required int sequenceNumber,
    required Uint8List packetWithLength,
    required Uint8List actualMac,
  }) =>
      throw UnsupportedError('Native crypto requires dart:ffi');

  void dispose() {}
}

final class NativeHmacSha256 implements Mac {
  NativeHmacSha256._();

  @override
  String get algorithmName => 'SHA-256/HMAC-Native';

  @override
  int get macSize => 32;

  @override
  void init(CipherParameters? params) =>
      throw UnsupportedError('Native crypto requires dart:ffi');

  @override
  void reset() {}

  @override
  Uint8List process(Uint8List data) =>
      throw UnsupportedError('Native crypto requires dart:ffi');

  @override
  void updateByte(int inp) =>
      throw UnsupportedError('Native crypto requires dart:ffi');

  @override
  void update(Uint8List inp, int inpOff, int len) =>
      throw UnsupportedError('Native crypto requires dart:ffi');

  @override
  int doFinal(Uint8List out, int outOff) =>
      throw UnsupportedError('Native crypto requires dart:ffi');

  Uint8List computeWithPrefix(Uint8List prefix, Uint8List data) =>
      throw UnsupportedError('Native crypto requires dart:ffi');

  Uint8List computeWithTwoPrefixes(
    Uint8List prefix1,
    Uint8List prefix2,
    Uint8List data,
  ) =>
      throw UnsupportedError('Native crypto requires dart:ffi');

  void dispose() {}
}

final class NativeHmacSha512 implements Mac {
  NativeHmacSha512._();

  @override
  String get algorithmName => 'SHA-512/HMAC-Native';

  @override
  int get macSize => 64;

  @override
  void init(CipherParameters? params) =>
      throw UnsupportedError('Native crypto requires dart:ffi');

  @override
  void reset() {}

  @override
  Uint8List process(Uint8List data) =>
      throw UnsupportedError('Native crypto requires dart:ffi');

  @override
  void updateByte(int inp) =>
      throw UnsupportedError('Native crypto requires dart:ffi');

  @override
  void update(Uint8List inp, int inpOff, int len) =>
      throw UnsupportedError('Native crypto requires dart:ffi');

  @override
  int doFinal(Uint8List out, int outOff) =>
      throw UnsupportedError('Native crypto requires dart:ffi');

  Uint8List computeWithPrefix(Uint8List prefix, Uint8List data) =>
      throw UnsupportedError('Native crypto requires dart:ffi');

  Uint8List computeWithTwoPrefixes(
    Uint8List prefix1,
    Uint8List prefix2,
    Uint8List data,
  ) =>
      throw UnsupportedError('Native crypto requires dart:ffi');

  void dispose() {}
}

final class NativeSha256Digest extends SHA256Digest {
  NativeSha256Digest._();
}

final class NativeSha512Digest extends SHA512Digest {
  NativeSha512Digest._();
}
