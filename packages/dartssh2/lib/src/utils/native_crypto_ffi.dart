import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

typedef _CapsNative = Uint32 Function();
typedef _CapsDart = int Function();

typedef _CtxSizeNative = Size Function();
typedef _CtxSizeDart = int Function();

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

typedef _AesCtrCtxInitNative = Int32 Function(
  Pointer<Void>,
  Pointer<Uint8>,
  Size,
  Pointer<Uint8>,
);
typedef _AesCtrCtxInitDart = int Function(
  Pointer<Void>,
  Pointer<Uint8>,
  int,
  Pointer<Uint8>,
);

typedef _AesCtrCtxSetIvNative = Int32 Function(
  Pointer<Void>,
  Pointer<Uint8>,
);
typedef _AesCtrCtxSetIvDart = int Function(
  Pointer<Void>,
  Pointer<Uint8>,
);

typedef _AesCtrCtxCryptNative = Int32 Function(
  Pointer<Void>,
  Pointer<Uint8>,
  Size,
  Pointer<Uint8>,
);
typedef _AesCtrCtxCryptDart = int Function(
  Pointer<Void>,
  Pointer<Uint8>,
  int,
  Pointer<Uint8>,
);

typedef _ShaHashNative = Int32 Function(
  Pointer<Uint8>,
  Size,
  Pointer<Uint8>,
);
typedef _ShaHashDart = int Function(
  Pointer<Uint8>,
  int,
  Pointer<Uint8>,
);

typedef _HmacOneShotNative = Int32 Function(
  Pointer<Uint8>,
  Size,
  Pointer<Uint8>,
  Size,
  Pointer<Uint8>,
  Size,
  Pointer<Uint8>,
);
typedef _HmacOneShotDart = int Function(
  Pointer<Uint8>,
  int,
  Pointer<Uint8>,
  int,
  Pointer<Uint8>,
  int,
  Pointer<Uint8>,
);

typedef _HmacCtxInitNative = Int32 Function(
  Pointer<Void>,
  Pointer<Uint8>,
  Size,
);
typedef _HmacCtxInitDart = int Function(
  Pointer<Void>,
  Pointer<Uint8>,
  int,
);

typedef _HmacCtxComputeNative = Int32 Function(
  Pointer<Void>,
  Pointer<Uint8>,
  Size,
  Pointer<Uint8>,
  Size,
  Pointer<Uint8>,
);
typedef _HmacCtxComputeDart = int Function(
  Pointer<Void>,
  Pointer<Uint8>,
  int,
  Pointer<Uint8>,
  int,
  Pointer<Uint8>,
);

typedef _FusedEtmEncryptNative = Int32 Function(
  Pointer<Void>,
  Pointer<Void>,
  Uint32,
  Pointer<Uint8>,
  Pointer<Uint8>,
  Size,
  Pointer<Uint8>,
  Pointer<Uint8>,
);
typedef _FusedEtmEncryptDart = int Function(
  Pointer<Void>,
  Pointer<Void>,
  int,
  Pointer<Uint8>,
  Pointer<Uint8>,
  int,
  Pointer<Uint8>,
  Pointer<Uint8>,
);

typedef _FusedEtmDecryptNative = Int32 Function(
  Pointer<Void>,
  Pointer<Void>,
  Uint32,
  Pointer<Uint8>,
  Pointer<Uint8>,
  Size,
  Pointer<Uint8>,
  Pointer<Uint8>,
);
typedef _FusedEtmDecryptDart = int Function(
  Pointer<Void>,
  Pointer<Void>,
  int,
  Pointer<Uint8>,
  Pointer<Uint8>,
  int,
  Pointer<Uint8>,
  Pointer<Uint8>,
);

typedef _X25519PubNative = Int32 Function(
  Pointer<Uint8>,
  Pointer<Uint8>,
);
typedef _X25519PubDart = int Function(
  Pointer<Uint8>,
  Pointer<Uint8>,
);

typedef _X25519SharedNative = Int32 Function(
  Pointer<Uint8>,
  Pointer<Uint8>,
  Pointer<Uint8>,
);
typedef _X25519SharedDart = int Function(
  Pointer<Uint8>,
  Pointer<Uint8>,
  Pointer<Uint8>,
);

T? _tryOptional<T>(T Function() lookup) {
  try {
    return lookup();
  } on Object {
    return null;
  }
}

int _align16(int size) => (size + 15) & ~15;

