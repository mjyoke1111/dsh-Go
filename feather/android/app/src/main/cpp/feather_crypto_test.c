#define _POSIX_C_SOURCE 200809L

#include "feather_crypto.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#ifdef FEATHER_CRYPTO_TEST_HOOKS
extern void feather_crypto_test_set_caps_mask(uint32_t mask);
extern void feather_crypto_test_poly1305_32(const uint8_t key32[32], const uint8_t *msg, size_t len, uint8_t tag[16]);
extern void feather_crypto_test_poly1305_default(const uint8_t key32[32], const uint8_t *msg, size_t len, uint8_t tag[16]);
extern void feather_crypto_test_x25519_32(uint8_t out32[32], const uint8_t scalar[32], const uint8_t point[32]);
#endif

static int g_failures = 0;

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
        g_failures++; \
        return; \
    } \
} while (0)

static int hex_nibble(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

static size_t hex_decode(const char *hex, uint8_t *out, size_t cap) {
    size_t slen = strlen(hex);
    if ((slen & 1u) != 0u || (slen / 2u) > cap) {
        fprintf(stderr, "hex_decode overflow/odd len=%zu\n", slen);
        abort();
    }
    size_t n = slen / 2u;
    for (size_t i = 0u; i < n; i++) {
        int hi = hex_nibble(hex[i * 2u]);
        int lo = hex_nibble(hex[i * 2u + 1u]);
        if (hi < 0 || lo < 0) abort();
        out[i] = (uint8_t)((hi << 4) | lo);
    }
    return n;
}

static uint64_t xorshift64(uint64_t *state) {
    uint64_t x = *state;
    x ^= x << 13u;
    x ^= x >> 7u;
    x ^= x << 17u;
    *state = x;
    return x;
}

static void fill_prng(uint8_t *buf, size_t len, uint64_t *state) {
    for (size_t i = 0u; i < len; i++) {
        buf[i] = (uint8_t)(xorshift64(state) & 0xFFu);
    }
}

static double now_sec(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

/* =========================================================================
 * 1. Allocator (Standard & Wipeable Header), Context Sizes & Capabilities
 * ========================================================================= */

static void test_buf_and_caps(void) {
    uint32_t caps1 = feather_crypto_caps();
    uint32_t caps2 = feather_crypto_caps();
    CHECK(caps1 == caps2, "caps must be deterministic");

    CHECK(feather_aes_gcm_ctx_size() == FEATHER_AES_GCM_CTX_SIZE, "gcm v1 ctx size mismatch");
    CHECK(feather_aes_gcm_ctx_size() == 320u, "gcm v1 ctx size must remain 320B");
    CHECK(feather_aes_gcm_ctx_size_v2() == FEATHER_AES_GCM_CTX_V2_SIZE, "gcm v2 ctx size mismatch");
    CHECK(feather_aes_gcm_ctx_size_v2() == 640u, "gcm v2 ctx size must be 640B");
    CHECK(feather_aes_ctr_ctx_size() == FEATHER_AES_CTR_CTX_SIZE, "ctr ctx size mismatch");
    CHECK(feather_hmac_sha256_ctx_size() == FEATHER_HMAC_SHA256_CTX_SIZE, "hmac256 ctx size mismatch");
    CHECK(feather_hmac_sha512_ctx_size() == FEATHER_HMAC_SHA512_CTX_SIZE, "hmac512 ctx size mismatch");

    CHECK(feather_buf_alloc(0u) == NULL, "alloc(0) must return NULL");
    CHECK(feather_buf_alloc(SIZE_MAX) == NULL, "alloc(SIZE_MAX) must return NULL");
    CHECK(feather_buf_alloc(SIZE_MAX - 16u) == NULL, "alloc(SIZE_MAX-16) must return NULL");

    void *p = feather_buf_alloc(137u);
    CHECK(p != NULL, "alloc(137) succeeded");
    CHECK((((uintptr_t)p) & 15u) == 0u, "alloc must be 16-byte aligned");
    memset(p, 0x5Au, 137u);
    feather_buf_wipe_free(p, 137u);

    feather_buf_free(NULL);
    feather_buf_wipe_free(NULL, 64u);

    /* Wipeable header allocator tests. */
    CHECK(feather_buf_alloc_wipeable(0u) == NULL, "wipeable(0) must return NULL");
    CHECK(feather_buf_alloc_wipeable(SIZE_MAX) == NULL, "wipeable(SIZE_MAX) must return NULL");
    CHECK(feather_buf_alloc_wipeable(SIZE_MAX - 32u) == NULL, "wipeable(SIZE_MAX-32) must return NULL");

    static const size_t w_sizes[] = { 1u, 15u, 16u, 137u, 640u, 36864u };
    for (size_t i = 0u; i < sizeof(w_sizes) / sizeof(w_sizes[0]); i++) {
        void *wp = feather_buf_alloc_wipeable(w_sizes[i]);
        CHECK(wp != NULL, "wipeable alloc succeeded");
        CHECK((((uintptr_t)wp) & 15u) == 0u, "wipeable alloc must be 16-byte aligned");
        memset(wp, 0xA5, w_sizes[i]);
        feather_buf_wipe_free_auto(wp);
    }
    feather_buf_wipe_free_auto(NULL);

    printf("[PASS] Allocator (standard + wipeable), context sizes & caps tests\n");
}

/* =========================================================================
 * 2. NIST SP 800-38D AES-128/192/256-GCM KAT Vectors & Nonce-Length Guard
 * ========================================================================= */

typedef struct {
    const char *name;
    const char *key;
    const char *iv;
    const char *pt;
    const char *aad;
    const char *ct;
    const char *tag;
} gcm_kat_t;

static const gcm_kat_t kGcmKats[] = {
    {
        "NIST TC1 (AES-128, empty)",
        "00000000000000000000000000000000",
        "000000000000000000000000",
        "", "", "",
        "58e2fccefa7e3061367f1d57a4e7455a"
    },
    {
        "NIST TC2 (AES-128, 16B)",
        "00000000000000000000000000000000",
        "000000000000000000000000",
        "00000000000000000000000000000000", "",
        "0388dace60b6a392f328c2b971b2fe78",
        "ab6e47d42cec13bdf53a67b21257bddf"
    },
    {
        "NIST TC3 (AES-128, 64B)",
        "feffe9928665731c6d6a8f9467308308",
        "cafebabefacedbaddecaf888",
        "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a72"
        "1c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b391aafd255",
        "",
        "42831ec2217774244b7221b784d0d49ce3aa212f2c02a4e035c17e2329aca12e"
        "21d514b25466931c7d8f6a5aac84aa051ba30b396a0aac973d58e091473f5985",
        "4d5c2af327cd64a62cf35abd2ba6fab4"
    },
    {
        "NIST TC4 (AES-128, 60B + 20B AAD)",
        "feffe9928665731c6d6a8f9467308308",
        "cafebabefacedbaddecaf888",
        "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a72"
        "1c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39",
        "feedfacedeadbeeffeedfacedeadbeefabaddad2",
        "42831ec2217774244b7221b784d0d49ce3aa212f2c02a4e035c17e2329aca12e"
        "21d514b25466931c7d8f6a5aac84aa051ba30b396a0aac973d58e091",
        "5bc94fbc3221a5db94fae95ae7121a47"
    },
    {
        "NIST TC5 (AES-128, 8B IV)",
        "feffe9928665731c6d6a8f9467308308",
        "cafebabefacedbad",
        "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a72"
        "1c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39",
        "feedfacedeadbeeffeedfacedeadbeefabaddad2",
        "61353b4c2806934a777ff51fa22a4755699b2a714fcdc6f83766e5f97b6c7423"
        "73806900e49f24b22b097544d4896b424989b5e1ebac0f07c23f4598",
        "3612d2e79e3b0785561be14aaca2fccb"
    },
    {
        "NIST TC6 (AES-128, 60B IV)",
        "feffe9928665731c6d6a8f9467308308",
        "9313225df88406e555909c5aff5269aa6a7a9538534f7da1e4c303d2a318a728"
        "c3c0c95156809539fcf0e2429a6b525416aedbf5a0de6a57a637b39b",
        "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a72"
        "1c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39",
        "feedfacedeadbeeffeedfacedeadbeefabaddad2",
        "8ce24998625615b603a033aca13fb894be9112a5c3a211a8ba262a3cca7e2ca7"
        "01e4a9a4fba43c90ccdcb281d48c7c6fd62875d2aca417034c34aee5",
        "619cc5aefffe0bfa462af43c1699d050"
    },
    {
        "NIST TC7 (AES-192, empty)",
        "000000000000000000000000000000000000000000000000",
        "000000000000000000000000",
        "", "", "",
        "cd33b28ac773f74ba00ed1f312572435"
    },
    {
        "NIST TC10 (AES-192, 60B + 20B AAD)",
        "feffe9928665731c6d6a8f9467308308feffe9928665731c",
        "cafebabefacedbaddecaf888",
        "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a72"
        "1c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39",
        "feedfacedeadbeeffeedfacedeadbeefabaddad2",
        "3980ca0b3c00e841eb06fac4872a2757859e1ceaa6efd984628593b40ca1e19c"
        "7d773d00c144c525ac619d18c84a3f4718e2448b2fe324d9ccda2710",
        "2519498e80f1478f37ba55bd6d27618c"
    },
    {
        "NIST TC13 (AES-256, empty)",
        "0000000000000000000000000000000000000000000000000000000000000000",
        "000000000000000000000000",
        "", "", "",
        "530f8afbc74536b9a963b4f1c4cb738b"
    },
    {
        "NIST TC14 (AES-256, 16B)",
        "0000000000000000000000000000000000000000000000000000000000000000",
        "000000000000000000000000",
        "00000000000000000000000000000000", "",
        "cea7403d4d606b6e074ec5d3baf39d18",
        "d0d1c8a799996bf0265b98b5d48ab919"
    },
    {
        "NIST TC15 (AES-256, 64B)",
        "feffe9928665731c6d6a8f9467308308feffe9928665731c6d6a8f9467308308",
        "cafebabefacedbaddecaf888",
        "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a72"
        "1c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b391aafd255",
        "",
        "522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa"
        "8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f662898015ad",
        "b094dac5d93471bdec1a502270e3cc6c"
    },
    {
        "NIST TC16 (AES-256, 60B + 20B AAD)",
        "feffe9928665731c6d6a8f9467308308feffe9928665731c6d6a8f9467308308",
        "cafebabefacedbaddecaf888",
        "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a72"
        "1c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39",
        "feedfacedeadbeeffeedfacedeadbeefabaddad2",
        "522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa"
        "8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f662",
        "76fc6ece0f4e1768cddf8853bb2d551b"
    },
    {
        "NIST TC18 (AES-256, 60B IV)",
        "feffe9928665731c6d6a8f9467308308feffe9928665731c6d6a8f9467308308",
        "9313225df88406e555909c5aff5269aa6a7a9538534f7da1e4c303d2a318a728"
        "c3c0c95156809539fcf0e2429a6b525416aedbf5a0de6a57a637b39b",
        "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a72"
        "1c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39",
        "feedfacedeadbeeffeedfacedeadbeefabaddad2",
        "5a8def2f0c9e53f1f75d7853659e2a20eeb2b22aafde6419a058ab4f6f746bf4"
        "0fc0c3b780f244452da3ebf1c5d82cdea2418997200ef82e44ae7e3f",
        "a44a8266ee1c8eb0c8b5d4cf5ae9f19a"
    }
};

static void test_aes_gcm_kats_mode(const char *mode_name) {
    size_t count = sizeof(kGcmKats) / sizeof(kGcmKats[0]);
    for (size_t i = 0u; i < count; i++) {
        const gcm_kat_t *v = &kGcmKats[i];
        uint8_t key[32], iv[64], pt[128], aad[64], exp_ct[128], exp_tag[16];
        uint8_t ct[128], dec[128], tag[16];

        size_t key_len = hex_decode(v->key, key, sizeof(key));
        size_t iv_len  = hex_decode(v->iv, iv, sizeof(iv));
        size_t pt_len  = hex_decode(v->pt, pt, sizeof(pt));
        size_t aad_len = hex_decode(v->aad, aad, sizeof(aad));
        size_t ct_len  = hex_decode(v->ct, exp_ct, sizeof(exp_ct));
        size_t tag_len = hex_decode(v->tag, exp_tag, sizeof(exp_tag));
        CHECK(ct_len == pt_len && tag_len == 16u, "KAT length invariant");

        void *ctx = feather_buf_alloc_wipeable(feather_aes_gcm_ctx_size());
        void *ctx_v2 = feather_buf_alloc_wipeable(feather_aes_gcm_ctx_size_v2());
        CHECK(ctx != NULL && ctx_v2 != NULL, "ctx alloc");
        CHECK(feather_aes_gcm_key_init(ctx, key, key_len) == FEATHER_CRYPTO_OK, v->name);
        CHECK(feather_aes_gcm_key_init_v2(ctx_v2, key, key_len) == FEATHER_CRYPTO_OK, v->name);

        /* Legacy 320B v1 API */
        CHECK(feather_aes_gcm_encrypt_ctx(ctx, iv, iv_len,
                                          aad_len ? aad : NULL, aad_len,
                                          pt_len ? pt : NULL, pt_len,
                                          pt_len ? ct : NULL, tag) == FEATHER_CRYPTO_OK, v->name);
        if (pt_len > 0u) {
            CHECK(memcmp(ct, exp_ct, pt_len) == 0, v->name);
        }
        CHECK(memcmp(tag, exp_tag, 16u) == 0, v->name);

        memset(dec, 0xCC, sizeof(dec));
        CHECK(feather_aes_gcm_decrypt_ctx(ctx, iv, iv_len,
                                          aad_len ? aad : NULL, aad_len,
                                          pt_len ? ct : NULL, pt_len,
                                          tag, pt_len ? dec : NULL) == FEATHER_CRYPTO_OK, v->name);
        if (pt_len > 0u) {
            CHECK(memcmp(dec, pt, pt_len) == 0, v->name);
        }

        /* 640B v2 8-way pipelined API */
        memset(ct, 0, sizeof(ct));
        memset(tag, 0, sizeof(tag));
        CHECK(feather_aes_gcm_encrypt_ctx_v2(ctx_v2, iv, iv_len,
                                             aad_len ? aad : NULL, aad_len,
                                             pt_len ? pt : NULL, pt_len,
                                             pt_len ? ct : NULL, tag) == FEATHER_CRYPTO_OK, v->name);
        if (pt_len > 0u) {
            CHECK(memcmp(ct, exp_ct, pt_len) == 0, "v2 ct mismatch");
        }
        CHECK(memcmp(tag, exp_tag, 16u) == 0, "v2 tag mismatch");

        memset(dec, 0xCC, sizeof(dec));
        CHECK(feather_aes_gcm_decrypt_ctx_v2(ctx_v2, iv, iv_len,
                                             aad_len ? aad : NULL, aad_len,
                                             pt_len ? ct : NULL, pt_len,
                                             tag, pt_len ? dec : NULL) == FEATHER_CRYPTO_OK, "v2 decrypt");
        if (pt_len > 0u) {
            CHECK(memcmp(dec, pt, pt_len) == 0, "v2 decrypt pt mismatch");
        }

        /* Cross-version magic mismatch must be rejected safely. */
        if (i == 0u) {
            uint8_t cross_buf[FEATHER_AES_GCM_CTX_V2_SIZE];
            memset(cross_buf, 0, sizeof(cross_buf));
            CHECK(feather_aes_gcm_key_init(cross_buf, key, key_len) == FEATHER_CRYPTO_OK, "cross v1 init");
            CHECK(feather_aes_gcm_encrypt_ctx_v2(cross_buf, iv, iv_len, aad_len ? aad : NULL, aad_len,
                                                 pt_len ? pt : NULL, pt_len, pt_len ? ct : NULL, tag) ==
                  FEATHER_CRYPTO_ERR_INVALID_ARG, "v1 ctx passed to v2 must fail");
            CHECK(feather_aes_gcm_key_init_v2(cross_buf, key, key_len) == FEATHER_CRYPTO_OK, "cross v2 init");
            CHECK(feather_aes_gcm_encrypt_ctx(cross_buf, iv, iv_len, aad_len ? aad : NULL, aad_len,
                                              pt_len ? pt : NULL, pt_len, pt_len ? ct : NULL, tag) ==
                  FEATHER_CRYPTO_ERR_INVALID_ARG, "v2 ctx passed to v1 must fail");
        }

        uint8_t bad_tag[16];
        memcpy(bad_tag, tag, 16u);
        bad_tag[15] ^= 0x01u;
        memset(dec, 0xA5, sizeof(dec));
        CHECK(feather_aes_gcm_decrypt_ctx(ctx, iv, iv_len,
                                          aad_len ? aad : NULL, aad_len,
                                          pt_len ? ct : NULL, pt_len,
                                          bad_tag, pt_len ? dec : NULL) == FEATHER_CRYPTO_ERR_AUTH_FAILED,
              "v1 tampered tag must fail");
        for (size_t b = 0u; b < sizeof(dec); b++) {
            CHECK(dec[b] == 0xA5u, "v1 pt_out must remain untouched on tag failure");
        }
        CHECK(feather_aes_gcm_decrypt_ctx_v2(ctx_v2, iv, iv_len,
                                             aad_len ? aad : NULL, aad_len,
                                             pt_len ? ct : NULL, pt_len,
                                             bad_tag, pt_len ? dec : NULL) == FEATHER_CRYPTO_ERR_AUTH_FAILED,
              "v2 tampered tag must fail");
        for (size_t b = 0u; b < sizeof(dec); b++) {
            CHECK(dec[b] == 0xA5u, "v2 pt_out must remain untouched on tag failure");
        }

        if (pt_len > 0u) {
            uint8_t inplace[128];
            memcpy(inplace, pt, pt_len);
            CHECK(feather_aes_gcm_encrypt_ctx(ctx, iv, iv_len, aad, aad_len,
                                              inplace, pt_len, inplace, tag) == FEATHER_CRYPTO_OK,
                  "v1 in-place encrypt");
            CHECK(memcmp(inplace, exp_ct, pt_len) == 0, "v1 in-place ct match");
            CHECK(memcmp(tag, exp_tag, 16u) == 0, "v1 in-place tag match");
            CHECK(feather_aes_gcm_decrypt_ctx(ctx, iv, iv_len, aad, aad_len,
                                              inplace, pt_len, tag, inplace) == FEATHER_CRYPTO_OK,
                  "v1 in-place decrypt");
            CHECK(memcmp(inplace, pt, pt_len) == 0, "v1 in-place pt match");

            CHECK(feather_aes_gcm_encrypt_ctx_v2(ctx_v2, iv, iv_len, aad, aad_len,
                                                 inplace, pt_len, inplace, tag) == FEATHER_CRYPTO_OK,
                  "v2 in-place encrypt");
            CHECK(memcmp(inplace, exp_ct, pt_len) == 0, "v2 in-place ct match");
            CHECK(memcmp(tag, exp_tag, 16u) == 0, "v2 in-place tag match");
            CHECK(feather_aes_gcm_decrypt_ctx_v2(ctx_v2, iv, iv_len, aad, aad_len,
                                                 inplace, pt_len, tag, inplace) == FEATHER_CRYPTO_OK,
                  "v2 in-place decrypt");
            CHECK(memcmp(inplace, pt, pt_len) == 0, "v2 in-place pt match");
        }

        uint8_t unaligned_raw[FEATHER_AES_GCM_CTX_SIZE + 3u];
        void *unaligned_ctx = unaligned_raw + 1u;
        CHECK(feather_aes_gcm_key_init(unaligned_ctx, key, key_len) == FEATHER_CRYPTO_OK, "v1 unaligned init");
        CHECK(feather_aes_gcm_encrypt_ctx(unaligned_ctx, iv, iv_len, aad, aad_len,
                                          pt, pt_len, ct, tag) == FEATHER_CRYPTO_OK, "v1 unaligned enc");
        CHECK(memcmp(tag, exp_tag, 16u) == 0, "v1 unaligned tag match");

        uint8_t unaligned_v2_raw[FEATHER_AES_GCM_CTX_V2_SIZE + 3u];
        void *unaligned_v2_ctx = unaligned_v2_raw + 1u;
        CHECK(feather_aes_gcm_key_init_v2(unaligned_v2_ctx, key, key_len) == FEATHER_CRYPTO_OK, "v2 unaligned init");
        CHECK(feather_aes_gcm_encrypt_ctx_v2(unaligned_v2_ctx, iv, iv_len, aad, aad_len,
                                             pt, pt_len, ct, tag) == FEATHER_CRYPTO_OK, "v2 unaligned enc");
        CHECK(memcmp(tag, exp_tag, 16u) == 0, "v2 unaligned tag match");

        memset(tag, 0, sizeof(tag));
        CHECK(feather_aes_gcm_encrypt(key, key_len, iv, iv_len, aad, aad_len, pt, pt_len, ct, tag) == FEATHER_CRYPTO_OK,
              "one-shot encrypt");
        CHECK(memcmp(tag, exp_tag, 16u) == 0, "one-shot tag");
        CHECK(feather_aes_gcm_decrypt(key, key_len, iv, iv_len, aad, aad_len, ct, pt_len, tag, dec) == FEATHER_CRYPTO_OK,
              "one-shot decrypt");
        if (pt_len > 0u) {
            CHECK(memcmp(dec, pt, pt_len) == 0, "one-shot pt");
        }

#if SIZE_MAX > 0x1FFFFFFFFFFFFFFFULL
        /* Nonce overflow guard before *8 bit-length conversion. */
        if (i == 0u) {
            CHECK(feather_aes_gcm_encrypt_ctx(ctx, iv, (size_t)0x2000000000000000ULL,
                                              NULL, 0u, NULL, 0u, NULL, tag) == FEATHER_CRYPTO_ERR_INVALID_ARG,
                  "v1 nonce_len overflow must be rejected");
            CHECK(feather_aes_gcm_encrypt_ctx_v2(ctx_v2, iv, (size_t)0x2000000000000000ULL,
                                                 NULL, 0u, NULL, 0u, NULL, tag) == FEATHER_CRYPTO_ERR_INVALID_ARG,
                  "v2 nonce_len overflow must be rejected");
        }
#endif

        feather_buf_wipe_free_auto(ctx);
        feather_buf_wipe_free_auto(ctx_v2);
    }
    printf("[PASS] AES-GCM NIST KATs (%s): %zu vectors\n", mode_name, count);
}

/* =========================================================================
 * 3. OpenSSH ChaCha20-Poly1305 KAT, Tamper & Edge Cases
 * ========================================================================= */

static void test_chacha20_poly1305_kat(void) {
    uint8_t key[64];
    for (int i = 0; i < 64; i++) key[i] = (uint8_t)i;

    uint8_t pt[32], exp_ct[64], out[64], dec[32];
    size_t pt_len = hex_decode("000000100468656c6c6f20776f726c6400010203", pt, sizeof(pt));
    size_t ct_len = hex_decode("bc79806b92aa79deb77e06debb1f4898a841587775aca6b6c01a2037e45c6712ba973d9b",
                               exp_ct, sizeof(exp_ct));
    CHECK(pt_len == 20u && ct_len == 36u, "ChaCha KAT sizes");

    const uint64_t seq = 0x01020304ULL;
    CHECK(feather_chacha20_poly1305_encrypt(key, seq, pt, pt_len, out) == FEATHER_CRYPTO_OK, "chacha enc");
    CHECK(memcmp(out, exp_ct, pt_len + 16u) == 0, "chacha KAT ct+tag mismatch");

    uint32_t dec_len = feather_chacha20_poly1305_decrypt_len(key, seq, out);
    CHECK(dec_len == 16u, "chacha decrypt_len mismatch");

    memset(dec, 0xCC, sizeof(dec));
    CHECK(feather_chacha20_poly1305_decrypt(key, seq, out, pt_len, dec) == FEATHER_CRYPTO_OK, "chacha dec");
    CHECK(memcmp(dec, pt, pt_len) == 0, "chacha dec pt mismatch");

    uint8_t ip[64];
    memcpy(ip, pt, pt_len);
    CHECK(feather_chacha20_poly1305_encrypt(key, seq, ip, pt_len, ip) == FEATHER_CRYPTO_OK, "chacha in-place enc");
    CHECK(memcmp(ip, exp_ct, pt_len + 16u) == 0, "chacha in-place ct match");
    CHECK(feather_chacha20_poly1305_decrypt(key, seq, ip, pt_len, ip) == FEATHER_CRYPTO_OK, "chacha in-place dec");
    CHECK(memcmp(ip, pt, pt_len) == 0, "chacha in-place pt match");

    size_t tamper_positions[3] = { 0u, 7u, pt_len + 15u };
    for (int t = 0; t < 3; t++) {
        uint8_t bad[64];
        memcpy(bad, exp_ct, pt_len + 16u);
        bad[tamper_positions[t]] ^= 0x01u;
        memset(dec, 0xA5, sizeof(dec));
        CHECK(feather_chacha20_poly1305_decrypt(key, seq, bad, pt_len, dec) == FEATHER_CRYPTO_ERR_AUTH_FAILED,
              "chacha tamper must fail");
        for (size_t b = 0u; b < sizeof(dec); b++) {
            CHECK(dec[b] == 0xA5u, "chacha out_pt untouched on auth failure");
        }
    }

    CHECK(feather_chacha20_poly1305_encrypt(key, seq, pt, 3u, out) == FEATHER_CRYPTO_ERR_INVALID_ARG, "pt_len < 4");
    CHECK(feather_chacha20_poly1305_decrypt(key, seq, exp_ct, 3u, dec) == FEATHER_CRYPTO_ERR_INVALID_ARG, "ct_len < 4");

    printf("[PASS] OpenSSH ChaCha20-Poly1305 KAT, in-place & tamper tests\n");
}

/* =========================================================================
 * 4. RFC 4344 / NIST SP 800-38A AES-CTR KAT, Pre-Keyed Ctx & Partial Stream
 * ========================================================================= */

static void test_aes_ctr_kat(void) {
    uint8_t key128[16], iv[16], pt[64], exp_ct[64], out[64], dec[64];
    hex_decode("2b7e151628aed2a6abf7158809cf4f3c", key128, sizeof(key128));
    hex_decode("f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff", iv, sizeof(iv));
    hex_decode("6bc1bee22e409f96e93d7e117393172a"
               "ae2d8a571e03ac9c9eb76fac45af8e51"
               "30c81c46a35ce411e5fbc1191a0a52ef"
               "f69f2445df4f9b17ad2b417be66c3710", pt, sizeof(pt));
    hex_decode("874d6191b620e3261bef6864990db6ce"
               "9806f66b7970fdff8617187bb9fffdff"
               "5ae4df3edbd5d35e5b4f09020db03eab"
               "1e031dda2fbe03d1792170a0f3009cee", exp_ct, sizeof(exp_ct));

    uint8_t iv1[16];
    memcpy(iv1, iv, 16u);
    CHECK(feather_aes_ctr_crypt(key128, 16u, iv1, pt, 64u, out) == FEATHER_CRYPTO_OK, "ctr 64B");
    CHECK(memcmp(out, exp_ct, 64u) == 0, "ctr NIST F.5.1 match");

    uint8_t exp_iv_after[16];
    hex_decode("f0f1f2f3f4f5f6f7f8f9fafbfcfdff03", exp_iv_after, sizeof(exp_iv_after));
    CHECK(memcmp(iv1, exp_iv_after, 16u) == 0, "ctr IV increment by 4");

    /* Pre-keyed AES-CTR context: arbitrary partial-block chunks must equal one-shot! */
    void *cctx = feather_buf_alloc_wipeable(feather_aes_ctr_ctx_size());
    CHECK(cctx != NULL, "ctr ctx alloc");
    CHECK(feather_aes_ctr_ctx_init(cctx, key128, 16u, iv) == FEATHER_CRYPTO_OK, "ctr ctx init");

    static const size_t chunks[] = { 1u, 3u, 5u, 7u, 11u, 13u, 24u }; /* sum = 64 */
    size_t off = 0u;
    memset(out, 0, sizeof(out));
    for (size_t i = 0u; i < sizeof(chunks) / sizeof(chunks[0]); i++) {
        CHECK(feather_aes_ctr_ctx_crypt(cctx, pt + off, chunks[i], out + off) == FEATHER_CRYPTO_OK, "ctr ctx chunk");
        off += chunks[i];
    }
    CHECK(off == 64u && memcmp(out, exp_ct, 64u) == 0, "ctr ctx partial-block stream mismatch");

    /* set_iv resets counter + clears partial keystream without re-expanding key. */
    CHECK(feather_aes_ctr_ctx_set_iv(cctx, iv) == FEATHER_CRYPTO_OK, "ctr ctx set_iv");
    memcpy(dec, out, 64u);
    CHECK(feather_aes_ctr_ctx_crypt(cctx, dec, 19u, dec) == FEATHER_CRYPTO_OK, "ctr ctx dec 1");
    CHECK(feather_aes_ctr_ctx_crypt(cctx, dec + 19u, 45u, dec + 19u) == FEATHER_CRYPTO_OK, "ctr ctx dec 2");
    CHECK(memcmp(dec, pt, 64u) == 0, "ctr ctx set_iv + split decrypt mismatch");

    /* Unaligned CTR context buffer + large 500-byte prime-chunk stream test. */
    uint8_t unaligned_raw[FEATHER_AES_CTR_CTX_SIZE + 3u];
    void *uctx = unaligned_raw + 1u;
    uint8_t big_pt[500], big_ref[500], big_stream[500];
    uint64_t rng = 0x123456789ABCDEF0ULL;
    fill_prng(big_pt, sizeof(big_pt), &rng);
    memcpy(iv1, iv, 16u);
    CHECK(feather_aes_ctr_crypt(key128, 16u, iv1, big_pt, sizeof(big_pt), big_ref) == FEATHER_CRYPTO_OK, "ctr 500B ref");
    CHECK(feather_aes_ctr_ctx_init(uctx, key128, 16u, iv) == FEATHER_CRYPTO_OK, "uctx init");
    static const size_t big_chunks[] = { 1u, 2u, 15u, 17u, 131u, 127u, 65u, 64u, 78u };
    off = 0u;
    for (size_t i = 0u; i < sizeof(big_chunks) / sizeof(big_chunks[0]); i++) {
        CHECK(feather_aes_ctr_ctx_crypt(uctx, big_pt + off, big_chunks[i], big_stream + off) == FEATHER_CRYPTO_OK, "uctx chunk");
        off += big_chunks[i];
    }
    CHECK(off == sizeof(big_pt) && memcmp(big_stream, big_ref, sizeof(big_pt)) == 0, "ctr 500B stream mismatch");
    feather_aes_ctr_ctx_wipe(uctx);
    feather_aes_ctr_ctx_wipe(cctx);
    feather_buf_wipe_free_auto(cctx);

    /* Full 128-bit counter wraparound. */
    uint8_t wrap_iv[16];
    memset(wrap_iv, 0xFF, 16u);
    uint8_t blk[32];
    memset(blk, 0x11, sizeof(blk));
    CHECK(feather_aes_ctr_crypt(key128, 16u, wrap_iv, blk, 32u, blk) == FEATHER_CRYPTO_OK, "ctr wrap enc");
    uint8_t exp_wrap[16];
    memset(exp_wrap, 0x00, 16u);
    exp_wrap[15] = 0x01u;
    CHECK(memcmp(wrap_iv, exp_wrap, 16u) == 0, "ctr 128-bit wraparound IV");

    /* NIST SP 800-38A F.5.5 AES-256-CTR */
    uint8_t key256[32], exp_ct256[32];
    hex_decode("603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4", key256, 32u);
    hex_decode("601ec313775789a5b7a7f504bbf3d228f443e3ca4d62b59aca84e990cacaf5c5", exp_ct256, 32u);
    memcpy(iv1, iv, 16u);
    CHECK(feather_aes_ctr_crypt(key256, 32u, iv1, pt, 32u, out) == FEATHER_CRYPTO_OK, "ctr256");
    CHECK(memcmp(out, exp_ct256, 32u) == 0, "ctr256 NIST F.5.5 match");

    printf("[PASS] AES-CTR NIST KATs, pre-keyed ctx, partial-block streaming & wrap\n");
}

/* =========================================================================
 * 5. FIPS 180-4 SHA-256 & SHA-512 KATs + RFC 4231 HMAC-SHA256 & HMAC-SHA512
 * ========================================================================= */

static void test_sha_and_hmac_kats(void) {
    uint8_t d256[32], exp256[32], d512[64], exp512[64];

    /* SHA-256 FIPS 180-4 KATs */
    hex_decode("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", exp256, 32u);
    CHECK(feather_sha256(NULL, 0u, d256) == FEATHER_CRYPTO_OK, "sha256 empty");
    CHECK(memcmp(d256, exp256, 32u) == 0, "sha256 empty match");

    hex_decode("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", exp256, 32u);
    CHECK(feather_sha256((const uint8_t *)"abc", 3u, d256) == FEATHER_CRYPTO_OK, "sha256 abc");
    CHECK(memcmp(d256, exp256, 32u) == 0, "sha256 abc match");

    const char *s256_2 = "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq";
    hex_decode("248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1", exp256, 32u);
    CHECK(feather_sha256((const uint8_t *)s256_2, strlen(s256_2), d256) == FEATHER_CRYPTO_OK, "sha256 2-block");
    CHECK(memcmp(d256, exp256, 32u) == 0, "sha256 2-block match");

    /* SHA-512 FIPS 180-4 KATs */
    hex_decode("cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce"
               "47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e", exp512, 64u);
    CHECK(feather_sha512(NULL, 0u, d512) == FEATHER_CRYPTO_OK, "sha512 empty");
    CHECK(memcmp(d512, exp512, 64u) == 0, "sha512 empty match");

    hex_decode("ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a"
               "2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f", exp512, 64u);
    CHECK(feather_sha512((const uint8_t *)"abc", 3u, d512) == FEATHER_CRYPTO_OK, "sha512 abc");
    CHECK(memcmp(d512, exp512, 64u) == 0, "sha512 abc match");

    const char *s512_2 = "abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmno"
                         "ijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu";
    hex_decode("8e959b75dae313da8cf4f72814fc143f8f7779c6eb9f7fa17299aeadb6889018"
               "501d289e4900f7e4331b99dec4b5433ac7d329eeb6dd26545e96e55b874be909", exp512, 64u);
    CHECK(feather_sha512((const uint8_t *)s512_2, strlen(s512_2), d512) == FEATHER_CRYPTO_OK, "sha512 112B");
    CHECK(memcmp(d512, exp512, 64u) == 0, "sha512 112B match");

    /* RFC 4231 HMAC-SHA256 KATs + pre-keyed ctx */
    uint8_t key[160], data[160], mac256[32], mac512[64];
    memset(key, 0x0b, 20u);
    size_t dlen = hex_decode("4869205468657265", data, sizeof(data)); /* "Hi There" */
    hex_decode("b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7", exp256, 32u);
    CHECK(feather_hmac_sha256(key, 20u, NULL, 0u, data, dlen, mac256) == FEATHER_CRYPTO_OK, "hmac256 tc1");
    CHECK(memcmp(mac256, exp256, 32u) == 0, "hmac256 tc1 match");

    /* RFC 4231 HMAC-SHA512 TC1 */
    hex_decode("87aa7cdea5ef619d4ff0b4241a1d6cb02379f4e2ce4ec2787ad0b30545e17cde"
               "daa833b7d6b8a702038b274eaea3f4e4be9d914eeb61f1702e696c203a126854", exp512, 64u);
    CHECK(feather_hmac_sha512(key, 20u, NULL, 0u, data, dlen, mac512) == FEATHER_CRYPTO_OK, "hmac512 tc1");
    CHECK(memcmp(mac512, exp512, 64u) == 0, "hmac512 tc1 match");

    /* RFC 4231 TC2: key="Jefe", data="what do ya want for nothing?" */
    const uint8_t *k2 = (const uint8_t *)"Jefe";
    const uint8_t *d2 = (const uint8_t *)"what do ya want for nothing?";
    hex_decode("5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843", exp256, 32u);
    hex_decode("164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea250554"
               "9758bf75c05a994a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737", exp512, 64u);

    void *h256 = feather_buf_alloc_wipeable(feather_hmac_sha256_ctx_size());
    void *h512 = feather_buf_alloc_wipeable(feather_hmac_sha512_ctx_size());
    CHECK(h256 && h512, "hmac ctx alloc");
    CHECK(feather_hmac_sha256_ctx_init(h256, k2, 4u) == FEATHER_CRYPTO_OK, "h256 init");
    CHECK(feather_hmac_sha512_ctx_init(h512, k2, 4u) == FEATHER_CRYPTO_OK, "h512 init");

    for (size_t split = 0u; split <= 28u; split++) {
        CHECK(feather_hmac_sha256_ctx_compute(h256, d2, split, d2 + split, 28u - split, mac256) == FEATHER_CRYPTO_OK, "h256 split");
        CHECK(memcmp(mac256, exp256, 32u) == 0, "h256 split parity");
        CHECK(feather_hmac_sha512_ctx_compute(h512, d2, split, d2 + split, 28u - split, mac512) == FEATHER_CRYPTO_OK, "h512 split");
        CHECK(memcmp(mac512, exp512, 64u) == 0, "h512 split parity");
    }

    /* RFC 4231 TC6 & TC7: 131-byte key (> 64B and > 128B block sizes!) */
    memset(key, 0xaa, 131u);
    const char *d6 = "Test Using Larger Than Block-Size Key - Hash Key First";
    hex_decode("60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54", exp256, 32u);
    hex_decode("80b24263c7c1a3ebb71493c1dd7be8b49b46d1f41b4aeec1121b013783f8f352"
               "6b56d037e05f2598bd0fd2215d6a1e5295e64f73f63f0aec8b915a985d786598", exp512, 64u);
    CHECK(feather_hmac_sha256_ctx_init(h256, key, 131u) == FEATHER_CRYPTO_OK, "h256 tc6 init");
    CHECK(feather_hmac_sha256_ctx_compute(h256, NULL, 0u, (const uint8_t *)d6, strlen(d6), mac256) == FEATHER_CRYPTO_OK, "h256 tc6");
    CHECK(memcmp(mac256, exp256, 32u) == 0, "h256 tc6 match");

    CHECK(feather_hmac_sha512_ctx_init(h512, key, 131u) == FEATHER_CRYPTO_OK, "h512 tc6 init");
    CHECK(feather_hmac_sha512_ctx_compute(h512, NULL, 0u, (const uint8_t *)d6, strlen(d6), mac512) == FEATHER_CRYPTO_OK, "h512 tc6");
    CHECK(memcmp(mac512, exp512, 64u) == 0, "h512 tc6 match");

    const char *d7 = "This is a test using a larger than block-size key and a larger than block-size data. "
                     "The key needs to be hashed before being used by the HMAC algorithm.";
    hex_decode("9b09ffa71b942fcb27635fbcd5b0e944bfdc63644f0713938a7f51535c3a35e2", exp256, 32u);
    hex_decode("e37b6a775dc87dbaa4dfa9f96e5e3ffddebd71f8867289865df5a32d20cdc944"
               "b6022cac3c4982b10d5eeb55c3e4de15134676fb6de0446065c97440fa8c6a58", exp512, 64u);
    CHECK(feather_hmac_sha256_ctx_compute(h256, (const uint8_t *)d7, 13u,
                                          (const uint8_t *)(d7 + 13u), strlen(d7) - 13u, mac256) == FEATHER_CRYPTO_OK, "h256 tc7");
    CHECK(memcmp(mac256, exp256, 32u) == 0, "h256 tc7 match");
    CHECK(feather_hmac_sha512_ctx_compute(h512, (const uint8_t *)d7, 13u,
                                          (const uint8_t *)(d7 + 13u), strlen(d7) - 13u, mac512) == FEATHER_CRYPTO_OK, "h512 tc7");
    CHECK(memcmp(mac512, exp512, 64u) == 0, "h512 tc7 match");

    feather_hmac_sha256_ctx_wipe(h256);
    feather_hmac_sha512_ctx_wipe(h512);
    feather_buf_wipe_free_auto(h256);
    feather_buf_wipe_free_auto(h512);

    printf("[PASS] FIPS 180-4 SHA-256/512 & RFC 4231 HMAC-SHA256/512 KATs + pre-keyed ctx\n");
}

/* =========================================================================
 * 6. Fused AES-CTR + HMAC-SHA256/512-ETM KATs, In-Place & Tamper Isolation
 * ========================================================================= */

static void test_fused_etm(void) {
    uint8_t aes_key[32], iv[16], mac_key[64];
    uint64_t rng = 0xFEEDFACECAFEBABEULL;
    fill_prng(aes_key, sizeof(aes_key), &rng);
    fill_prng(iv, sizeof(iv), &rng);
    fill_prng(mac_key, sizeof(mac_key), &rng);

    void *ctr_enc = feather_buf_alloc_wipeable(feather_aes_ctr_ctx_size());
    void *ctr_dec = feather_buf_alloc_wipeable(feather_aes_ctr_ctx_size());
    void *ctr_ref = feather_buf_alloc_wipeable(feather_aes_ctr_ctx_size());
    void *h256    = feather_buf_alloc_wipeable(feather_hmac_sha256_ctx_size());
    void *h512    = feather_buf_alloc_wipeable(feather_hmac_sha512_ctx_size());
    CHECK(ctr_enc && ctr_dec && ctr_ref && h256 && h512, "etm ctx alloc");

    CHECK(feather_aes_ctr_ctx_init(ctr_enc, aes_key, 32u, iv) == FEATHER_CRYPTO_OK, "etm enc ctr init");
    CHECK(feather_aes_ctr_ctx_init(ctr_dec, aes_key, 32u, iv) == FEATHER_CRYPTO_OK, "etm dec ctr init");
    CHECK(feather_aes_ctr_ctx_init(ctr_ref, aes_key, 32u, iv) == FEATHER_CRYPTO_OK, "etm ref ctr init");
    CHECK(feather_hmac_sha256_ctx_init(h256, mac_key, 32u) == FEATHER_CRYPTO_OK, "etm h256 init");
    CHECK(feather_hmac_sha512_ctx_init(h512, mac_key, 64u) == FEATHER_CRYPTO_OK, "etm h512 init");

    static const size_t lens[] = { 16u, 32u, 64u, 128u, 144u, 4096u, 32768u };
    uint8_t *pt      = (uint8_t *)feather_buf_alloc(32768u);
    uint8_t *ct      = (uint8_t *)feather_buf_alloc(32768u);
    uint8_t *ct_ref  = (uint8_t *)feather_buf_alloc(32768u);
    uint8_t *dec     = (uint8_t *)feather_buf_alloc(32768u);
    CHECK(pt && ct && ct_ref && dec, "etm bufs");

    for (size_t i = 0u; i < sizeof(lens) / sizeof(lens[0]); i++) {
        size_t n = lens[i];
        uint32_t seq = (uint32_t)(100u + i);
        uint8_t pkt_len4[4] = {
            (uint8_t)(n >> 24u), (uint8_t)(n >> 16u), (uint8_t)(n >> 8u), (uint8_t)n
        };
        uint8_t hdr8[8] = {
            (uint8_t)(seq >> 24u), (uint8_t)(seq >> 16u), (uint8_t)(seq >> 8u), (uint8_t)seq,
            pkt_len4[0], pkt_len4[1], pkt_len4[2], pkt_len4[3]
        };
        uint8_t mac256[32], ref_mac256[32], mac512[64], ref_mac512[64];
        fill_prng(pt, n, &rng);

        /* Fused HMAC-SHA256-ETM encrypt (in-place) vs separate reference. */
        memcpy(ct, pt, n);
        CHECK(feather_aes_ctr_hmac_etm_encrypt(ctr_enc, h256, seq, pkt_len4, ct, n, ct, mac256) == FEATHER_CRYPTO_OK,
              "etm256 enc");
        CHECK(feather_aes_ctr_ctx_crypt(ctr_ref, pt, n, ct_ref) == FEATHER_CRYPTO_OK, "etm256 ref ctr");
        CHECK(feather_hmac_sha256(mac_key, 32u, hdr8, 8u, ct_ref, n, ref_mac256) == FEATHER_CRYPTO_OK, "etm256 ref mac");
        CHECK(memcmp(ct, ct_ref, n) == 0, "etm256 ct parity");
        CHECK(memcmp(mac256, ref_mac256, 32u) == 0, "etm256 mac parity");

        /* Tamper MAC, seq, pkt_len4, ct -> must fail without touching dec OR advancing ctr_dec! */
        uint8_t bad_mac[32];
        memcpy(bad_mac, mac256, 32u);
        bad_mac[0] ^= 0x80u;
        memset(dec, 0xA5, n);
        CHECK(feather_aes_ctr_hmac_etm_decrypt(ctr_dec, h256, seq, pkt_len4, ct, n, bad_mac, dec) == FEATHER_CRYPTO_ERR_AUTH_FAILED,
              "etm256 bad mac");
        for (size_t b = 0u; b < n; b++) CHECK(dec[b] == 0xA5u, "etm256 no leak on bad mac");

        CHECK(feather_aes_ctr_hmac_etm_decrypt(ctr_dec, h256, seq + 1u, pkt_len4, ct, n, mac256, dec) == FEATHER_CRYPTO_ERR_AUTH_FAILED,
              "etm256 bad seq");
        uint8_t bad_len4[4] = { pkt_len4[0], pkt_len4[1], pkt_len4[2], (uint8_t)(pkt_len4[3] ^ 1u) };
        CHECK(feather_aes_ctr_hmac_etm_decrypt(ctr_dec, h256, seq, bad_len4, ct, n, mac256, dec) == FEATHER_CRYPTO_ERR_AUTH_FAILED,
              "etm256 bad len4");

        /* Now valid decrypt MUST still succeed (proving failed decrypts did NOT advance CTR counter!). */
        CHECK(feather_aes_ctr_hmac_etm_decrypt(ctr_dec, h256, seq, pkt_len4, ct, n, mac256, dec) == FEATHER_CRYPTO_OK,
              "etm256 dec after failed attempts");
        CHECK(memcmp(dec, pt, n) == 0, "etm256 dec pt match");

        /* Fused HMAC-SHA512-ETM roundtrip & tamper. */
        memcpy(ct, pt, n);
        CHECK(feather_aes_ctr_hmac512_etm_encrypt(ctr_enc, h512, seq, pkt_len4, ct, n, ct, mac512) == FEATHER_CRYPTO_OK,
              "etm512 enc");
        CHECK(feather_aes_ctr_ctx_crypt(ctr_ref, pt, n, ct_ref) == FEATHER_CRYPTO_OK, "etm512 ref ctr");
        CHECK(feather_hmac_sha512(mac_key, 64u, hdr8, 8u, ct_ref, n, ref_mac512) == FEATHER_CRYPTO_OK, "etm512 ref mac");
        CHECK(memcmp(ct, ct_ref, n) == 0 && memcmp(mac512, ref_mac512, 64u) == 0, "etm512 parity");

        uint8_t bad_mac512[64];
        memcpy(bad_mac512, mac512, 64u);
        bad_mac512[63] ^= 1u;
        memset(dec, 0x5A, n);
        CHECK(feather_aes_ctr_hmac512_etm_decrypt(ctr_dec, h512, seq, pkt_len4, ct, n, bad_mac512, dec) == FEATHER_CRYPTO_ERR_AUTH_FAILED,
              "etm512 tamper");
        for (size_t b = 0u; b < n; b++) CHECK(dec[b] == 0x5Au, "etm512 no leak");
        CHECK(feather_aes_ctr_hmac512_etm_decrypt(ctr_dec, h512, seq, pkt_len4, ct, n, mac512, dec) == FEATHER_CRYPTO_OK,
              "etm512 dec");
        CHECK(memcmp(dec, pt, n) == 0, "etm512 dec pt match");
    }

    feather_buf_wipe_free_auto(ctr_enc);
    feather_buf_wipe_free_auto(ctr_dec);
    feather_buf_wipe_free_auto(ctr_ref);
    feather_buf_wipe_free_auto(h256);
    feather_buf_wipe_free_auto(h512);
    feather_buf_free(pt);
    feather_buf_free(ct);
    feather_buf_free(ct_ref);
    feather_buf_free(dec);
    printf("[PASS] Fused AES-CTR + HMAC-SHA256/512-ETM parity, in-place & tamper tests\n");
}

/* =========================================================================
 * 7. RFC 7748 X25519 KATs, 1,000-Iteration Test & Low-Order Point Rejection
 * ========================================================================= */

static void test_x25519_rfc7748(void) {
    uint8_t scalar[32], point[32], exp[32], out[32];

    /* RFC 7748 Section 5.2 Test Vector 1 */
    hex_decode("a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4", scalar, 32u);
    hex_decode("e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c", point, 32u);
    hex_decode("c3da55379de9c6908e94ea4df28d084f32eccf03491c71f754b4075577a28552", exp, 32u);
    CHECK(feather_x25519_shared_secret(out, scalar, point) == FEATHER_CRYPTO_OK, "x25519 v1");
    CHECK(memcmp(out, exp, 32u) == 0, "x25519 v1 match");
#ifdef FEATHER_CRYPTO_TEST_HOOKS
    feather_crypto_test_x25519_32(out, scalar, point);
    CHECK(memcmp(out, exp, 32u) == 0, "x25519_32 v1 match");
#endif

    /* RFC 7748 Section 5.2 Test Vector 2 */
    hex_decode("4b66e9d4d1b4673c5ad22691957d6af5c11b6421e0ea01d42ca4169e7918ba0d", scalar, 32u);
    hex_decode("e5210f12786811d3f4b7959d0538ae2c31dbe7106fc03c3efc4cd549c715a493", point, 32u);
    hex_decode("95cbde9476e8907d7aade45cb4b873f88b595a68799fa152e6f8f7647aac7957", exp, 32u);
    CHECK(feather_x25519_shared_secret(out, scalar, point) == FEATHER_CRYPTO_OK, "x25519 v2");
    CHECK(memcmp(out, exp, 32u) == 0, "x25519 v2 match");
#ifdef FEATHER_CRYPTO_TEST_HOOKS
    feather_crypto_test_x25519_32(out, scalar, point);
    CHECK(memcmp(out, exp, 32u) == 0, "x25519_32 v2 match");
#endif

    /* RFC 7748 Section 6.1 Diffie-Hellman (Alice <-> Bob) */
    uint8_t a_priv[32], a_pub[32], a_pub_exp[32];
    uint8_t b_priv[32], b_pub[32], b_pub_exp[32];
    uint8_t sh_a[32], sh_b[32], sh_exp[32];
    hex_decode("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a", a_priv, 32u);
    hex_decode("8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a", a_pub_exp, 32u);
    hex_decode("5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb", b_priv, 32u);
    hex_decode("de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f", b_pub_exp, 32u);
    hex_decode("4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742", sh_exp, 32u);

    CHECK(feather_x25519_public_key(a_pub, a_priv) == FEATHER_CRYPTO_OK, "x25519 alice pub");
    CHECK(memcmp(a_pub, a_pub_exp, 32u) == 0, "x25519 alice pub match");
    CHECK(feather_x25519_public_key(b_pub, b_priv) == FEATHER_CRYPTO_OK, "x25519 bob pub");
    CHECK(memcmp(b_pub, b_pub_exp, 32u) == 0, "x25519 bob pub match");
    CHECK(feather_x25519_shared_secret(sh_a, a_priv, b_pub) == FEATHER_CRYPTO_OK, "x25519 alice shared");
    CHECK(feather_x25519_shared_secret(sh_b, b_priv, a_pub) == FEATHER_CRYPTO_OK, "x25519 bob shared");
    CHECK(memcmp(sh_a, sh_exp, 32u) == 0 && memcmp(sh_b, sh_exp, 32u) == 0, "x25519 DH shared match");

    /* RFC 7748 Section 5.2 1,000-iteration test starting at k = u = 9 */
    uint8_t k[32], u[32], next_k[32];
    uint8_t exp_iter1[32], exp_iter1000[32];
    hex_decode("422c8e7a6227d7bca1350b3e2bb7279f7897b87bb6854b783c60e80311ae3079", exp_iter1, 32u);
    hex_decode("684cf59ba83309552800ef566f2f4d3c1c3887c49360e3875f2eb94d99532c51", exp_iter1000, 32u);

    memset(k, 0, 32u); k[0] = 9u;
    memset(u, 0, 32u); u[0] = 9u;
    for (int iter = 1; iter <= 1000; iter++) {
        CHECK(feather_x25519_shared_secret(next_k, k, u) == FEATHER_CRYPTO_OK, "x25519 iter");
        memcpy(u, k, 32u);
        memcpy(k, next_k, 32u);
        if (iter == 1) {
            CHECK(memcmp(k, exp_iter1, 32u) == 0, "x25519 iter 1 match");
        }
    }
    CHECK(memcmp(k, exp_iter1000, 32u) == 0, "x25519 iter 1000 match");

#ifdef FEATHER_CRYPTO_TEST_HOOKS
    /* Also verify 32-bit portable X25519 matches 1,000-iteration RFC 7748 vector! */
    memset(k, 0, 32u); k[0] = 9u;
    memset(u, 0, 32u); u[0] = 9u;
    for (int iter = 1; iter <= 1000; iter++) {
        feather_crypto_test_x25519_32(next_k, k, u);
        memcpy(u, k, 32u);
        memcpy(k, next_k, 32u);
    }
    CHECK(memcmp(k, exp_iter1000, 32u) == 0, "x25519_32 iter 1000 match");
#endif

    /* Low-order point rejection (all canonical & non-canonical small-order points). */
    static const char *kLowOrderPoints[] = {
        "0000000000000000000000000000000000000000000000000000000000000000", /* 0 */
        "0100000000000000000000000000000000000000000000000000000000000000", /* 1 */
        "e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800", /* order 8 */
        "5f9c95bca3508c24b1d0b1559c83ef5b04445cc4581c8e86d8224eddd09f1157", /* order 8 */
        "ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f", /* p - 1 (order 2) */
        "edffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f", /* p (0 mod p) */
        "eeffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f", /* p + 1 (1 mod p) */
        "0000000000000000000000000000000000000000000000000000000000000080", /* 0 with bit 255 set */
    };
    uint8_t zeros[32];
    memset(zeros, 0, sizeof(zeros));
    for (size_t i = 0u; i < sizeof(kLowOrderPoints) / sizeof(kLowOrderPoints[0]); i++) {
        hex_decode(kLowOrderPoints[i], point, 32u);
        memset(out, 0xCC, sizeof(out));
        CHECK(feather_x25519_shared_secret(out, a_priv, point) == FEATHER_CRYPTO_ERR_LOW_ORDER,
              "low-order peer point must be rejected");
        CHECK(memcmp(out, zeros, 32u) == 0, "rejected shared secret must be zeroed");
    }

    printf("[PASS] RFC 7748 X25519 KATs, 1,000-iter (64b + 32b) & 8 low-order point rejections\n");
}

/* =========================================================================
 * 8. HW vs SW Bit-Exact Parity Across 100 Randomized Lengths (0..65536)
 * ========================================================================= */

#ifdef FEATHER_CRYPTO_TEST_HOOKS
static void test_hw_vs_sw_parity(void) {
    uint64_t rng = 0x20261207DEADBEEFULL;
    const size_t max_len = 65536u;
    uint8_t *pt     = (uint8_t *)feather_buf_alloc(max_len + 64u);
    uint8_t *ct_hw  = (uint8_t *)feather_buf_alloc(max_len + 64u);
    uint8_t *ct_sw  = (uint8_t *)feather_buf_alloc(max_len + 64u);
    uint8_t *ct_alt = (uint8_t *)feather_buf_alloc(max_len + 64u);
    uint8_t *dec_hw = (uint8_t *)feather_buf_alloc(max_len + 64u);
    uint8_t *dec_sw = (uint8_t *)feather_buf_alloc(max_len + 64u);
    void *ctx = feather_buf_alloc_wipeable(feather_aes_gcm_ctx_size());
    void *ctx_v2 = feather_buf_alloc_wipeable(feather_aes_gcm_ctx_size_v2());
    CHECK(pt && ct_hw && ct_sw && ct_alt && dec_hw && dec_sw && ctx && ctx_v2, "parity buffers alloc");

    static const size_t edge_lens[] = {
        0u, 1u, 3u, 4u, 7u, 15u, 16u, 17u, 31u, 32u, 47u, 48u, 63u, 64u, 65u,
        127u, 128u, 129u, 143u, 144u, 191u, 192u, 255u, 256u, 257u, 260u,
        511u, 512u, 513u, 768u, 1024u, 4095u, 4096u, 16384u, 32768u, 32773u, 65535u, 65536u
    };
    const size_t n_edges = sizeof(edge_lens) / sizeof(edge_lens[0]);

    for (size_t i = 0u; i < 100u; i++) {
        size_t len = (i < n_edges) ? edge_lens[i] : (size_t)(xorshift64(&rng) % (max_len + 1u));
        size_t key_lens[3] = { 16u, 24u, 32u };
        size_t klen = key_lens[i % 3u];
        size_t iv_len = (i % 7u == 0u) ? (1u + (size_t)(xorshift64(&rng) % 48u)) : 12u;
        size_t aad_len = (i % 4u == 0u) ? 4u : (size_t)(xorshift64(&rng) % 160u);

        uint8_t key[64], iv[64], aad[160], tag_hw[16], tag_sw[16];
        fill_prng(key, 64u, &rng);
        fill_prng(iv, iv_len, &rng);
        fill_prng(aad, aad_len, &rng);
        fill_prng(pt, len, &rng);

        /* Legacy 320B v1 AES-GCM HW vs SW */
        feather_crypto_test_set_caps_mask(0x7FFFFFFFu);
        CHECK(feather_aes_gcm_key_init(ctx, key, klen) == FEATHER_CRYPTO_OK, "parity gcm v1 init");
        CHECK(feather_aes_gcm_encrypt_ctx(ctx, iv, iv_len, aad, aad_len, pt, len, ct_hw, tag_hw) == FEATHER_CRYPTO_OK,
              "parity gcm v1 hw enc");
        feather_crypto_test_set_caps_mask(0u);
        CHECK(feather_aes_gcm_encrypt_ctx(ctx, iv, iv_len, aad, aad_len, pt, len, ct_sw, tag_sw) == FEATHER_CRYPTO_OK,
              "parity gcm v1 sw enc");

        CHECK(memcmp(tag_hw, tag_sw, 16u) == 0, "GCM v1 HW vs SW tag mismatch");
        if (len > 0u) {
            CHECK(memcmp(ct_hw, ct_sw, len) == 0, "GCM v1 HW vs SW ct mismatch");
        }

        feather_crypto_test_set_caps_mask(0x7FFFFFFFu);
        CHECK(feather_aes_gcm_decrypt_ctx(ctx, iv, iv_len, aad, aad_len, ct_sw, len, tag_sw, dec_hw) == FEATHER_CRYPTO_OK,
              "parity gcm v1 hw dec");
        feather_crypto_test_set_caps_mask(0u);
        CHECK(feather_aes_gcm_decrypt_ctx(ctx, iv, iv_len, aad, aad_len, ct_hw, len, tag_hw, dec_sw) == FEATHER_CRYPTO_OK,
              "parity gcm v1 sw dec");
        if (len > 0u) {
            CHECK(memcmp(dec_hw, pt, len) == 0 && memcmp(dec_sw, pt, len) == 0, "GCM v1 HW/SW dec mismatch");
        }

        /* 8-way 640B v2 AES-GCM HW vs SW */
        feather_crypto_test_set_caps_mask(0x7FFFFFFFu);
        CHECK(feather_aes_gcm_key_init_v2(ctx_v2, key, klen) == FEATHER_CRYPTO_OK, "parity gcm v2 init");
        CHECK(feather_aes_gcm_encrypt_ctx_v2(ctx_v2, iv, iv_len, aad, aad_len, pt, len, ct_hw, tag_hw) == FEATHER_CRYPTO_OK,
              "parity gcm v2 hw enc");
        CHECK(memcmp(tag_hw, tag_sw, 16u) == 0, "GCM v2 HW vs v1 SW tag mismatch");
        if (len > 0u) {
            CHECK(memcmp(ct_hw, ct_sw, len) == 0, "GCM v2 HW vs v1 SW ct mismatch");
        }
        feather_crypto_test_set_caps_mask(0u);
        CHECK(feather_aes_gcm_encrypt_ctx_v2(ctx_v2, iv, iv_len, aad, aad_len, pt, len, ct_alt, tag_sw) == FEATHER_CRYPTO_OK,
              "parity gcm v2 sw enc");
        CHECK(memcmp(tag_hw, tag_sw, 16u) == 0, "GCM v2 HW vs SW tag mismatch");
        if (len > 0u) {
            CHECK(memcmp(ct_hw, ct_alt, len) == 0, "GCM v2 HW vs SW ct mismatch");
        }

        feather_crypto_test_set_caps_mask(0x7FFFFFFFu);
        CHECK(feather_aes_gcm_decrypt_ctx_v2(ctx_v2, iv, iv_len, aad, aad_len, ct_alt, len, tag_sw, dec_hw) == FEATHER_CRYPTO_OK,
              "parity gcm v2 hw dec");
        feather_crypto_test_set_caps_mask(0u);
        CHECK(feather_aes_gcm_decrypt_ctx_v2(ctx_v2, iv, iv_len, aad, aad_len, ct_hw, len, tag_hw, dec_sw) == FEATHER_CRYPTO_OK,
              "parity gcm v2 sw dec");
        if (len > 0u) {
            CHECK(memcmp(dec_hw, pt, len) == 0 && memcmp(dec_sw, pt, len) == 0, "GCM v2 HW/SW dec mismatch");
        }

        /* 8-way AES-CTR HW vs SW */
        uint8_t iv_hw[16], iv_sw[16];
        fill_prng(iv_hw, 16u, &rng);
        memcpy(iv_sw, iv_hw, 16u);
        feather_crypto_test_set_caps_mask(0x7FFFFFFFu);
        CHECK(feather_aes_ctr_crypt(key, klen, iv_hw, pt, len, ct_hw) == FEATHER_CRYPTO_OK, "ctr hw");
        feather_crypto_test_set_caps_mask(0u);
        CHECK(feather_aes_ctr_crypt(key, klen, iv_sw, pt, len, ct_sw) == FEATHER_CRYPTO_OK, "ctr sw");
        CHECK(memcmp(iv_hw, iv_sw, 16u) == 0, "CTR HW vs SW iv mismatch");
        if (len > 0u) {
            CHECK(memcmp(ct_hw, ct_sw, len) == 0, "CTR HW vs SW ct mismatch");
        }

        /* ChaCha20-Poly1305 HW (AVX2/SSSE3/SSE2/NEON) vs SW */
        size_t cp_len = (len < 4u) ? (len + 4u) : len;
        uint64_t seq = xorshift64(&rng);
        feather_crypto_test_set_caps_mask(0x7FFFFFFFu);
        CHECK(feather_chacha20_poly1305_encrypt(key, seq, pt, cp_len, ct_hw) == FEATHER_CRYPTO_OK, "chacha hw enc");
        feather_crypto_test_set_caps_mask(0u);
        CHECK(feather_chacha20_poly1305_encrypt(key, seq, pt, cp_len, ct_sw) == FEATHER_CRYPTO_OK, "chacha sw enc");
        CHECK(memcmp(ct_hw, ct_sw, cp_len + 16u) == 0, "ChaCha HW vs SW mismatch");

        /* Also exercise SSSE3-only and SSE2-only masks on x86_64 (no-op SW on ARM64). */
        feather_crypto_test_set_caps_mask(FEATHER_CAP_X86_SSSE3 | FEATHER_CAP_X86_SSE2);
        CHECK(feather_chacha20_poly1305_encrypt(key, seq, pt, cp_len, ct_alt) == FEATHER_CRYPTO_OK, "chacha ssse3 enc");
        CHECK(memcmp(ct_alt, ct_sw, cp_len + 16u) == 0, "ChaCha SSSE3 vs SW mismatch");
        feather_crypto_test_set_caps_mask(FEATHER_CAP_X86_SSE2);
        CHECK(feather_chacha20_poly1305_encrypt(key, seq, pt, cp_len, ct_alt) == FEATHER_CRYPTO_OK, "chacha sse2 enc");
        CHECK(memcmp(ct_alt, ct_sw, cp_len + 16u) == 0, "ChaCha SSE2 vs SW mismatch");

        /* Cross-check Poly1305 32-bit fallback directly against default (64-bit) output! */
        uint8_t ptag32[16], ptag_def[16];
        feather_crypto_test_poly1305_32(key, pt, len, ptag32);
        feather_crypto_test_poly1305_default(key, pt, len, ptag_def);
        CHECK(memcmp(ptag32, ptag_def, 16u) == 0, "Poly1305 32-bit vs 64-bit tag mismatch");

        feather_crypto_test_set_caps_mask(0x7FFFFFFFu);
        CHECK(feather_chacha20_poly1305_decrypt(key, seq, ct_sw, cp_len, dec_hw) == FEATHER_CRYPTO_OK, "chacha hw dec");
        CHECK(memcmp(dec_hw, pt, cp_len) == 0, "chacha hw dec pt");

        /* SHA-256 & HMAC-SHA256 HW (ARMv8 SHA2 / x86 SHA-NI) vs SW */
        uint8_t sha_hw[32], sha_sw[32];
        feather_crypto_test_set_caps_mask(0x7FFFFFFFu);
        CHECK(feather_sha256(pt, len, sha_hw) == FEATHER_CRYPTO_OK, "sha256 hw");
        feather_crypto_test_set_caps_mask(0u);
        CHECK(feather_sha256(pt, len, sha_sw) == FEATHER_CRYPTO_OK, "sha256 sw");
        CHECK(memcmp(sha_hw, sha_sw, 32u) == 0, "SHA-256 HW vs SW mismatch");

        uint8_t mac_hw[32], mac_sw[32];
        size_t hmac_klen = 1u + (size_t)(xorshift64(&rng) % 64u);
        feather_crypto_test_set_caps_mask(0x7FFFFFFFu);
        CHECK(feather_hmac_sha256(key, hmac_klen, aad, aad_len, pt, len, mac_hw) == FEATHER_CRYPTO_OK, "hmac hw");
        feather_crypto_test_set_caps_mask(0u);
        CHECK(feather_hmac_sha256(key, hmac_klen, aad, aad_len, pt, len, mac_sw) == FEATHER_CRYPTO_OK, "hmac sw");
        CHECK(memcmp(mac_hw, mac_sw, 32u) == 0, "HMAC HW vs SW mismatch");
    }

    /* Verify Poly1305 32-bit fallback matches RFC 8439 Section 2.5.2 KAT vector. */
    uint8_t pkey[32], pexp[16], ptag[16];
    hex_decode("85d6be7857556d337f4452fe42d506a80103808afb0db2fd4abff6af4149f51b", pkey, 32u);
    const char *pmsg = "Cryptographic Forum Research Group";
    hex_decode("a8061dc1305136c6c22b8baf0c0127a9", pexp, 16u);
    feather_crypto_test_poly1305_32(pkey, (const uint8_t *)pmsg, strlen(pmsg), ptag);
    CHECK(memcmp(ptag, pexp, 16u) == 0, "Poly1305 32-bit RFC 8439 KAT mismatch");

    feather_crypto_test_set_caps_mask(0x7FFFFFFFu);
    feather_buf_wipe_free_auto(ctx);
    feather_buf_wipe_free_auto(ctx_v2);
    feather_buf_free(pt);
    feather_buf_free(ct_hw);
    feather_buf_free(ct_sw);
    feather_buf_free(ct_alt);
    feather_buf_free(dec_hw);
    feather_buf_free(dec_sw);
    printf("[PASS] HW vs SW bit-exact parity across 100 lengths (8-way GCM/CTR, ChaCha, Poly32, SHA-256, HMAC)\n");
}
#endif

/* =========================================================================
 * 9. Throughput Benchmark (32 KiB SSH Packet Profile + X25519 KEX)
 * ========================================================================= */

static void run_benchmarks(void) {
    const size_t pkt_size = 32768u;
    const size_t iters = 1024u; /* 32 MiB per benchmark */
    const double total_mb = ((double)pkt_size * (double)iters) / (1024.0 * 1024.0);

    uint8_t key[64], nonce[12], iv[16], aad[4], tag[16], mac256[32], mac512[64];
    for (int i = 0; i < 64; i++) key[i] = (uint8_t)(i * 7 + 3);
    for (int i = 0; i < 12; i++) nonce[i] = (uint8_t)(i + 1);
    for (int i = 0; i < 16; i++) iv[i] = (uint8_t)(i + 1);
    aad[0] = 0; aad[1] = 0; aad[2] = 0x80; aad[3] = 0;

    uint8_t *pt  = (uint8_t *)feather_buf_alloc(pkt_size + 32u);
    uint8_t *ct  = (uint8_t *)feather_buf_alloc(pkt_size + 32u);
    uint8_t *dec = (uint8_t *)feather_buf_alloc(pkt_size + 32u);
    void *ctx128  = feather_buf_alloc_wipeable(feather_aes_gcm_ctx_size_v2());
    void *ctx256  = feather_buf_alloc_wipeable(feather_aes_gcm_ctx_size_v2());
    void *ctr_ctx = feather_buf_alloc_wipeable(feather_aes_ctr_ctx_size());
    void *h256    = feather_buf_alloc_wipeable(feather_hmac_sha256_ctx_size());
    void *h512    = feather_buf_alloc_wipeable(feather_hmac_sha512_ctx_size());
    memset(pt, 0x42, pkt_size);
    feather_aes_gcm_key_init_v2(ctx128, key, 16u);
    feather_aes_gcm_key_init_v2(ctx256, key, 32u);
    feather_aes_ctr_ctx_init(ctr_ctx, key, 16u, iv);
    feather_hmac_sha256_ctx_init(h256, key, 32u);
    feather_hmac_sha512_ctx_init(h512, key, 64u);

    uint32_t caps = feather_crypto_caps();
    /* Brief warm-up to eliminate cold-start jitter on the first benchmark. */
    for (size_t w = 0u; w < 64u; w++) {
        nonce[11] = (uint8_t)w;
        feather_aes_gcm_encrypt_ctx_v2(ctx128, nonce, 12u, aad, 4u, pt, pkt_size, ct, tag);
    }
    printf("\n=== Throughput Benchmark (32 KiB packets x %zu = %.0f MiB, caps=0x%08x) ===\n",
           iters, total_mb, caps);

    double t0 = now_sec();
    for (size_t i = 0u; i < iters; i++) {
        nonce[11] = (uint8_t)i;
        feather_aes_gcm_encrypt_ctx_v2(ctx128, nonce, 12u, aad, 4u, pt, pkt_size, ct, tag);
    }
    double dt = now_sec() - t0;
    printf("  AES-128-GCM encrypt        : %8.1f MB/s (%.2f ms)\n", total_mb / dt, dt * 1e3);

    feather_aes_gcm_encrypt_ctx_v2(ctx128, nonce, 12u, aad, 4u, pt, pkt_size, ct, tag);
    t0 = now_sec();
    for (size_t i = 0u; i < iters; i++) {
        feather_aes_gcm_decrypt_ctx_v2(ctx128, nonce, 12u, aad, 4u, ct, pkt_size, tag, dec);
    }
    dt = now_sec() - t0;
    printf("  AES-128-GCM decrypt        : %8.1f MB/s (%.2f ms)\n", total_mb / dt, dt * 1e3);

    t0 = now_sec();
    for (size_t i = 0u; i < iters; i++) {
        nonce[11] = (uint8_t)i;
        feather_aes_gcm_encrypt_ctx_v2(ctx256, nonce, 12u, aad, 4u, pt, pkt_size, ct, tag);
    }
    dt = now_sec() - t0;
    printf("  AES-256-GCM encrypt        : %8.1f MB/s (%.2f ms)\n", total_mb / dt, dt * 1e3);

    feather_aes_gcm_encrypt_ctx_v2(ctx256, nonce, 12u, aad, 4u, pt, pkt_size, ct, tag);
    t0 = now_sec();
    for (size_t i = 0u; i < iters; i++) {
        feather_aes_gcm_decrypt_ctx_v2(ctx256, nonce, 12u, aad, 4u, ct, pkt_size, tag, dec);
    }
    dt = now_sec() - t0;
    printf("  AES-256-GCM decrypt        : %8.1f MB/s (%.2f ms)\n", total_mb / dt, dt * 1e3);

    t0 = now_sec();
    for (size_t i = 0u; i < iters; i++) {
        feather_chacha20_poly1305_encrypt(key, (uint64_t)i, pt, pkt_size, ct);
    }
    dt = now_sec() - t0;
    printf("  ChaCha20-Poly1305 encrypt  : %8.1f MB/s (%.2f ms)\n", total_mb / dt, dt * 1e3);

    feather_chacha20_poly1305_encrypt(key, 7ULL, pt, pkt_size, ct);
    t0 = now_sec();
    for (size_t i = 0u; i < iters; i++) {
        feather_chacha20_poly1305_decrypt(key, 7ULL, ct, pkt_size, dec);
    }
    dt = now_sec() - t0;
    printf("  ChaCha20-Poly1305 decrypt  : %8.1f MB/s (%.2f ms)\n", total_mb / dt, dt * 1e3);

    t0 = now_sec();
    for (size_t i = 0u; i < iters; i++) {
        feather_aes_ctr_ctx_crypt(ctr_ctx, pt, pkt_size, ct);
    }
    dt = now_sec() - t0;
    printf("  AES-128-CTR (pre-keyed)    : %8.1f MB/s (%.2f ms)\n", total_mb / dt, dt * 1e3);

    t0 = now_sec();
    for (size_t i = 0u; i < iters; i++) {
        feather_sha256(pt, pkt_size, mac256);
    }
    dt = now_sec() - t0;
    printf("  SHA-256                    : %8.1f MB/s (%.2f ms)\n", total_mb / dt, dt * 1e3);

    t0 = now_sec();
    for (size_t i = 0u; i < iters; i++) {
        feather_sha512(pt, pkt_size, mac512);
    }
    dt = now_sec() - t0;
    printf("  SHA-512                    : %8.1f MB/s (%.2f ms)\n", total_mb / dt, dt * 1e3);

    t0 = now_sec();
    for (size_t i = 0u; i < iters; i++) {
        feather_hmac_sha256_ctx_compute(h256, aad, 4u, pt, pkt_size, mac256);
    }
    dt = now_sec() - t0;
    printf("  HMAC-SHA256 (pre-keyed)    : %8.1f MB/s (%.2f ms)\n", total_mb / dt, dt * 1e3);

    t0 = now_sec();
    for (size_t i = 0u; i < iters; i++) {
        feather_hmac_sha512_ctx_compute(h512, aad, 4u, pt, pkt_size, mac512);
    }
    dt = now_sec() - t0;
    printf("  HMAC-SHA512 (pre-keyed)    : %8.1f MB/s (%.2f ms)\n", total_mb / dt, dt * 1e3);

    t0 = now_sec();
    for (size_t i = 0u; i < iters; i++) {
        feather_aes_ctr_hmac_etm_encrypt(ctr_ctx, h256, (uint32_t)i, aad, pt, pkt_size, ct, mac256);
    }
    dt = now_sec() - t0;
    printf("  Fused CTR+HMAC256-ETM enc  : %8.1f MB/s (%.2f ms)\n", total_mb / dt, dt * 1e3);

    feather_aes_ctr_ctx_set_iv(ctr_ctx, iv);
    feather_aes_ctr_hmac_etm_encrypt(ctr_ctx, h256, 7u, aad, pt, pkt_size, ct, mac256);
    t0 = now_sec();
    for (size_t i = 0u; i < iters; i++) {
        feather_aes_ctr_ctx_set_iv(ctr_ctx, iv);
        feather_aes_ctr_hmac_etm_decrypt(ctr_ctx, h256, 7u, aad, ct, pkt_size, mac256, dec);
    }
    dt = now_sec() - t0;
    printf("  Fused CTR+HMAC256-ETM dec  : %8.1f MB/s (%.2f ms)\n", total_mb / dt, dt * 1e3);

    /* X25519 benchmark */
    const size_t x_iters = 2000u;
    uint8_t x_pub[32], x_sh[32];
    feather_x25519_public_key(x_pub, key + 32u);
    t0 = now_sec();
    for (size_t i = 0u; i < x_iters; i++) {
        key[0] = (uint8_t)i;
        feather_x25519_shared_secret(x_sh, key, x_pub);
    }
    dt = now_sec() - t0;
    printf("  X25519 shared secret       : %8.0f ops/s (%.1f us/op)\n",
           (double)x_iters / dt, (dt * 1e6) / (double)x_iters);

    feather_buf_wipe_free_auto(ctx128);
    feather_buf_wipe_free_auto(ctx256);
    feather_buf_wipe_free_auto(ctr_ctx);
    feather_buf_wipe_free_auto(h256);
    feather_buf_wipe_free_auto(h512);
    feather_buf_free(pt);
    feather_buf_free(ct);
    feather_buf_free(dec);
}

int main(int argc, char **argv) {
    int do_bench = 0;
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--bench") == 0) {
            do_bench = 1;
        }
    }

    printf("feather_crypto_caps() = 0x%08x\n", feather_crypto_caps());
    test_buf_and_caps();
    test_aes_gcm_kats_mode("HW/default");
#ifdef FEATHER_CRYPTO_TEST_HOOKS
    feather_crypto_test_set_caps_mask(0u);
    test_aes_gcm_kats_mode("SW-forced");
    feather_crypto_test_set_caps_mask(0x7FFFFFFFu);
#endif
    test_chacha20_poly1305_kat();
    test_aes_ctr_kat();
    test_sha_and_hmac_kats();
    test_fused_etm();
    test_x25519_rfc7748();
#ifdef FEATHER_CRYPTO_TEST_HOOKS
    test_hw_vs_sw_parity();
#endif

    if (g_failures != 0) {
        fprintf(stderr, "FAILED with %d errors\n", g_failures);
        return 1;
    }

    if (do_bench) {
        run_benchmarks();
    }

    printf("\nALL FEATHER CRYPTO TESTS PASSED!\n");
    return 0;
}
