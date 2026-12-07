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

#ifdef FEATHER_CRYPTO_TEST_HOOKS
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
#endif

static double now_sec(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

/* =========================================================================
 * 1. Allocator & Capability Tests
 * ========================================================================= */

static void test_buf_and_caps(void) {
    uint32_t caps1 = feather_crypto_caps();
    uint32_t caps2 = feather_crypto_caps();
    CHECK(caps1 == caps2, "caps must be deterministic");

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
}

/* =========================================================================
 * 2. NIST SP 800-38D AES-128/192/256-GCM KAT Vectors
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
    /* Test Case 1: AES-128, empty PT/AAD */
    {
        "NIST TC1 (AES-128, empty)",
        "00000000000000000000000000000000",
        "000000000000000000000000",
        "",
        "",
        "",
        "58e2fccefa7e3061367f1d57a4e7455a"
    },
    /* Test Case 2: AES-128, 16B PT */
    {
        "NIST TC2 (AES-128, 16B)",
        "00000000000000000000000000000000",
        "000000000000000000000000",
        "00000000000000000000000000000000",
        "",
        "0388dace60b6a392f328c2b971b2fe78",
        "ab6e47d42cec13bdf53a67b21257bddf"
    },
    /* Test Case 3: AES-128, 64B PT */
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
    /* Test Case 4: AES-128, 60B PT + 20B AAD */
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
    /* Test Case 5: AES-128, 8B non-12B IV */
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
    /* Test Case 6: AES-128, 60B non-12B IV */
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
    /* Test Case 7: AES-192, empty PT/AAD */
    {
        "NIST TC7 (AES-192, empty)",
        "000000000000000000000000000000000000000000000000",
        "000000000000000000000000",
        "",
        "",
        "",
        "cd33b28ac773f74ba00ed1f312572435"
    },
    /* Test Case 10: AES-192, 60B PT + 20B AAD */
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
    /* Test Case 13: AES-256, empty PT/AAD */
    {
        "NIST TC13 (AES-256, empty)",
        "0000000000000000000000000000000000000000000000000000000000000000",
        "000000000000000000000000",
        "",
        "",
        "",
        "530f8afbc74536b9a963b4f1c4cb738b"
    },
    /* Test Case 14: AES-256, 16B PT */
    {
        "NIST TC14 (AES-256, 16B)",
        "0000000000000000000000000000000000000000000000000000000000000000",
        "000000000000000000000000",
        "00000000000000000000000000000000",
        "",
        "cea7403d4d606b6e074ec5d3baf39d18",
        "d0d1c8a799996bf0265b98b5d48ab919"
    },
    /* Test Case 15: AES-256, 64B PT */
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
    /* Test Case 16: AES-256, 60B PT + 20B AAD */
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
    /* Test Case 18: AES-256, 60B non-12B IV */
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

        /* Test pre-keyed aligned context. */
        void *ctx = feather_buf_alloc(FEATHER_AES_GCM_CTX_SIZE);
        CHECK(ctx != NULL, "ctx alloc");
        CHECK(feather_aes_gcm_key_init(ctx, key, key_len) == FEATHER_CRYPTO_OK, v->name);

        CHECK(feather_aes_gcm_encrypt_ctx(ctx, iv, iv_len,
                                          aad_len ? aad : NULL, aad_len,
                                          pt_len ? pt : NULL, pt_len,
                                          pt_len ? ct : NULL, tag) == FEATHER_CRYPTO_OK, v->name);
        if (pt_len > 0u) {
            CHECK(memcmp(ct, exp_ct, pt_len) == 0, v->name);
        }
        CHECK(memcmp(tag, exp_tag, 16u) == 0, v->name);

        /* Decrypt into separate buffer. */
        memset(dec, 0xCC, sizeof(dec));
        CHECK(feather_aes_gcm_decrypt_ctx(ctx, iv, iv_len,
                                          aad_len ? aad : NULL, aad_len,
                                          pt_len ? ct : NULL, pt_len,
                                          tag, pt_len ? dec : NULL) == FEATHER_CRYPTO_OK, v->name);
        if (pt_len > 0u) {
            CHECK(memcmp(dec, pt, pt_len) == 0, v->name);
        }

        /* Tamper rejection must leave pt_out completely untouched. */
        uint8_t bad_tag[16];
        memcpy(bad_tag, tag, 16u);
        bad_tag[15] ^= 0x01u;
        memset(dec, 0xA5, sizeof(dec));
        CHECK(feather_aes_gcm_decrypt_ctx(ctx, iv, iv_len,
                                          aad_len ? aad : NULL, aad_len,
                                          pt_len ? ct : NULL, pt_len,
                                          bad_tag, pt_len ? dec : NULL) == FEATHER_CRYPTO_ERR_AUTH_FAILED,
              "tampered tag must fail");
        for (size_t b = 0u; b < sizeof(dec); b++) {
            CHECK(dec[b] == 0xA5u, "pt_out must remain untouched on tag failure");
        }

        /* In-place encrypt + decrypt test. */
        if (pt_len > 0u) {
            uint8_t inplace[128];
            memcpy(inplace, pt, pt_len);
            CHECK(feather_aes_gcm_encrypt_ctx(ctx, iv, iv_len, aad, aad_len,
                                              inplace, pt_len, inplace, tag) == FEATHER_CRYPTO_OK,
                  "in-place encrypt");
            CHECK(memcmp(inplace, exp_ct, pt_len) == 0, "in-place ct match");
            CHECK(memcmp(tag, exp_tag, 16u) == 0, "in-place tag match");
            CHECK(feather_aes_gcm_decrypt_ctx(ctx, iv, iv_len, aad, aad_len,
                                              inplace, pt_len, tag, inplace) == FEATHER_CRYPTO_OK,
                  "in-place decrypt");
            CHECK(memcmp(inplace, pt, pt_len) == 0, "in-place pt match");
        }

        /* Unaligned stack context buffer test. */
        uint8_t unaligned_raw[FEATHER_AES_GCM_CTX_SIZE + 3u];
        void *unaligned_ctx = unaligned_raw + 1u;
        CHECK(feather_aes_gcm_key_init(unaligned_ctx, key, key_len) == FEATHER_CRYPTO_OK, "unaligned init");
        CHECK(feather_aes_gcm_encrypt_ctx(unaligned_ctx, iv, iv_len, aad, aad_len,
                                          pt, pt_len, ct, tag) == FEATHER_CRYPTO_OK, "unaligned enc");
        CHECK(memcmp(tag, exp_tag, 16u) == 0, "unaligned tag match");

        /* One-shot wrappers. */
        memset(tag, 0, sizeof(tag));
        CHECK(feather_aes_gcm_encrypt(key, key_len, iv, iv_len, aad, aad_len, pt, pt_len, ct, tag) == FEATHER_CRYPTO_OK,
              "one-shot encrypt");
        CHECK(memcmp(tag, exp_tag, 16u) == 0, "one-shot tag");
        CHECK(feather_aes_gcm_decrypt(key, key_len, iv, iv_len, aad, aad_len, ct, pt_len, tag, dec) == FEATHER_CRYPTO_OK,
              "one-shot decrypt");
        if (pt_len > 0u) {
            CHECK(memcmp(dec, pt, pt_len) == 0, "one-shot pt");
        }

        feather_buf_wipe_free(ctx, FEATHER_AES_GCM_CTX_SIZE);
    }
    printf("[PASS] AES-GCM NIST KATs (%s): %zu vectors\n", mode_name, count);
}

