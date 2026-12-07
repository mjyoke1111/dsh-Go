import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

typedef _CapsNative = Uint32 Function();
typedef _CapsDart = int Function();

typedef _BufAllocNative = Pointer<Void> Function(Size);
typedef _BufAllocDart = Pointer<Void> Function(int);

typedef _BufFreeNative = Void Function(Pointer<Void>);
typedef _BufFreeDart = void Function(Pointer<Void>);

typedef _BufWipeFreeNative = Void Function(Pointer<Void>, Size);
typedef _BufWipeFreeDart = void Function(Pointer<Void>, int);

typedef _AesGcmKeyInitNative = Int32 Function(
  Pointer<Void>,
  Pointer<Uint8>,
  Size,
);
typedef _AesGcmKeyInitDart = int Function(
  Pointer<Void>,
  Pointer<Uint8>,
  int,
);

typedef _AesGcmCryptCtxNative = Int32 Function(
  Pointer<Void>,
  Pointer<Uint8>,
  Size,
  Pointer<Uint8>,
  Size,
  Pointer<Uint8>,
  Size,
  Pointer<Uint8>,
  Pointer<Uint8>,
);
typedef _AesGcmCryptCtxDart = int Function(
  Pointer<Void>,
  Pointer<Uint8>,
  int,
  Pointer<Uint8>,
  int,
  Pointer<Uint8>,
  int,
  Pointer<Uint8>,
  Pointer<Uint8>,
);

typedef _ChaChaCryptNative = Int32 Function(
  Pointer<Uint8>,
  Uint64,
  Pointer<Uint8>,
  Size,
  Pointer<Uint8>,
);
typedef _ChaChaCryptDart = int Function(
  Pointer<Uint8>,
  int,
  Pointer<Uint8>,
  int,
  Pointer<Uint8>,
);

typedef _ChaChaDecryptLenNative = Uint32 Function(
  Pointer<Uint8>,
  Uint64,
  Pointer<Uint8>,
);
typedef _ChaChaDecryptLenDart = int Function(
  Pointer<Uint8>,
  int,
  Pointer<Uint8>,
);

typedef _AesCtrCryptNative = Int32 Function(
  Pointer<Uint8>,
  Size,
  Pointer<Uint8>,
  Pointer<Uint8>,
  Size,
  Pointer<Uint8>,
);
typedef _AesCtrCryptDart = int Function(
  Pointer<Uint8>,
  int,
  Pointer<Uint8>,
  Pointer<Uint8>,
  int,
  Pointer<Uint8>,
);

typedef _HmacSha256Native = Int32 Function(
  Pointer<Uint8>,
  Size,
  Pointer<Uint8>,
  Size,
  Pointer<Uint8>,
  Size,
  Pointer<Uint8>,
);
typedef _HmacSha256Dart = int Function(
  Pointer<Uint8>,
  int,
  Pointer<Uint8>,
  int,
  Pointer<Uint8>,
  int,
  Pointer<Uint8>,
);

final class _FeatherCryptoBindings {
  _FeatherCryptoBindings(DynamicLibrary lib)
      : caps = lib.lookupFunction<_CapsNative, _CapsDart>(
          'feather_crypto_caps',
          isLeaf: true,
        ),
        bufAlloc = lib.lookupFunction<_BufAllocNative, _BufAllocDart>(
          'feather_buf_alloc',
          isLeaf: true,
        ),
        bufFree = lib.lookupFunction<_BufFreeNative, _BufFreeDart>(
          'feather_buf_free',
          isLeaf: true,
        ),
        bufWipeFree = lib.lookupFunction<_BufWipeFreeNative, _BufWipeFreeDart>(
          'feather_buf_wipe_free',
          isLeaf: true,
        ),
        aesGcmKeyInit =
            lib.lookupFunction<_AesGcmKeyInitNative, _AesGcmKeyInitDart>(
          'feather_aes_gcm_key_init',
          isLeaf: true,
        ),
        aesGcmEncryptCtx =
            lib.lookupFunction<_AesGcmCryptCtxNative, _AesGcmCryptCtxDart>(
          'feather_aes_gcm_encrypt_ctx',
          isLeaf: true,
        ),
        aesGcmDecryptCtx =
            lib.lookupFunction<_AesGcmCryptCtxNative, _AesGcmCryptCtxDart>(
          'feather_aes_gcm_decrypt_ctx',
          isLeaf: true,
        ),
        chachaEncrypt =
            lib.lookupFunction<_ChaChaCryptNative, _ChaChaCryptDart>(
          'feather_chacha20_poly1305_encrypt',
          isLeaf: true,
        ),
        chachaDecrypt =
            lib.lookupFunction<_ChaChaCryptNative, _ChaChaCryptDart>(
          'feather_chacha20_poly1305_decrypt',
          isLeaf: true,
        ),
        chachaDecryptLen =
            lib.lookupFunction<_ChaChaDecryptLenNative, _ChaChaDecryptLenDart>(
          'feather_chacha20_poly1305_decrypt_len',
          isLeaf: true,
        ),
        aesCtrCrypt = lib.lookupFunction<_AesCtrCryptNative, _AesCtrCryptDart>(
          'feather_aes_ctr_crypt',
          isLeaf: true,
        ),
        hmacSha256 = lib.lookupFunction<_HmacSha256Native, _HmacSha256Dart>(
          'feather_hmac_sha256',
          isLeaf: true,
        ),
        finalizer = NativeFinalizer(
          lib.lookup<NativeFinalizerFunction>('feather_buf_free'),
        );

