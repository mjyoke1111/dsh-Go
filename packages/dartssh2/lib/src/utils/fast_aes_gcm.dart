import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:pointycastle/export.dart';

import 'native_crypto.dart';

/// NIST SP 800-38D AES-GCM (AES-128 / AES-192 / AES-256) AEAD engine.
///
/// Uses a pooled single-slab native C11 hardware-accelerated backend (ARMv8
/// AES+PMULL / x86_64 AES-NI+PCLMULQDQ) when available via [NativeSshCrypto],
/// falling back automatically to a pure-Dart 8-bit Shoup GHASH implementation
/// with zero per-block heap allocations.
class FastAesGcmCipher {
  static const int blockSize = 16;
  static const int tagSize = 16;

  /// Precomputed 256-entry reduction table for shifting a GF(2^128) element
  /// right by 8 bits (multiplying by x^8 modulo x^128 + x^7 + x^2 + x + 1).
  /// Each entry is pre-shifted `<< 16` for direct XOR into the high 32-bit word.
  static final Uint32List _reductionTable = _buildReductionTable();

  FastAesGcmCipher(
    Uint8List key, {
    @visibleForTesting bool forcePureDart = false,
  }) {
    if (key.length != 16 && key.length != 24 && key.length != 32) {
      throw ArgumentError.value(
        key.length,
        'key.length',
        'AES-GCM key must be 16, 24, or 32 bytes',
      );
    }

    if (!forcePureDart) {
      _native = NativeSshCrypto.createAesGcm(key);
    } else {
      _native = null;
    }

    if (_native == null) {
      // GCM only ever uses forward AES encryption (for H, J0, and CTR keystream).
      final aes = AESEngine()..init(true, KeyParameter(Uint8List.fromList(key)));
      final hBlock = Uint8List(blockSize);
      aes.processBlock(hBlock, 0, hBlock, 0);
      _aes = aes;
      _table = _buildShoupTable(hBlock);
    } else {
      _aes = null;
      _table = null;
    }
  }

  late final NativeAesGcmHandle? _native;
  late final AESEngine? _aes;
  late final Uint32List? _table;

  /// Whether this cipher instance is backed by native hardware-accelerated FFI.
  bool get isNative => _native != null;

  /// Securely wipes and releases any native key schedule slab. Idempotent.
  void dispose() {
    _native?.dispose();
  }

  // Reusable 16-byte scratch buffers (zero per-packet / per-block allocations).
  final Uint8List _counterBuf = Uint8List(blockSize);
  final Uint8List _keystreamBuf = Uint8List(blockSize);
  final Uint8List _s0Buf = Uint8List(blockSize);
  final Uint8List _scratchBlock = Uint8List(blockSize);
  final Uint8List _tagBuf = Uint8List(tagSize);

  // GHASH accumulator stored as four big-endian unsigned 32-bit words.
  int _y0 = 0;
  int _y1 = 0;
  int _y2 = 0;
  int _y3 = 0;

  /// Encrypts [plaintext] with [nonce] and optional [aad], returning a freshly
  /// allocated `ciphertext || tag` buffer of length `plaintext.length + 16`.
  Uint8List encrypt({
    required Uint8List nonce,
    required Uint8List plaintext,
    Uint8List? aad,
  }) {
    final output = Uint8List(plaintext.length + tagSize);
    encryptInto(
      nonce: nonce,
      input: plaintext,
      output: output,
      aad: aad,
    );
    return output;
  }

