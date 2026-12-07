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

#ifdef __cplusplus
extern "C" {
#endif

/* Status codes returned by feather_crypto functions. */
#define FEATHER_CRYPTO_OK               0
#define FEATHER_CRYPTO_ERR_INVALID_ARG (-1)
#define FEATHER_CRYPTO_ERR_AUTH_FAILED (-2)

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

/* Required byte size for an opaque pre-keyed AES-GCM context buffer. */
#define FEATHER_AES_GCM_CTX_SIZE 320u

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
 * Expands an AES-128/192/256 key (`key_len` in {16, 24, 32}) and precomputes
 * GHASH powers H..H^4 into `ctx_buf` (at least FEATHER_AES_GCM_CTX_SIZE bytes).
 */
FEATHER_CRYPTO_API int32_t feather_aes_gcm_key_init(
    void *ctx_buf,
    const uint8_t *key,
    size_t key_len
);

/**
 * Encrypts `pt` into `ct_out` and writes the 16-byte authentication tag to
 * `tag_out` using a pre-initialized context from feather_aes_gcm_key_init().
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
 * decrypting into `pt_out`. On tag mismatch returns FEATHER_CRYPTO_ERR_AUTH_FAILED
 * without modifying `pt_out`. Supports safe in-place operation (`ct == pt_out`).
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

#ifdef __cplusplus
}
#endif

#endif /* FEATHER_CRYPTO_H */