  final _CapsDart caps;
  final _BufAllocDart bufAlloc;
  final _BufFreeDart bufFree;
  final _BufWipeFreeDart bufWipeFree;
  final _AesGcmKeyInitDart aesGcmKeyInit;
  final _AesGcmCryptCtxDart aesGcmEncryptCtx;
  final _AesGcmCryptCtxDart aesGcmDecryptCtx;
  final _ChaChaCryptDart chachaEncrypt;
  final _ChaChaCryptDart chachaDecrypt;
  final _ChaChaDecryptLenDart chachaDecryptLen;
  final _AesCtrCryptDart aesCtrCrypt;
  final _HmacSha256Dart hmacSha256;
  final NativeFinalizer finalizer;
}

/// Runtime bridge to the optional native C11 hardware-accelerated SSH crypto
/// library (`libfeather_extract` / `libfeather_crypto`).
///
/// Looks up symbols lazily once, caching `null` safely when no native library
/// is available so callers fall back transparently to pure Dart.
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

  static const int _errAuthFailed = -2;

  static bool _loaded = false;
  static _FeatherCryptoBindings? _bindings;
  static int _cachedCaps = 0;

  static _FeatherCryptoBindings? _ensureBindings() {
    if (_loaded) return _bindings;
    _loaded = true;

    for (final candidate in _candidateLibraries()) {
      final lib = _tryOpen(candidate);
      if (lib == null) continue;
      final bound = _tryBind(lib);
      if (bound != null) {
        _bindings = bound;
        _cachedCaps = bound.caps();
        return bound;
      }
    }

    try {
      final bound = _tryBind(DynamicLibrary.process());
      if (bound != null) {
        _bindings = bound;
        _cachedCaps = bound.caps();
        return bound;
      }
    } on Object {
      // Process image does not export feather_crypto symbols.
    }

    return null;
  }

  static List<String> _candidateLibraries() {
    final candidates = <String>[];
    final envPath = Platform.environment['FEATHER_CRYPTO_LIB'];
    if (envPath != null && envPath.isNotEmpty) {
      candidates.add(envPath);
    }

    final execDir = _executableDir();
    if (Platform.isAndroid) {
      candidates.addAll(const ['libfeather_extract.so', 'libfeather_crypto.so']);
    } else if (Platform.isLinux) {
      candidates.addAll(const ['libfeather_crypto.so', 'libfeather_extract.so']);
      if (execDir != null) {
        candidates.add('$execDir/lib/libfeather_crypto.so');
        candidates.add('$execDir/libfeather_crypto.so');
      }
    } else if (Platform.isMacOS || Platform.isIOS) {
      candidates.add('libfeather_crypto.dylib');
      if (execDir != null) {
        candidates.add('$execDir/../Frameworks/libfeather_crypto.dylib');
        candidates.add('$execDir/libfeather_crypto.dylib');
      }
    } else if (Platform.isWindows) {
      candidates.add('feather_crypto.dll');
      if (execDir != null) {
        candidates.add('$execDir\\feather_crypto.dll');
      }
    }
    return candidates;
  }

  static String? _executableDir() {
    try {
      final exe = Platform.resolvedExecutable;
      if (exe.isEmpty) return null;
      return File(exe).parent.path;
    } on Object {
      return null;
    }
  }

  static DynamicLibrary? _tryOpen(String path) {
    try {
      return DynamicLibrary.open(path);
    } on Object {
      return null;
    }
  }

  static _FeatherCryptoBindings? _tryBind(DynamicLibrary lib) {
    try {
      return _FeatherCryptoBindings(lib);
    } on Object {
      return null;
    }
  }

  /// Whether the native crypto library was loaded and all symbols resolved.
  static bool get isAvailable => _ensureBindings() != null;

  /// Runtime hardware capability bitmask (`cap*` constants), or `0` if unavailable.
  static int get capabilitiesBitmask {
    _ensureBindings();
    return _cachedCaps;
  }

  /// Human-readable description of the active crypto acceleration backend.
  static String get capabilitySummary {
    if (!isAvailable) return 'Pure Dart';
    final caps = _cachedCaps;
    final features = <String>[];
    if ((caps & capArmAes) != 0) features.add('AES');
    if ((caps & capArmPmull) != 0) features.add('PMULL');
    if ((caps & capArmSha2) != 0) features.add('SHA2');
    if ((caps & capArmNeon) != 0) features.add('NEON');
    if (features.isNotEmpty) {
      return 'ARMv8 ${features.join('+')}';
    }
    if ((caps & capX86Aesni) != 0) features.add('AES-NI');
    if ((caps & capX86Pclmul) != 0) features.add('PCLMUL');
    if ((caps & capX86Ssse3) != 0) features.add('SSSE3');
    if ((caps & capX86Avx2) != 0) features.add('AVX2');
    if ((caps & capX86Sha) != 0) features.add('SHA');
    if (features.isNotEmpty) {
      return 'x86_64 ${features.join('+')}';
    }
    return 'Native C (SW)';
  }

  static NativeAesGcmHandle? createAesGcm(Uint8List key) {
    final bindings = _ensureBindings();
    if (bindings == null) return null;
    return NativeAesGcmHandle._create(bindings, key);
  }

  static NativeChaChaHandle? createChaCha20Poly1305(Uint8List keyMaterial) {
    final bindings = _ensureBindings();
    if (bindings == null) return null;
    return NativeChaChaHandle._create(bindings, keyMaterial);
  }

  static NativeAesCtrCipher? createAesCtrCipher(Uint8List key, Uint8List iv) {
    final bindings = _ensureBindings();
    if (bindings == null) return null;
    return NativeAesCtrCipher._create(bindings, key, iv);
  }

  static NativeHmacSha256? createHmacSha256(Uint8List key) {
    final bindings = _ensureBindings();
    if (bindings == null) return null;
    return NativeHmacSha256._create(bindings, key);
  }

  static void disposeIfNative(Object? object) {
    if (object is NativeAesCtrCipher) {
      object.dispose();
    } else if (object is NativeHmacSha256) {
      object.dispose();
    }
  }
}