  /// Encrypts `input[inputOffset .. inputOffset + inputLength)` and writes
  /// `ciphertext || tag` into `output[outputOffset .. outputOffset + len + 16)`.
  ///
  /// Supports safe in-place encryption when `identical(input, output)` and
  /// `inputOffset == outputOffset`. Returns total bytes written (`len + 16`).
  int encryptInto({
    required Uint8List nonce,
    required Uint8List input,
    required Uint8List output,
    int inputOffset = 0,
    int? inputLength,
    int outputOffset = 0,
    Uint8List? aad,
    int aadOffset = 0,
    int? aadLength,
  }) {
    final inLen = inputLength ?? (input.length - inputOffset);
    final aadLen = aad == null ? 0 : (aadLength ?? (aad.length - aadOffset));
    _validateSlice(input, inputOffset, inLen, 'input');
    if (aad != null) {
      _validateSlice(aad, aadOffset, aadLen, 'aad');
    }
    _validateSlice(output, outputOffset, inLen + tagSize, 'output');
    if (nonce.isEmpty) {
      throw ArgumentError.value(
        nonce.length,
        'nonce.length',
        'AES-GCM nonce must not be empty',
      );
    }

    final native = _native;
    if (native != null) {
      return native.encryptInto(
        nonce: nonce,
        input: input,
        output: output,
        inputOffset: inputOffset,
        inputLength: inLen,
        outputOffset: outputOffset,
        aad: aad,
        aadOffset: aadOffset,
        aadLength: aadLen,
      );
    }

    final aes = _aes!;
    _prepareJ0AndS0(nonce);
    var counter = (_readUint32BE(_counterBuf, 12) + 1) & 0xffffffff;

    _y0 = 0;
    _y1 = 0;
    _y2 = 0;
    _y3 = 0;
    if (aad != null && aadLen > 0) {
      _ghashBytes(aad, aadOffset, aadLen);
    }

    var inOff = inputOffset;
    var outOff = outputOffset;
    final inEnd = inputOffset + inLen;

    while (inOff + blockSize <= inEnd) {
      _writeUint32BE(_counterBuf, 12, counter);
      counter = (counter + 1) & 0xffffffff;
      aes.processBlock(_counterBuf, 0, _keystreamBuf, 0);

      final c0 = _readUint32BE(input, inOff) ^ _readUint32BE(_keystreamBuf, 0);
      final c1 =
          _readUint32BE(input, inOff + 4) ^ _readUint32BE(_keystreamBuf, 4);
      final c2 =
          _readUint32BE(input, inOff + 8) ^ _readUint32BE(_keystreamBuf, 8);
      final c3 =
          _readUint32BE(input, inOff + 12) ^ _readUint32BE(_keystreamBuf, 12);

      _writeUint32BE(output, outOff, c0);
      _writeUint32BE(output, outOff + 4, c1);
      _writeUint32BE(output, outOff + 8, c2);
      _writeUint32BE(output, outOff + 12, c3);

      _ghashMul(_y0 ^ c0, _y1 ^ c1, _y2 ^ c2, _y3 ^ c3);

      inOff += blockSize;
      outOff += blockSize;
    }

    if (inOff < inEnd) {
      final rem = inEnd - inOff;
      _writeUint32BE(_counterBuf, 12, counter);
      aes.processBlock(_counterBuf, 0, _keystreamBuf, 0);
      _scratchBlock.fillRange(0, blockSize, 0);
      for (var i = 0; i < rem; i++) {
        final c = input[inOff + i] ^ _keystreamBuf[i];
        output[outOff + i] = c;
        _scratchBlock[i] = c;
      }
      _ghashMul(
        _y0 ^ _readUint32BE(_scratchBlock, 0),
        _y1 ^ _readUint32BE(_scratchBlock, 4),
        _y2 ^ _readUint32BE(_scratchBlock, 8),
        _y3 ^ _readUint32BE(_scratchBlock, 12),
      );
      outOff += rem;
    }

    _ghashLengthBlock(aadLen, inLen);

    _writeUint32BE(output, outOff, _y0 ^ _readUint32BE(_s0Buf, 0));
    _writeUint32BE(output, outOff + 4, _y1 ^ _readUint32BE(_s0Buf, 4));
    _writeUint32BE(output, outOff + 8, _y2 ^ _readUint32BE(_s0Buf, 8));
    _writeUint32BE(output, outOff + 12, _y3 ^ _readUint32BE(_s0Buf, 12));

    return inLen + tagSize;
  }

  /// Authenticates and decrypts [ciphertextAndTag] (`ciphertext || 16-byte tag`).
  ///
  /// Verifies the 16-byte authentication tag in constant time BEFORE decrypting
  /// any plaintext. Throws [InvalidCipherTextException] on authentication
  /// failure without producing or leaking plaintext.
  Uint8List decrypt({
    required Uint8List nonce,
    required Uint8List ciphertextAndTag,
    Uint8List? aad,
  }) {
    if (ciphertextAndTag.length < tagSize) {
      throw InvalidCipherTextException('AES-GCM ciphertext too short');
    }
    final output = Uint8List(ciphertextAndTag.length - tagSize);
    decryptInto(
      nonce: nonce,
      input: ciphertextAndTag,
      output: output,
      aad: aad,
    );
    return output;
  }

