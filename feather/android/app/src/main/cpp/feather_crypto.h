#ifndef FEATHER_CRYPTO_H
#define FEATHER_CRYPTO_H

#include <stddef.h>
#include <stdint.h>

#if defined(_WIN32) || defined(__CYGWIN__)
#  define FEATHER_CRYPTO_API __declspec(dllexport)
#elif defined(__GNUC__) || defined(__clang__)
#  define FEATHER_CRYPTO_API __attribute__((visibility("default"), used))
#else
#  define FEATHER_CRYPTO_API
#endif

#define FEATHER_CRYPTO_EXPORT FEATHER_CRYPTO_API

#ifdef __cplusplus
extern "C" {
#endif

/* Status codes returned by feather_crypto functions. */
#define FEATHER_CRYPTO_OK               0
#define FEATHER_CRYPTO_ERR_INVALID_ARG (-1)
#define FEATHER_CRYPTO_ERR_AUTH_FAILED (-2)
#define FEATHER_CRYPTO_ERR_LOW_ORDER   (-3)

/* Hardware capability bitmask returned by feather_crypto_caps(). */
#define FEATHER_CAP_ARM_AES     (1u << 0)
#define FEATHER_CAP_ARM_PMULL   (1u << 1)
#define FEATHER_CAP_ARM_SHA2    (1u << 2)
#define FEATHER_CAP_ARM_NEON    (1u << 3)
#define FEATHER_CAP_X86_AESNI   (1u << 4)
#define FEATHER_CAP_X86_PCLMUL  (1u << 5)
#define FEATHER_CAP_X86_SSSE3   (1u << 6)
#define FEATHER_CAP_X86_AVX2    (1u << 7)
#define FEATHER_CAP_X86_SHA     (1u << 8)
#define FEATHER_CAP_X86_SSE2    (1u << 9)

/* Required byte sizes for opaque pre-keyed context buffers. */
#define FEATHER_AES_GCM_CTX_SIZE     320u
#define FEATHER_AES_GCM_CTX_V2_SIZE  640u
#define FEATHER_AES_CTR_CTX_SIZE     304u
#define FEATHER_HMAC_SHA256_CTX_SIZE  80u
#define FEATHER_HMAC_SHA512_CTX_SIZE 144u

/**
 * Returns the cached runtime CPU crypto capability bitmask (FEATHER_CAP_*).
 */
FEATHER_CRYPTO_API uint32_t feather_crypto_caps(void);

/**
 * Allocates a 16-byte aligned buffer of `size` bytes.
 * Returns NULL when `size == 0`, on overflow, or on allocation failure.
 */
FEATHER_CRYPTO_API void *feather_buf_alloc(size_t size);

/**
 * Frees a buffer allocated by feather_buf_alloc(). Safe to call with NULL.
 */
FEATHER_CRYPTO_API void feather_buf_free(void *ptr);

/**
 * Securely wipes `size` bytes of `ptr` with a volatile barrier, then frees it.
 * Safe to call with NULL.
 */
FEATHER_CRYPTO_API void feather_buf_wipe_free(void *ptr, size_t size);

/**
 * Allocates a 16-byte aligned buffer of `size` bytes prefixed by an aligned
 * 16-byte header recording its length so feather_buf_wipe_free_auto() can
 * unconditionally wipe the full allocation on GC finalization.
 * Must be freed ONLY with feather_buf_wipe_free_auto().
 */
FEATHER_CRYPTO_EXPORT void *feather_buf_alloc_wipeable(size_t size);

/**
 * Securely wipes and frees a buffer allocated by feather_buf_alloc_wipeable().
 * Safe to call with NULL. Suitable as a Dart NativeFinalizer callback.
 */
FEATHER_CRYPTO_EXPORT void feather_buf_wipe_free_auto(void *ptr);

/**
 * Returns the exact byte size required for a legacy v1 pre-keyed AES-GCM context buffer (320 bytes).
 */
FEATHER_CRYPTO_EXPORT size_t feather_aes_gcm_ctx_size(void);

/**
 * Expands an AES-128/192/256 key (`key_len` in {16, 24, 32}) and precomputes
 * GHASH powers H..H^4 into the legacy 320-byte v1 `ctx_buf`
 * (at least feather_aes_gcm_ctx_size() bytes).
 */
FEATHER_CRYPTO_API int32_t feather_aes_gcm_key_init(
    void *ctx_buf,
    const uint8_t *key,
    size_t key_len
);

/**
 * Encrypts `pt` into `ct_out` and writes the 16-byte authentication tag to
 * `tag_out` using a pre-initialized v1 context from feather_aes_gcm_key_init().
 * Supports safe in-place operation (`pt == ct_out`).
 */
FEATHER_CRYPTO_API int32_t feather_aes_gcm_encrypt_ctx(
    const void *ctx_buf,
    const uint8_t *nonce,
    size_t nonce_len,
    const uint8_t *aad,
    size_t aad_len,
    const uint8_t *pt,
    size_t pt_len,
    uint8_t *ct_out,
    uint8_t *tag_out
);

/**
 * Authenticates `aad` and `ct` against `tag_in` in constant time BEFORE
 * decrypting into `pt_out` using a pre-initialized v1 context.
 * On tag mismatch returns FEATHER_CRYPTO_ERR_AUTH_FAILED without modifying `pt_out`.
 * Supports safe in-place operation (`ct == pt_out`).
 */
FEATHER_CRYPTO_API int32_t feather_aes_gcm_decrypt_ctx(
    const void *ctx_buf,
    const uint8_t *nonce,
    size_t nonce_len,
    const uint8_t *aad,
    size_t aad_len,
    const uint8_t *ct,
    size_t ct_len,
    const uint8_t *tag_in,
    uint8_t *pt_out
);

/**
 * Returns the exact byte size required for an 8-way pipelined v2 pre-keyed
 * AES-GCM context buffer (640 bytes).
 */
FEATHER_CRYPTO_EXPORT size_t feather_aes_gcm_ctx_size_v2(void);

/**
 * Expands an AES-128/192/256 key (`key_len` in {16, 24, 32}) and precomputes
 * GHASH powers H..H^8 + reflected/Karatsuba tables into the 640-byte v2 `ctx_buf`
 * (at least feather_aes_gcm_ctx_size_v2() bytes).
 */
FEATHER_CRYPTO_EXPORT int32_t feather_aes_gcm_key_init_v2(
    void *ctx_buf,
    const uint8_t *key,
    size_t key_len
);

/**
 * Encrypts `pt` into `ct_out` and writes the 16-byte authentication tag to
 * `tag_out` using a pre-initialized v2 context from feather_aes_gcm_key_init_v2().
 * Supports safe in-place operation (`pt == ct_out`).
 */
FEATHER_CRYPTO_EXPORT int32_t feather_aes_gcm_encrypt_ctx_v2(
    const void *ctx_buf,
    const uint8_t *nonce,
    size_t nonce_len,
    const uint8_t *aad,
    size_t aad_len,
    const uint8_t *pt,
    size_t pt_len,
    uint8_t *ct_out,
    uint8_t *tag_out
);

/**
 * Authenticates `aad` and `ct` against `tag_in` in constant time BEFORE
 * decrypting into `pt_out` using a pre-initialized v2 context.
 * On tag mismatch returns FEATHER_CRYPTO_ERR_AUTH_FAILED without modifying `pt_out`.
 * Supports safe in-place operation (`ct == pt_out`).
 */
FEATHER_CRYPTO_EXPORT int32_t feather_aes_gcm_decrypt_ctx_v2(
    const void *ctx_buf,
    const uint8_t *nonce,
    size_t nonce_len,
    const uint8_t *aad,
    size_t aad_len,
    const uint8_t *ct,
    size_t ct_len,
    const uint8_t *tag_in,
    uint8_t *pt_out
);

/**
 * One-shot AES-GCM encryption wrapper.
 */
FEATHER_CRYPTO_API int32_t feather_aes_gcm_encrypt(
    const uint8_t *key,
    size_t key_len,
    const uint8_t *nonce,
    size_t nonce_len,
    const uint8_t *aad,
    size_t aad_len,
    const uint8_t *pt,
    size_t pt_len,
    uint8_t *ct_out,
    uint8_t *tag_out
);

/**
 * One-shot AES-GCM authenticated decryption wrapper.
 */
FEATHER_CRYPTO_API int32_t feather_aes_gcm_decrypt(
    const uint8_t *key,
    size_t key_len,
    const uint8_t *nonce,
    size_t nonce_len,
    const uint8_t *aad,
    size_t aad_len,
    const uint8_t *ct,
    size_t ct_len,
    const uint8_t *tag_in,
    uint8_t *pt_out
);

/**
 * Encrypts a packet under OpenSSH `chacha20-poly1305@openssh.com`:
 * `K_2 = key64[0..32)`, `K_1 = key64[32..64)`, 8-byte BE `seq` nonce.
 * `pt_len` must be >= 4; writes `pt_len + 16` bytes (`enc_len || enc_body || tag`)
 * to `out_ct_tag`. Supports safe in-place operation (`pt == out_ct_tag`).
 */
FEATHER_CRYPTO_API int32_t feather_chacha20_poly1305_encrypt(
    const uint8_t key64[64],
    uint64_t seq,
    const uint8_t *pt,
    size_t pt_len,
    uint8_t *out_ct_tag
);

/**
 * Authenticates and decrypts an OpenSSH `chacha20-poly1305@openssh.com` packet.
 * `ct_len` is the ciphertext length excluding the trailing 16-byte Poly1305 tag
 * (`ct_tag` must contain `ct_len + 16` bytes; `ct_len >= 4`).
 * Verifies the tag in constant time BEFORE decrypting into `out_pt`.
 * Supports safe in-place operation (`ct_tag == out_pt`).
 */
FEATHER_CRYPTO_API int32_t feather_chacha20_poly1305_decrypt(
    const uint8_t key64[64],
    uint64_t seq,
    const uint8_t *ct_tag,
    size_t ct_len,
    uint8_t *out_pt
);

/**
 * Decrypts the 4-byte encrypted length header under `K_1 = key64[32..64)`
 * without authenticating it, returning the big-endian uint32 packet length.
 */
FEATHER_CRYPTO_API uint32_t feather_chacha20_poly1305_decrypt_len(
    const uint8_t key64[64],
    uint64_t seq,
    const uint8_t enc_len4[4]
);

/**
 * Encrypts or decrypts `len` bytes using AES-128/192/256-CTR (RFC 4344),
 * updating the 128-bit big-endian counter `iv_inout` in place.
 * Supports safe in-place operation (`in == out`).
 */
FEATHER_CRYPTO_API int32_t feather_aes_ctr_crypt(
    const uint8_t *key,
    size_t key_len,
    uint8_t iv_inout[16],
    const uint8_t *in,
    size_t len,
    uint8_t *out
);

/**
 * Returns the exact byte size required for a pre-keyed AES-CTR context buffer.
 */
FEATHER_CRYPTO_EXPORT size_t feather_aes_ctr_ctx_size(void);

/**
 * Initializes a pre-keyed AES-128/192/256-CTR context in `ctx_buf`
 * (at least feather_aes_ctr_ctx_size() bytes) with expanded round keys and `iv`.
 */
FEATHER_CRYPTO_EXPORT int32_t feather_aes_ctr_ctx_init(
    void *ctx_buf,
    const uint8_t *key,
    size_t key_len,
    const uint8_t iv[16]
);

/**
 * Resets the 128-bit big-endian counter and clears buffered partial-block
 * keystream on an already-initialized AES-CTR context without re-expanding keys.
 */
FEATHER_CRYPTO_EXPORT int32_t feather_aes_ctr_ctx_set_iv(
    void *ctx_buf,
    const uint8_t iv[16]
);

/**
 * Encrypts or decrypts `len` bytes using a pre-keyed AES-CTR context,
 * preserving partial-block keystream across arbitrary chunk sizes.
 * Supports safe in-place operation (`in == out`).
 */
FEATHER_CRYPTO_EXPORT int32_t feather_aes_ctr_ctx_crypt(
    void *ctx_buf,
    const uint8_t *in,
    size_t len,
    uint8_t *out
);

/**
 * Securely wipes an AES-CTR context buffer. Safe to call with NULL.
 */
FEATHER_CRYPTO_EXPORT void feather_aes_ctr_ctx_wipe(void *ctx_buf);

/**
 * Computes one-shot FIPS 180-4 SHA-256 digest of `data[0..len)` into `digest_out`.
 */
FEATHER_CRYPTO_EXPORT int32_t feather_sha256(
    const uint8_t *data,
    size_t len,
    uint8_t digest_out[32]
);

/**
 * Computes one-shot FIPS 180-4 SHA-512 digest of `data[0..len)` into `digest_out`.
 */
FEATHER_CRYPTO_EXPORT int32_t feather_sha512(
    const uint8_t *data,
    size_t len,
    uint8_t digest_out[64]
);

/**
 * Computes RFC 2104 / RFC 4231 HMAC-SHA256 over `prefix || data` into `mac_out`.
 */
FEATHER_CRYPTO_API int32_t feather_hmac_sha256(
    const uint8_t *key,
    size_t key_len,
    const uint8_t *prefix,
    size_t prefix_len,
    const uint8_t *data,
    size_t data_len,
    uint8_t mac_out[32]
);

/**
 * Returns the exact byte size required for a pre-keyed HMAC-SHA256 context.
 */
FEATHER_CRYPTO_EXPORT size_t feather_hmac_sha256_ctx_size(void);

/**
 * Precomputes SHA-256 ipad/opad midstates for `key[0..key_len)` into `ctx_buf`.
 */
FEATHER_CRYPTO_EXPORT int32_t feather_hmac_sha256_ctx_init(
    void *ctx_buf,
    const uint8_t *key,
    size_t key_len
);

/**
 * Computes HMAC-SHA256 over `prefix || data` using precomputed midstates.
 */
FEATHER_CRYPTO_EXPORT int32_t feather_hmac_sha256_ctx_compute(
    const void *ctx_buf,
    const uint8_t *prefix,
    size_t prefix_len,
    const uint8_t *data,
    size_t data_len,
    uint8_t mac_out[32]
);

/**
 * Securely wipes a pre-keyed HMAC-SHA256 context. Safe to call with NULL.
 */
FEATHER_CRYPTO_EXPORT void feather_hmac_sha256_ctx_wipe(void *ctx_buf);

/**
 * Computes RFC 2104 / RFC 4231 HMAC-SHA512 over `prefix || data` into `mac_out`.
 */
FEATHER_CRYPTO_EXPORT int32_t feather_hmac_sha512(
    const uint8_t *key,
    size_t key_len,
    const uint8_t *prefix,
    size_t prefix_len,
    const uint8_t *data,
    size_t data_len,
    uint8_t mac_out[64]
);

/**
 * Returns the exact byte size required for a pre-keyed HMAC-SHA512 context.
 */
FEATHER_CRYPTO_EXPORT size_t feather_hmac_sha512_ctx_size(void);

/**
 * Precomputes SHA-512 ipad/opad midstates for `key[0..key_len)` into `ctx_buf`.
 */
FEATHER_CRYPTO_EXPORT int32_t feather_hmac_sha512_ctx_init(
    void *ctx_buf,
    const uint8_t *key,
    size_t key_len
);

/**
 * Computes HMAC-SHA512 over `prefix || data` using precomputed midstates.
 */
FEATHER_CRYPTO_EXPORT int32_t feather_hmac_sha512_ctx_compute(
    const void *ctx_buf,
    const uint8_t *prefix,
    size_t prefix_len,
    const uint8_t *data,
    size_t data_len,
    uint8_t mac_out[64]
);

/**
 * Securely wipes a pre-keyed HMAC-SHA512 context. Safe to call with NULL.
 */
FEATHER_CRYPTO_EXPORT void feather_hmac_sha512_ctx_wipe(void *ctx_buf);

/**
 * Fused OpenSSH AES-CTR + HMAC-SHA256-ETM encrypt in a single native call:
 * encrypts `pt[0..len)` into `ct_out[0..len)` (safe in-place), then computes
 * HMAC-SHA256 over `be32(seq) || pkt_len4[0..4) || ct_out[0..len)` into `mac_out`.
 */
FEATHER_CRYPTO_EXPORT int32_t feather_aes_ctr_hmac_etm_encrypt(
    void *ctr_ctx_buf,
    const void *hmac_ctx_buf,
    uint32_t seq,
    const uint8_t pkt_len4[4],
    const uint8_t *pt,
    size_t len,
    uint8_t *ct_out,
    uint8_t mac_out[32]
);

/**
 * Fused OpenSSH AES-CTR + HMAC-SHA256-ETM decrypt in a single native call:
 * verifies HMAC-SHA256 over `be32(seq) || pkt_len4[0..4) || ct[0..len)` in
 * constant time BEFORE decrypting. On mismatch returns FEATHER_CRYPTO_ERR_AUTH_FAILED
 * without modifying `pt_out` or advancing `ctr_ctx_buf`. Safe in-place (`ct == pt_out`).
 */
FEATHER_CRYPTO_EXPORT int32_t feather_aes_ctr_hmac_etm_decrypt(
    void *ctr_ctx_buf,
    const void *hmac_ctx_buf,
    uint32_t seq,
    const uint8_t pkt_len4[4],
    const uint8_t *ct,
    size_t len,
    const uint8_t mac_in[32],
    uint8_t *pt_out
);

/**
 * Fused OpenSSH AES-CTR + HMAC-SHA512-ETM encrypt in a single native call.
 */
FEATHER_CRYPTO_EXPORT int32_t feather_aes_ctr_hmac512_etm_encrypt(
    void *ctr_ctx_buf,
    const void *hmac512_ctx_buf,
    uint32_t seq,
    const uint8_t pkt_len4[4],
    const uint8_t *pt,
    size_t len,
    uint8_t *ct_out,
    uint8_t mac_out[64]
);

/**
 * Fused OpenSSH AES-CTR + HMAC-SHA512-ETM decrypt in a single native call.
 */
FEATHER_CRYPTO_EXPORT int32_t feather_aes_ctr_hmac512_etm_decrypt(
    void *ctr_ctx_buf,
    const void *hmac512_ctx_buf,
    uint32_t seq,
    const uint8_t pkt_len4[4],
    const uint8_t *ct,
    size_t len,
    const uint8_t mac_in[64],
    uint8_t *pt_out
);

/**
 * Computes RFC 7748 X25519 public key `X25519(priv32, 9)` into `out32`.
 */
FEATHER_CRYPTO_EXPORT int32_t feather_x25519_public_key(
    uint8_t out32[32],
    const uint8_t priv32[32]
);

/**
 * Computes RFC 7748 X25519 shared secret `X25519(priv32, peer32)` into `out32`.
 * Explicitly rejects all-zero shared secrets (small-order peer points) by
 * clearing `out32` and returning FEATHER_CRYPTO_ERR_LOW_ORDER.
 */
FEATHER_CRYPTO_EXPORT int32_t feather_x25519_shared_secret(
    uint8_t out32[32],
    const uint8_t priv32[32],
    const uint8_t peer32[32]
);

#ifdef __cplusplus
}
#endif

#endif /* FEATHER_CRYPTO_H */