/// Pooled single-slab native AES-GCM context (`320B ctx + 64B meta + 36 KiB IO`).
final class NativeAesGcmHandle implements Finalizable {
  static const int _tagOffset = 320;
  static const int _nonceOffset = 336;
  static const int _nonceInlineCap = 16;
  static const int _aadOffset = 352;
  static const int _aadInlineCap = 32;
  static const int _ioOffset = 384;
  static const int _ioCap = 36 * 1024;
  static const int _slabSize = _ioOffset + _ioCap;

  NativeAesGcmHandle._(this._bindings, this._slab) {
    final base = _slab.address;
    _tagPtr = Pointer<Uint8>.fromAddress(base + _tagOffset);
    _noncePtr = Pointer<Uint8>.fromAddress(base + _nonceOffset);
    _aadPtr = Pointer<Uint8>.fromAddress(base + _aadOffset);
    _ioPtr = Pointer<Uint8>.fromAddress(base + _ioOffset);
    _tagView = _tagPtr.asTypedList(16);
    _nonceView = _noncePtr.asTypedList(_nonceInlineCap);
    _aadView = _aadPtr.asTypedList(_aadInlineCap);
    _ioView = _ioPtr.asTypedList(_ioCap);
    _bindings.finalizer.attach(
      this,
      _slab,
      detach: this,
      externalSize: _slabSize,
    );
  }

  static NativeAesGcmHandle? _create(
    _FeatherCryptoBindings bindings,
    Uint8List key,
  ) {
    if (key.length != 16 && key.length != 24 && key.length != 32) {
      return null;
    }
    final slab = bindings.bufAlloc(_slabSize);
    if (slab.address == 0) return null;
    final keyPtr = Pointer<Uint8>.fromAddress(slab.address + _ioOffset);
    final keyView = keyPtr.asTypedList(key.length);
    keyView.setRange(0, key.length, key);
    final rc = bindings.aesGcmKeyInit(slab, keyPtr, key.length);
    keyView.fillRange(0, key.length, 0);
    if (rc != 0) {
      bindings.bufWipeFree(slab, _slabSize);
      return null;
    }
    return NativeAesGcmHandle._(bindings, slab);
  }