  /// Authenticates `input[inputOffset .. inputOffset + inputLength)` and, ONLY
  /// after constant-time tag verification succeeds, decrypts plaintext into
  /// `output[outputOffset .. outputOffset + inputLength - 16)`.
  ///
  /// On tag failure, throws [InvalidCipherTextException] without touching
  /// [output]. Supports safe in-place decryption when `identical(input, output)`
  /// and `inputOffset == outputOffset`.
  int decryptInto({
    required Uint8List nonce,
    required Uint8List input,
    required Uint8List output,
    int inputOffset = 0,
    int? inputLength,
    int outputOffset = 0,
    Uint8List? aad,
    int aadOffset = 0,
    int? aadLength,
  }) {
    final inLen = inputLength ?? (input.length - inputOffset);
    final aadLen = aad == null ? 0 : (aadLength ?? (aad.length - aadOffset));
    _validateSlice(input, inputOffset, inLen, 'input');
    if (aad != null) {
      _validateSlice(aad, aadOffset, aadLen, 'aad');
    }
    if (inLen < tagSize) {
      throw InvalidCipherTextException('AES-GCM ciphertext too short');
    }
    final cipherLen = inLen - tagSize;
    _validateSlice(output, outputOffset, cipherLen, 'output');
    if (nonce.isEmpty) {
      throw ArgumentError.value(
        nonce.length,
        'nonce.length',
        'AES-GCM nonce must not be empty',
      );
    }

    final native = _native;
    if (native != null) {
      return native.decryptInto(
        nonce: nonce,
        input: input,
        output: output,
        inputOffset: inputOffset,
        inputLength: inLen,
        outputOffset: outputOffset,
        aad: aad,
        aadOffset: aadOffset,
        aadLength: aadLen,
      );
    }

    final aes = _aes!;
    _prepareJ0AndS0(nonce);

    _y0 = 0;
    _y1 = 0;
    _y2 = 0;
    _y3 = 0;
    if (aad != null && aadLen > 0) {
      _ghashBytes(aad, aadOffset, aadLen);
    }
    if (cipherLen > 0) {
      _ghashBytes(input, inputOffset, cipherLen);
    }
    _ghashLengthBlock(aadLen, cipherLen);

    _writeUint32BE(_tagBuf, 0, _y0 ^ _readUint32BE(_s0Buf, 0));
    _writeUint32BE(_tagBuf, 4, _y1 ^ _readUint32BE(_s0Buf, 4));
    _writeUint32BE(_tagBuf, 8, _y2 ^ _readUint32BE(_s0Buf, 8));
    _writeUint32BE(_tagBuf, 12, _y3 ^ _readUint32BE(_s0Buf, 12));

    final tagOffset = inputOffset + cipherLen;
    var diff = 0;
    for (var i = 0; i < tagSize; i++) {
      diff |= _tagBuf[i] ^ input[tagOffset + i];
    }
    if (diff != 0) {
      throw InvalidCipherTextException('AES-GCM authentication failed');
    }

    var counter = (_readUint32BE(_counterBuf, 12) + 1) & 0xffffffff;
    var inOff = inputOffset;
    var outOff = outputOffset;
    final inEnd = inputOffset + cipherLen;

    while (inOff + blockSize <= inEnd) {
      _writeUint32BE(_counterBuf, 12, counter);
      counter = (counter + 1) & 0xffffffff;
      aes.processBlock(_counterBuf, 0, _keystreamBuf, 0);

      final p0 = _readUint32BE(input, inOff) ^ _readUint32BE(_keystreamBuf, 0);
      final p1 =
          _readUint32BE(input, inOff + 4) ^ _readUint32BE(_keystreamBuf, 4);
      final p2 =
          _readUint32BE(input, inOff + 8) ^ _readUint32BE(_keystreamBuf, 8);
      final p3 =
          _readUint32BE(input, inOff + 12) ^ _readUint32BE(_keystreamBuf, 12);

      _writeUint32BE(output, outOff, p0);
      _writeUint32BE(output, outOff + 4, p1);
      _writeUint32BE(output, outOff + 8, p2);
      _writeUint32BE(output, outOff + 12, p3);

      inOff += blockSize;
      outOff += blockSize;
    }

    if (inOff < inEnd) {
      final rem = inEnd - inOff;
      _writeUint32BE(_counterBuf, 12, counter);
      aes.processBlock(_counterBuf, 0, _keystreamBuf, 0);
      for (var i = 0; i < rem; i++) {
        output[outOff + i] = input[inOff + i] ^ _keystreamBuf[i];
      }
    }

    return cipherLen;
  }