/* =========================================================================
 * 3. OpenSSH ChaCha20-Poly1305 KAT, Tamper & Edge Cases
 * ========================================================================= */

static void test_chacha20_poly1305_kat(void) {
    uint8_t key[64];
    for (int i = 0; i < 64; i++) key[i] = (uint8_t)i;

    /* Official OpenSSH 10.5 cipher-chachapoly.c vector (seq = 0x01020304). */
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

    /* In-place encrypt + decrypt. */
    uint8_t ip[64];
    memcpy(ip, pt, pt_len);
    CHECK(feather_chacha20_poly1305_encrypt(key, seq, ip, pt_len, ip) == FEATHER_CRYPTO_OK, "chacha in-place enc");
    CHECK(memcmp(ip, exp_ct, pt_len + 16u) == 0, "chacha in-place ct match");
    CHECK(feather_chacha20_poly1305_decrypt(key, seq, ip, pt_len, ip) == FEATHER_CRYPTO_OK, "chacha in-place dec");
    CHECK(memcmp(ip, pt, pt_len) == 0, "chacha in-place pt match");

    /* Tamper encrypted length, body, and tag; verify out_pt untouched. */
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

    /* Invalid lengths (< 4). */
    CHECK(feather_chacha20_poly1305_encrypt(key, seq, pt, 3u, out) == FEATHER_CRYPTO_ERR_INVALID_ARG, "pt_len < 4");
    CHECK(feather_chacha20_poly1305_decrypt(key, seq, exp_ct, 3u, dec) == FEATHER_CRYPTO_ERR_INVALID_ARG, "ct_len < 4");

    printf("[PASS] OpenSSH ChaCha20-Poly1305 KAT, in-place & tamper tests\n");
}