  final _FeatherCryptoBindings _bindings;
  Pointer<Void> _slab;
  late final Pointer<Uint8> _tagPtr;
  late final Pointer<Uint8> _noncePtr;
  late final Pointer<Uint8> _aadPtr;
  late final Pointer<Uint8> _ioPtr;
  late final Uint8List _tagView;
  late final Uint8List _nonceView;
  late final Uint8List _aadView;
  late final Uint8List _ioView;
  bool _disposed = false;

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
  }) {
    if (_disposed) {
      throw StateError('FastAesGcmCipher has been disposed');
    }
    if (nonce.length <= _nonceInlineCap &&
        aadLength <= _aadInlineCap &&
        inputLength <= _ioCap) {
      _nonceView.setRange(0, nonce.length, nonce);
      if (aad != null && aadLength > 0) {
        _aadView.setRange(0, aadLength, aad, aadOffset);
      }
      if (inputLength > 0) {
        _ioView.setRange(0, inputLength, input, inputOffset);
      }
      final rc = _bindings.aesGcmEncryptCtx(
        _slab,
        _noncePtr,
        nonce.length,
        aadLength > 0 ? _aadPtr : nullptr,
        aadLength,
        inputLength > 0 ? _ioPtr : nullptr,
        inputLength,
        inputLength > 0 ? _ioPtr : nullptr,
        _tagPtr,
      );
      if (rc != 0) {
        throw StateError('Native AES-GCM encrypt failed ($rc)');
      }
      if (inputLength > 0) {
        output.setRange(outputOffset, outputOffset + inputLength, _ioView);
      }
      output.setRange(
        outputOffset + inputLength,
        outputOffset + inputLength + 16,
        _tagView,
      );
      return inputLength + 16;
    }
    return _encryptOversized(
      nonce: nonce,
      input: input,
      output: output,
      inputOffset: inputOffset,
      inputLength: inputLength,
      outputOffset: outputOffset,
      aad: aad,
      aadOffset: aadOffset,
      aadLength: aadLength,
    );
  }

  int _encryptOversized({
    required Uint8List nonce,
    required Uint8List input,
    required Uint8List output,
    required int inputOffset,
    required int inputLength,
    required int outputOffset,
    Uint8List? aad,
    required int aadOffset,
    required int aadLength,
  }) {
    final nonceAlign = (nonce.length + 15) & ~15;
    final aadAlign = (aadLength + 15) & ~15;
    final total = nonceAlign + aadAlign + (inputLength > 0 ? inputLength : 16);
    final tmp = _bindings.bufAlloc(total);
    if (tmp.address == 0) {
      throw StateError('Native AES-GCM buffer allocation failed');
    }
    try {
      final base = tmp.address;
      final nPtr = Pointer<Uint8>.fromAddress(base);
      final aPtr = Pointer<Uint8>.fromAddress(base + nonceAlign);
      final dPtr = Pointer<Uint8>.fromAddress(base + nonceAlign + aadAlign);
      nPtr.asTypedList(nonce.length).setRange(0, nonce.length, nonce);
      if (aad != null && aadLength > 0) {
        aPtr.asTypedList(aadLength).setRange(0, aadLength, aad, aadOffset);
      }
      final Uint8List? dView =
          inputLength > 0 ? dPtr.asTypedList(inputLength) : null;
      if (dView != null) {
        dView.setRange(0, inputLength, input, inputOffset);
      }
      final rc = _bindings.aesGcmEncryptCtx(
        _slab,
        nPtr,
        nonce.length,
        aadLength > 0 ? aPtr : nullptr,
        aadLength,
        inputLength > 0 ? dPtr : nullptr,
        inputLength,
        inputLength > 0 ? dPtr : nullptr,
        _tagPtr,
      );
      if (rc != 0) {
        throw StateError('Native AES-GCM encrypt failed ($rc)');
      }
      if (dView != null) {
        output.setRange(outputOffset, outputOffset + inputLength, dView);
      }
      output.setRange(
        outputOffset + inputLength,
        outputOffset + inputLength + 16,
        _tagView,
      );
      return inputLength + 16;
    } finally {
      _bindings.bufWipeFree(tmp, total);
    }
  }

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
  }) {
    if (_disposed) {
      throw StateError('FastAesGcmCipher has been disposed');
    }
    if (inputLength < 16) {
      throw InvalidCipherTextException('AES-GCM ciphertext shorter than 16-byte tag');
    }
    final cipherLen = inputLength - 16;
    if (nonce.length <= _nonceInlineCap &&
        aadLength <= _aadInlineCap &&
        cipherLen <= _ioCap) {
      _nonceView.setRange(0, nonce.length, nonce);
      if (aad != null && aadLength > 0) {
        _aadView.setRange(0, aadLength, aad, aadOffset);
      }
      if (cipherLen > 0) {
        _ioView.setRange(0, cipherLen, input, inputOffset);
      }
      _tagView.setRange(0, 16, input, inputOffset + cipherLen);
      final rc = _bindings.aesGcmDecryptCtx(
        _slab,
        _noncePtr,
        nonce.length,
        aadLength > 0 ? _aadPtr : nullptr,
        aadLength,
        cipherLen > 0 ? _ioPtr : nullptr,
        cipherLen,
        _tagPtr,
        cipherLen > 0 ? _ioPtr : nullptr,
      );
      if (rc == NativeSshCrypto._errAuthFailed) {
        throw InvalidCipherTextException('AES-GCM authentication failed');
      }
      if (rc != 0) {
        throw StateError('Native AES-GCM decrypt failed ($rc)');
      }
      if (cipherLen > 0) {
        output.setRange(outputOffset, outputOffset + cipherLen, _ioView);
      }
      return cipherLen;
    }
    return _decryptOversized(
      nonce: nonce,
      input: input,
      output: output,
      inputOffset: inputOffset,
      cipherLen: cipherLen,
      outputOffset: outputOffset,
      aad: aad,
      aadOffset: aadOffset,
      aadLength: aadLength,
    );
  }

  int _decryptOversized({
    required Uint8List nonce,
    required Uint8List input,
    required Uint8List output,
    required int inputOffset,
    required int cipherLen,
    required int outputOffset,
    Uint8List? aad,
    required int aadOffset,
    required int aadLength,
  }) {
    final nonceAlign = (nonce.length + 15) & ~15;
    final aadAlign = (aadLength + 15) & ~15;
    final total = nonceAlign + aadAlign + (cipherLen > 0 ? cipherLen : 16);
    final tmp = _bindings.bufAlloc(total);
    if (tmp.address == 0) {
      throw StateError('Native AES-GCM buffer allocation failed');
    }
    try {
      final base = tmp.address;
      final nPtr = Pointer<Uint8>.fromAddress(base);
      final aPtr = Pointer<Uint8>.fromAddress(base + nonceAlign);
      final dPtr = Pointer<Uint8>.fromAddress(base + nonceAlign + aadAlign);
      nPtr.asTypedList(nonce.length).setRange(0, nonce.length, nonce);
      if (aad != null && aadLength > 0) {
        aPtr.asTypedList(aadLength).setRange(0, aadLength, aad, aadOffset);
      }
      final Uint8List? dView =
          cipherLen > 0 ? dPtr.asTypedList(cipherLen) : null;
      if (dView != null) {
        dView.setRange(0, cipherLen, input, inputOffset);
      }
      _tagView.setRange(0, 16, input, inputOffset + cipherLen);
      final rc = _bindings.aesGcmDecryptCtx(
        _slab,
        nPtr,
        nonce.length,
        aadLength > 0 ? aPtr : nullptr,
        aadLength,
        cipherLen > 0 ? dPtr : nullptr,
        cipherLen,
        _tagPtr,
        cipherLen > 0 ? dPtr : nullptr,
      );
      if (rc == NativeSshCrypto._errAuthFailed) {
        throw InvalidCipherTextException('AES-GCM authentication failed');
      }
      if (rc != 0) {
        throw StateError('Native AES-GCM decrypt failed ($rc)');
      }
      if (dView != null) {
        output.setRange(outputOffset, outputOffset + cipherLen, dView);
      }
      return cipherLen;
    } finally {
      _bindings.bufWipeFree(tmp, total);
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _bindings.finalizer.detach(this);
    _bindings.bufWipeFree(_slab, _slabSize);
    _slab = nullptr;
  }
}