  void _prepareJ0AndS0(Uint8List nonce) {
    if (nonce.isEmpty) {
      throw ArgumentError.value(
        nonce.length,
        'nonce.length',
        'AES-GCM nonce must not be empty',
      );
    }
    if (nonce.length == 12) {
      _counterBuf.setRange(0, 12, nonce);
      _counterBuf[12] = 0;
      _counterBuf[13] = 0;
      _counterBuf[14] = 0;
      _counterBuf[15] = 1;
    } else {
      _y0 = 0;
      _y1 = 0;
      _y2 = 0;
      _y3 = 0;
      _ghashBytes(nonce, 0, nonce.length);
      final ivHi = nonce.length ~/ 0x20000000;
      final ivLo = (nonce.length & 0x1fffffff) << 3;
      _ghashMul(_y0, _y1, _y2 ^ ivHi, _y3 ^ ivLo);
      _writeUint32BE(_counterBuf, 0, _y0);
      _writeUint32BE(_counterBuf, 4, _y1);
      _writeUint32BE(_counterBuf, 8, _y2);
      _writeUint32BE(_counterBuf, 12, _y3);
    }
    _aes!.processBlock(_counterBuf, 0, _s0Buf, 0);
  }

  void _ghashLengthBlock(int aadLen, int cipherLen) {
    final aadHi = aadLen ~/ 0x20000000;
    final aadLo = (aadLen & 0x1fffffff) << 3;
    final cipherHi = cipherLen ~/ 0x20000000;
    final cipherLo = (cipherLen & 0x1fffffff) << 3;
    _ghashMul(
      _y0 ^ aadHi,
      _y1 ^ aadLo,
      _y2 ^ cipherHi,
      _y3 ^ cipherLo,
    );
  }

  void _ghashBytes(Uint8List data, int offset, int length) {
    if (length == 4) {
      // Fast path for SSH's 4-byte AAD (packet_length).
      _ghashMul(_y0 ^ _readUint32BE(data, offset), _y1, _y2, _y3);
      return;
    }

    var off = offset;
    final end = offset + length;
    while (off + blockSize <= end) {
      _ghashMul(
        _y0 ^ _readUint32BE(data, off),
        _y1 ^ _readUint32BE(data, off + 4),
        _y2 ^ _readUint32BE(data, off + 8),
        _y3 ^ _readUint32BE(data, off + 12),
      );
      off += blockSize;
    }

    final rem = end - off;
    if (rem > 0) {
      _scratchBlock.fillRange(0, blockSize, 0);
      for (var i = 0; i < rem; i++) {
        _scratchBlock[i] = data[off + i];
      }
      _ghashMul(
        _y0 ^ _readUint32BE(_scratchBlock, 0),
        _y1 ^ _readUint32BE(_scratchBlock, 4),
        _y2 ^ _readUint32BE(_scratchBlock, 8),
        _y3 ^ _readUint32BE(_scratchBlock, 12),
      );
    }
  }