/// Thrown when an X25519 peer supplies a small-order public key whose shared
/// secret reduces to all zeroes (RFC 7748 §6.1 / RFC 8731 §3).
final class NativeX25519LowOrderError extends StateError {
  NativeX25519LowOrderError([
    super.message =
        'Native X25519 shared secret is all-zero (low-order peer public key)',
  ]);
}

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
        bufWipeFree = lib.lookupFunction<_BufWipeFreeNative, _BufWipeFreeDart>(
          'feather_buf_wipe_free',
          isLeaf: true,
        ),
        bufAllocWipeable = _tryOptional(
          () => lib.lookupFunction<_BufAllocNative, _BufAllocDart>(
            'feather_buf_alloc_wipeable',
            isLeaf: true,
          ),
        ),
        bufWipeFreeAuto = _tryOptional(
          () => lib.lookupFunction<_BufFreeNative, _BufFreeDart>(
            'feather_buf_wipe_free_auto',
            isLeaf: true,
          ),
        ),
        _wipeFreeAutoPtr = _tryOptional(
          () => lib.lookup<NativeFinalizerFunction>(
            'feather_buf_wipe_free_auto',
          ),
        ),
        _aesGcmKeyInitV1 =
            lib.lookupFunction<_AesGcmKeyInitNative, _AesGcmKeyInitDart>(
          'feather_aes_gcm_key_init',
          isLeaf: true,
        ),
        _aesGcmEncryptCtxV1 =
            lib.lookupFunction<_AesGcmCryptCtxNative, _AesGcmCryptCtxDart>(
          'feather_aes_gcm_encrypt_ctx',
          isLeaf: true,
        ),
        _aesGcmDecryptCtxV1 =
            lib.lookupFunction<_AesGcmCryptCtxNative, _AesGcmCryptCtxDart>(
          'feather_aes_gcm_decrypt_ctx',
          isLeaf: true,
        ),
        _aesGcmCtxSizeV2Fn = _tryOptional(
          () => lib.lookupFunction<_CtxSizeNative, _CtxSizeDart>(
            'feather_aes_gcm_ctx_size_v2',
            isLeaf: true,
          ),
        ),
        _aesGcmKeyInitV2 = _tryOptional(
          () => lib.lookupFunction<_AesGcmKeyInitNative, _AesGcmKeyInitDart>(
            'feather_aes_gcm_key_init_v2',
            isLeaf: true,
          ),
        ),
        _aesGcmEncryptCtxV2 = _tryOptional(
          () => lib.lookupFunction<_AesGcmCryptCtxNative, _AesGcmCryptCtxDart>(
            'feather_aes_gcm_encrypt_ctx_v2',
            isLeaf: true,
          ),
        ),
        _aesGcmDecryptCtxV2 = _tryOptional(
          () => lib.lookupFunction<_AesGcmCryptCtxNative, _AesGcmCryptCtxDart>(
            'feather_aes_gcm_decrypt_ctx_v2',
            isLeaf: true,
          ),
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
        hmacSha256 =
            lib.lookupFunction<_HmacOneShotNative, _HmacOneShotDart>(
          'feather_hmac_sha256',
          isLeaf: true,
        ),
        _aesGcmCtxSizeFn = _tryOptional(
          () => lib.lookupFunction<_CtxSizeNative, _CtxSizeDart>(
            'feather_aes_gcm_ctx_size',
            isLeaf: true,
          ),
        ),
        _aesCtrCtxSizeFn = _tryOptional(
          () => lib.lookupFunction<_CtxSizeNative, _CtxSizeDart>(
            'feather_aes_ctr_ctx_size',
            isLeaf: true,
          ),
        ),
        aesCtrCtxInit = _tryOptional(
          () => lib.lookupFunction<_AesCtrCtxInitNative, _AesCtrCtxInitDart>(
            'feather_aes_ctr_ctx_init',
            isLeaf: true,
          ),
        ),
        aesCtrCtxSetIv = _tryOptional(
          () => lib.lookupFunction<_AesCtrCtxSetIvNative, _AesCtrCtxSetIvDart>(
            'feather_aes_ctr_ctx_set_iv',
            isLeaf: true,
          ),
        ),
        aesCtrCtxCrypt = _tryOptional(
          () => lib.lookupFunction<_AesCtrCtxCryptNative, _AesCtrCtxCryptDart>(
            'feather_aes_ctr_ctx_crypt',
            isLeaf: true,
          ),
        ),
        aesCtrCtxWipe = _tryOptional(
          () => lib.lookupFunction<_BufFreeNative, _BufFreeDart>(
            'feather_aes_ctr_ctx_wipe',
            isLeaf: true,
          ),
        ),
        sha256 = _tryOptional(
          () => lib.lookupFunction<_ShaHashNative, _ShaHashDart>(
            'feather_sha256',
            isLeaf: true,
          ),
        ),
        sha512 = _tryOptional(
          () => lib.lookupFunction<_ShaHashNative, _ShaHashDart>(
            'feather_sha512',
            isLeaf: true,
          ),
        ),
        _hmacSha256CtxSizeFn = _tryOptional(
          () => lib.lookupFunction<_CtxSizeNative, _CtxSizeDart>(
            'feather_hmac_sha256_ctx_size',
            isLeaf: true,
          ),
        ),
        hmacSha256CtxInit = _tryOptional(
          () => lib.lookupFunction<_HmacCtxInitNative, _HmacCtxInitDart>(
            'feather_hmac_sha256_ctx_init',
            isLeaf: true,
          ),
        ),
        hmacSha256CtxCompute = _tryOptional(
          () => lib.lookupFunction<_HmacCtxComputeNative, _HmacCtxComputeDart>(
            'feather_hmac_sha256_ctx_compute',
            isLeaf: true,
          ),
        ),
        hmacSha256CtxWipe = _tryOptional(
          () => lib.lookupFunction<_BufFreeNative, _BufFreeDart>(
            'feather_hmac_sha256_ctx_wipe',
            isLeaf: true,
          ),
        ),
        _hmacSha512CtxSizeFn = _tryOptional(
          () => lib.lookupFunction<_CtxSizeNative, _CtxSizeDart>(
            'feather_hmac_sha512_ctx_size',
            isLeaf: true,
          ),
        ),
        hmacSha512CtxInit = _tryOptional(
          () => lib.lookupFunction<_HmacCtxInitNative, _HmacCtxInitDart>(
            'feather_hmac_sha512_ctx_init',
            isLeaf: true,
          ),
        ),
        hmacSha512CtxCompute = _tryOptional(
          () => lib.lookupFunction<_HmacCtxComputeNative, _HmacCtxComputeDart>(
            'feather_hmac_sha512_ctx_compute',
            isLeaf: true,
          ),
        ),
        hmacSha512CtxWipe = _tryOptional(
          () => lib.lookupFunction<_BufFreeNative, _BufFreeDart>(
            'feather_hmac_sha512_ctx_wipe',
            isLeaf: true,
          ),
        ),
        fusedEtm256Encrypt = _tryOptional(
          () =>
              lib.lookupFunction<_FusedEtmEncryptNative, _FusedEtmEncryptDart>(
            'feather_aes_ctr_hmac_etm_encrypt',
            isLeaf: true,
          ),
        ),
        fusedEtm256Decrypt = _tryOptional(
          () =>
              lib.lookupFunction<_FusedEtmDecryptNative, _FusedEtmDecryptDart>(
            'feather_aes_ctr_hmac_etm_decrypt',
            isLeaf: true,
          ),
        ),
        fusedEtm512Encrypt = _tryOptional(
          () =>
              lib.lookupFunction<_FusedEtmEncryptNative, _FusedEtmEncryptDart>(
            'feather_aes_ctr_hmac512_etm_encrypt',
            isLeaf: true,
          ),
        ),
        fusedEtm512Decrypt = _tryOptional(
          () =>
              lib.lookupFunction<_FusedEtmDecryptNative, _FusedEtmDecryptDart>(
            'feather_aes_ctr_hmac512_etm_decrypt',
            isLeaf: true,
          ),
        ),
        x25519PublicKey = _tryOptional(
          () => lib.lookupFunction<_X25519PubNative, _X25519PubDart>(
            'feather_x25519_public_key',
            isLeaf: true,
          ),
        ),
        x25519SharedSecret = _tryOptional(
          () => lib.lookupFunction<_X25519SharedNative, _X25519SharedDart>(
            'feather_x25519_shared_secret',
            isLeaf: true,
          ),
        ),
        _bufFreePtr = lib.lookup<NativeFinalizerFunction>('feather_buf_free') {
    hasWipeableAllocator = bufAllocWipeable != null &&
        bufWipeFreeAuto != null &&
        _wipeFreeAutoPtr != null;
    finalizer = NativeFinalizer(
      hasWipeableAllocator ? _wipeFreeAutoPtr! : _bufFreePtr,
    );
    const maxSaneCtxSize = 65536;
    final rawGcmV2Size = _aesGcmCtxSizeV2Fn?.call();
    final gcmKeyInitV2 = _aesGcmKeyInitV2;
    final gcmEncryptCtxV2 = _aesGcmEncryptCtxV2;
    final gcmDecryptCtxV2 = _aesGcmDecryptCtxV2;
    if (rawGcmV2Size != null &&
        rawGcmV2Size >= 640 &&
        rawGcmV2Size <= maxSaneCtxSize &&
        gcmKeyInitV2 != null &&
        gcmEncryptCtxV2 != null &&
        gcmDecryptCtxV2 != null) {
      aesGcmCtxSize = _align16(rawGcmV2Size);
      aesGcmKeyInit = gcmKeyInitV2;
      aesGcmEncryptCtx = gcmEncryptCtxV2;
      aesGcmDecryptCtx = gcmDecryptCtxV2;
    } else {
      final rawGcmV1Size = _aesGcmCtxSizeFn?.call() ?? 320;
      if (rawGcmV1Size < 320 || rawGcmV1Size > maxSaneCtxSize) {
        throw StateError(
          'Invalid feather_aes_gcm_ctx_size: $rawGcmV1Size (expected >= 320)',
        );
      }
      aesGcmCtxSize = _align16(rawGcmV1Size);
      aesGcmKeyInit = _aesGcmKeyInitV1;
      aesGcmEncryptCtx = _aesGcmEncryptCtxV1;
      aesGcmDecryptCtx = _aesGcmDecryptCtxV1;
    }

    final rawCtrSize = _aesCtrCtxSizeFn?.call() ?? 0;
    aesCtrCtxSize = (rawCtrSize >= 304 && rawCtrSize <= maxSaneCtxSize)
        ? _align16(rawCtrSize)
        : 0;

    final rawHmac256Size = _hmacSha256CtxSizeFn?.call() ?? 0;
    hmacSha256CtxSize =
        (rawHmac256Size >= 80 && rawHmac256Size <= maxSaneCtxSize)
            ? _align16(rawHmac256Size)
            : 0;

    final rawHmac512Size = _hmacSha512CtxSizeFn?.call() ?? 0;
    hmacSha512CtxSize =
        (rawHmac512Size >= 144 && rawHmac512Size <= maxSaneCtxSize)
            ? _align16(rawHmac512Size)
            : 0;
  }

  final _CapsDart caps;
  final _BufAllocDart bufAlloc;
  final _BufWipeFreeDart bufWipeFree;
  final _BufAllocDart? bufAllocWipeable;
  final _BufFreeDart? bufWipeFreeAuto;
  final Pointer<NativeFinalizerFunction>? _wipeFreeAutoPtr;
  final Pointer<NativeFinalizerFunction> _bufFreePtr;
  final _AesGcmKeyInitDart _aesGcmKeyInitV1;
  final _AesGcmCryptCtxDart _aesGcmEncryptCtxV1;
  final _AesGcmCryptCtxDart _aesGcmDecryptCtxV1;
  final _CtxSizeDart? _aesGcmCtxSizeV2Fn;
  final _AesGcmKeyInitDart? _aesGcmKeyInitV2;
  final _AesGcmCryptCtxDart? _aesGcmEncryptCtxV2;
  final _AesGcmCryptCtxDart? _aesGcmDecryptCtxV2;
  late final _AesGcmKeyInitDart aesGcmKeyInit;
  late final _AesGcmCryptCtxDart aesGcmEncryptCtx;
  late final _AesGcmCryptCtxDart aesGcmDecryptCtx;
  final _ChaChaCryptDart chachaEncrypt;
  final _ChaChaCryptDart chachaDecrypt;
  final _ChaChaDecryptLenDart chachaDecryptLen;
  final _AesCtrCryptDart aesCtrCrypt;
  final _HmacOneShotDart hmacSha256;

  final _CtxSizeDart? _aesGcmCtxSizeFn;
  final _CtxSizeDart? _aesCtrCtxSizeFn;
  final _AesCtrCtxInitDart? aesCtrCtxInit;
  final _AesCtrCtxSetIvDart? aesCtrCtxSetIv;
  final _AesCtrCtxCryptDart? aesCtrCtxCrypt;
  final _BufFreeDart? aesCtrCtxWipe;

  final _ShaHashDart? sha256;
  final _ShaHashDart? sha512;

  final _CtxSizeDart? _hmacSha256CtxSizeFn;
  final _HmacCtxInitDart? hmacSha256CtxInit;
  final _HmacCtxComputeDart? hmacSha256CtxCompute;
  final _BufFreeDart? hmacSha256CtxWipe;

  final _CtxSizeDart? _hmacSha512CtxSizeFn;
  final _HmacCtxInitDart? hmacSha512CtxInit;
  final _HmacCtxComputeDart? hmacSha512CtxCompute;
  final _BufFreeDart? hmacSha512CtxWipe;

  final _FusedEtmEncryptDart? fusedEtm256Encrypt;
  final _FusedEtmDecryptDart? fusedEtm256Decrypt;
  final _FusedEtmEncryptDart? fusedEtm512Encrypt;
  final _FusedEtmDecryptDart? fusedEtm512Decrypt;

  final _X25519PubDart? x25519PublicKey;
  final _X25519SharedDart? x25519SharedSecret;

  late final bool hasWipeableAllocator;
  late final NativeFinalizer finalizer;
  late final int aesGcmCtxSize;
  late final int aesCtrCtxSize;
  late final int hmacSha256CtxSize;
  late final int hmacSha512CtxSize;

  bool get hasPrekeyedCtr =>
      aesCtrCtxSize >= 304 &&
      aesCtrCtxInit != null &&
      aesCtrCtxSetIv != null &&
      aesCtrCtxCrypt != null;

  bool get hasPrekeyedHmacSha256 =>
      hmacSha256CtxSize >= 80 &&
      hmacSha256CtxInit != null &&
      hmacSha256CtxCompute != null;

  bool get hasPrekeyedHmacSha512 =>
      hmacSha512CtxSize >= 144 &&
      hmacSha512CtxInit != null &&
      hmacSha512CtxCompute != null;

  bool get hasFusedEtm256 =>
      hasPrekeyedCtr &&
      hasPrekeyedHmacSha256 &&
      fusedEtm256Encrypt != null &&
      fusedEtm256Decrypt != null;

  bool get hasFusedEtm512 =>
      hasPrekeyedCtr &&
      hasPrekeyedHmacSha512 &&
      fusedEtm512Encrypt != null &&
      fusedEtm512Decrypt != null;

  bool get hasX25519 => x25519PublicKey != null && x25519SharedSecret != null;

  Pointer<Void> allocSlab(int size) =>
      hasWipeableAllocator ? bufAllocWipeable!(size) : bufAlloc(size);

  void wipeFreeSlab(Pointer<Void> ptr, int size) {
    if (ptr.address == 0) return;
    if (hasWipeableAllocator) {
      bufWipeFreeAuto!(ptr);
    } else {
      bufWipeFree(ptr, size);
    }
  }
}