/// Pooled single-slab native OpenSSH ChaCha20-Poly1305 context (`64B key + 36 KiB IO`).
final class NativeChaChaHandle implements Finalizable {
  static const int _keySize = 64;
  static const int _lenOffset = 64;
  static const int _ioOffset = 80;
  static const int _ioCap = 36 * 1024;
  static const int _slabSize = _ioOffset + _ioCap;

  NativeChaChaHandle._(this._bindings, this._slab) {
    final base = _slab.address;
    _keyPtr = Pointer<Uint8>.fromAddress(base);
    _lenPtr = Pointer<Uint8>.fromAddress(base + _lenOffset);
    _ioPtr = Pointer<Uint8>.fromAddress(base + _ioOffset);
    _lenView = _lenPtr.asTypedList(4);
    _ioView = _ioPtr.asTypedList(_ioCap);
    _bindings.finalizer.attach(
      this,
      _slab,
      detach: this,
      externalSize: _slabSize,
    );
  }

  static NativeChaChaHandle? _create(
    _FeatherCryptoBindings bindings,
    Uint8List keyMaterial,
  ) {
    if (keyMaterial.length != _keySize) return null;
    final slab = bindings.bufAlloc(_slabSize);
    if (slab.address == 0) return null;
    Pointer<Uint8>.fromAddress(slab.address)
        .asTypedList(_keySize)
        .setRange(0, _keySize, keyMaterial);
    return NativeChaChaHandle._(bindings, slab);
  }

  final _FeatherCryptoBindings _bindings;
  Pointer<Void> _slab;
  late final Pointer<Uint8> _keyPtr;
  late final Pointer<Uint8> _lenPtr;
  late final Pointer<Uint8> _ioPtr;
  late final Uint8List _lenView;
  late final Uint8List _ioView;
  bool _disposed = false;

  Uint8List encryptPacket(Uint8List packet, int sequenceNumber) {
    final totalOut = packet.length + 16;
    final out = Uint8List(totalOut);
    _encryptRange(packet, packet.length, sequenceNumber, out);
    return out;
  }

  void encryptPacketInPlace(
    Uint8List buffer,
    int plaintextLength,
    int sequenceNumber,
  ) {
    _encryptRange(buffer, plaintextLength, sequenceNumber, buffer);
  }

  void _encryptRange(
    Uint8List src,
    int plaintextLength,
    int sequenceNumber,
    Uint8List dst,
  ) {
    if (_disposed) {
      throw StateError('OpenSSHChaCha20Poly1305 has been disposed');
    }
    if (plaintextLength < 4 || plaintextLength > src.length) {
      throw ArgumentError.value(plaintextLength, 'plaintextLength', 'must be >= 4 and <= src.length');
    }
    final totalOut = plaintextLength + 16;
    if (totalOut <= _ioCap) {
      _ioView.setRange(0, plaintextLength, src);
      final rc = _bindings.chachaEncrypt(
        _keyPtr,
        sequenceNumber,
        _ioPtr,
        plaintextLength,
        _ioPtr,
      );
      if (rc != 0) {
        throw StateError('Native ChaCha20-Poly1305 encrypt failed ($rc)');
      }
      dst.setRange(0, totalOut, _ioView);
      return;
    }

    final tmp = _bindings.bufAlloc(totalOut);
    if (tmp.address == 0) {
      throw StateError('Native ChaCha20-Poly1305 buffer allocation failed');
    }
    try {
      final ptr = Pointer<Uint8>.fromAddress(tmp.address);
      final view = ptr.asTypedList(totalOut);
      view.setRange(0, plaintextLength, src);
      final rc = _bindings.chachaEncrypt(
        _keyPtr,
        sequenceNumber,
        ptr,
        plaintextLength,
        ptr,
      );
      if (rc != 0) {
        throw StateError('Native ChaCha20-Poly1305 encrypt failed ($rc)');
      }
      dst.setRange(0, totalOut, view);
    } finally {
      _bindings.bufWipeFree(tmp, totalOut);
    }
  }