  /// Computes `(y0, y1, y2, y3) * H mod (x^128 + x^7 + x^2 + x + 1)` using
  /// Shoup's 8-bit table (16 lookups + 16 XORs, zero heap allocations).
  void _ghashMul(int y0, int y1, int y2, int y3) {
    final m = _table!;
    final red = _reductionTable;

    // Byte 15 (LSB of y3).
    var idx = (y3 & 0xff) << 2;
    var z0 = m[idx];
    var z1 = m[idx + 1];
    var z2 = m[idx + 2];
    var z3 = m[idx + 3];

    // Bytes 14, 13, 12 of y3.
    for (var s = 8; s <= 24; s += 8) {
      final rem = z3 & 0xff;
      z3 = (z3 >>> 8) | ((z2 & 0xff) << 24);
      z2 = (z2 >>> 8) | ((z1 & 0xff) << 24);
      z1 = (z1 >>> 8) | ((z0 & 0xff) << 24);
      z0 = (z0 >>> 8) ^ red[rem];
      idx = ((y3 >>> s) & 0xff) << 2;
      z0 ^= m[idx];
      z1 ^= m[idx + 1];
      z2 ^= m[idx + 2];
      z3 ^= m[idx + 3];
    }

    // Bytes 11..8 (y2), 7..4 (y1), 3..0 (y0).
    for (var w = 0; w < 3; w++) {
      final word = w == 0 ? y2 : (w == 1 ? y1 : y0);
      for (var s = 0; s <= 24; s += 8) {
        final rem = z3 & 0xff;
        z3 = (z3 >>> 8) | ((z2 & 0xff) << 24);
        z2 = (z2 >>> 8) | ((z1 & 0xff) << 24);
        z1 = (z1 >>> 8) | ((z0 & 0xff) << 24);
        z0 = (z0 >>> 8) ^ red[rem];
        idx = ((word >>> s) & 0xff) << 2;
        z0 ^= m[idx];
        z1 ^= m[idx + 1];
        z2 ^= m[idx + 2];
        z3 ^= m[idx + 3];
      }
    }

    _y0 = z0;
    _y1 = z1;
    _y2 = z2;
    _y3 = z3;
  }

  static Uint32List _buildReductionTable() {
    final table = Uint32List(256);
    for (var rem = 0; rem < 256; rem++) {
      var r = 0;
      for (var k = 0; k < 8; k++) {
        if (((rem >>> (7 - k)) & 1) != 0) {
          r ^= 0xE100 >>> k;
        }
      }
      table[rem] = r << 16;
    }
    return table;
  }

  static Uint32List _buildShoupTable(Uint8List hBlock) {
    final table = Uint32List(256 * 4);
    const base128 = 128 * 4;
    table[base128] = _readUint32BE(hBlock, 0);
    table[base128 + 1] = _readUint32BE(hBlock, 4);
    table[base128 + 2] = _readUint32BE(hBlock, 8);
    table[base128 + 3] = _readUint32BE(hBlock, 12);

    // M[64], M[32], M[16], M[8], M[4], M[2], M[1] = x^k * H.
    for (var step = 64; step >= 1; step >>>= 1) {
      final prev = (step << 1) * 4;
      final w0 = table[prev];
      final w1 = table[prev + 1];
      final w2 = table[prev + 2];
      final w3 = table[prev + 3];
      final lsb = w3 & 1;
      final cur = step * 4;
      table[cur + 3] = (w3 >>> 1) | ((w2 & 1) << 31);
      table[cur + 2] = (w2 >>> 1) | ((w1 & 1) << 31);
      table[cur + 1] = (w1 >>> 1) | ((w0 & 1) << 31);
      table[cur] = (w0 >>> 1) ^ (lsb != 0 ? 0xE1000000 : 0);
    }

    // Fill remaining entries via GF(2) linearity: M[step + j] = M[step] ^ M[j].
    for (var step = 2; step < 256; step <<= 1) {
      final stepIdx = step * 4;
      final s0 = table[stepIdx];
      final s1 = table[stepIdx + 1];
      final s2 = table[stepIdx + 2];
      final s3 = table[stepIdx + 3];
      for (var j = 1; j < step; j++) {
        final jIdx = j * 4;
        final dst = (step + j) * 4;
        table[dst] = s0 ^ table[jIdx];
        table[dst + 1] = s1 ^ table[jIdx + 1];
        table[dst + 2] = s2 ^ table[jIdx + 2];
        table[dst + 3] = s3 ^ table[jIdx + 3];
      }
    }

    return table;
  }

  static void _validateSlice(Uint8List buf, int offset, int length, String name) {
    if (offset < 0 || length < 0 || offset + length > buf.length) {
      throw RangeError.range(
        length,
        0,
        buf.length - offset,
        '${name}Length',
      );
    }
  }

  static int _readUint32BE(Uint8List buf, int offset) {
    return (buf[offset] << 24) |
        (buf[offset + 1] << 16) |
        (buf[offset + 2] << 8) |
        buf[offset + 3];
  }

  static void _writeUint32BE(Uint8List buf, int offset, int value) {
    buf[offset] = (value >>> 24) & 0xff;
    buf[offset + 1] = (value >>> 16) & 0xff;
    buf[offset + 2] = (value >>> 8) & 0xff;
    buf[offset + 3] = value & 0xff;
  }
}