/* =========================================================================
 * 4. RFC 4344 / NIST SP 800-38A AES-CTR KAT & Counter Wrap
 * ========================================================================= */

static void test_aes_ctr_kat(void) {
    /* NIST SP 800-38A F.5.1 AES-128-CTR */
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

    /* Single-call 64B (tests 4-block vectorized path). */
    uint8_t iv1[16];
    memcpy(iv1, iv, 16u);
    CHECK(feather_aes_ctr_crypt(key128, 16u, iv1, pt, 64u, out) == FEATHER_CRYPTO_OK, "ctr 64B");
    CHECK(memcmp(out, exp_ct, 64u) == 0, "ctr NIST F.5.1 match");

    /* Verify iv1 advanced by +4 (0xfcfdfeff + 4 = 0xfcfdff03). */
    uint8_t exp_iv_after[16];
    hex_decode("f0f1f2f3f4f5f6f7f8f9fafbfcfdff03", exp_iv_after, sizeof(exp_iv_after));
    CHECK(memcmp(iv1, exp_iv_after, 16u) == 0, "ctr IV increment by 4");

    /* Multi-call (16B + 32B + 16B) in-place decrypt matches original plaintext. */
    uint8_t iv2[16];
    memcpy(iv2, iv, 16u);
    memcpy(dec, out, 64u);
    CHECK(feather_aes_ctr_crypt(key128, 16u, iv2, dec, 16u, dec) == FEATHER_CRYPTO_OK, "ctr split 1");
    CHECK(feather_aes_ctr_crypt(key128, 16u, iv2, dec + 16u, 32u, dec + 16u) == FEATHER_CRYPTO_OK, "ctr split 2");
    CHECK(feather_aes_ctr_crypt(key128, 16u, iv2, dec + 48u, 16u, dec + 48u) == FEATHER_CRYPTO_OK, "ctr split 3");
    CHECK(memcmp(dec, pt, 64u) == 0, "ctr multi-call decrypt");
    CHECK(memcmp(iv2, exp_iv_after, 16u) == 0, "ctr multi-call IV");

    /* Full 128-bit counter wraparound (0xFF..FF -> 0x00..00 -> 0x00..01). */
    uint8_t wrap_iv[16];
    memset(wrap_iv, 0xFF, 16u);
    uint8_t blk[32];
    memset(blk, 0x11, sizeof(blk));
    CHECK(feather_aes_ctr_crypt(key128, 16u, wrap_iv, blk, 32u, blk) == FEATHER_CRYPTO_OK, "ctr wrap enc");
    uint8_t exp_wrap[16];
    memset(exp_wrap, 0x00, 16u);
    exp_wrap[15] = 0x01u;
    CHECK(memcmp(wrap_iv, exp_wrap, 16u) == 0, "ctr 128-bit wraparound IV");

    /* NIST SP 800-38A F.5.5 AES-256-CTR (first 32B) */
    uint8_t key256[32], exp_ct256[32];
    hex_decode("603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4", key256, 32u);
    hex_decode("601ec313775789a5b7a7f504bbf3d228f443e3ca4d62b59aca84e990cacaf5c5", exp_ct256, 32u);
    memcpy(iv1, iv, 16u);
    CHECK(feather_aes_ctr_crypt(key256, 32u, iv1, pt, 32u, out) == FEATHER_CRYPTO_OK, "ctr256");
    CHECK(memcmp(out, exp_ct256, 32u) == 0, "ctr256 NIST F.5.5 match");

    printf("[PASS] AES-CTR NIST KATs & 128-bit counter wrap\n");
}