  int decryptPacketLength(Uint8List encryptedLength, int sequenceNumber) {
    if (_disposed) {
      throw StateError('OpenSSHChaCha20Poly1305 has been disposed');
    }
    if (encryptedLength.length < 4) {
      throw ArgumentError.value(encryptedLength.length, 'encryptedLength.length', 'must be >= 4');
    }
    _lenView[0] = encryptedLength[0];
    _lenView[1] = encryptedLength[1];
    _lenView[2] = encryptedLength[2];
    _lenView[3] = encryptedLength[3];
    return _bindings.chachaDecryptLen(_keyPtr, sequenceNumber, _lenPtr);
  }

  Uint8List decryptPacket(Uint8List packet, int sequenceNumber) {
    if (_disposed) {
      throw StateError('OpenSSHChaCha20Poly1305 has been disposed');
    }
    final totalIn = packet.length;
    if (totalIn < 20) {
      throw InvalidCipherTextException('OpenSSH ChaCha20-Poly1305 packet too short');
    }
    final ctLen = totalIn - 16;
    if (totalIn <= _ioCap) {
      _ioView.setRange(0, totalIn, packet);
      final rc = _bindings.chachaDecrypt(
        _keyPtr,
        sequenceNumber,
        _ioPtr,
        ctLen,
        _ioPtr,
      );
      if (rc == NativeSshCrypto._errAuthFailed) {
        throw InvalidCipherTextException(
          'OpenSSH ChaCha20-Poly1305 authentication failed',
        );
      }
      if (rc != 0) {
        throw StateError('Native ChaCha20-Poly1305 decrypt failed ($rc)');
      }
      final out = Uint8List(ctLen);
      out.setRange(0, ctLen, _ioView);
      return out;
    }

    final tmp = _bindings.bufAlloc(totalIn);
    if (tmp.address == 0) {
      throw StateError('Native ChaCha20-Poly1305 buffer allocation failed');
    }
    try {
      final ptr = Pointer<Uint8>.fromAddress(tmp.address);
      final view = ptr.asTypedList(totalIn);
      view.setRange(0, totalIn, packet);
      final rc = _bindings.chachaDecrypt(
        _keyPtr,
        sequenceNumber,
        ptr,
        ctLen,
        ptr,
      );
      if (rc == NativeSshCrypto._errAuthFailed) {
        throw InvalidCipherTextException(
          'OpenSSH ChaCha20-Poly1305 authentication failed',
        );
      }
      if (rc != 0) {
        throw StateError('Native ChaCha20-Poly1305 decrypt failed ($rc)');
      }
      final out = Uint8List(ctLen);
      out.setRange(0, ctLen, view);
      return out;
    } finally {
      _bindings.bufWipeFree(tmp, totalIn);
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _bindings.finalizer.detach(this);
    _bindings.bufWipeFree(_slab, _slabSize);
    _slab = nullptr;
  }
}

/// Hardware-accelerated AES-CTR [BlockCipher] backed by `feather_aes_ctr_crypt`.
final class NativeAesCtrCipher implements BlockCipher, Finalizable {
  static const int _ivOffset = 32;
  static const int _ioOffset = 48;
  static const int _ioCap = 36 * 1024;
  static const int _slabSize = _ioOffset + _ioCap;

  NativeAesCtrCipher._(
    this._bindings,
    this._slab,
    this._keyLen,
    Uint8List initialIv,
  ) : _initialIv = Uint8List.fromList(initialIv) {
    final base = _slab.address;
    _keyPtr = Pointer<Uint8>.fromAddress(base);
    _ivPtr = Pointer<Uint8>.fromAddress(base + _ivOffset);
    _ioPtr = Pointer<Uint8>.fromAddress(base + _ioOffset);
    _keyView = _keyPtr.asTypedList(32);
    _ivView = _ivPtr.asTypedList(16);
    _ioView = _ioPtr.asTypedList(_ioCap);
    _bindings.finalizer.attach(
      this,
      _slab,
      detach: this,
      externalSize: _slabSize,
    );
  }

  static NativeAesCtrCipher? _create(
    _FeatherCryptoBindings bindings,
    Uint8List key,
    Uint8List iv,
  ) {
    if ((key.length != 16 && key.length != 24 && key.length != 32) ||
        iv.length != 16) {
      return null;
    }
    final slab = bindings.bufAlloc(_slabSize);
    if (slab.address == 0) return null;
    final base = slab.address;
    Pointer<Uint8>.fromAddress(base)
        .asTypedList(key.length)
        .setRange(0, key.length, key);
    Pointer<Uint8>.fromAddress(base + _ivOffset)
        .asTypedList(16)
        .setRange(0, 16, iv);
    return NativeAesCtrCipher._(bindings, slab, key.length, iv);
  }

  final _FeatherCryptoBindings _bindings;
  Pointer<Void> _slab;
  int _keyLen;
  Uint8List _initialIv;
  late final Pointer<Uint8> _keyPtr;
  late final Pointer<Uint8> _ivPtr;
  late final Pointer<Uint8> _ioPtr;
  late final Uint8List _keyView;
  late final Uint8List _ivView;
  late final Uint8List _ioView;
  bool _disposed = false;