/// Isolate-local scratch slab for one-shot SHA-256, SHA-512, and X25519 calls.
final class _OneShotScratch implements Finalizable {
  static const int _digestOffset = 0; // 64B
  static const int _x25519PrivOffset = 64; // 32B
  static const int _x25519PeerOffset = 96; // 32B
  static const int _x25519OutOffset = 128; // 32B
  static const int _ioOffset = 160;
  static const int _ioCap = 36 * 1024;
  static const int _slabSize = _ioOffset + _ioCap;

  _OneShotScratch._(this._bindings, this._slab) {
    final base = _slab.address;
    _digestPtr = Pointer<Uint8>.fromAddress(base + _digestOffset);
    _xPrivPtr = Pointer<Uint8>.fromAddress(base + _x25519PrivOffset);
    _xPeerPtr = Pointer<Uint8>.fromAddress(base + _x25519PeerOffset);
    _xOutPtr = Pointer<Uint8>.fromAddress(base + _x25519OutOffset);
    _ioPtr = Pointer<Uint8>.fromAddress(base + _ioOffset);

    _digestView32 = _digestPtr.asTypedList(32);
    _digestView64 = _digestPtr.asTypedList(64);
    _xPrivView = _xPrivPtr.asTypedList(32);
    _xPeerView = _xPeerPtr.asTypedList(32);
    _xOutView = _xOutPtr.asTypedList(32);
    _ioView = _ioPtr.asTypedList(_ioCap);

    _bindings.finalizer.attach(
      this,
      _slab,
      detach: this,
      externalSize: _slabSize,
    );
  }

  static _OneShotScratch? _create(_FeatherCryptoBindings bindings) {
    final slab = bindings.allocSlab(_slabSize);
    if (slab.address == 0) return null;
    return _OneShotScratch._(bindings, slab);
  }

  final _FeatherCryptoBindings _bindings;
  final Pointer<Void> _slab;
  late final Pointer<Uint8> _digestPtr;
  late final Pointer<Uint8> _xPrivPtr;
  late final Pointer<Uint8> _xPeerPtr;
  late final Pointer<Uint8> _xOutPtr;
  late final Pointer<Uint8> _ioPtr;
  late final Uint8List _digestView32;
  late final Uint8List _digestView64;
  late final Uint8List _xPrivView;
  late final Uint8List _xPeerView;
  late final Uint8List _xOutView;
  late final Uint8List _ioView;

  Uint8List hash(
    _ShaHashDart fn,
    Uint8List data, {
    required bool is512,
  }) {
    final len = data.length;
    final digestLen = is512 ? 64 : 32;
    if (len <= _ioCap) {
      try {
        if (len > 0) {
          _ioView.setRange(0, len, data);
        }
        final rc = fn(len > 0 ? _ioPtr : nullptr, len, _digestPtr);
        if (rc != 0) {
          throw StateError('Native SHA-${is512 ? 512 : 256} failed ($rc)');
        }
        return Uint8List.fromList(is512 ? _digestView64 : _digestView32);
      } finally {
        if (len > 0) {
          _ioView.fillRange(0, len, 0);
        }
        _digestView64.fillRange(0, digestLen, 0);
      }
    }

    final tmp = _bindings.bufAlloc(len);
    if (tmp.address == 0) {
      throw StateError('Native SHA buffer allocation failed');
    }
    try {
      final ptr = Pointer<Uint8>.fromAddress(tmp.address);
      ptr.asTypedList(len).setRange(0, len, data);
      final rc = fn(ptr, len, _digestPtr);
      if (rc != 0) {
        throw StateError('Native SHA-${is512 ? 512 : 256} failed ($rc)');
      }
      return Uint8List.fromList(is512 ? _digestView64 : _digestView32);
    } finally {
      _bindings.bufWipeFree(tmp, len);
      _digestView64.fillRange(0, digestLen, 0);
    }
  }

  Uint8List x25519PublicKey(Uint8List privateKey) {
    if (privateKey.length != 32) {
      throw ArgumentError.value(
        privateKey.length,
        'privateKey.length',
        'X25519 private key must be 32 bytes',
      );
    }
    try {
      _xPrivView.setRange(0, 32, privateKey);
      final rc = _bindings.x25519PublicKey!(_xOutPtr, _xPrivPtr);
      if (rc != 0) {
        throw StateError('Native X25519 public key failed ($rc)');
      }
      return Uint8List.fromList(_xOutView);
    } finally {
      _xPrivView.fillRange(0, 32, 0);
      _xOutView.fillRange(0, 32, 0);
    }
  }

  Uint8List x25519SharedSecret(Uint8List privateKey, Uint8List peerPublicKey) {
    if (privateKey.length != 32) {
      throw ArgumentError.value(
        privateKey.length,
        'privateKey.length',
        'X25519 private key must be 32 bytes',
      );
    }
    if (peerPublicKey.length != 32) {
      throw ArgumentError.value(
        peerPublicKey.length,
        'peerPublicKey.length',
        'X25519 peer public key must be 32 bytes',
      );
    }
    try {
      _xPrivView.setRange(0, 32, privateKey);
      _xPeerView.setRange(0, 32, peerPublicKey);
      final rc = _bindings.x25519SharedSecret!(_xOutPtr, _xPrivPtr, _xPeerPtr);
      if (rc == NativeSshCrypto._errLowOrder) {
        throw NativeX25519LowOrderError();
      }
      if (rc != 0) {
        throw StateError('Native X25519 shared secret failed ($rc)');
      }
      return Uint8List.fromList(_xOutView);
    } finally {
      _xPrivView.fillRange(0, 32, 0);
      _xPeerView.fillRange(0, 32, 0);
      _xOutView.fillRange(0, 32, 0);
    }
  }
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
  static const int capX86Sse2 = 1 << 9;

  static const int _errAuthFailed = -2;
  static const int _errLowOrder = -3;

  static bool _loaded = false;
  static _FeatherCryptoBindings? _bindings;
  static _OneShotScratch? _scratch;
  static int _cachedCaps = 0;

  static _FeatherCryptoBindings? _ensureBindings() {
    if (_loaded) return _bindings;
    _loaded = true;

    // 1. Honor explicit FEATHER_CRYPTO_LIB override first on all platforms.
    final envPath = Platform.environment['FEATHER_CRYPTO_LIB'];
    if (envPath != null && envPath.isNotEmpty) {
      final lib = _tryOpen(envPath);
      if (lib != null) {
        final bound = _tryBind(lib);
        if (bound != null) {
          _bindings = bound;
          _cachedCaps = bound.caps();
          return bound;
        }
      }
    }

    // 2. On Apple platforms (iOS & macOS), feather_crypto.c is linked into the
    //    host executable with exported symbols; probe DynamicLibrary.process()
    //    first before touching dynamic library paths.
    if (Platform.isIOS || Platform.isMacOS) {
      final processBound = _tryBindProcess();
      if (processBound != null) {
        _bindings = processBound;
        _cachedCaps = processBound.caps();
        return processBound;
      }
    }

    // 3. Probe platform-specific shared library locations.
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

    // 4. Process-image fallback on non-Apple platforms.
    if (!Platform.isIOS && !Platform.isMacOS) {
      final processBound = _tryBindProcess();
      if (processBound != null) {
        _bindings = processBound;
        _cachedCaps = processBound.caps();
        return processBound;
      }
    }

    return null;
  }

  static _FeatherCryptoBindings? _tryBindProcess() {
    try {
      return _tryBind(DynamicLibrary.process());
    } on Object {
      return null;
    }
  }