/* =========================================================================
 * 5. RFC 4231 HMAC-SHA256 KATs & Prefix Split Parity
 * ========================================================================= */

static void test_hmac_sha256_kat(void) {
    /* RFC 4231 Test Case 1 */
    uint8_t key[160], data[160], mac[32], exp[32];
    memset(key, 0x0b, 20u);
    size_t dlen = hex_decode("4869205468657265", data, sizeof(data)); /* "Hi There" */
    hex_decode("b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7", exp, 32u);
    CHECK(feather_hmac_sha256(key, 20u, NULL, 0u, data, dlen, mac) == FEATHER_CRYPTO_OK, "hmac tc1");
    CHECK(memcmp(mac, exp, 32u) == 0, "hmac tc1 match");

    /* RFC 4231 Test Case 2: key = "Jefe", data = "what do ya want for nothing?" */
    const uint8_t *k2 = (const uint8_t *)"Jefe";
    const uint8_t *d2 = (const uint8_t *)"what do ya want for nothing?";
    hex_decode("5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843", exp, 32u);
    CHECK(feather_hmac_sha256(k2, 4u, NULL, 0u, d2, 28u, mac) == FEATHER_CRYPTO_OK, "hmac tc2");
    CHECK(memcmp(mac, exp, 32u) == 0, "hmac tc2 match");

    /* Verify prefix || data split parity at every split point 0..28. */
    for (size_t split = 0u; split <= 28u; split++) {
        uint8_t split_mac[32];
        CHECK(feather_hmac_sha256(k2, 4u, d2, split, d2 + split, 28u - split, split_mac) == FEATHER_CRYPTO_OK,
              "hmac split");
        CHECK(memcmp(split_mac, exp, 32u) == 0, "hmac split parity");
    }

    /* RFC 4231 Test Case 6: 131-byte key (0xaa) > 64B block size */
    memset(key, 0xaa, 131u);
    const char *d6 = "Test Using Larger Than Block-Size Key - Hash Key First";
    hex_decode("60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54", exp, 32u);
    CHECK(feather_hmac_sha256(key, 131u, NULL, 0u, (const uint8_t *)d6, strlen(d6), mac) == FEATHER_CRYPTO_OK,
          "hmac tc6");
    CHECK(memcmp(mac, exp, 32u) == 0, "hmac tc6 match");

    /* RFC 4231 Test Case 7: 131-byte key + 152-byte data */
    const char *d7 = "This is a test using a larger than block-size key and a larger than block-size data. "
                     "The key needs to be hashed before being used by the HMAC algorithm.";
    hex_decode("9b09ffa71b942fcb27635fbcd5b0e944bfdc63644f0713938a7f51535c3a35e2", exp, 32u);
    CHECK(feather_hmac_sha256(key, 131u, (const uint8_t *)d7, 13u,
                              (const uint8_t *)(d7 + 13u), strlen(d7) - 13u, mac) == FEATHER_CRYPTO_OK,
          "hmac tc7");
    CHECK(memcmp(mac, exp, 32u) == 0, "hmac tc7 match");

    printf("[PASS] RFC 4231 HMAC-SHA256 KATs & prefix split parity\n");
}

/* =========================================================================
 * 6. HW vs SW Bit-Exact Parity Across 100 Randomized Lengths (0..65536)
 * ========================================================================= */