  @override
  String get algorithmName => 'AES/CTR-Native';

  @override
  int get blockSize => 16;

  @override
  void init(bool forEncryption, CipherParameters? params) {
    if (_disposed) throw StateError('NativeAesCtrCipher has been disposed');
    if (params is ParametersWithIV<KeyParameter>) {
      final key = params.parameters?.key;
      final iv = params.iv;
      if (key == null ||
          (key.length != 16 && key.length != 24 && key.length != 32) ||
          iv.length != 16) {
        throw ArgumentError('Invalid AES-CTR key or IV length');
      }
      _keyLen = key.length;
      _keyView.setRange(0, _keyLen, key);
      _ivView.setRange(0, 16, iv);
      _initialIv = Uint8List.fromList(iv);
    } else {
      throw ArgumentError('Expected ParametersWithIV<KeyParameter>');
    }
  }

  @override
  void reset() {
    if (_disposed) return;
    _ivView.setRange(0, 16, _initialIv);
  }

  @override
  Uint8List process(Uint8List data) => processBytes(data);

  @override
  int processBlock(Uint8List inp, int inpOff, Uint8List out, int outOff) {
    if (_disposed) throw StateError('NativeAesCtrCipher has been disposed');
    _ioView.setRange(0, 16, inp, inpOff);
    final rc = _bindings.aesCtrCrypt(_keyPtr, _keyLen, _ivPtr, _ioPtr, 16, _ioPtr);
    if (rc != 0) {
      throw StateError('Native AES-CTR crypt failed ($rc)');
    }
    out.setRange(outOff, outOff + 16, _ioView);
    return 16;
  }

  /// Processes an arbitrary-length buffer in pooled 36 KiB FFI chunks.
  Uint8List processBytes(Uint8List data) {
    if (_disposed) throw StateError('NativeAesCtrCipher has been disposed');
    final len = data.length;
    if (len == 0) return Uint8List(0);
    final out = Uint8List(len);
    var off = 0;
    while (off < len) {
      final take = (len - off) > _ioCap ? _ioCap : (len - off);
      _ioView.setRange(0, take, data, off);
      final rc =
          _bindings.aesCtrCrypt(_keyPtr, _keyLen, _ivPtr, _ioPtr, take, _ioPtr);
      if (rc != 0) {
        throw StateError('Native AES-CTR crypt failed ($rc)');
      }
      out.setRange(off, off + take, _ioView);
      off += take;
    }
    return out;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _bindings.finalizer.detach(this);
    _bindings.bufWipeFree(_slab, _slabSize);
    _slab = nullptr;
  }
}

/// Hardware-accelerated HMAC-SHA256 [Mac] backed by `feather_hmac_sha256`.
final class NativeHmacSha256 implements Mac, Finalizable {
  static const int _keyCap = 64;
  static const int _macOffset = 64;
  static const int _prefixOffset = 96;
  static const int _prefixCap = 32;
  static const int _dataOffset = 128;
  static const int _dataCap = 36 * 1024;
  static const int _slabSize = _dataOffset + _dataCap;

  NativeHmacSha256._(this._bindings, this._slab, this._keyLen) {
    final base = _slab.address;
    _keyPtr = Pointer<Uint8>.fromAddress(base);
    _macPtr = Pointer<Uint8>.fromAddress(base + _macOffset);
    _prefixPtr = Pointer<Uint8>.fromAddress(base + _prefixOffset);
    _dataPtr = Pointer<Uint8>.fromAddress(base + _dataOffset);
    _keyView = _keyPtr.asTypedList(_keyCap);
    _macView = _macPtr.asTypedList(32);
    _prefixView = _prefixPtr.asTypedList(_prefixCap);
    _dataView = _dataPtr.asTypedList(_dataCap);
    _bindings.finalizer.attach(
      this,
      _slab,
      detach: this,
      externalSize: _slabSize,
    );
  }

  static NativeHmacSha256? _create(
    _FeatherCryptoBindings bindings,
    Uint8List key,
  ) {
    if (key.length > _keyCap) return null;
    final slab = bindings.bufAlloc(_slabSize);
    if (slab.address == 0) return null;
    if (key.isNotEmpty) {
      Pointer<Uint8>.fromAddress(slab.address)
          .asTypedList(key.length)
          .setRange(0, key.length, key);
    }
    return NativeHmacSha256._(bindings, slab, key.length);
  }

  final _FeatherCryptoBindings _bindings;
  Pointer<Void> _slab;
  int _keyLen;
  late final Pointer<Uint8> _keyPtr;
  late final Pointer<Uint8> _macPtr;
  late final Pointer<Uint8> _prefixPtr;
  late final Pointer<Uint8> _dataPtr;
  late final Uint8List _keyView;
  late final Uint8List _macView;
  late final Uint8List _prefixView;
  late final Uint8List _dataView;
  final BytesBuilder _pending = BytesBuilder(copy: false);
  bool _disposed = false;

  @override
  String get algorithmName => 'SHA-256/HMAC-Native';