  static List<String> _candidateLibraries() {
    final candidates = <String>[];
    final execDir = _executableDir();
    if (Platform.isAndroid) {
      candidates.addAll(const ['libfeather_extract.so', 'libfeather_crypto.so']);
    } else if (Platform.isLinux) {
      candidates.addAll(const ['libfeather_crypto.so', 'libfeather_extract.so']);
      if (execDir != null) {
        candidates.add('$execDir/lib/libfeather_crypto.so');
        candidates.add('$execDir/libfeather_crypto.so');
      }
    } else if (Platform.isIOS) {
      if (execDir != null) {
        candidates.add('$execDir/Frameworks/libfeather_crypto.dylib');
        candidates.add('$execDir/libfeather_crypto.dylib');
      }
      candidates.add('libfeather_crypto.dylib');
    } else if (Platform.isMacOS) {
      if (execDir != null) {
        candidates.add('$execDir/../Frameworks/libfeather_crypto.dylib');
        candidates.add('$execDir/Frameworks/libfeather_crypto.dylib');
        candidates.add('$execDir/libfeather_crypto.dylib');
      }
      candidates.add('libfeather_crypto.dylib');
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

  static _OneShotScratch? _ensureScratch(_FeatherCryptoBindings bindings) {
    return _scratch ??= _OneShotScratch._create(bindings);
  }

  /// Whether the native crypto library was loaded and core symbols resolved.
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
    if ((caps & capX86Sse2) != 0) features.add('SSE2');
    if (features.isNotEmpty) {
      return 'x86_64 ${features.join('+')}';
    }
    return 'Native C (SW)';
  }

  static bool get hasX25519 => _ensureBindings()?.hasX25519 ?? false;

  static bool get hasSha256 => _ensureBindings()?.sha256 != null;

  static bool get hasSha512 => _ensureBindings()?.sha512 != null;

  static bool get hasHmacSha512 =>
      _ensureBindings()?.hasPrekeyedHmacSha512 ?? false;

  static bool get hasPrekeyedCtr => _ensureBindings()?.hasPrekeyedCtr ?? false;

  static bool get hasPrekeyedHmac =>
      _ensureBindings()?.hasPrekeyedHmacSha256 ?? false;

  static bool get hasFusedEtm {
    final bindings = _ensureBindings();
    return bindings != null &&
        (bindings.hasFusedEtm256 || bindings.hasFusedEtm512);
  }

  static bool get hasWipeableAllocator =>
      _ensureBindings()?.hasWipeableAllocator ?? false;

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

  static NativeHmacSha512? createHmacSha512(Uint8List key) {
    final bindings = _ensureBindings();
    if (bindings == null) return null;
    return NativeHmacSha512._create(bindings, key);
  }

  static NativeSha256Digest? createSha256Digest() {
    final bindings = _ensureBindings();
    if (bindings == null || bindings.sha256 == null) return null;
    return NativeSha256Digest._(bindings);
  }

  static NativeSha512Digest? createSha512Digest() {
    final bindings = _ensureBindings();
    if (bindings == null || bindings.sha512 == null) return null;
    return NativeSha512Digest._(bindings);
  }

  static Uint8List? sha256(Uint8List data) {
    final bindings = _ensureBindings();
    final fn = bindings?.sha256;
    if (bindings == null || fn == null) return null;
    final scratch = _ensureScratch(bindings);
    if (scratch == null) return null;
    return scratch.hash(fn, data, is512: false);
  }

  static Uint8List? sha512(Uint8List data) {
    final bindings = _ensureBindings();
    final fn = bindings?.sha512;
    if (bindings == null || fn == null) return null;
    final scratch = _ensureScratch(bindings);
    if (scratch == null) return null;
    return scratch.hash(fn, data, is512: true);
  }

  static Uint8List? x25519PublicKey(Uint8List privateKey) {
    final bindings = _ensureBindings();
    if (bindings == null || !bindings.hasX25519) return null;
    final scratch = _ensureScratch(bindings);
    if (scratch == null) return null;
    return scratch.x25519PublicKey(privateKey);
  }

  static Uint8List? x25519SharedSecret(
    Uint8List privateKey,
    Uint8List peerPublicKey,
  ) {
    final bindings = _ensureBindings();
    if (bindings == null || !bindings.hasX25519) return null;
    final scratch = _ensureScratch(bindings);
    if (scratch == null) return null;
    return scratch.x25519SharedSecret(privateKey, peerPublicKey);
  }

  static void disposeIfNative(Object? object) {
    if (object is NativeAesCtrCipher) {
      object.dispose();
    } else if (object is NativeHmacSha256) {
      object.dispose();
    } else if (object is NativeHmacSha512) {
      object.dispose();
    } else if (object is NativeAesGcmHandle) {
      object.dispose();
    } else if (object is NativeChaChaHandle) {
      object.dispose();
    }
  }
}

/// Pooled single-slab native AES-GCM context (`ctxSize + 64B meta + 36 KiB IO`).
final class NativeAesGcmHandle implements Finalizable {
  static const int _nonceInlineCap = 16;
  static const int _aadInlineCap = 32;
  static const int _ioCap = 36 * 1024;

  NativeAesGcmHandle._(this._bindings, this._slab, int ctxSize)
      : _slabSize = ctxSize + 64 + _ioCap {
    final base = _slab.address;
    _tagPtr = Pointer<Uint8>.fromAddress(base + ctxSize);
    _noncePtr = Pointer<Uint8>.fromAddress(base + ctxSize + 16);
    _aadPtr = Pointer<Uint8>.fromAddress(base + ctxSize + 32);
    _ioPtr = Pointer<Uint8>.fromAddress(base + ctxSize + 64);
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
    final ctxSize = bindings.aesGcmCtxSize;
    final ioOffset = ctxSize + 64;
    final slabSize = ioOffset + _ioCap;
    final slab = bindings.allocSlab(slabSize);
    if (slab.address == 0) return null;
    final keyPtr = Pointer<Uint8>.fromAddress(slab.address + ioOffset);
    final keyView = keyPtr.asTypedList(key.length);
    keyView.setRange(0, key.length, key);
    final rc = bindings.aesGcmKeyInit(slab, keyPtr, key.length);
    keyView.fillRange(0, key.length, 0);
    if (rc != 0) {
      bindings.wipeFreeSlab(slab, slabSize);
      return null;
    }
    return NativeAesGcmHandle._(bindings, slab, ctxSize);
  }

  final _FeatherCryptoBindings _bindings;
  Pointer<Void> _slab;
  final int _slabSize;
  late final Pointer<Uint8> _tagPtr;
  late final Pointer<Uint8> _noncePtr;
  late final Pointer<Uint8> _aadPtr;
  late final Pointer<Uint8> _ioPtr;
  late final Uint8List _tagView;
  late final Uint8List _nonceView;
  late final Uint8List _aadView;
  late final Uint8List _ioView;
  bool _disposed = false;

  static void _validateAadAndBounds({
    required Uint8List nonce,
    required Uint8List input,
    required int inputOffset,
    required int inputLength,
    required Uint8List output,
    required int outputOffset,
    required int requiredOutputLength,
    required Uint8List? aad,
    required int aadOffset,
    required int aadLength,
  }) {
    if (nonce.isEmpty) {
      throw ArgumentError.value(
        nonce.length,
        'nonce.length',
        'AES-GCM nonce must not be empty',
      );
    }
    if (aad == null && aadLength > 0) {
      throw ArgumentError.value(
        aadLength,
        'aadLength',
        'aadLength must be 0 when aad is null',
      );
    }
    if (inputOffset < 0 ||
        inputLength < 0 ||
        inputOffset + inputLength > input.length) {
      throw RangeError.range(
        inputLength,
        0,
        input.length - inputOffset,
        'inputLength',
      );
    }
    if (outputOffset < 0 ||
        requiredOutputLength < 0 ||
        outputOffset + requiredOutputLength > output.length) {
      throw RangeError.range(
        requiredOutputLength,
        0,
        output.length - outputOffset,
        'output',
      );
    }
    if (aad != null &&
        (aadOffset < 0 || aadLength < 0 || aadOffset + aadLength > aad.length)) {
      throw RangeError.range(
        aadLength,
        0,
        aad.length - aadOffset,
        'aadLength',
      );
    }
    if (aadLength < 0) {
      throw ArgumentError.value(aadLength, 'aadLength', 'must be >= 0');
    }
  }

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
    _validateAadAndBounds(
      nonce: nonce,
      input: input,
      inputOffset: inputOffset,
      inputLength: inputLength,
      output: output,
      outputOffset: outputOffset,
      requiredOutputLength: inputLength + 16,
      aad: aad,
      aadOffset: aadOffset,
      aadLength: aadLength,
    );

    final hasAad = aad != null && aadLength > 0;
    final effectiveAadLen = hasAad ? aadLength : 0;
    if (nonce.length <= _nonceInlineCap &&
        effectiveAadLen <= _aadInlineCap &&
        inputLength <= _ioCap) {
      _nonceView.setRange(0, nonce.length, nonce);
      if (hasAad) {
        _aadView.setRange(0, effectiveAadLen, aad, aadOffset);
      }
      if (inputLength > 0) {
        _ioView.setRange(0, inputLength, input, inputOffset);
      }
      final rc = _bindings.aesGcmEncryptCtx(
        _slab,
        _noncePtr,
        nonce.length,
        hasAad ? _aadPtr : nullptr,
        effectiveAadLen,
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
      aadLength: effectiveAadLen,
    );
  }

  /// Builds an SSH AES-GCM packet directly inside the native slab to avoid an
  /// intermediate plaintext copy into the output buffer before FFI.
  Uint8List encryptSshPacket({
    required Uint8List nonce,
    required Uint8List payload,
    required int paddingLength,
    required void Function(Uint8List buffer, int offset, int length)
        fillPadding,
  }) {
    if (_disposed) {
      throw StateError('FastAesGcmCipher has been disposed');
    }
    if (nonce.isEmpty) {
      throw ArgumentError.value(
        nonce.length,
        'nonce.length',
        'AES-GCM nonce must not be empty',
      );
    }
    if (paddingLength < 0 || paddingLength > 255) {
      throw RangeError.range(paddingLength, 0, 255, 'paddingLength');
    }
    final packetLength = 1 + payload.length + paddingLength;
    final out = Uint8List(4 + packetLength + 16);
    out[0] = (packetLength >>> 24) & 0xff;
    out[1] = (packetLength >>> 16) & 0xff;
    out[2] = (packetLength >>> 8) & 0xff;
    out[3] = packetLength & 0xff;

    if (nonce.length <= _nonceInlineCap && packetLength <= _ioCap) {
      _nonceView.setRange(0, nonce.length, nonce);
      _aadView[0] = out[0];
      _aadView[1] = out[1];
      _aadView[2] = out[2];
      _aadView[3] = out[3];
      _ioView[0] = paddingLength;
      if (payload.isNotEmpty) {
        _ioView.setRange(1, 1 + payload.length, payload);
      }
      fillPadding(_ioView, 1 + payload.length, paddingLength);
      final rc = _bindings.aesGcmEncryptCtx(
        _slab,
        _noncePtr,
        nonce.length,
        _aadPtr,
        4,
        _ioPtr,
        packetLength,
        _ioPtr,
        _tagPtr,
      );
      if (rc != 0) {
        throw StateError('Native AES-GCM encrypt failed ($rc)');
      }
      out.setRange(4, 4 + packetLength, _ioView);
      out.setRange(4 + packetLength, 4 + packetLength + 16, _tagView);
      return out;
    }

    out[4] = paddingLength;
    if (payload.isNotEmpty) {
      out.setRange(5, 5 + payload.length, payload);
    }
    fillPadding(out, 5 + payload.length, paddingLength);
    encryptInto(
      nonce: nonce,
      aad: out,
      aadOffset: 0,
      aadLength: 4,
      input: out,
      inputOffset: 4,
      inputLength: packetLength,
      output: out,
      outputOffset: 4,
    );
    return out;
  }