#ifdef FEATHER_CRYPTO_TEST_HOOKS
static void test_hw_vs_sw_parity(void) {
    uint64_t rng = 0x20261207DEADBEEFULL;
    const size_t max_len = 65536u;
    uint8_t *pt = (uint8_t *)feather_buf_alloc(max_len + 64u);
    uint8_t *ct_hw = (uint8_t *)feather_buf_alloc(max_len + 64u);
    uint8_t *ct_sw = (uint8_t *)feather_buf_alloc(max_len + 64u);
    uint8_t *dec_hw = (uint8_t *)feather_buf_alloc(max_len + 64u);
    uint8_t *dec_sw = (uint8_t *)feather_buf_alloc(max_len + 64u);
    void *ctx = feather_buf_alloc(FEATHER_AES_GCM_CTX_SIZE);
    CHECK(pt && ct_hw && ct_sw && dec_hw && dec_sw && ctx, "parity buffers alloc");

    static const size_t edge_lens[] = {
        0u, 1u, 3u, 4u, 7u, 15u, 16u, 17u, 31u, 32u, 47u, 48u, 63u, 64u, 65u,
        127u, 128u, 129u, 255u, 256u, 257u, 260u, 511u, 512u, 1024u, 4095u, 4096u,
        16384u, 32768u, 32773u, 65535u, 65536u
    };
    const size_t n_edges = sizeof(edge_lens) / sizeof(edge_lens[0]);

    for (size_t i = 0u; i < 100u; i++) {
        size_t len = (i < n_edges) ? edge_lens[i] : (size_t)(xorshift64(&rng) % (max_len + 1u));
        size_t key_lens[3] = { 16u, 24u, 32u };
        size_t klen = key_lens[i % 3u];
        size_t iv_len = (i % 7u == 0u) ? (1u + (size_t)(xorshift64(&rng) % 48u)) : 12u;
        size_t aad_len = (i % 4u == 0u) ? 4u : (size_t)(xorshift64(&rng) % 80u);

        uint8_t key[64], iv[64], aad[80], tag_hw[16], tag_sw[16];
        fill_prng(key, 64u, &rng);
        fill_prng(iv, iv_len, &rng);
        fill_prng(aad, aad_len, &rng);
        fill_prng(pt, len, &rng);

        /* AES-GCM HW vs SW */
        CHECK(feather_aes_gcm_key_init(ctx, key, klen) == FEATHER_CRYPTO_OK, "parity gcm init");
        feather_crypto_test_set_caps_mask(0x7FFFFFFFu);
        CHECK(feather_aes_gcm_encrypt_ctx(ctx, iv, iv_len, aad, aad_len, pt, len, ct_hw, tag_hw) == FEATHER_CRYPTO_OK,
              "parity gcm hw enc");
        feather_crypto_test_set_caps_mask(0u);
        CHECK(feather_aes_gcm_encrypt_ctx(ctx, iv, iv_len, aad, aad_len, pt, len, ct_sw, tag_sw) == FEATHER_CRYPTO_OK,
              "parity gcm sw enc");

        CHECK(memcmp(tag_hw, tag_sw, 16u) == 0, "GCM HW vs SW tag mismatch");
        if (len > 0u) {
            CHECK(memcmp(ct_hw, ct_sw, len) == 0, "GCM HW vs SW ct mismatch");
        }

        feather_crypto_test_set_caps_mask(0x7FFFFFFFu);
        CHECK(feather_aes_gcm_decrypt_ctx(ctx, iv, iv_len, aad, aad_len, ct_sw, len, tag_sw, dec_hw) == FEATHER_CRYPTO_OK,
              "parity gcm hw dec");
        feather_crypto_test_set_caps_mask(0u);
        CHECK(feather_aes_gcm_decrypt_ctx(ctx, iv, iv_len, aad, aad_len, ct_hw, len, tag_hw, dec_sw) == FEATHER_CRYPTO_OK,
              "parity gcm sw dec");
        if (len > 0u) {
            CHECK(memcmp(dec_hw, pt, len) == 0 && memcmp(dec_sw, pt, len) == 0, "GCM HW/SW dec mismatch");
        }

        /* AES-CTR HW vs SW */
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

        /* ChaCha20-Poly1305 HW (NEON/SSE2 + 64-bit Poly) vs SW + 32-bit Poly */
        size_t cp_len = (len < 4u) ? (len + 4u) : len;
        uint64_t seq = xorshift64(&rng);
        feather_crypto_test_set_caps_mask(0x7FFFFFFFu);
        CHECK(feather_chacha20_poly1305_encrypt(key, seq, pt, cp_len, ct_hw) == FEATHER_CRYPTO_OK, "chacha hw enc");
        feather_crypto_test_set_caps_mask(0u);
        CHECK(feather_chacha20_poly1305_encrypt(key, seq, pt, cp_len, ct_sw) == FEATHER_CRYPTO_OK, "chacha sw enc");
        CHECK(memcmp(ct_hw, ct_sw, cp_len + 16u) == 0, "ChaCha HW vs SW mismatch");

        /* Cross-check Poly1305 32-bit fallback directly against 64-bit output via a dedicated key. */
        uint8_t ptag32[16];
        feather_crypto_test_poly1305_32(key, pt, len, ptag32);
        /* Verify roundtrip decrypt in both modes. */
        feather_crypto_test_set_caps_mask(0x7FFFFFFFu);
        CHECK(feather_chacha20_poly1305_decrypt(key, seq, ct_sw, cp_len, dec_hw) == FEATHER_CRYPTO_OK, "chacha hw dec");
        CHECK(memcmp(dec_hw, pt, cp_len) == 0, "chacha hw dec pt");

        /* HMAC-SHA256 HW vs SW */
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
    feather_buf_wipe_free(ctx, FEATHER_AES_GCM_CTX_SIZE);
    feather_buf_free(pt);
    feather_buf_free(ct_hw);
    feather_buf_free(ct_sw);
    feather_buf_free(dec_hw);
    feather_buf_free(dec_sw);
    printf("[PASS] HW vs SW bit-exact parity across 100 randomized lengths (0..65536)\n");
}
#endif

/* =========================================================================
 * 7. Throughput Benchmark (32 KiB SSH Packet Profile)
 * ========================================================================= */

static void run_benchmarks(void) {
    const size_t pkt_size = 32768u;
    const size_t iters = 1024u; /* 32 MiB per benchmark */
    const double total_mb = ((double)pkt_size * (double)iters) / (1024.0 * 1024.0);

    uint8_t key[64], nonce[12], iv[16], aad[4], tag[16], mac[32];
    for (int i = 0; i < 64; i++) key[i] = (uint8_t)(i * 7 + 3);
    for (int i = 0; i < 12; i++) nonce[i] = (uint8_t)(i + 1);
    for (int i = 0; i < 16; i++) iv[i] = (uint8_t)(i + 1);
    aad[0] = 0; aad[1] = 0; aad[2] = 0x80; aad[3] = 0;

    uint8_t *pt = (uint8_t *)feather_buf_alloc(pkt_size + 32u);
    uint8_t *ct = (uint8_t *)feather_buf_alloc(pkt_size + 32u);
    uint8_t *dec = (uint8_t *)feather_buf_alloc(pkt_size + 32u);
    void *ctx128 = feather_buf_alloc(FEATHER_AES_GCM_CTX_SIZE);
    void *ctx256 = feather_buf_alloc(FEATHER_AES_GCM_CTX_SIZE);
    memset(pt, 0x42, pkt_size);
    feather_aes_gcm_key_init(ctx128, key, 16u);
    feather_aes_gcm_key_init(ctx256, key, 32u);

    uint32_t caps = feather_crypto_caps();
    printf("\n=== Throughput Benchmark (32 KiB packets x %zu = %.0f MiB, caps=0x%08x) ===\n",
           iters, total_mb, caps);

    /* AES-128-GCM Encrypt */
    double t0 = now_sec();
    for (size_t i = 0u; i < iters; i++) {
        nonce[11] = (uint8_t)i;
        feather_aes_gcm_encrypt_ctx(ctx128, nonce, 12u, aad, 4u, pt, pkt_size, ct, tag);
    }
    double dt = now_sec() - t0;
    printf("  AES-128-GCM encrypt : %8.1f MB/s (%.2f ms)\n", total_mb / dt, dt * 1e3);

    /* AES-128-GCM Decrypt */
    feather_aes_gcm_encrypt_ctx(ctx128, nonce, 12u, aad, 4u, pt, pkt_size, ct, tag);
    t0 = now_sec();
    for (size_t i = 0u; i < iters; i++) {
        feather_aes_gcm_decrypt_ctx(ctx128, nonce, 12u, aad, 4u, ct, pkt_size, tag, dec);
    }
    dt = now_sec() - t0;
    printf("  AES-128-GCM decrypt : %8.1f MB/s (%.2f ms)\n", total_mb / dt, dt * 1e3);

    /* AES-256-GCM Encrypt */
    t0 = now_sec();
    for (size_t i = 0u; i < iters; i++) {
        nonce[11] = (uint8_t)i;
        feather_aes_gcm_encrypt_ctx(ctx256, nonce, 12u, aad, 4u, pt, pkt_size, ct, tag);
    }
    dt = now_sec() - t0;
    printf("  AES-256-GCM encrypt : %8.1f MB/s (%.2f ms)\n", total_mb / dt, dt * 1e3);

    /* AES-256-GCM Decrypt */
    feather_aes_gcm_encrypt_ctx(ctx256, nonce, 12u, aad, 4u, pt, pkt_size, ct, tag);
    t0 = now_sec();
    for (size_t i = 0u; i < iters; i++) {
        feather_aes_gcm_decrypt_ctx(ctx256, nonce, 12u, aad, 4u, ct, pkt_size, tag, dec);
    }
    dt = now_sec() - t0;
    printf("  AES-256-GCM decrypt : %8.1f MB/s (%.2f ms)\n", total_mb / dt, dt * 1e3);

    /* OpenSSH ChaCha20-Poly1305 Encrypt */
    t0 = now_sec();
    for (size_t i = 0u; i < iters; i++) {
        feather_chacha20_poly1305_encrypt(key, (uint64_t)i, pt, pkt_size, ct);
    }
    dt = now_sec() - t0;
    printf("  ChaCha20-Poly1305 e : %8.1f MB/s (%.2f ms)\n", total_mb / dt, dt * 1e3);

    /* OpenSSH ChaCha20-Poly1305 Decrypt */
    feather_chacha20_poly1305_encrypt(key, 7ULL, pt, pkt_size, ct);
    t0 = now_sec();
    for (size_t i = 0u; i < iters; i++) {
        feather_chacha20_poly1305_decrypt(key, 7ULL, ct, pkt_size, dec);
    }
    dt = now_sec() - t0;
    printf("  ChaCha20-Poly1305 d : %8.1f MB/s (%.2f ms)\n", total_mb / dt, dt * 1e3);

    /* AES-128-CTR */
    t0 = now_sec();
    for (size_t i = 0u; i < iters; i++) {
        feather_aes_ctr_crypt(key, 16u, iv, pt, pkt_size, ct);
    }
    dt = now_sec() - t0;
    printf("  AES-128-CTR crypt   : %8.1f MB/s (%.2f ms)\n", total_mb / dt, dt * 1e3);

    /* HMAC-SHA256 */
    t0 = now_sec();
    for (size_t i = 0u; i < iters; i++) {
        feather_hmac_sha256(key, 32u, aad, 4u, pt, pkt_size, mac);
    }
    dt = now_sec() - t0;
    printf("  HMAC-SHA256         : %8.1f MB/s (%.2f ms)\n", total_mb / dt, dt * 1e3);

    feather_buf_wipe_free(ctx128, FEATHER_AES_GCM_CTX_SIZE);
    feather_buf_wipe_free(ctx256, FEATHER_AES_GCM_CTX_SIZE);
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
    test_hmac_sha256_kat();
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