  @override
  int get macSize => 32;

  @override
  void init(CipherParameters? params) {
    if (_disposed) throw StateError('NativeHmacSha256 has been disposed');
    if (params is! KeyParameter || params.key.length > _keyCap) {
      throw ArgumentError('Expected KeyParameter with <= $_keyCap byte key');
    }
    _keyLen = params.key.length;
    if (_keyLen > 0) {
      _keyView.setRange(0, _keyLen, params.key);
    }
    _pending.clear();
  }

  @override
  void reset() {
    _pending.clear();
  }

  @override
  void updateByte(int inp) {
    _pending.addByte(inp);
  }

  @override
  void update(Uint8List inp, int inpOff, int len) {
    if (len <= 0) return;
    if (inpOff == 0 && len == inp.length) {
      _pending.add(inp);
    } else {
      _pending.add(Uint8List.sublistView(inp, inpOff, inpOff + len));
    }
  }

  @override
  int doFinal(Uint8List out, int outOff) {
    final data = _pending.takeBytes();
    final mac = computeWithPrefix(_emptyBytes, data);
    out.setRange(outOff, outOff + 32, mac);
    return 32;
  }

  static final Uint8List _emptyBytes = Uint8List(0);

  @override
  Uint8List process(Uint8List data) => computeWithPrefix(_emptyBytes, data);

  /// Computes HMAC-SHA256 over `prefix || data` in a single FFI call.
  Uint8List computeWithPrefix(Uint8List prefix, Uint8List data) {
    if (_disposed) throw StateError('NativeHmacSha256 has been disposed');
    if (prefix.length <= _prefixCap && data.length <= _dataCap) {
      if (prefix.isNotEmpty) {
        _prefixView.setRange(0, prefix.length, prefix);
      }
      if (data.isNotEmpty) {
        _dataView.setRange(0, data.length, data);
      }
      final rc = _bindings.hmacSha256(
        _keyLen > 0 ? _keyPtr : nullptr,
        _keyLen,
        prefix.isNotEmpty ? _prefixPtr : nullptr,
        prefix.length,
        data.isNotEmpty ? _dataPtr : nullptr,
        data.length,
        _macPtr,
      );
      if (rc != 0) {
        throw StateError('Native HMAC-SHA256 failed ($rc)');
      }
      return Uint8List.fromList(_macView);
    }

    final pAlign = (prefix.length + 15) & ~15;
    final total = pAlign + (data.isNotEmpty ? data.length : 16);
    final tmp = _bindings.bufAlloc(total);
    if (tmp.address == 0) {
      throw StateError('Native HMAC-SHA256 buffer allocation failed');
    }
    try {
      final pPtr = Pointer<Uint8>.fromAddress(tmp.address);
      final dPtr = Pointer<Uint8>.fromAddress(tmp.address + pAlign);
      if (prefix.isNotEmpty) {
        pPtr.asTypedList(prefix.length).setRange(0, prefix.length, prefix);
      }
      if (data.isNotEmpty) {
        dPtr.asTypedList(data.length).setRange(0, data.length, data);
      }
      final rc = _bindings.hmacSha256(
        _keyLen > 0 ? _keyPtr : nullptr,
        _keyLen,
        prefix.isNotEmpty ? pPtr : nullptr,
        prefix.length,
        data.isNotEmpty ? dPtr : nullptr,
        data.length,
        _macPtr,
      );
      if (rc != 0) {
        throw StateError('Native HMAC-SHA256 failed ($rc)');
      }
      return Uint8List.fromList(_macView);
    } finally {
      _bindings.bufWipeFree(tmp, total);
    }
  }

  /// Computes HMAC-SHA256 over `prefix1 || prefix2 || data` in a single FFI call.
  Uint8List computeWithTwoPrefixes(
    Uint8List prefix1,
    Uint8List prefix2,
    Uint8List data,
  ) {
    if (_disposed) throw StateError('NativeHmacSha256 has been disposed');
    final pLen = prefix1.length + prefix2.length;
    if (pLen <= _prefixCap && data.length <= _dataCap) {
      if (prefix1.isNotEmpty) {
        _prefixView.setRange(0, prefix1.length, prefix1);
      }
      if (prefix2.isNotEmpty) {
        _prefixView.setRange(prefix1.length, pLen, prefix2);
      }
      if (data.isNotEmpty) {
        _dataView.setRange(0, data.length, data);
      }
      final rc = _bindings.hmacSha256(
        _keyLen > 0 ? _keyPtr : nullptr,
        _keyLen,
        pLen > 0 ? _prefixPtr : nullptr,
        pLen,
        data.isNotEmpty ? _dataPtr : nullptr,
        data.length,
        _macPtr,
      );
      if (rc != 0) {
        throw StateError('Native HMAC-SHA256 failed ($rc)');
      }
      return Uint8List.fromList(_macView);
    }

    final combined = Uint8List(pLen)
      ..setRange(0, prefix1.length, prefix1)
      ..setRange(prefix1.length, pLen, prefix2);
    return computeWithPrefix(combined, data);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _pending.clear();
    _bindings.finalizer.detach(this);
    _bindings.bufWipeFree(_slab, _slabSize);
    _slab = nullptr;
  }
}