  Uint8List decryptSshPacket({
    required Uint8List nonce,
    required Uint8List aad,
    required Uint8List encryptedInput,
  }) {
    if (_disposed) {
      throw StateError('FastAesGcmCipher has been disposed');
    }
    if (nonce.isEmpty) {
      throw ArgumentError.value(
        nonce.length,
        'nonce.length',
        'AES-GCM nonce must not be empty',
      );
    }
    if (encryptedInput.length < 16) {
      throw InvalidCipherTextException(
        'AES-GCM ciphertext shorter than 16-byte tag',
      );
    }
    final out = Uint8List(encryptedInput.length - 16);
    decryptInto(
      nonce: nonce,
      input: encryptedInput,
      output: out,
      inputOffset: 0,
      inputLength: encryptedInput.length,
      outputOffset: 0,
      aad: aad,
      aadOffset: 0,
      aadLength: aad.length,
    );
    return out;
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
    final hasAad = aad != null && aadLength > 0;
    final nonceAlign = _align16(nonce.length);
    final aadAlign = hasAad ? _align16(aadLength) : 0;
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
      if (hasAad) {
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
        hasAad ? aPtr : nullptr,
        hasAad ? aadLength : 0,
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
      throw InvalidCipherTextException(
        'AES-GCM ciphertext shorter than 16-byte tag',
      );
    }
    final cipherLen = inputLength - 16;
    _validateAadAndBounds(
      nonce: nonce,
      input: input,
      inputOffset: inputOffset,
      inputLength: inputLength,
      output: output,
      outputOffset: outputOffset,
      requiredOutputLength: cipherLen,
      aad: aad,
      aadOffset: aadOffset,
      aadLength: aadLength,
    );

    final hasAad = aad != null && aadLength > 0;
    final effectiveAadLen = hasAad ? aadLength : 0;
    if (nonce.length <= _nonceInlineCap &&
        effectiveAadLen <= _aadInlineCap &&
        cipherLen <= _ioCap) {
      _nonceView.setRange(0, nonce.length, nonce);
      if (hasAad) {
        _aadView.setRange(0, effectiveAadLen, aad, aadOffset);
      }
      if (cipherLen > 0) {
        _ioView.setRange(0, cipherLen, input, inputOffset);
      }
      _tagView.setRange(0, 16, input, inputOffset + cipherLen);
      final rc = _bindings.aesGcmDecryptCtx(
        _slab,
        _noncePtr,
        nonce.length,
        hasAad ? _aadPtr : nullptr,
        effectiveAadLen,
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
      aadLength: effectiveAadLen,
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
    final hasAad = aad != null && aadLength > 0;
    final nonceAlign = _align16(nonce.length);
    final aadAlign = hasAad ? _align16(aadLength) : 0;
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
      if (hasAad) {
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
        hasAad ? aPtr : nullptr,
        hasAad ? aadLength : 0,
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
    _bindings.wipeFreeSlab(_slab, _slabSize);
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
    final slab = bindings.allocSlab(_slabSize);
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

  /// Frames `[4B len || 1B padLen || payload || randomPadding]` directly into
  /// the native slab, encrypts + authenticates in-place, and copies out once.
  Uint8List encryptSshPacket({
    required Uint8List payload,
    required int paddingLength,
    required int sequenceNumber,
    required void Function(Uint8List buffer, int offset, int length)
        fillPadding,
  }) {
    if (_disposed) {
      throw StateError('OpenSSHChaCha20Poly1305 has been disposed');
    }
    if (paddingLength < 0 || paddingLength > 255) {
      throw RangeError.range(paddingLength, 0, 255, 'paddingLength');
    }
    if (sequenceNumber < 0 || sequenceNumber > 0xffffffff) {
      throw RangeError.range(
        sequenceNumber,
        0,
        0xffffffff,
        'sequenceNumber',
      );
    }
    final packetLength = 1 + payload.length + paddingLength;
    final plaintextLength = 4 + packetLength;
    final totalOut = plaintextLength + 16;
    final out = Uint8List(totalOut);

    if (totalOut <= _ioCap) {
      _ioView[0] = (packetLength >>> 24) & 0xff;
      _ioView[1] = (packetLength >>> 16) & 0xff;
      _ioView[2] = (packetLength >>> 8) & 0xff;
      _ioView[3] = packetLength & 0xff;
      _ioView[4] = paddingLength;
      if (payload.isNotEmpty) {
        _ioView.setRange(5, 5 + payload.length, payload);
      }
      fillPadding(_ioView, 5 + payload.length, paddingLength);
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
      out.setRange(0, totalOut, _ioView);
      return out;
    }

    out[0] = (packetLength >>> 24) & 0xff;
    out[1] = (packetLength >>> 16) & 0xff;
    out[2] = (packetLength >>> 8) & 0xff;
    out[3] = packetLength & 0xff;
    out[4] = paddingLength;
    if (payload.isNotEmpty) {
      out.setRange(5, 5 + payload.length, payload);
    }
    fillPadding(out, 5 + payload.length, paddingLength);
    _encryptRange(out, plaintextLength, sequenceNumber, out);
    return out;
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
      throw ArgumentError.value(
        plaintextLength,
        'plaintextLength',
        'must be >= 4 and <= src.length',
      );
    }
    final totalOut = plaintextLength + 16;
    if (totalOut > dst.length) {
      throw ArgumentError.value(
        dst.length,
        'dst.length',
        'must be >= plaintextLength + 16 ($totalOut)',
      );
    }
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
      throw ArgumentError.value(
        encryptedLength.length,
        'encryptedLength.length',
        'must be >= 4',
      );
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
      throw InvalidCipherTextException(
        'OpenSSH ChaCha20-Poly1305 packet too short',
      );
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
    _bindings.wipeFreeSlab(_slab, _slabSize);
    _slab = nullptr;
  }
}

/// Hardware-accelerated pre-keyed AES-CTR [BlockCipher] with partial-block
/// keystream preservation and fused AES-CTR + HMAC-{256,512}-ETM support.
final class NativeAesCtrCipher implements BlockCipher, Finalizable {
  static const int _ioCap = 36 * 1024;

  NativeAesCtrCipher._(
    this._bindings,
    this._slab,
    this._ctxSize,
    this._usePrekeyedCtx,
    this._keyLen,
    Uint8List initialIv,
  )   : _slabSize = _ctxSize + 96 + _ioCap,
        _initialIv = Uint8List.fromList(initialIv) {
    final base = _slab.address;
    _keyPtr = Pointer<Uint8>.fromAddress(base);
    _ivPtr = Pointer<Uint8>.fromAddress(base + _ctxSize);
    _lenPtr = Pointer<Uint8>.fromAddress(base + _ctxSize + 16);
    _macPtr = Pointer<Uint8>.fromAddress(base + _ctxSize + 32);
    _ioPtr = Pointer<Uint8>.fromAddress(base + _ctxSize + 96);

    _keyView = _keyPtr.asTypedList(32);
    _ivView = _ivPtr.asTypedList(16);
    _lenView = _lenPtr.asTypedList(4);
    _macView32 = _macPtr.asTypedList(32);
    _macView64 = _macPtr.asTypedList(64);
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
    final usePrekeyed = bindings.hasPrekeyedCtr;
    final ctxSize = usePrekeyed ? bindings.aesCtrCtxSize : 32;
    final slabSize = ctxSize + 96 + _ioCap;
    final slab = bindings.allocSlab(slabSize);
    if (slab.address == 0) return null;

    final base = slab.address;
    final ivPtr = Pointer<Uint8>.fromAddress(base + ctxSize);
    ivPtr.asTypedList(16).setRange(0, 16, iv);

    if (usePrekeyed) {
      final keyTmpPtr = Pointer<Uint8>.fromAddress(base + ctxSize + 96);
      final keyTmpView = keyTmpPtr.asTypedList(key.length);
      keyTmpView.setRange(0, key.length, key);
      final rc = bindings.aesCtrCtxInit!(slab, keyTmpPtr, key.length, ivPtr);
      keyTmpView.fillRange(0, key.length, 0);
      if (rc != 0) {
        bindings.wipeFreeSlab(slab, slabSize);
        return null;
      }
    } else {
      final keyView = Pointer<Uint8>.fromAddress(base).asTypedList(32);
      keyView.fillRange(0, 32, 0);
      keyView.setRange(0, key.length, key);
    }

    return NativeAesCtrCipher._(
      bindings,
      slab,
      ctxSize,
      usePrekeyed,
      key.length,
      iv,
    );
  }

  final _FeatherCryptoBindings _bindings;
  Pointer<Void> _slab;
  final int _ctxSize;
  final int _slabSize;
  final bool _usePrekeyedCtx;
  int _keyLen;
  Uint8List _initialIv;
  late final Pointer<Uint8> _keyPtr;
  late final Pointer<Uint8> _ivPtr;
  late final Pointer<Uint8> _lenPtr;
  late final Pointer<Uint8> _macPtr;
  late final Pointer<Uint8> _ioPtr;
  late final Uint8List _keyView;
  late final Uint8List _ivView;
  late final Uint8List _lenView;
  late final Uint8List _macView32;
  late final Uint8List _macView64;
  late final Uint8List _ioView;

  // Legacy fallback partial-block keystream buffer (when pre-keyed C ctx is absent).
  final Uint8List _partialKs = Uint8List(16);
  int _partialKsOff = 16;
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
      _ivView.setRange(0, 16, iv);
      _initialIv = Uint8List.fromList(iv);
      _partialKs.fillRange(0, 16, 0);
      _partialKsOff = 16;

      if (_usePrekeyedCtx) {
        _ioView.setRange(0, _keyLen, key);
        final rc = _bindings.aesCtrCtxInit!(_slab, _ioPtr, _keyLen, _ivPtr);
        _ioView.fillRange(0, _keyLen, 0);
        if (rc != 0) {
          throw StateError('Native AES-CTR ctx init failed ($rc)');
        }
      } else {
        _keyView.setRange(0, _keyLen, key);
        if (_keyLen < 32) {
          _keyView.fillRange(_keyLen, 32, 0);
        }
      }
    } else {
      throw ArgumentError('Expected ParametersWithIV<KeyParameter>');
    }
  }

  @override
  void reset() {
    if (_disposed) return;
    _ivView.setRange(0, 16, _initialIv);
    _partialKs.fillRange(0, 16, 0);
    _partialKsOff = 16;
    if (_usePrekeyedCtx) {
      final rc = _bindings.aesCtrCtxSetIv!(_slab, _ivPtr);
      if (rc != 0) {
        throw StateError('Native AES-CTR set_iv failed ($rc)');
      }
    }
  }

  @override
  Uint8List process(Uint8List data) => processBytes(data);

  @override
  int processBlock(Uint8List inp, int inpOff, Uint8List out, int outOff) {
    if (_disposed) throw StateError('NativeAesCtrCipher has been disposed');
    if (_usePrekeyedCtx) {
      _ioView.setRange(0, 16, inp, inpOff);
      final rc = _bindings.aesCtrCtxCrypt!(_slab, _ioPtr, 16, _ioPtr);
      if (rc != 0) {
        throw StateError('Native AES-CTR crypt failed ($rc)');
      }
      out.setRange(outOff, outOff + 16, _ioView);
      return 16;
    }
    final slice = Uint8List.sublistView(inp, inpOff, inpOff + 16);
    final res = processBytes(slice);
    out.setRange(outOff, outOff + 16, res);
    return 16;
  }

  /// Processes an arbitrary-length buffer in pooled 36 KiB FFI chunks while
  /// preserving partial-block keystream across calls.
  Uint8List processBytes(Uint8List data) {
    if (_disposed) throw StateError('NativeAesCtrCipher has been disposed');
    final len = data.length;
    if (len == 0) return Uint8List(0);
    final out = Uint8List(len);

    if (_usePrekeyedCtx) {
      var off = 0;
      while (off < len) {
        final take = (len - off) > _ioCap ? _ioCap : (len - off);
        _ioView.setRange(0, take, data, off);
        final rc = _bindings.aesCtrCtxCrypt!(_slab, _ioPtr, take, _ioPtr);
        if (rc != 0) {
          throw StateError('Native AES-CTR crypt failed ($rc)');
        }
        out.setRange(off, off + take, _ioView);
        off += take;
      }
      return out;
    }

    // Legacy fallback (older binary without pre-keyed ctx) with Dart-side
    // partial-block keystream preservation.
    var off = 0;
    if (_partialKsOff < 16) {
      final avail = 16 - _partialKsOff;
      final take = len < avail ? len : avail;
      for (var i = 0; i < take; i++) {
        out[i] = data[i] ^ _partialKs[_partialKsOff + i];
      }
      _partialKsOff += take;
      if (_partialKsOff == 16) {
        _partialKs.fillRange(0, 16, 0);
      }
      off += take;
      if (off == len) return out;
    }

    final remTotal = len - off;
    final fullBytes = remTotal & ~15;
    var fullOff = 0;
    while (fullOff < fullBytes) {
      final remaining = fullBytes - fullOff;
      final take = remaining > _ioCap ? _ioCap : remaining;
      _ioView.setRange(0, take, data, off + fullOff);
      final rc =
          _bindings.aesCtrCrypt(_keyPtr, _keyLen, _ivPtr, _ioPtr, take, _ioPtr);
      if (rc != 0) {
        throw StateError('Native AES-CTR crypt failed ($rc)');
      }
      out.setRange(off + fullOff, off + fullOff + take, _ioView);
      fullOff += take;
    }
    off += fullBytes;

    if (off < len) {
      final tail = len - off;
      _ioView.fillRange(0, 16, 0);
      final rc =
          _bindings.aesCtrCrypt(_keyPtr, _keyLen, _ivPtr, _ioPtr, 16, _ioPtr);
      if (rc != 0) {
        throw StateError('Native AES-CTR crypt failed ($rc)');
      }
      _partialKs.setRange(0, 16, _ioView);
      for (var i = 0; i < tail; i++) {
        out[off + i] = data[off + i] ^ _partialKs[i];
      }
      _partialKsOff = tail;
    }
    return out;
  }

  /// Whether this cipher can execute single-call fused Encrypt-Then-MAC with [mac].
  bool canFuseEtmWith(Mac mac) {
    if (_disposed || !_usePrekeyedCtx) return false;
    if (mac is NativeHmacSha256) {
      return !mac._disposed &&
          mac._usePrekeyedCtx &&
          _bindings.fusedEtm256Encrypt != null &&
          _bindings.fusedEtm256Decrypt != null;
    }
    if (mac is NativeHmacSha512) {
      return !mac._disposed &&
          mac._usePrekeyedCtx &&
          _bindings.fusedEtm512Encrypt != null &&
          _bindings.fusedEtm512Decrypt != null;
    }
    return false;
  }

  /// Frames, encrypts, and MACs an SSH ETM packet in a single native FFI call.
  Uint8List encryptSshEtmPacket({
    required Mac mac,
    required int sequenceNumber,
    required Uint8List payload,
    required int paddingLength,
    required void Function(Uint8List buffer, int offset, int length)
        fillPadding,
  }) {
    if (_disposed) throw StateError('NativeAesCtrCipher has been disposed');
    if (paddingLength < 0 || paddingLength > 255) {
      throw RangeError.range(paddingLength, 0, 255, 'paddingLength');
    }
    if (sequenceNumber < 0 || sequenceNumber > 0xffffffff) {
      throw RangeError.range(
        sequenceNumber,
        0,
        0xffffffff,
        'sequenceNumber',
      );
    }
    final packetLength = 1 + payload.length + paddingLength;
    final macSize = mac.macSize;
    final out = Uint8List(4 + packetLength + macSize);
    out[0] = (packetLength >>> 24) & 0xff;
    out[1] = (packetLength >>> 16) & 0xff;
    out[2] = (packetLength >>> 8) & 0xff;
    out[3] = packetLength & 0xff;

    final Pointer<Void> hmacCtx;
    final _FusedEtmEncryptDart encryptFn;
    final Uint8List macView;
    if (mac is NativeHmacSha256 && canFuseEtmWith(mac)) {
      hmacCtx = mac._slab;
      encryptFn = _bindings.fusedEtm256Encrypt!;
      macView = _macView32;
    } else if (mac is NativeHmacSha512 && canFuseEtmWith(mac)) {
      hmacCtx = mac._slab;
      encryptFn = _bindings.fusedEtm512Encrypt!;
      macView = _macView64;
    } else {
      throw StateError('Fused ETM is not available for ${mac.algorithmName}');
    }

    _lenView[0] = out[0];
    _lenView[1] = out[1];
    _lenView[2] = out[2];
    _lenView[3] = out[3];

    if (packetLength <= _ioCap) {
      _ioView[0] = paddingLength;
      if (payload.isNotEmpty) {
        _ioView.setRange(1, 1 + payload.length, payload);
      }
      fillPadding(_ioView, 1 + payload.length, paddingLength);
      final rc = encryptFn(
        _slab,
        hmacCtx,
        sequenceNumber,
        _lenPtr,
        _ioPtr,
        packetLength,
        _ioPtr,
        _macPtr,
      );
      if (rc != 0) {
        throw StateError('Native fused AES-CTR+HMAC-ETM encrypt failed ($rc)');
      }
      out.setRange(4, 4 + packetLength, _ioView);
      out.setRange(4 + packetLength, 4 + packetLength + macSize, macView);
      return out;
    }

    final tmp = _bindings.bufAlloc(packetLength);
    if (tmp.address == 0) {
      throw StateError('Native fused ETM buffer allocation failed');
    }
    try {
      final ptr = Pointer<Uint8>.fromAddress(tmp.address);
      final view = ptr.asTypedList(packetLength);
      view[0] = paddingLength;
      if (payload.isNotEmpty) {
        view.setRange(1, 1 + payload.length, payload);
      }
      fillPadding(view, 1 + payload.length, paddingLength);
      final rc = encryptFn(
        _slab,
        hmacCtx,
        sequenceNumber,
        _lenPtr,
        ptr,
        packetLength,
        ptr,
        _macPtr,
      );
      if (rc != 0) {
        throw StateError('Native fused AES-CTR+HMAC-ETM encrypt failed ($rc)');
      }
      out.setRange(4, 4 + packetLength, view);
      out.setRange(4 + packetLength, 4 + packetLength + macSize, macView);
      return out;
    } finally {
      _bindings.bufWipeFree(tmp, packetLength);
    }
  }

  /// Encrypts `packet[4 .. 4 + packetLength)` in place and writes the ETM MAC
  /// into `packet[4 + packetLength .. 4 + packetLength + mac.macSize)` in one call.
  void encryptEtmInPlace({
    required Mac mac,
    required int sequenceNumber,
    required Uint8List packet,
    required int packetLength,
  }) {
    if (_disposed) throw StateError('NativeAesCtrCipher has been disposed');
    if (sequenceNumber < 0 || sequenceNumber > 0xffffffff) {
      throw RangeError.range(
        sequenceNumber,
        0,
        0xffffffff,
        'sequenceNumber',
      );
    }
    final macSize = mac.macSize;
    if (packetLength < 0 || packet.length < 4 + packetLength + macSize) {
      throw ArgumentError.value(
        packet.length,
        'packet.length',
        'Buffer too small for fused ETM packet',
      );
    }

    final Pointer<Void> hmacCtx;
    final _FusedEtmEncryptDart encryptFn;
    final Uint8List macView;
    if (mac is NativeHmacSha256 && canFuseEtmWith(mac)) {
      hmacCtx = mac._slab;
      encryptFn = _bindings.fusedEtm256Encrypt!;
      macView = _macView32;
    } else if (mac is NativeHmacSha512 && canFuseEtmWith(mac)) {
      hmacCtx = mac._slab;
      encryptFn = _bindings.fusedEtm512Encrypt!;
      macView = _macView64;
    } else {
      throw StateError('Fused ETM is not available for ${mac.algorithmName}');
    }

    _lenView[0] = packet[0];
    _lenView[1] = packet[1];
    _lenView[2] = packet[2];
    _lenView[3] = packet[3];

    if (packetLength <= _ioCap) {
      if (packetLength > 0) {
        _ioView.setRange(0, packetLength, packet, 4);
      }
      final rc = encryptFn(
        _slab,
        hmacCtx,
        sequenceNumber,
        _lenPtr,
        packetLength > 0 ? _ioPtr : nullptr,
        packetLength,
        packetLength > 0 ? _ioPtr : nullptr,
        _macPtr,
      );
      if (rc != 0) {
        throw StateError('Native fused AES-CTR+HMAC-ETM encrypt failed ($rc)');
      }
      if (packetLength > 0) {
        packet.setRange(4, 4 + packetLength, _ioView);
      }
      packet.setRange(4 + packetLength, 4 + packetLength + macSize, macView);
      return;
    }

    final tmp = _bindings.bufAlloc(packetLength);
    if (tmp.address == 0) {
      throw StateError('Native fused ETM buffer allocation failed');
    }
    try {
      final ptr = Pointer<Uint8>.fromAddress(tmp.address);
      final view = ptr.asTypedList(packetLength);
      view.setRange(0, packetLength, packet, 4);
      final rc = encryptFn(
        _slab,
        hmacCtx,
        sequenceNumber,
        _lenPtr,
        ptr,
        packetLength,
        ptr,
        _macPtr,
      );
      if (rc != 0) {
        throw StateError('Native fused AES-CTR+HMAC-ETM encrypt failed ($rc)');
      }
      packet.setRange(4, 4 + packetLength, view);
      packet.setRange(4 + packetLength, 4 + packetLength + macSize, macView);
    } finally {
      _bindings.bufWipeFree(tmp, packetLength);
    }
  }

  /// Verifies the ETM MAC in constant time BEFORE decrypting `packetWithLength[4..]`.
  /// Throws [InvalidCipherTextException] on MAC mismatch without advancing CTR state.
  Uint8List decryptEtm({
    required Mac mac,
    required int sequenceNumber,
    required Uint8List packetWithLength,
    required Uint8List actualMac,
  }) {
    if (_disposed) throw StateError('NativeAesCtrCipher has been disposed');
    if (sequenceNumber < 0 || sequenceNumber > 0xffffffff) {
      throw RangeError.range(
        sequenceNumber,
        0,
        0xffffffff,
        'sequenceNumber',
      );
    }
    if (packetWithLength.length < 4) {
      throw ArgumentError.value(
        packetWithLength.length,
        'packetWithLength.length',
        'must be >= 4',
      );
    }
    final macSize = mac.macSize;
    if (actualMac.length != macSize) {
      throw ArgumentError.value(actualMac, 'actualMac', 'Invalid MAC size');
    }

    final Pointer<Void> hmacCtx;
    final _FusedEtmDecryptDart decryptFn;
    final Uint8List macView;
    if (mac is NativeHmacSha256 && canFuseEtmWith(mac)) {
      hmacCtx = mac._slab;
      decryptFn = _bindings.fusedEtm256Decrypt!;
      macView = _macView32;
    } else if (mac is NativeHmacSha512 && canFuseEtmWith(mac)) {
      hmacCtx = mac._slab;
      decryptFn = _bindings.fusedEtm512Decrypt!;
      macView = _macView64;
    } else {
      throw StateError('Fused ETM is not available for ${mac.algorithmName}');
    }

    final cipherLen = packetWithLength.length - 4;
    _lenView[0] = packetWithLength[0];
    _lenView[1] = packetWithLength[1];
    _lenView[2] = packetWithLength[2];
    _lenView[3] = packetWithLength[3];
    macView.setRange(0, macSize, actualMac);

    if (cipherLen <= _ioCap) {
      if (cipherLen > 0) {
        _ioView.setRange(0, cipherLen, packetWithLength, 4);
      }
      final rc = decryptFn(
        _slab,
        hmacCtx,
        sequenceNumber,
        _lenPtr,
        cipherLen > 0 ? _ioPtr : nullptr,
        cipherLen,
        _macPtr,
        cipherLen > 0 ? _ioPtr : nullptr,
      );
      if (rc == NativeSshCrypto._errAuthFailed) {
        throw InvalidCipherTextException('SSH ETM MAC verification failed');
      }
      if (rc != 0) {
        throw StateError('Native fused AES-CTR+HMAC-ETM decrypt failed ($rc)');
      }
      final out = Uint8List(cipherLen);
      if (cipherLen > 0) {
        out.setRange(0, cipherLen, _ioView);
      }
      return out;
    }

    final tmp = _bindings.bufAlloc(cipherLen);
    if (tmp.address == 0) {
      throw StateError('Native fused ETM buffer allocation failed');
    }
    try {
      final ptr = Pointer<Uint8>.fromAddress(tmp.address);
      final view = ptr.asTypedList(cipherLen);
      view.setRange(0, cipherLen, packetWithLength, 4);
      final rc = decryptFn(
        _slab,
        hmacCtx,
        sequenceNumber,
        _lenPtr,
        ptr,
        cipherLen,
        _macPtr,
        ptr,
      );
      if (rc == NativeSshCrypto._errAuthFailed) {
        throw InvalidCipherTextException('SSH ETM MAC verification failed');
      }
      if (rc != 0) {
        throw StateError('Native fused AES-CTR+HMAC-ETM decrypt failed ($rc)');
      }
      return Uint8List.fromList(view);
    } finally {
      _bindings.bufWipeFree(tmp, cipherLen);
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _partialKs.fillRange(0, 16, 0);
    _partialKsOff = 16;
    if (_usePrekeyedCtx) {
      _bindings.aesCtrCtxWipe?.call(_slab);
    }
    _bindings.finalizer.detach(this);
    _bindings.wipeFreeSlab(_slab, _slabSize);
    _slab = nullptr;
  }
}

/// Hardware-accelerated pre-keyed HMAC-SHA256 [Mac] (arbitrary key lengths).
final class NativeHmacSha256 implements Mac, Finalizable {
  static const int _legacyKeyCap = 64;
  static const int _prefixCap = 32;
  static const int _dataCap = 36 * 1024;

  NativeHmacSha256._(
    this._bindings,
    this._slab,
    int ctxSize,
    this._usePrekeyedCtx,
    this._legacyKeyLen,
  ) : _slabSize = ctxSize + 64 + _dataCap {
    final base = _slab.address;
    _keyPtr = Pointer<Uint8>.fromAddress(base);
    _macPtr = Pointer<Uint8>.fromAddress(base + ctxSize);
    _prefixPtr = Pointer<Uint8>.fromAddress(base + ctxSize + 32);
    _dataPtr = Pointer<Uint8>.fromAddress(base + ctxSize + 64);
    _keyView = _keyPtr.asTypedList(_legacyKeyCap);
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
    final usePrekeyed = bindings.hasPrekeyedHmacSha256;
    final ctxSize = usePrekeyed ? bindings.hmacSha256CtxSize : _legacyKeyCap;
    final slabSize = ctxSize + 64 + _dataCap;
    final slab = bindings.allocSlab(slabSize);
    if (slab.address == 0) return null;

    var legacyKeyLen = 0;
    if (usePrekeyed) {
      final rc = _initPrekeyedCtx(
        bindings,
        bindings.hmacSha256CtxInit!,
        slab,
        Pointer<Uint8>.fromAddress(slab.address + ctxSize + 64),
        _dataCap,
        key,
      );
      if (rc != 0) {
        bindings.wipeFreeSlab(slab, slabSize);
        return null;
      }
    } else {
      final effectiveKey =
          key.length > _legacyKeyCap ? SHA256Digest().process(key) : key;
      legacyKeyLen = effectiveKey.length;
      final keyView = Pointer<Uint8>.fromAddress(slab.address)
          .asTypedList(_legacyKeyCap);
      keyView.fillRange(0, _legacyKeyCap, 0);
      if (legacyKeyLen > 0) {
        keyView.setRange(0, legacyKeyLen, effectiveKey);
      }
    }

    return NativeHmacSha256._(
      bindings,
      slab,
      ctxSize,
      usePrekeyed,
      legacyKeyLen,
    );
  }

  static int _initPrekeyedCtx(
    _FeatherCryptoBindings bindings,
    _HmacCtxInitDart initFn,
    Pointer<Void> ctxPtr,
    Pointer<Uint8> inlineScratchPtr,
    int inlineCap,
    Uint8List key,
  ) {
    if (key.isEmpty) {
      return initFn(ctxPtr, nullptr, 0);
    }
    if (key.length <= inlineCap) {
      final view = inlineScratchPtr.asTypedList(key.length);
      view.setRange(0, key.length, key);
      final rc = initFn(ctxPtr, inlineScratchPtr, key.length);
      view.fillRange(0, key.length, 0);
      return rc;
    }
    final tmp = bindings.bufAlloc(key.length);
    if (tmp.address == 0) return -1;
    try {
      final ptr = Pointer<Uint8>.fromAddress(tmp.address);
      ptr.asTypedList(key.length).setRange(0, key.length, key);
      return initFn(ctxPtr, ptr, key.length);
    } finally {
      bindings.bufWipeFree(tmp, key.length);
    }
  }

  final _FeatherCryptoBindings _bindings;
  Pointer<Void> _slab;
  final int _slabSize;
  final bool _usePrekeyedCtx;
  int _legacyKeyLen;
  late final Pointer<Uint8> _keyPtr;
  late final Pointer<Uint8> _macPtr;
  late final Pointer<Uint8> _prefixPtr;
  late final Pointer<Uint8> _dataPtr;
  late final Uint8List _keyView;
  late final Uint8List _macView;
  late final Uint8List _prefixView;
  late final Uint8List _dataView;
  final BytesBuilder _pending = BytesBuilder(copy: true);
  bool _disposed = false;

  @override
  String get algorithmName => 'SHA-256/HMAC-Native';

  @override
  int get macSize => 32;

  @override
  void init(CipherParameters? params) {
    if (_disposed) throw StateError('NativeHmacSha256 has been disposed');
    if (params is! KeyParameter) {
      throw ArgumentError('Expected KeyParameter');
    }
    final key = params.key;
    if (_usePrekeyedCtx) {
      final rc = _initPrekeyedCtx(
        _bindings,
        _bindings.hmacSha256CtxInit!,
        _slab,
        _dataPtr,
        _dataCap,
        key,
      );
      if (rc != 0) {
        throw StateError('Native HMAC-SHA256 ctx init failed ($rc)');
      }
    } else {
      final effectiveKey =
          key.length > _legacyKeyCap ? SHA256Digest().process(key) : key;
      _legacyKeyLen = effectiveKey.length;
      _keyView.fillRange(0, _legacyKeyCap, 0);
      if (_legacyKeyLen > 0) {
        _keyView.setRange(0, _legacyKeyLen, effectiveKey);
      }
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

  int _computeNative(
    Pointer<Uint8> prefixPtr,
    int prefixLen,
    Pointer<Uint8> dataPtr,
    int dataLen,
  ) {
    if (_usePrekeyedCtx) {
      return _bindings.hmacSha256CtxCompute!(
        _slab,
        prefixPtr,
        prefixLen,
        dataPtr,
        dataLen,
        _macPtr,
      );
    }
    return _bindings.hmacSha256(
      _legacyKeyLen > 0 ? _keyPtr : nullptr,
      _legacyKeyLen,
      prefixPtr,
      prefixLen,
      dataPtr,
      dataLen,
      _macPtr,
    );
  }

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
      final rc = _computeNative(
        prefix.isNotEmpty ? _prefixPtr : nullptr,
        prefix.length,
        data.isNotEmpty ? _dataPtr : nullptr,
        data.length,
      );
      if (rc != 0) {
        throw StateError('Native HMAC-SHA256 failed ($rc)');
      }
      return Uint8List.fromList(_macView);
    }

    final pAlign = _align16(prefix.length);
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
      final rc = _computeNative(
        prefix.isNotEmpty ? pPtr : nullptr,
        prefix.length,
        data.isNotEmpty ? dPtr : nullptr,
        data.length,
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
      final rc = _computeNative(
        pLen > 0 ? _prefixPtr : nullptr,
        pLen,
        data.isNotEmpty ? _dataPtr : nullptr,
        data.length,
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
    if (_usePrekeyedCtx) {
      _bindings.hmacSha256CtxWipe?.call(_slab);
    }
    _bindings.finalizer.detach(this);
    _bindings.wipeFreeSlab(_slab, _slabSize);
    _slab = nullptr;
  }
}

/// Hardware-accelerated pre-keyed HMAC-SHA512 [Mac] (arbitrary key lengths).
final class NativeHmacSha512 implements Mac, Finalizable {
  static const int _prefixCap = 32;
  static const int _dataCap = 36 * 1024;

  NativeHmacSha512._(
    this._bindings,
    this._slab,
    int ctxSize,
    this._usePrekeyedCtx,
  ) : _slabSize = ctxSize + 96 + _dataCap {
    final base = _slab.address;
    _macPtr = Pointer<Uint8>.fromAddress(base + ctxSize);
    _prefixPtr = Pointer<Uint8>.fromAddress(base + ctxSize + 64);
    _dataPtr = Pointer<Uint8>.fromAddress(base + ctxSize + 96);
    _macView = _macPtr.asTypedList(64);
    _prefixView = _prefixPtr.asTypedList(_prefixCap);
    _dataView = _dataPtr.asTypedList(_dataCap);
    _bindings.finalizer.attach(
      this,
      _slab,
      detach: this,
      externalSize: _slabSize,
    );
  }

  static NativeHmacSha512? _create(
    _FeatherCryptoBindings bindings,
    Uint8List key,
  ) {
    if (!bindings.hasPrekeyedHmacSha512) return null;
    final ctxSize = bindings.hmacSha512CtxSize;
    final slabSize = ctxSize + 96 + _dataCap;
    final slab = bindings.allocSlab(slabSize);
    if (slab.address == 0) return null;

    final rc = NativeHmacSha256._initPrekeyedCtx(
      bindings,
      bindings.hmacSha512CtxInit!,
      slab,
      Pointer<Uint8>.fromAddress(slab.address + ctxSize + 96),
      _dataCap,
      key,
    );
    if (rc != 0) {
      bindings.wipeFreeSlab(slab, slabSize);
      return null;
    }

    return NativeHmacSha512._(bindings, slab, ctxSize, true);
  }

  final _FeatherCryptoBindings _bindings;
  Pointer<Void> _slab;
  final int _slabSize;
  final bool _usePrekeyedCtx;
  late final Pointer<Uint8> _macPtr;
  late final Pointer<Uint8> _prefixPtr;
  late final Pointer<Uint8> _dataPtr;
  late final Uint8List _macView;
  late final Uint8List _prefixView;
  late final Uint8List _dataView;
  final BytesBuilder _pending = BytesBuilder(copy: true);
  bool _disposed = false;

  @override
  String get algorithmName => 'SHA-512/HMAC-Native';

  @override
  int get macSize => 64;

  @override
  void init(CipherParameters? params) {
    if (_disposed) throw StateError('NativeHmacSha512 has been disposed');
    if (params is! KeyParameter) {
      throw ArgumentError('Expected KeyParameter');
    }
    final rc = NativeHmacSha256._initPrekeyedCtx(
      _bindings,
      _bindings.hmacSha512CtxInit!,
      _slab,
      _dataPtr,
      _dataCap,
      params.key,
    );
    if (rc != 0) {
      throw StateError('Native HMAC-SHA512 ctx init failed ($rc)');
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
    out.setRange(outOff, outOff + 64, mac);
    return 64;
  }

  static final Uint8List _emptyBytes = Uint8List(0);

  @override
  Uint8List process(Uint8List data) => computeWithPrefix(_emptyBytes, data);

  Uint8List computeWithPrefix(Uint8List prefix, Uint8List data) {
    if (_disposed) throw StateError('NativeHmacSha512 has been disposed');
    if (prefix.length <= _prefixCap && data.length <= _dataCap) {
      if (prefix.isNotEmpty) {
        _prefixView.setRange(0, prefix.length, prefix);
      }
      if (data.isNotEmpty) {
        _dataView.setRange(0, data.length, data);
      }
      final rc = _bindings.hmacSha512CtxCompute!(
        _slab,
        prefix.isNotEmpty ? _prefixPtr : nullptr,
        prefix.length,
        data.isNotEmpty ? _dataPtr : nullptr,
        data.length,
        _macPtr,
      );
      if (rc != 0) {
        throw StateError('Native HMAC-SHA512 failed ($rc)');
      }
      return Uint8List.fromList(_macView);
    }

    final pAlign = _align16(prefix.length);
    final total = pAlign + (data.isNotEmpty ? data.length : 16);
    final tmp = _bindings.bufAlloc(total);
    if (tmp.address == 0) {
      throw StateError('Native HMAC-SHA512 buffer allocation failed');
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
      final rc = _bindings.hmacSha512CtxCompute!(
        _slab,
        prefix.isNotEmpty ? pPtr : nullptr,
        prefix.length,
        data.isNotEmpty ? dPtr : nullptr,
        data.length,
        _macPtr,
      );
      if (rc != 0) {
        throw StateError('Native HMAC-SHA512 failed ($rc)');
      }
      return Uint8List.fromList(_macView);
    } finally {
      _bindings.bufWipeFree(tmp, total);
    }
  }

  Uint8List computeWithTwoPrefixes(
    Uint8List prefix1,
    Uint8List prefix2,
    Uint8List data,
  ) {
    if (_disposed) throw StateError('NativeHmacSha512 has been disposed');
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
      final rc = _bindings.hmacSha512CtxCompute!(
        _slab,
        pLen > 0 ? _prefixPtr : nullptr,
        pLen,
        data.isNotEmpty ? _dataPtr : nullptr,
        data.length,
        _macPtr,
      );
      if (rc != 0) {
        throw StateError('Native HMAC-SHA512 failed ($rc)');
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
    _bindings.hmacSha512CtxWipe?.call(_slab);
    _bindings.finalizer.detach(this);
    _bindings.wipeFreeSlab(_slab, _slabSize);
    _slab = nullptr;
  }
}

/// Hardware-accelerated SHA-256 [Digest] extending [SHA256Digest] so existing
/// `isA<SHA256Digest>()` checks continue to pass transparently.
final class NativeSha256Digest extends SHA256Digest {
  NativeSha256Digest._(this._bindings) : _pending = BytesBuilder(copy: true);

  final _FeatherCryptoBindings _bindings;
  final BytesBuilder _pending;

  @override
  void reset() {
    _pending.clear();
    super.reset();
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
    final digest = _compute(data);
    out.setRange(outOff, outOff + 32, digest);
    return 32;
  }

  @override
  Uint8List process(Uint8List data) {
    _pending.clear();
    return _compute(data);
  }

  Uint8List _compute(Uint8List data) {
    final scratch = NativeSshCrypto._ensureScratch(_bindings);
    final fn = _bindings.sha256;
    if (scratch != null && fn != null) {
      return scratch.hash(fn, data, is512: false);
    }
    return SHA256Digest().process(data);
  }
}

/// Fast C11 64-bit SHA-512 [Digest] extending [SHA512Digest] so existing
/// `isA<SHA512Digest>()` checks continue to pass transparently.
final class NativeSha512Digest extends SHA512Digest {
  NativeSha512Digest._(this._bindings) : _pending = BytesBuilder(copy: true);

  final _FeatherCryptoBindings _bindings;
  final BytesBuilder _pending;

  @override
  void reset() {
    _pending.clear();
    super.reset();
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
    final digest = _compute(data);
    out.setRange(outOff, outOff + 64, digest);
    return 64;
  }

  @override
  Uint8List process(Uint8List data) {
    _pending.clear();
    return _compute(data);
  }

  Uint8List _compute(Uint8List data) {
    final scratch = NativeSshCrypto._ensureScratch(_bindings);
    final fn = _bindings.sha512;
    if (scratch != null && fn != null) {
      return scratch.hash(fn, data, is512: true);
    }
    return SHA512Digest().process(data);
  }
}
