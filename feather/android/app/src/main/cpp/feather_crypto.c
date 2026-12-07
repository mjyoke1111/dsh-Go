#if !defined(_WIN32) && !defined(_GNU_SOURCE) && !defined(_POSIX_C_SOURCE) && !defined(__APPLE__)
#  define _POSIX_C_SOURCE 200112L
#endif

#include "feather_crypto.h"

#include <limits.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#  include <malloc.h>
#  include <windows.h>
#  if defined(_MSC_VER)
#    include <intrin.h>
#  endif
#endif

#if !defined(FEATHER_CRYPTO_STANDALONE) || !FEATHER_CRYPTO_STANDALONE
#  include "feather_extract.h"
#endif

#if defined(__aarch64__) && (!defined(__BYTE_ORDER__) || __BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__) && !defined(_MSC_VER)
#  define FEATHER_ARM64_INTRINSICS 1
#  include <arm_neon.h>
#  if defined(__clang__)
#    define FEATHER_TARGET_ARM_CRYPTO        __attribute__((target("crypto"), noinline))
#    define FEATHER_TARGET_ARM_CRYPTO_INLINE __attribute__((target("crypto"), always_inline)) static inline
#  elif defined(__GNUC__)
#    define FEATHER_TARGET_ARM_CRYPTO        __attribute__((target("+crypto"), noinline))
#    define FEATHER_TARGET_ARM_CRYPTO_INLINE __attribute__((target("+crypto"), always_inline)) static inline
#  else
#    define FEATHER_TARGET_ARM_CRYPTO
#    define FEATHER_TARGET_ARM_CRYPTO_INLINE static inline
#  endif
#  define FEATHER_NOINLINE __attribute__((noinline))
#else
#  define FEATHER_ARM64_INTRINSICS 0
#endif

#if (defined(__x86_64__) || defined(_M_X64)) && (!defined(__BYTE_ORDER__) || __BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__)
#  define FEATHER_X86_64_INTRINSICS 1
#  if defined(_MSC_VER)
#    include <immintrin.h>
#    define FEATHER_TARGET_X86_AES_GCM        __declspec(noinline)
#    define FEATHER_TARGET_X86_AES_GCM_INLINE static __forceinline
#    define FEATHER_TARGET_X86_AES            __declspec(noinline)
#    define FEATHER_NOINLINE                  __declspec(noinline)
#  else
#    include <cpuid.h>
#    include <emmintrin.h>
#    include <tmmintrin.h>
#    include <wmmintrin.h>
#    define FEATHER_TARGET_X86_AES_GCM        __attribute__((target("aes,pclmul,ssse3"), noinline))
#    define FEATHER_TARGET_X86_AES_GCM_INLINE __attribute__((target("aes,pclmul,ssse3"), always_inline)) static inline
#    define FEATHER_TARGET_X86_AES            __attribute__((target("aes"), noinline))
#    ifndef FEATHER_NOINLINE
#      define FEATHER_NOINLINE __attribute__((noinline))
#    endif
#  endif
#else
#  define FEATHER_X86_64_INTRINSICS 0
#endif

#ifndef FEATHER_NOINLINE
#  if defined(_MSC_VER)
#    define FEATHER_NOINLINE __declspec(noinline)
#  elif defined(__GNUC__) || defined(__clang__)
#    define FEATHER_NOINLINE __attribute__((noinline))
#  else
#    define FEATHER_NOINLINE
#  endif
#endif

#if defined(__GNUC__) && !defined(__clang__)
#  define FEATHER_COLD_OPT __attribute__((optimize("Os"), noinline))
#elif defined(__clang__)
#  define FEATHER_COLD_OPT __attribute__((minsize, noinline))
#else
#  define FEATHER_COLD_OPT FEATHER_NOINLINE
#endif

#if (defined(__aarch64__) || defined(_M_ARM64)) && (defined(__linux__) || defined(__ANDROID__))
#  include <sys/auxv.h>
#  ifndef AT_HWCAP
#    define AT_HWCAP 16
#  endif
#  ifndef HWCAP_AES
#    define HWCAP_AES (1UL << 3)
#  endif
#  ifndef HWCAP_PMULL
#    define HWCAP_PMULL (1UL << 4)
#  endif
#  ifndef HWCAP_SHA2
#    define HWCAP_SHA2 (1UL << 6)
#  endif
#elif defined(__APPLE__) && defined(__aarch64__)
#  include <sys/sysctl.h>
#endif

/* =========================================================================
 * Common Helpers
 * ========================================================================= */

static inline uint32_t fc_load_be32(const uint8_t *p) {
    return ((uint32_t)p[0] << 24u) |
           ((uint32_t)p[1] << 16u) |
           ((uint32_t)p[2] << 8u)  |
           ((uint32_t)p[3]);
}

static inline void fc_store_be32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v >> 24u);
    p[1] = (uint8_t)(v >> 16u);
    p[2] = (uint8_t)(v >> 8u);
    p[3] = (uint8_t)(v);
}

static inline uint64_t fc_load_be64(const uint8_t *p) {
    return ((uint64_t)fc_load_be32(p) << 32u) | (uint64_t)fc_load_be32(p + 4u);
}

static inline void fc_store_be64(uint8_t *p, uint64_t v) {
    fc_store_be32(p, (uint32_t)(v >> 32u));
    fc_store_be32(p + 4u, (uint32_t)v);
}

static inline uint32_t fc_load_le32(const uint8_t *p) {
    return ((uint32_t)p[0])        |
           ((uint32_t)p[1] << 8u)  |
           ((uint32_t)p[2] << 16u) |
           ((uint32_t)p[3] << 24u);
}

static inline void fc_store_le32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v);
    p[1] = (uint8_t)(v >> 8u);
    p[2] = (uint8_t)(v >> 16u);
    p[3] = (uint8_t)(v >> 24u);
}

static inline uint64_t fc_load_le64(const uint8_t *p) {
    return (uint64_t)fc_load_le32(p) | ((uint64_t)fc_load_le32(p + 4u) << 32u);
}

static inline void fc_store_le64(uint8_t *p, uint64_t v) {
    fc_store_le32(p, (uint32_t)v);
    fc_store_le32(p + 4u, (uint32_t)(v >> 32u));
}

static inline uint32_t fc_rotl32(uint32_t x, unsigned n) {
    return (x << n) | (x >> (32u - n));
}

#if defined(FEATHER_CRYPTO_STANDALONE) && FEATHER_CRYPTO_STANDALONE
static inline uint32_t fc_rotr32(uint32_t x, unsigned n) {
    return (x >> n) | (x << (32u - n));
}
#endif

static void fc_secure_wipe(void *ptr, size_t len) {
    if (ptr == NULL || len == 0u) {
        return;
    }
#if defined(_WIN32)
    SecureZeroMemory(ptr, len);
#else
    volatile uint8_t *p = (volatile uint8_t *)ptr;
    for (size_t i = 0u; i < len; i++) {
        p[i] = 0u;
    }
#  if defined(__GNUC__) || defined(__clang__)
    __asm__ __volatile__("" : : "r"(ptr) : "memory");
#  endif
#endif
}

static int fc_ct_memeq(const uint8_t *a, const uint8_t *b, size_t len) {
    volatile uint8_t diff = 0u;
    for (size_t i = 0u; i < len; i++) {
        diff = (uint8_t)(diff | (uint8_t)(a[i] ^ b[i]));
    }
    return diff == 0u;
}

/* =========================================================================
 * Runtime CPU Feature Detection (Atomic-Cached)
 * ========================================================================= */

#define FC_CAPS_INIT_BIT 0x80000000u

#ifdef FEATHER_CRYPTO_TEST_HOOKS
static uint32_t g_fc_test_caps_mask = 0x7FFFFFFFu;
void feather_crypto_test_set_caps_mask(uint32_t mask) {
    g_fc_test_caps_mask = mask & 0x7FFFFFFFu;
}
#endif

static uint32_t fc_detect_caps_uncached(void) {
    uint32_t caps = 0u;

#if FEATHER_ARM64_INTRINSICS
#  if !defined(__BYTE_ORDER__) || __BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__
    caps |= FEATHER_CAP_ARM_NEON;
#    if defined(__linux__) || defined(__ANDROID__)
    unsigned long hwcap = getauxval(AT_HWCAP);
    if ((hwcap & (unsigned long)HWCAP_AES) != 0UL) {
        caps |= FEATHER_CAP_ARM_AES;
    }
    if ((hwcap & (unsigned long)HWCAP_PMULL) != 0UL) {
        caps |= FEATHER_CAP_ARM_PMULL;
    }
    if ((hwcap & (unsigned long)HWCAP_SHA2) != 0UL) {
        caps |= FEATHER_CAP_ARM_SHA2;
    }
#    elif defined(__APPLE__)
    uint32_t val = 0u;
    size_t sz = sizeof(val);
    if (sysctlbyname("hw.optional.arm.FEAT_AES", &val, &sz, NULL, 0) == 0 && val != 0u) {
        caps |= FEATHER_CAP_ARM_AES;
    }
    val = 0u;
    sz = sizeof(val);
    if (sysctlbyname("hw.optional.arm.FEAT_PMULL", &val, &sz, NULL, 0) == 0 && val != 0u) {
        caps |= FEATHER_CAP_ARM_PMULL;
    }
    val = 0u;
    sz = sizeof(val);
    if (sysctlbyname("hw.optional.arm.FEAT_SHA256", &val, &sz, NULL, 0) == 0 && val != 0u) {
        caps |= FEATHER_CAP_ARM_SHA2;
    }
#    elif defined(_WIN32)
#      ifndef PF_ARM_V8_CRYPTO_INSTRUCTIONS_AVAILABLE
#        define PF_ARM_V8_CRYPTO_INSTRUCTIONS_AVAILABLE 30
#      endif
    if (IsProcessorFeaturePresent(PF_ARM_V8_CRYPTO_INSTRUCTIONS_AVAILABLE)) {
        caps |= FEATHER_CAP_ARM_AES | FEATHER_CAP_ARM_PMULL | FEATHER_CAP_ARM_SHA2;
    }
#    endif
#  endif
#elif defined(__x86_64__) || defined(_M_X64)
    uint32_t eax = 0u, ebx = 0u, ecx = 0u, edx = 0u;
    uint32_t max_leaf = 0u;
#  if defined(_MSC_VER)
    int info[4];
    __cpuid(info, 0);
    max_leaf = (uint32_t)info[0];
    if (max_leaf >= 1u) {
        __cpuid(info, 1);
        eax = (uint32_t)info[0];
        ebx = (uint32_t)info[1];
        ecx = (uint32_t)info[2];
        edx = (uint32_t)info[3];
    }
#  else
    max_leaf = __get_cpuid_max(0u, NULL);
    if (max_leaf >= 1u) {
        __get_cpuid(1u, &eax, &ebx, &ecx, &edx);
    }
#  endif
    (void)eax;
    (void)ebx;
    (void)edx;

    if ((ecx & (1u << 1)) != 0u) {
        caps |= FEATHER_CAP_X86_PCLMUL;
    }
    if ((ecx & (1u << 9)) != 0u) {
        caps |= FEATHER_CAP_X86_SSSE3;
    }
    if ((ecx & (1u << 25)) != 0u) {
        caps |= FEATHER_CAP_X86_AESNI;
    }

    int os_avx = 0;
    if ((ecx & (1u << 27)) != 0u && (ecx & (1u << 28)) != 0u) {
        uint64_t xcr0 = 0ULL;
#  if defined(_MSC_VER)
        xcr0 = _xgetbv(0);
#  else
        uint32_t xlo = 0u, xhi = 0u;
        __asm__ __volatile__(".byte 0x0f, 0x01, 0xd0" : "=a"(xlo), "=d"(xhi) : "c"(0u));
        xcr0 = ((uint64_t)xhi << 32u) | (uint64_t)xlo;
#  endif
        if ((xcr0 & 0x6ULL) == 0x6ULL) {
            os_avx = 1;
        }
    }

    if (max_leaf >= 7u) {
        uint32_t eax7 = 0u, ebx7 = 0u, ecx7 = 0u, edx7 = 0u;
#  if defined(_MSC_VER)
        int info7[4];
        __cpuidex(info7, 7, 0);
        ebx7 = (uint32_t)info7[1];
        (void)eax7; (void)ecx7; (void)edx7;
#  else
        __get_cpuid_count(7u, 0u, &eax7, &ebx7, &ecx7, &edx7);
        (void)eax7; (void)ecx7; (void)edx7;
#  endif
        if (os_avx && (ebx7 & (1u << 5)) != 0u) {
            caps |= FEATHER_CAP_X86_AVX2;
        }
        if ((ebx7 & (1u << 29)) != 0u) {
            caps |= FEATHER_CAP_X86_SHA;
        }
    }
#endif

    return caps;
}

FEATHER_CRYPTO_API uint32_t feather_crypto_caps(void) {
#if defined(_MSC_VER)
    static volatile LONG g_caps_state = 0;
    uint32_t state = (uint32_t)InterlockedCompareExchange(&g_caps_state, 0, 0);
    if ((state & FC_CAPS_INIT_BIT) == 0u) {
        uint32_t detected = fc_detect_caps_uncached() | FC_CAPS_INIT_BIT;
        InterlockedExchange(&g_caps_state, (LONG)detected);
        state = detected;
    }
#else
    static uint32_t g_caps_state = 0u;
    uint32_t state = __atomic_load_n(&g_caps_state, __ATOMIC_RELAXED);
    if ((state & FC_CAPS_INIT_BIT) == 0u) {
        uint32_t detected = fc_detect_caps_uncached() | FC_CAPS_INIT_BIT;
        __atomic_store_n(&g_caps_state, detected, __ATOMIC_RELAXED);
        state = detected;
    }
#endif
    uint32_t caps = state & ~FC_CAPS_INIT_BIT;
#ifdef FEATHER_CRYPTO_TEST_HOOKS
    caps &= g_fc_test_caps_mask;
#endif
    return caps;
}

/* =========================================================================
 * Aligned Buffer Allocator & Secure Free
 * ========================================================================= */

FEATHER_CRYPTO_API void *feather_buf_alloc(size_t size) {
    if (size == 0u || size > (SIZE_MAX - 32u)) {
        return NULL;
    }
#if defined(_WIN32)
    return _aligned_malloc(size, 16u);
#else
    void *ptr = NULL;
    if (posix_memalign(&ptr, 16u, size) != 0) {
        return NULL;
    }
    return ptr;
#endif
}

FEATHER_CRYPTO_API void feather_buf_free(void *ptr) {
    if (ptr == NULL) {
        return;
    }
#if defined(_WIN32)
    _aligned_free(ptr);
#else
    free(ptr);
#endif
}

FEATHER_CRYPTO_API void feather_buf_wipe_free(void *ptr, size_t size) {
    if (ptr == NULL) {
        return;
    }
    fc_secure_wipe(ptr, size);
    feather_buf_free(ptr);
}

/* =========================================================================
 * AES Core (FIPS 197 Key Expansion + Compact SW Fallback)
 * ========================================================================= */

static const uint8_t kAesSbox[256] = {
    0x63u, 0x7cu, 0x77u, 0x7bu, 0xf2u, 0x6bu, 0x6fu, 0xc5u,
    0x30u, 0x01u, 0x67u, 0x2bu, 0xfeu, 0xd7u, 0xabu, 0x76u,
    0xcau, 0x82u, 0xc9u, 0x7du, 0xfau, 0x59u, 0x47u, 0xf0u,
    0xadu, 0xd4u, 0xa2u, 0xafu, 0x9cu, 0xa4u, 0x72u, 0xc0u,
    0xb7u, 0xfdu, 0x93u, 0x26u, 0x36u, 0x3fu, 0xf7u, 0xccu,
    0x34u, 0xa5u, 0xe5u, 0xf1u, 0x71u, 0xd8u, 0x31u, 0x15u,
    0x04u, 0xc7u, 0x23u, 0xc3u, 0x18u, 0x96u, 0x05u, 0x9au,
    0x07u, 0x12u, 0x80u, 0xe2u, 0xebu, 0x27u, 0xb2u, 0x75u,
    0x09u, 0x83u, 0x2cu, 0x1au, 0x1bu, 0x6eu, 0x5au, 0xa0u,
    0x52u, 0x3bu, 0xd6u, 0xb3u, 0x29u, 0xe3u, 0x2fu, 0x84u,
    0x53u, 0xd1u, 0x00u, 0xedu, 0x20u, 0xfcu, 0xb1u, 0x5bu,
    0x6au, 0xcbu, 0xbeu, 0x39u, 0x4au, 0x4cu, 0x58u, 0xcfu,
    0xd0u, 0xefu, 0xaau, 0xfbu, 0x43u, 0x4du, 0x33u, 0x85u,
    0x45u, 0xf9u, 0x02u, 0x7fu, 0x50u, 0x3cu, 0x9fu, 0xa8u,
    0x51u, 0xa3u, 0x40u, 0x8fu, 0x92u, 0x9du, 0x38u, 0xf5u,
    0xbcu, 0xb6u, 0xdau, 0x21u, 0x10u, 0xffu, 0xf3u, 0xd2u,
    0xcdu, 0x0cu, 0x13u, 0xecu, 0x5fu, 0x97u, 0x44u, 0x17u,
    0xc4u, 0xa7u, 0x7eu, 0x3du, 0x64u, 0x5du, 0x19u, 0x73u,
    0x60u, 0x81u, 0x4fu, 0xdcu, 0x22u, 0x2au, 0x90u, 0x88u,
    0x46u, 0xeeu, 0xb8u, 0x14u, 0xdeu, 0x5eu, 0x0bu, 0xdbu,
    0xe0u, 0x32u, 0x3au, 0x0au, 0x49u, 0x06u, 0x24u, 0x5cu,
    0xc2u, 0xd3u, 0xacu, 0x62u, 0x91u, 0x95u, 0xe4u, 0x79u,
    0xe7u, 0xc8u, 0x37u, 0x6du, 0x8du, 0xd5u, 0x4eu, 0xa9u,
    0x6cu, 0x56u, 0xf4u, 0xeau, 0x65u, 0x7au, 0xaeu, 0x08u,
    0xbau, 0x78u, 0x25u, 0x2eu, 0x1cu, 0xa6u, 0xb4u, 0xc6u,
    0xe8u, 0xddu, 0x74u, 0x1fu, 0x4bu, 0xbdu, 0x8bu, 0x8au,
    0x70u, 0x3eu, 0xb5u, 0x66u, 0x48u, 0x03u, 0xf6u, 0x0eu,
    0x61u, 0x35u, 0x57u, 0xb9u, 0x86u, 0xc1u, 0x1du, 0x9eu,
    0xe1u, 0xf8u, 0x98u, 0x11u, 0x69u, 0xd9u, 0x8eu, 0x94u,
    0x9bu, 0x1eu, 0x87u, 0xe9u, 0xceu, 0x55u, 0x28u, 0xdfu,
    0x8cu, 0xa1u, 0x89u, 0x0du, 0xbfu, 0xe6u, 0x42u, 0x68u,
    0x41u, 0x99u, 0x2du, 0x0fu, 0xb0u, 0x54u, 0xbbu, 0x16u
};

static const uint8_t kAesRcon[10] = {
    0x01u, 0x02u, 0x04u, 0x08u, 0x10u, 0x20u, 0x40u, 0x80u, 0x1bu, 0x36u
};

static inline uint8_t aes_xtime(uint8_t x) {
    return (uint8_t)((x << 1u) ^ ((x & 0x80u) ? 0x1bu : 0x00u));
}

static uint32_t aes_sub_word(uint32_t w) {
    return ((uint32_t)kAesSbox[(w >> 24u) & 0xFFu] << 24u) |
           ((uint32_t)kAesSbox[(w >> 16u) & 0xFFu] << 16u) |
           ((uint32_t)kAesSbox[(w >> 8u)  & 0xFFu] << 8u)  |
           ((uint32_t)kAesSbox[w & 0xFFu]);
}

FEATHER_COLD_OPT
static int32_t aes_expand_key(const uint8_t *key, size_t key_len, uint8_t rk_bytes[240], uint32_t *nr_out) {
    uint32_t nk, nr;
    if (key == NULL) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    if (key_len == 16u) {
        nk = 4u;
        nr = 10u;
    } else if (key_len == 24u) {
        nk = 6u;
        nr = 12u;
    } else if (key_len == 32u) {
        nk = 8u;
        nr = 14u;
    } else {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }

    uint32_t w[60];
    for (uint32_t i = 0u; i < nk; i++) {
        w[i] = fc_load_be32(key + i * 4u);
    }
    uint32_t total_words = 4u * (nr + 1u);
    for (uint32_t i = nk; i < total_words; i++) {
        uint32_t tmp = w[i - 1u];
        if ((i % nk) == 0u) {
            tmp = aes_sub_word(fc_rotl32(tmp, 8u)) ^ ((uint32_t)kAesRcon[(i / nk) - 1u] << 24u);
        } else if (nk == 8u && (i % nk) == 4u) {
            tmp = aes_sub_word(tmp);
        }
        w[i] = w[i - nk] ^ tmp;
    }

    for (uint32_t i = 0u; i < total_words; i++) {
        fc_store_be32(rk_bytes + i * 4u, w[i]);
    }
    fc_secure_wipe(w, sizeof(w));
    *nr_out = nr;
    return FEATHER_CRYPTO_OK;
}

FEATHER_COLD_OPT
static void aes_encrypt_block_sw(const uint8_t *rk, uint32_t nr, const uint8_t in[16], uint8_t out[16]) {
    uint8_t s[16];
    for (size_t i = 0u; i < 16u; i++) {
        s[i] = (uint8_t)(in[i] ^ rk[i]);
    }

    for (uint32_t r = 1u; r < nr; r++) {
        uint8_t t[16];
        t[0]  = kAesSbox[s[0]];  t[1]  = kAesSbox[s[5]];  t[2]  = kAesSbox[s[10]]; t[3]  = kAesSbox[s[15]];
        t[4]  = kAesSbox[s[4]];  t[5]  = kAesSbox[s[9]];  t[6]  = kAesSbox[s[14]]; t[7]  = kAesSbox[s[3]];
        t[8]  = kAesSbox[s[8]];  t[9]  = kAesSbox[s[13]]; t[10] = kAesSbox[s[2]];  t[11] = kAesSbox[s[7]];
        t[12] = kAesSbox[s[12]]; t[13] = kAesSbox[s[1]];  t[14] = kAesSbox[s[6]];  t[15] = kAesSbox[s[11]];

        const uint8_t *rkp = rk + r * 16u;
        for (size_t c = 0u; c < 16u; c += 4u) {
            uint8_t a0 = t[c], a1 = t[c + 1u], a2 = t[c + 2u], a3 = t[c + 3u];
            uint8_t xr = (uint8_t)(a0 ^ a1 ^ a2 ^ a3);
            s[c]      = (uint8_t)(a0 ^ xr ^ aes_xtime((uint8_t)(a0 ^ a1)) ^ rkp[c]);
            s[c + 1u] = (uint8_t)(a1 ^ xr ^ aes_xtime((uint8_t)(a1 ^ a2)) ^ rkp[c + 1u]);
            s[c + 2u] = (uint8_t)(a2 ^ xr ^ aes_xtime((uint8_t)(a2 ^ a3)) ^ rkp[c + 2u]);
            s[c + 3u] = (uint8_t)(a3 ^ xr ^ aes_xtime((uint8_t)(a3 ^ a0)) ^ rkp[c + 3u]);
        }
    }

    const uint8_t *last_rk = rk + nr * 16u;
    out[0]  = (uint8_t)(kAesSbox[s[0]]  ^ last_rk[0]);
    out[1]  = (uint8_t)(kAesSbox[s[5]]  ^ last_rk[1]);
    out[2]  = (uint8_t)(kAesSbox[s[10]] ^ last_rk[2]);
    out[3]  = (uint8_t)(kAesSbox[s[15]] ^ last_rk[3]);
    out[4]  = (uint8_t)(kAesSbox[s[4]]  ^ last_rk[4]);
    out[5]  = (uint8_t)(kAesSbox[s[9]]  ^ last_rk[5]);
    out[6]  = (uint8_t)(kAesSbox[s[14]] ^ last_rk[6]);
    out[7]  = (uint8_t)(kAesSbox[s[3]]  ^ last_rk[7]);
    out[8]  = (uint8_t)(kAesSbox[s[8]]  ^ last_rk[8]);
    out[9]  = (uint8_t)(kAesSbox[s[13]] ^ last_rk[9]);
    out[10] = (uint8_t)(kAesSbox[s[2]]  ^ last_rk[10]);
    out[11] = (uint8_t)(kAesSbox[s[7]]  ^ last_rk[11]);
    out[12] = (uint8_t)(kAesSbox[s[12]] ^ last_rk[12]);
    out[13] = (uint8_t)(kAesSbox[s[1]]  ^ last_rk[13]);
    out[14] = (uint8_t)(kAesSbox[s[6]]  ^ last_rk[14]);
    out[15] = (uint8_t)(kAesSbox[s[11]] ^ last_rk[15]);
}

/* =========================================================================
 * AES-GCM Context & Portable SW Fallback (4-bit Shoup GHASH)
 * ========================================================================= */

#define FC_GCM_MAGIC 0x4647434Du

typedef struct {
    uint8_t rk[240];
    uint8_t h_pow[4][16];
    uint32_t nr;
    uint32_t magic;
    uint32_t flags;
    uint32_t reserved;
} fc_aes_gcm_ctx_t;

typedef char fc_assert_gcm_ctx_size[(sizeof(fc_aes_gcm_ctx_t) <= FEATHER_AES_GCM_CTX_SIZE) ? 1 : -1];

static const uint16_t kGhashRed4[16] = {
    0x0000u, 0x1c20u, 0x3840u, 0x2460u, 0x7080u, 0x6ca0u, 0x48c0u, 0x54e0u,
    0xe100u, 0xfd20u, 0xd940u, 0xc560u, 0x9180u, 0x8da0u, 0xa9c0u, 0xb5e0u
};

FEATHER_COLD_OPT
static void ghash_gf128_mul_sw(const uint8_t a[16], const uint8_t b[16], uint8_t out[16]) {
    uint64_t v_hi = fc_load_be64(b);
    uint64_t v_lo = fc_load_be64(b + 8u);
    uint64_t z_hi = 0ULL;
    uint64_t z_lo = 0ULL;

    for (size_t byte_i = 0u; byte_i < 16u; byte_i++) {
        uint8_t byte_val = a[byte_i];
        for (int bit = 7; bit >= 0; bit--) {
            uint64_t mask = -(uint64_t)((byte_val >> bit) & 1u);
            z_hi ^= v_hi & mask;
            z_lo ^= v_lo & mask;
            uint64_t lsb = -(v_lo & 1ULL);
            v_lo = (v_lo >> 1u) | (v_hi << 63u);
            v_hi = (v_hi >> 1u) ^ (lsb & 0xE100000000000000ULL);
        }
    }
    fc_store_be64(out, z_hi);
    fc_store_be64(out + 8u, z_lo);
}

typedef struct {
    uint64_t hi[16];
    uint64_t lo[16];
} fc_ghash_tbl4_t;

FEATHER_COLD_OPT
static void ghash_build_tbl4(fc_ghash_tbl4_t *tbl, const uint8_t h[16]) {
    tbl->hi[0] = 0ULL;
    tbl->lo[0] = 0ULL;
    tbl->hi[8] = fc_load_be64(h);
    tbl->lo[8] = fc_load_be64(h + 8u);

    for (size_t step = 4u; step >= 1u; step >>= 1u) {
        uint64_t p_hi = tbl->hi[step << 1u];
        uint64_t p_lo = tbl->lo[step << 1u];
        uint64_t lsb = -(p_lo & 1ULL);
        tbl->lo[step] = (p_lo >> 1u) | (p_hi << 63u);
        tbl->hi[step] = (p_hi >> 1u) ^ (lsb & 0xE100000000000000ULL);
    }
    for (size_t step = 2u; step < 16u; step <<= 1u) {
        for (size_t j = 1u; j < step; j++) {
            tbl->hi[step + j] = tbl->hi[step] ^ tbl->hi[j];
            tbl->lo[step + j] = tbl->lo[step] ^ tbl->lo[j];
        }
    }
}

FEATHER_COLD_OPT
static void ghash_mul_tbl4(const fc_ghash_tbl4_t *tbl, uint64_t *y_hi, uint64_t *y_lo) {
    uint64_t x[2] = { *y_lo, *y_hi };
    uint64_t z_hi = 0ULL;
    uint64_t z_lo = 0ULL;

    for (int w = 0; w < 2; w++) {
        uint64_t word = x[w];
        for (int i = 0; i < 16; i++) {
            uint64_t nib = (word >> (i * 4)) & 0xFULL;
            uint64_t rem = z_lo & 0xFULL;
            z_lo = (z_lo >> 4u) | (z_hi << 60u);
            z_hi = (z_hi >> 4u) ^ ((uint64_t)kGhashRed4[rem] << 48u);
            z_hi ^= tbl->hi[nib];
            z_lo ^= tbl->lo[nib];
        }
    }
    *y_hi = z_hi;
    *y_lo = z_lo;
}

FEATHER_COLD_OPT
static void ghash_update_sw(const fc_ghash_tbl4_t *tbl, uint64_t *y_hi, uint64_t *y_lo,
                            const uint8_t *data, size_t len) {
    while (len >= 16u) {
        *y_hi ^= fc_load_be64(data);
        *y_lo ^= fc_load_be64(data + 8u);
        ghash_mul_tbl4(tbl, y_hi, y_lo);
        data += 16u;
        len -= 16u;
    }
    if (len > 0u) {
        uint8_t pad[16];
        memset(pad, 0, sizeof(pad));
        memcpy(pad, data, len);
        *y_hi ^= fc_load_be64(pad);
        *y_lo ^= fc_load_be64(pad + 8u);
        ghash_mul_tbl4(tbl, y_hi, y_lo);
    }
}

FEATHER_COLD_OPT
static int32_t aes_gcm_exec_sw(const fc_aes_gcm_ctx_t *ctx, const uint8_t *nonce, size_t nonce_len,
                               const uint8_t *aad, size_t aad_len, const uint8_t *in, size_t len,
                               uint8_t *out, uint8_t *tag_io, int encrypt) {
    fc_ghash_tbl4_t tbl;
    ghash_build_tbl4(&tbl, ctx->h_pow[0]);

    uint8_t j0[16], s0[16];
    if (nonce_len == 12u) {
        memcpy(j0, nonce, 12u);
        j0[12] = 0u; j0[13] = 0u; j0[14] = 0u; j0[15] = 1u;
    } else {
        uint64_t jy_hi = 0ULL, jy_lo = 0ULL;
        ghash_update_sw(&tbl, &jy_hi, &jy_lo, nonce, nonce_len);
        jy_lo ^= (uint64_t)nonce_len * 8ULL;
        ghash_mul_tbl4(&tbl, &jy_hi, &jy_lo);
        fc_store_be64(j0, jy_hi);
        fc_store_be64(j0 + 8u, jy_lo);
    }
    aes_encrypt_block_sw(ctx->rk, ctx->nr, j0, s0);

    uint64_t y_hi = 0ULL, y_lo = 0ULL;
    if (aad_len > 0u) {
        ghash_update_sw(&tbl, &y_hi, &y_lo, aad, aad_len);
    }

    uint8_t ctr[16];
    memcpy(ctr, j0, 16u);
    uint32_t c32 = fc_load_be32(ctr + 12u) + 1u;

    if (!encrypt) {
        if (len > 0u) {
            ghash_update_sw(&tbl, &y_hi, &y_lo, in, len);
        }
        y_hi ^= (uint64_t)aad_len * 8ULL;
        y_lo ^= (uint64_t)len * 8ULL;
        ghash_mul_tbl4(&tbl, &y_hi, &y_lo);

        uint8_t expected[16];
        fc_store_be64(expected, y_hi ^ fc_load_be64(s0));
        fc_store_be64(expected + 8u, y_lo ^ fc_load_be64(s0 + 8u));
        if (!fc_ct_memeq(expected, tag_io, 16u)) {
            return FEATHER_CRYPTO_ERR_AUTH_FAILED;
        }
    }

    size_t off = 0u;
    while (off < len) {
        uint8_t ks[16];
        fc_store_be32(ctr + 12u, c32);
        c32++;
        aes_encrypt_block_sw(ctx->rk, ctx->nr, ctr, ks);
        size_t take = (len - off >= 16u) ? 16u : (len - off);
        for (size_t i = 0u; i < take; i++) {
            out[off + i] = (uint8_t)(in[off + i] ^ ks[i]);
        }
        if (encrypt) {
            if (take == 16u) {
                y_hi ^= fc_load_be64(out + off);
                y_lo ^= fc_load_be64(out + off + 8u);
            } else {
                uint8_t pad[16];
                memset(pad, 0, sizeof(pad));
                memcpy(pad, out + off, take);
                y_hi ^= fc_load_be64(pad);
                y_lo ^= fc_load_be64(pad + 8u);
            }
            ghash_mul_tbl4(&tbl, &y_hi, &y_lo);
        }
        off += take;
    }

    if (encrypt) {
        y_hi ^= (uint64_t)aad_len * 8ULL;
        y_lo ^= (uint64_t)len * 8ULL;
        ghash_mul_tbl4(&tbl, &y_hi, &y_lo);
        fc_store_be64(tag_io, y_hi ^ fc_load_be64(s0));
        fc_store_be64(tag_io + 8u, y_lo ^ fc_load_be64(s0 + 8u));
    }
    return FEATHER_CRYPTO_OK;
}

/* =========================================================================
 * ARMv8 Crypto Extension (AES + PMULL) Hardware Backend
 * ========================================================================= */

#if FEATHER_ARM64_INTRINSICS

FEATHER_TARGET_ARM_CRYPTO_INLINE uint64x2_t arm_bswap128(uint8x16_t v) {
    uint8x16_t r = vrev64q_u8(v);
    return vreinterpretq_u64_u8(vextq_u8(r, r, 8));
}

FEATHER_TARGET_ARM_CRYPTO_INLINE uint64x2_t arm_ghash_prep_h(const uint8_t h_bytes[16]) {
    uint64x2_t h = arm_bswap128(vld1q_u8(h_bytes));
    uint64_t h0 = vgetq_lane_u64(h, 0);
    uint64_t h1 = vgetq_lane_u64(h, 1);
    uint64_t mask = -(h1 >> 63u);
    uint64_t r1 = ((h1 << 1u) | (h0 >> 63u)) ^ (mask & 0xC200000000000000ULL);
    uint64_t r0 = (h0 << 1u) ^ (mask & 1ULL);
    return vcombine_u64(vcreate_u64(r0), vcreate_u64(r1));
}

/* Two-step Montgomery reduction modulo t^128 + t^127 + t^126 + t^121 + 1. */
FEATHER_TARGET_ARM_CRYPTO_INLINE uint64x2_t arm_ghash_reduce(uint64x2_t w_lo, uint64x2_t w_hi) {
    const poly64_t p1 = (poly64_t)0xC200000000000000ULL;
    uint64x2_t r1 = vreinterpretq_u64_p128(vmull_p64((poly64_t)vgetq_lane_u64(w_lo, 0), p1));
    uint64x2_t t1 = veorq_u64(vextq_u64(w_lo, w_lo, 1), r1);
    uint64x2_t r2 = vreinterpretq_u64_p128(vmull_p64((poly64_t)vgetq_lane_u64(t1, 0), p1));
    uint64x2_t t2 = veorq_u64(vextq_u64(t1, t1, 1), r2);
    return veorq_u64(w_hi, t2);
}

FEATHER_TARGET_ARM_CRYPTO_INLINE uint64x2_t arm_ghash_mul1(uint64x2_t y, uint64x2_t h) {
    poly64_t y0 = (poly64_t)vgetq_lane_u64(y, 0);
    poly64_t y1 = (poly64_t)vgetq_lane_u64(y, 1);
    poly64_t h0 = (poly64_t)vgetq_lane_u64(h, 0);
    poly64_t h1 = (poly64_t)vgetq_lane_u64(h, 1);

    uint64x2_t lo = vreinterpretq_u64_p128(vmull_p64(y0, h0));
    uint64x2_t hi = vreinterpretq_u64_p128(vmull_p64(y1, h1));
    uint64x2_t mid = vreinterpretq_u64_p128(vmull_p64((poly64_t)((uint64_t)y0 ^ (uint64_t)y1),
                                                      (poly64_t)((uint64_t)h0 ^ (uint64_t)h1)));
    mid = veorq_u64(mid, veorq_u64(lo, hi));

    uint64x2_t zero = vdupq_n_u64(0ULL);
    return arm_ghash_reduce(veorq_u64(lo, vextq_u64(zero, mid, 1)),
                            veorq_u64(hi, vextq_u64(mid, zero, 1)));
}

FEATHER_TARGET_ARM_CRYPTO_INLINE uint64x2_t arm_ghash_mul4(
    uint64x2_t y, uint64x2_t x0, uint64x2_t x1, uint64x2_t x2, uint64x2_t x3,
    uint64x2_t h1, uint64x2_t h2, uint64x2_t h3, uint64x2_t h4
) {
    uint64x2_t a0 = veorq_u64(y, x0);
    uint64_t a0l = vgetq_lane_u64(a0, 0), a0h = vgetq_lane_u64(a0, 1);
    uint64_t x1l = vgetq_lane_u64(x1, 0), x1h = vgetq_lane_u64(x1, 1);
    uint64_t x2l = vgetq_lane_u64(x2, 0), x2h = vgetq_lane_u64(x2, 1);
    uint64_t x3l = vgetq_lane_u64(x3, 0), x3h = vgetq_lane_u64(x3, 1);

    uint64_t h4l = vgetq_lane_u64(h4, 0), h4h = vgetq_lane_u64(h4, 1);
    uint64_t h3l = vgetq_lane_u64(h3, 0), h3h = vgetq_lane_u64(h3, 1);
    uint64_t h2l = vgetq_lane_u64(h2, 0), h2h = vgetq_lane_u64(h2, 1);
    uint64_t h1l = vgetq_lane_u64(h1, 0), h1h = vgetq_lane_u64(h1, 1);

    uint64x2_t lo  = vreinterpretq_u64_p128(vmull_p64((poly64_t)a0l, (poly64_t)h4l));
    uint64x2_t hi  = vreinterpretq_u64_p128(vmull_p64((poly64_t)a0h, (poly64_t)h4h));
    uint64x2_t kar = vreinterpretq_u64_p128(vmull_p64((poly64_t)(a0l ^ a0h), (poly64_t)(h4l ^ h4h)));

    lo  = veorq_u64(lo,  vreinterpretq_u64_p128(vmull_p64((poly64_t)x1l, (poly64_t)h3l)));
    hi  = veorq_u64(hi,  vreinterpretq_u64_p128(vmull_p64((poly64_t)x1h, (poly64_t)h3h)));
    kar = veorq_u64(kar, vreinterpretq_u64_p128(vmull_p64((poly64_t)(x1l ^ x1h), (poly64_t)(h3l ^ h3h))));

    lo  = veorq_u64(lo,  vreinterpretq_u64_p128(vmull_p64((poly64_t)x2l, (poly64_t)h2l)));
    hi  = veorq_u64(hi,  vreinterpretq_u64_p128(vmull_p64((poly64_t)x2h, (poly64_t)h2h)));
    kar = veorq_u64(kar, vreinterpretq_u64_p128(vmull_p64((poly64_t)(x2l ^ x2h), (poly64_t)(h2l ^ h2h))));

    lo  = veorq_u64(lo,  vreinterpretq_u64_p128(vmull_p64((poly64_t)x3l, (poly64_t)h1l)));
    hi  = veorq_u64(hi,  vreinterpretq_u64_p128(vmull_p64((poly64_t)x3h, (poly64_t)h1h)));
    kar = veorq_u64(kar, vreinterpretq_u64_p128(vmull_p64((poly64_t)(x3l ^ x3h), (poly64_t)(h1l ^ h1h))));

    uint64x2_t mid = veorq_u64(kar, veorq_u64(lo, hi));
    uint64x2_t zero = vdupq_n_u64(0ULL);
    return arm_ghash_reduce(veorq_u64(lo, vextq_u64(zero, mid, 1)),
                            veorq_u64(hi, vextq_u64(mid, zero, 1)));
}

FEATHER_TARGET_ARM_CRYPTO_INLINE uint64x2_t arm_ghash_bytes(
    uint64x2_t y, uint64x2_t h1, uint64x2_t h2, uint64x2_t h3, uint64x2_t h4,
    const uint8_t *data, size_t len
) {
    while (len >= 64u) {
        y = arm_ghash_mul4(y,
                           arm_bswap128(vld1q_u8(data)),
                           arm_bswap128(vld1q_u8(data + 16u)),
                           arm_bswap128(vld1q_u8(data + 32u)),
                           arm_bswap128(vld1q_u8(data + 48u)),
                           h1, h2, h3, h4);
        data += 64u;
        len -= 64u;
    }
    while (len >= 16u) {
        y = arm_ghash_mul1(veorq_u64(y, arm_bswap128(vld1q_u8(data))), h1);
        data += 16u;
        len -= 16u;
    }
    if (len > 0u) {
        uint8_t pad[16];
        memset(pad, 0, sizeof(pad));
        memcpy(pad, data, len);
        y = arm_ghash_mul1(veorq_u64(y, arm_bswap128(vld1q_u8(pad))), h1);
    }
    return y;
}

FEATHER_TARGET_ARM_CRYPTO_INLINE uint8x16_t arm_aes_enc1(const uint8x16_t *rk, uint32_t nr, uint8x16_t s) {
    for (uint32_t r = 0u; r < nr - 1u; r++) {
        s = vaesmcq_u8(vaeseq_u8(s, rk[r]));
    }
    return veorq_u8(vaeseq_u8(s, rk[nr - 1u]), rk[nr]);
}

FEATHER_TARGET_ARM_CRYPTO_INLINE void arm_aes_enc4(
    const uint8x16_t *rk, uint32_t nr,
    uint8x16_t *s0, uint8x16_t *s1, uint8x16_t *s2, uint8x16_t *s3
) {
    uint8x16_t b0 = *s0, b1 = *s1, b2 = *s2, b3 = *s3;
    for (uint32_t r = 0u; r < nr - 1u; r++) {
        uint8x16_t k = rk[r];
        b0 = vaesmcq_u8(vaeseq_u8(b0, k));
        b1 = vaesmcq_u8(vaeseq_u8(b1, k));
        b2 = vaesmcq_u8(vaeseq_u8(b2, k));
        b3 = vaesmcq_u8(vaeseq_u8(b3, k));
    }
    uint8x16_t k_pen = rk[nr - 1u];
    uint8x16_t k_end = rk[nr];
    *s0 = veorq_u8(vaeseq_u8(b0, k_pen), k_end);
    *s1 = veorq_u8(vaeseq_u8(b1, k_pen), k_end);
    *s2 = veorq_u8(vaeseq_u8(b2, k_pen), k_end);
    *s3 = veorq_u8(vaeseq_u8(b3, k_pen), k_end);
}

FEATHER_TARGET_ARM_CRYPTO_INLINE uint8x16_t arm_set_gcm_ctr(uint8x16_t base, uint32_t c32) {
    return vreinterpretq_u8_u32(vsetq_lane_u32(__builtin_bswap32(c32), vreinterpretq_u32_u8(base), 3));
}

FEATHER_TARGET_ARM_CRYPTO
static int32_t arm_aes_gcm_exec_ctx(const fc_aes_gcm_ctx_t *ctx,
                                    const uint8_t *nonce, size_t nonce_len,
                                    const uint8_t *aad, size_t aad_len,
                                    const uint8_t *in, size_t len,
                                    uint8_t *out, uint8_t *tag_io, int encrypt) {
    uint8x16_t rk[15];
    uint32_t nr = ctx->nr;
    for (uint32_t r = 0u; r <= nr; r++) {
        rk[r] = vld1q_u8(ctx->rk + r * 16u);
    }

    uint64x2_t h1 = arm_ghash_prep_h(ctx->h_pow[0]);
    uint64x2_t h2 = arm_ghash_prep_h(ctx->h_pow[1]);
    uint64x2_t h3 = arm_ghash_prep_h(ctx->h_pow[2]);
    uint64x2_t h4 = arm_ghash_prep_h(ctx->h_pow[3]);

    uint8_t j0_bytes[16];
    if (nonce_len == 12u) {
        memcpy(j0_bytes, nonce, 12u);
        j0_bytes[12] = 0u; j0_bytes[13] = 0u; j0_bytes[14] = 0u; j0_bytes[15] = 1u;
    } else {
        uint64x2_t jy = arm_ghash_bytes(vdupq_n_u64(0ULL), h1, h2, h3, h4, nonce, nonce_len);
        uint64x2_t jlen = vcombine_u64(vcreate_u64((uint64_t)nonce_len * 8ULL), vcreate_u64(0ULL));
        jy = arm_ghash_mul1(veorq_u64(jy, jlen), h1);
        vst1q_u8(j0_bytes, vreinterpretq_u8_u64(arm_bswap128(vreinterpretq_u8_u64(jy))));
    }

    uint8x16_t j0 = vld1q_u8(j0_bytes);
    uint8x16_t s0 = arm_aes_enc1(rk, nr, j0);
    uint32_t c32 = fc_load_be32(j0_bytes + 12u) + 1u;

    uint64x2_t y = vdupq_n_u64(0ULL);
    if (aad_len > 0u) {
        y = arm_ghash_bytes(y, h1, h2, h3, h4, aad, aad_len);
    }

    if (!encrypt) {
        /* Authenticate ciphertext completely BEFORE modifying out. */
        if (len > 0u) {
            y = arm_ghash_bytes(y, h1, h2, h3, h4, in, len);
        }
        uint64x2_t len_blk = vcombine_u64(vcreate_u64((uint64_t)len * 8ULL),
                                          vcreate_u64((uint64_t)aad_len * 8ULL));
        y = arm_ghash_mul1(veorq_u64(y, len_blk), h1);

        uint8_t expected[16];
        vst1q_u8(expected, veorq_u8(vreinterpretq_u8_u64(arm_bswap128(vreinterpretq_u8_u64(y))), s0));
        if (!fc_ct_memeq(expected, tag_io, 16u)) {
            return FEATHER_CRYPTO_ERR_AUTH_FAILED;
        }
    }

    size_t off = 0u;
    if (encrypt) {
        while (off + 64u <= len) {
            uint8x16_t k0 = arm_set_gcm_ctr(j0, c32);
            uint8x16_t k1 = arm_set_gcm_ctr(j0, c32 + 1u);
            uint8x16_t k2 = arm_set_gcm_ctr(j0, c32 + 2u);
            uint8x16_t k3 = arm_set_gcm_ctr(j0, c32 + 3u);
            c32 += 4u;
            arm_aes_enc4(rk, nr, &k0, &k1, &k2, &k3);

            uint8x16_t c0 = veorq_u8(vld1q_u8(in + off), k0);
            uint8x16_t c1 = veorq_u8(vld1q_u8(in + off + 16u), k1);
            uint8x16_t c2 = veorq_u8(vld1q_u8(in + off + 32u), k2);
            uint8x16_t c3 = veorq_u8(vld1q_u8(in + off + 48u), k3);

            vst1q_u8(out + off, c0);
            vst1q_u8(out + off + 16u, c1);
            vst1q_u8(out + off + 32u, c2);
            vst1q_u8(out + off + 48u, c3);

            y = arm_ghash_mul4(y, arm_bswap128(c0), arm_bswap128(c1), arm_bswap128(c2), arm_bswap128(c3),
                               h1, h2, h3, h4);
            off += 64u;
        }
    } else {
        while (off + 64u <= len) {
            uint8x16_t k0 = arm_set_gcm_ctr(j0, c32);
            uint8x16_t k1 = arm_set_gcm_ctr(j0, c32 + 1u);
            uint8x16_t k2 = arm_set_gcm_ctr(j0, c32 + 2u);
            uint8x16_t k3 = arm_set_gcm_ctr(j0, c32 + 3u);
            c32 += 4u;
            arm_aes_enc4(rk, nr, &k0, &k1, &k2, &k3);

            vst1q_u8(out + off,       veorq_u8(vld1q_u8(in + off), k0));
            vst1q_u8(out + off + 16u, veorq_u8(vld1q_u8(in + off + 16u), k1));
            vst1q_u8(out + off + 32u, veorq_u8(vld1q_u8(in + off + 32u), k2));
            vst1q_u8(out + off + 48u, veorq_u8(vld1q_u8(in + off + 48u), k3));
            off += 64u;
        }
    }

    while (off + 16u <= len) {
        uint8x16_t ks = arm_aes_enc1(rk, nr, arm_set_gcm_ctr(j0, c32));
        c32++;
        uint8x16_t blk = veorq_u8(vld1q_u8(in + off), ks);
        vst1q_u8(out + off, blk);
        if (encrypt) {
            y = arm_ghash_mul1(veorq_u64(y, arm_bswap128(blk)), h1);
        }
        off += 16u;
    }

    if (off < len) {
        uint8_t ks_bytes[16];
        uint8_t pad[16];
        size_t rem = len - off;
        vst1q_u8(ks_bytes, arm_aes_enc1(rk, nr, arm_set_gcm_ctr(j0, c32)));
        memset(pad, 0, sizeof(pad));
        for (size_t i = 0u; i < rem; i++) {
            uint8_t b = (uint8_t)(in[off + i] ^ ks_bytes[i]);
            out[off + i] = b;
            pad[i] = b;
        }
        if (encrypt) {
            y = arm_ghash_mul1(veorq_u64(y, arm_bswap128(vld1q_u8(pad))), h1);
        }
    }

    if (encrypt) {
        uint64x2_t len_blk = vcombine_u64(vcreate_u64((uint64_t)len * 8ULL),
                                          vcreate_u64((uint64_t)aad_len * 8ULL));
        y = arm_ghash_mul1(veorq_u64(y, len_blk), h1);
        vst1q_u8(tag_io, veorq_u8(vreinterpretq_u8_u64(arm_bswap128(vreinterpretq_u8_u64(y))), s0));
    }
    return FEATHER_CRYPTO_OK;
}

FEATHER_TARGET_ARM_CRYPTO_INLINE uint8x16_t arm_ctr128_vec(uint64_t hi, uint64_t lo) {
    uint64x2_t v = vcombine_u64(vcreate_u64(__builtin_bswap64(hi)), vcreate_u64(__builtin_bswap64(lo)));
    return vreinterpretq_u8_u64(v);
}

FEATHER_TARGET_ARM_CRYPTO
static void arm_aes_ctr_crypt(const uint8_t rk_bytes[240], uint32_t nr,
                              uint8_t iv_inout[16], const uint8_t *in, size_t len, uint8_t *out) {
    uint8x16_t rk[15];
    for (uint32_t r = 0u; r <= nr; r++) {
        rk[r] = vld1q_u8(rk_bytes + r * 16u);
    }

    uint64_t hi = fc_load_be64(iv_inout);
    uint64_t lo = fc_load_be64(iv_inout + 8u);
    size_t off = 0u;

    while (off + 64u <= len) {
        uint8x16_t k0 = arm_ctr128_vec(hi, lo);
        lo += 1ULL; if (lo == 0ULL) hi += 1ULL;
        uint8x16_t k1 = arm_ctr128_vec(hi, lo);
        lo += 1ULL; if (lo == 0ULL) hi += 1ULL;
        uint8x16_t k2 = arm_ctr128_vec(hi, lo);
        lo += 1ULL; if (lo == 0ULL) hi += 1ULL;
        uint8x16_t k3 = arm_ctr128_vec(hi, lo);
        lo += 1ULL; if (lo == 0ULL) hi += 1ULL;

        arm_aes_enc4(rk, nr, &k0, &k1, &k2, &k3);
        vst1q_u8(out + off,       veorq_u8(vld1q_u8(in + off), k0));
        vst1q_u8(out + off + 16u, veorq_u8(vld1q_u8(in + off + 16u), k1));
        vst1q_u8(out + off + 32u, veorq_u8(vld1q_u8(in + off + 32u), k2));
        vst1q_u8(out + off + 48u, veorq_u8(vld1q_u8(in + off + 48u), k3));
        off += 64u;
    }

    while (off + 16u <= len) {
        uint8x16_t ks = arm_aes_enc1(rk, nr, arm_ctr128_vec(hi, lo));
        lo += 1ULL; if (lo == 0ULL) hi += 1ULL;
        vst1q_u8(out + off, veorq_u8(vld1q_u8(in + off), ks));
        off += 16u;
    }

    if (off < len) {
        uint8_t ks[16];
        size_t rem = len - off;
        vst1q_u8(ks, arm_aes_enc1(rk, nr, arm_ctr128_vec(hi, lo)));
        lo += 1ULL; if (lo == 0ULL) hi += 1ULL;
        for (size_t i = 0u; i < rem; i++) {
            out[off + i] = (uint8_t)(in[off + i] ^ ks[i]);
        }
    }

    fc_store_be64(iv_inout, hi);
    fc_store_be64(iv_inout + 8u, lo);
}

#endif /* FEATHER_ARM64_INTRINSICS */

/* =========================================================================
 * x86_64 Hardware Backend (AES-NI + PCLMULQDQ + SSSE3)
 * ========================================================================= */

#if FEATHER_X86_64_INTRINSICS

FEATHER_TARGET_X86_AES_GCM_INLINE __m128i x86_bswap128(__m128i v) {
    const __m128i mask = _mm_set_epi8(0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15);
    return _mm_shuffle_epi8(v, mask);
}

FEATHER_TARGET_X86_AES_GCM_INLINE __m128i x86_ghash_prep_h(const uint8_t h_bytes[16]) {
    uint64_t h1 = fc_load_be64(h_bytes);
    uint64_t h0 = fc_load_be64(h_bytes + 8u);
    uint64_t mask = -(h1 >> 63u);
    uint64_t r1 = ((h1 << 1u) | (h0 >> 63u)) ^ (mask & 0xC200000000000000ULL);
    uint64_t r0 = (h0 << 1u) ^ (mask & 1ULL);
    return _mm_set_epi64x((long long)r1, (long long)r0);
}

FEATHER_TARGET_X86_AES_GCM_INLINE __m128i x86_ghash_reduce(__m128i w_lo, __m128i w_hi) {
    const __m128i poly = _mm_set_epi64x(0LL, (long long)0xC200000000000000ULL);
    __m128i r1 = _mm_clmulepi64_si128(w_lo, poly, 0x00);
    __m128i t1 = _mm_xor_si128(_mm_shuffle_epi32(w_lo, 0x4E), r1);
    __m128i r2 = _mm_clmulepi64_si128(t1, poly, 0x00);
    __m128i t2 = _mm_xor_si128(_mm_shuffle_epi32(t1, 0x4E), r2);
    return _mm_xor_si128(w_hi, t2);
}

FEATHER_TARGET_X86_AES_GCM_INLINE __m128i x86_ghash_mul1(__m128i y, __m128i h) {
    __m128i lo = _mm_clmulepi64_si128(y, h, 0x00);
    __m128i hi = _mm_clmulepi64_si128(y, h, 0x11);
    __m128i yx = _mm_xor_si128(y, _mm_shuffle_epi32(y, 0x4E));
    __m128i hx = _mm_xor_si128(h, _mm_shuffle_epi32(h, 0x4E));
    __m128i mid = _mm_xor_si128(_mm_clmulepi64_si128(yx, hx, 0x00), _mm_xor_si128(lo, hi));
    return x86_ghash_reduce(_mm_xor_si128(lo, _mm_slli_si128(mid, 8)),
                            _mm_xor_si128(hi, _mm_srli_si128(mid, 8)));
}

FEATHER_TARGET_X86_AES_GCM_INLINE __m128i x86_ghash_mul4(
    __m128i y, __m128i x0, __m128i x1, __m128i x2, __m128i x3,
    const __m128i hp[4], const __m128i hpx[4]
) {
    __m128i a0 = _mm_xor_si128(y, x0);
    __m128i lo  = _mm_clmulepi64_si128(a0, hp[3], 0x00);
    __m128i hi  = _mm_clmulepi64_si128(a0, hp[3], 0x11);
    __m128i kar = _mm_clmulepi64_si128(_mm_xor_si128(a0, _mm_shuffle_epi32(a0, 0x4E)), hpx[3], 0x00);

    lo  = _mm_xor_si128(lo,  _mm_clmulepi64_si128(x1, hp[2], 0x00));
    hi  = _mm_xor_si128(hi,  _mm_clmulepi64_si128(x1, hp[2], 0x11));
    kar = _mm_xor_si128(kar, _mm_clmulepi64_si128(_mm_xor_si128(x1, _mm_shuffle_epi32(x1, 0x4E)), hpx[2], 0x00));

    lo  = _mm_xor_si128(lo,  _mm_clmulepi64_si128(x2, hp[1], 0x00));
    hi  = _mm_xor_si128(hi,  _mm_clmulepi64_si128(x2, hp[1], 0x11));
    kar = _mm_xor_si128(kar, _mm_clmulepi64_si128(_mm_xor_si128(x2, _mm_shuffle_epi32(x2, 0x4E)), hpx[1], 0x00));

    lo  = _mm_xor_si128(lo,  _mm_clmulepi64_si128(x3, hp[0], 0x00));
    hi  = _mm_xor_si128(hi,  _mm_clmulepi64_si128(x3, hp[0], 0x11));
    kar = _mm_xor_si128(kar, _mm_clmulepi64_si128(_mm_xor_si128(x3, _mm_shuffle_epi32(x3, 0x4E)), hpx[0], 0x00));

    __m128i mid = _mm_xor_si128(kar, _mm_xor_si128(lo, hi));
    return x86_ghash_reduce(_mm_xor_si128(lo, _mm_slli_si128(mid, 8)),
                            _mm_xor_si128(hi, _mm_srli_si128(mid, 8)));
}

FEATHER_TARGET_X86_AES_GCM_INLINE __m128i x86_ghash_bytes(
    __m128i y, const __m128i hp[4], const __m128i hpx[4],
    const uint8_t *data, size_t len
) {
    while (len >= 64u) {
        __m128i x0 = x86_bswap128(_mm_loadu_si128((const __m128i *)(const void *)(data)));
        __m128i x1 = x86_bswap128(_mm_loadu_si128((const __m128i *)(const void *)(data + 16u)));
        __m128i x2 = x86_bswap128(_mm_loadu_si128((const __m128i *)(const void *)(data + 32u)));
        __m128i x3 = x86_bswap128(_mm_loadu_si128((const __m128i *)(const void *)(data + 48u)));
        y = x86_ghash_mul4(y, x0, x1, x2, x3, hp, hpx);
        data += 64u;
        len -= 64u;
    }
    while (len >= 16u) {
        __m128i x = x86_bswap128(_mm_loadu_si128((const __m128i *)(const void *)data));
        y = x86_ghash_mul1(_mm_xor_si128(y, x), hp[0]);
        data += 16u;
        len -= 16u;
    }
    if (len > 0u) {
        uint8_t pad[16];
        memset(pad, 0, sizeof(pad));
        memcpy(pad, data, len);
        __m128i x = x86_bswap128(_mm_loadu_si128((const __m128i *)(const void *)pad));
        y = x86_ghash_mul1(_mm_xor_si128(y, x), hp[0]);
    }
    return y;
}

#define X86_AES_ENC1(rk, nr, state_var) do { \
    __m128i _s = _mm_xor_si128((state_var), (rk)[0]); \
    for (uint32_t _r = 1u; _r < (nr); _r++) { \
        _s = _mm_aesenc_si128(_s, (rk)[_r]); \
    } \
    (state_var) = _mm_aesenclast_si128(_s, (rk)[(nr)]); \
} while (0)

#define X86_AES_ENC4(rk, nr, s0, s1, s2, s3) do { \
    __m128i _b0 = _mm_xor_si128((s0), (rk)[0]); \
    __m128i _b1 = _mm_xor_si128((s1), (rk)[0]); \
    __m128i _b2 = _mm_xor_si128((s2), (rk)[0]); \
    __m128i _b3 = _mm_xor_si128((s3), (rk)[0]); \
    for (uint32_t _r = 1u; _r < (nr); _r++) { \
        __m128i _k = (rk)[_r]; \
        _b0 = _mm_aesenc_si128(_b0, _k); \
        _b1 = _mm_aesenc_si128(_b1, _k); \
        _b2 = _mm_aesenc_si128(_b2, _k); \
        _b3 = _mm_aesenc_si128(_b3, _k); \
    } \
    __m128i _kend = (rk)[(nr)]; \
    (s0) = _mm_aesenclast_si128(_b0, _kend); \
    (s1) = _mm_aesenclast_si128(_b1, _kend); \
    (s2) = _mm_aesenclast_si128(_b2, _kend); \
    (s3) = _mm_aesenclast_si128(_b3, _kend); \
} while (0)

static inline __m128i x86_set_gcm_ctr(const uint8_t j0_bytes[16], uint32_t c32) {
    uint8_t b[16];
    memcpy(b, j0_bytes, 12u);
    fc_store_be32(b + 12u, c32);
    return _mm_loadu_si128((const __m128i *)(const void *)b);
}

FEATHER_TARGET_X86_AES_GCM
static int32_t x86_aes_gcm_exec_ctx(const fc_aes_gcm_ctx_t *ctx,
                                    const uint8_t *nonce, size_t nonce_len,
                                    const uint8_t *aad, size_t aad_len,
                                    const uint8_t *in, size_t len,
                                    uint8_t *out, uint8_t *tag_io, int encrypt) {
    __m128i rk[15];
    uint32_t nr = ctx->nr;
    for (uint32_t r = 0u; r <= nr; r++) {
        rk[r] = _mm_loadu_si128((const __m128i *)(const void *)(ctx->rk + r * 16u));
    }

    __m128i hp[4], hpx[4];
    for (int i = 0; i < 4; i++) {
        hp[i] = x86_ghash_prep_h(ctx->h_pow[i]);
        hpx[i] = _mm_xor_si128(hp[i], _mm_shuffle_epi32(hp[i], 0x4E));
    }

    uint8_t j0_bytes[16];
    if (nonce_len == 12u) {
        memcpy(j0_bytes, nonce, 12u);
        j0_bytes[12] = 0u; j0_bytes[13] = 0u; j0_bytes[14] = 0u; j0_bytes[15] = 1u;
    } else {
        __m128i jy = x86_ghash_bytes(_mm_setzero_si128(), hp, hpx, nonce, nonce_len);
        __m128i jlen = _mm_set_epi64x(0LL, (long long)((uint64_t)nonce_len * 8ULL));
        jy = x86_ghash_mul1(_mm_xor_si128(jy, jlen), hp[0]);
        _mm_storeu_si128((__m128i *)(void *)j0_bytes, x86_bswap128(jy));
    }

    __m128i s0 = _mm_loadu_si128((const __m128i *)(const void *)j0_bytes);
    X86_AES_ENC1(rk, nr, s0);
    uint32_t c32 = fc_load_be32(j0_bytes + 12u) + 1u;

    __m128i y = _mm_setzero_si128();
    if (aad_len > 0u) {
        y = x86_ghash_bytes(y, hp, hpx, aad, aad_len);
    }

    if (!encrypt) {
        if (len > 0u) {
            y = x86_ghash_bytes(y, hp, hpx, in, len);
        }
        __m128i len_blk = _mm_set_epi64x((long long)((uint64_t)aad_len * 8ULL), (long long)((uint64_t)len * 8ULL));
        y = x86_ghash_mul1(_mm_xor_si128(y, len_blk), hp[0]);

        uint8_t expected[16];
        _mm_storeu_si128((__m128i *)(void *)expected, _mm_xor_si128(x86_bswap128(y), s0));
        if (!fc_ct_memeq(expected, tag_io, 16u)) {
            return FEATHER_CRYPTO_ERR_AUTH_FAILED;
        }
    }

    size_t off = 0u;
    while (off + 64u <= len) {
        __m128i k0 = x86_set_gcm_ctr(j0_bytes, c32);
        __m128i k1 = x86_set_gcm_ctr(j0_bytes, c32 + 1u);
        __m128i k2 = x86_set_gcm_ctr(j0_bytes, c32 + 2u);
        __m128i k3 = x86_set_gcm_ctr(j0_bytes, c32 + 3u);
        c32 += 4u;
        X86_AES_ENC4(rk, nr, k0, k1, k2, k3);

        __m128i c0 = _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off)), k0);
        __m128i c1 = _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off + 16u)), k1);
        __m128i c2 = _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off + 32u)), k2);
        __m128i c3 = _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off + 48u)), k3);

        _mm_storeu_si128((__m128i *)(void *)(out + off), c0);
        _mm_storeu_si128((__m128i *)(void *)(out + off + 16u), c1);
        _mm_storeu_si128((__m128i *)(void *)(out + off + 32u), c2);
        _mm_storeu_si128((__m128i *)(void *)(out + off + 48u), c3);

        if (encrypt) {
            y = x86_ghash_mul4(y, x86_bswap128(c0), x86_bswap128(c1), x86_bswap128(c2), x86_bswap128(c3), hp, hpx);
        }
        off += 64u;
    }

    while (off + 16u <= len) {
        __m128i ks = x86_set_gcm_ctr(j0_bytes, c32);
        X86_AES_ENC1(rk, nr, ks);
        c32++;
        __m128i cb = _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off)), ks);
        _mm_storeu_si128((__m128i *)(void *)(out + off), cb);
        if (encrypt) {
            y = x86_ghash_mul1(_mm_xor_si128(y, x86_bswap128(cb)), hp[0]);
        }
        off += 16u;
    }

    if (off < len) {
        uint8_t ks_bytes[16], pad[16];
        size_t rem = len - off;
        __m128i ks = x86_set_gcm_ctr(j0_bytes, c32);
        X86_AES_ENC1(rk, nr, ks);
        _mm_storeu_si128((__m128i *)(void *)ks_bytes, ks);
        memset(pad, 0, sizeof(pad));
        for (size_t i = 0u; i < rem; i++) {
            uint8_t b = (uint8_t)(in[off + i] ^ ks_bytes[i]);
            out[off + i] = b;
            pad[i] = b;
        }
        if (encrypt) {
            y = x86_ghash_mul1(_mm_xor_si128(y, x86_bswap128(_mm_loadu_si128((const __m128i *)(const void *)pad))), hp[0]);
        }
    }

    if (encrypt) {
        __m128i len_blk = _mm_set_epi64x((long long)((uint64_t)aad_len * 8ULL), (long long)((uint64_t)len * 8ULL));
        y = x86_ghash_mul1(_mm_xor_si128(y, len_blk), hp[0]);
        _mm_storeu_si128((__m128i *)(void *)tag_io, _mm_xor_si128(x86_bswap128(y), s0));
    }
    return FEATHER_CRYPTO_OK;
}

FEATHER_TARGET_X86_AES
static void x86_aes_ctr_crypt(const uint8_t rk_bytes[240], uint32_t nr,
                              uint8_t iv_inout[16], const uint8_t *in, size_t len, uint8_t *out) {
    __m128i rk[15];
    for (uint32_t r = 0u; r <= nr; r++) {
        rk[r] = _mm_loadu_si128((const __m128i *)(const void *)(rk_bytes + r * 16u));
    }

    uint64_t hi = fc_load_be64(iv_inout);
    uint64_t lo = fc_load_be64(iv_inout + 8u);
    size_t off = 0u;

    while (off + 64u <= len) {
        uint8_t cbuf[64];
        for (int b = 0; b < 4; b++) {
            fc_store_be64(cbuf + b * 16, hi);
            fc_store_be64(cbuf + b * 16 + 8, lo);
            lo += 1ULL;
            if (lo == 0ULL) hi += 1ULL;
        }
        __m128i k0 = _mm_loadu_si128((const __m128i *)(const void *)(cbuf));
        __m128i k1 = _mm_loadu_si128((const __m128i *)(const void *)(cbuf + 16));
        __m128i k2 = _mm_loadu_si128((const __m128i *)(const void *)(cbuf + 32));
        __m128i k3 = _mm_loadu_si128((const __m128i *)(const void *)(cbuf + 48));
        X86_AES_ENC4(rk, nr, k0, k1, k2, k3);
        _mm_storeu_si128((__m128i *)(void *)(out + off),
                         _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off)), k0));
        _mm_storeu_si128((__m128i *)(void *)(out + off + 16u),
                         _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off + 16u)), k1));
        _mm_storeu_si128((__m128i *)(void *)(out + off + 32u),
                         _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off + 32u)), k2));
        _mm_storeu_si128((__m128i *)(void *)(out + off + 48u),
                         _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off + 48u)), k3));
        off += 64u;
    }

    while (off + 16u <= len) {
        uint8_t cbuf[16];
        fc_store_be64(cbuf, hi);
        fc_store_be64(cbuf + 8, lo);
        lo += 1ULL;
        if (lo == 0ULL) hi += 1ULL;
        __m128i ks = _mm_loadu_si128((const __m128i *)(const void *)cbuf);
        X86_AES_ENC1(rk, nr, ks);
        _mm_storeu_si128((__m128i *)(void *)(out + off),
                         _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off)), ks));
        off += 16u;
    }

    if (off < len) {
        uint8_t cbuf[16], ks_bytes[16];
        size_t rem = len - off;
        fc_store_be64(cbuf, hi);
        fc_store_be64(cbuf + 8, lo);
        lo += 1ULL;
        if (lo == 0ULL) hi += 1ULL;
        __m128i ks = _mm_loadu_si128((const __m128i *)(const void *)cbuf);
        X86_AES_ENC1(rk, nr, ks);
        _mm_storeu_si128((__m128i *)(void *)ks_bytes, ks);
        for (size_t i = 0u; i < rem; i++) {
            out[off + i] = (uint8_t)(in[off + i] ^ ks_bytes[i]);
        }
    }

    fc_store_be64(iv_inout, hi);
    fc_store_be64(iv_inout + 8u, lo);
}

#undef X86_AES_ENC1
#undef X86_AES_ENC4

#endif /* FEATHER_X86_64_INTRINSICS */

/* =========================================================================
 * Public AES-GCM & AES-CTR Entry Points
 * ========================================================================= */

FEATHER_CRYPTO_API int32_t feather_aes_gcm_key_init(
    void *ctx_buf,
    const uint8_t *key,
    size_t key_len
) {
    if (ctx_buf == NULL || key == NULL) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    fc_aes_gcm_ctx_t local;
    memset(&local, 0, sizeof(local));

    int32_t rc = aes_expand_key(key, key_len, local.rk, &local.nr);
    if (rc != FEATHER_CRYPTO_OK) {
        return rc;
    }

    uint8_t zero[16];
    memset(zero, 0, sizeof(zero));
    aes_encrypt_block_sw(local.rk, local.nr, zero, local.h_pow[0]);
    ghash_gf128_mul_sw(local.h_pow[0], local.h_pow[0], local.h_pow[1]);
    ghash_gf128_mul_sw(local.h_pow[1], local.h_pow[0], local.h_pow[2]);
    ghash_gf128_mul_sw(local.h_pow[2], local.h_pow[0], local.h_pow[3]);
    local.magic = FC_GCM_MAGIC;

    memcpy(ctx_buf, &local, sizeof(local));
    fc_secure_wipe(&local, sizeof(local));
    return FEATHER_CRYPTO_OK;
}

static int32_t fc_aes_gcm_dispatch(
    const void *ctx_buf,
    const uint8_t *nonce, size_t nonce_len,
    const uint8_t *aad, size_t aad_len,
    const uint8_t *in, size_t len,
    uint8_t *out, uint8_t *tag_io, int encrypt
) {
    if (ctx_buf == NULL || nonce == NULL || nonce_len == 0u || tag_io == NULL) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    if ((aad_len > 0u && aad == NULL) || (len > 0u && (in == NULL || out == NULL))) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    /* NIST SP 800-38D limits: P <= 2^39 - 256 bits, A <= 2^64 - 1 bits. */
    if ((uint64_t)len > 0xFFFFFFFE0ULL || (uint64_t)aad_len > 0x1FFFFFFFFFFFFFFFULL) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }

    fc_aes_gcm_ctx_t local_copy;
    const fc_aes_gcm_ctx_t *ctx;
    if ((((uintptr_t)ctx_buf) & 15u) == 0u) {
        ctx = (const fc_aes_gcm_ctx_t *)ctx_buf;
    } else {
        memcpy(&local_copy, ctx_buf, sizeof(local_copy));
        ctx = &local_copy;
    }
    if (ctx->magic != FC_GCM_MAGIC || (ctx->nr != 10u && ctx->nr != 12u && ctx->nr != 14u)) {
        if (ctx == &local_copy) fc_secure_wipe(&local_copy, sizeof(local_copy));
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }

    int32_t rc;
    uint32_t caps = feather_crypto_caps();
#if FEATHER_ARM64_INTRINSICS
    if ((caps & (FEATHER_CAP_ARM_AES | FEATHER_CAP_ARM_PMULL)) == (FEATHER_CAP_ARM_AES | FEATHER_CAP_ARM_PMULL)) {
        rc = arm_aes_gcm_exec_ctx(ctx, nonce, nonce_len, aad, aad_len, in, len, out, tag_io, encrypt);
    } else
#elif FEATHER_X86_64_INTRINSICS
    if ((caps & (FEATHER_CAP_X86_AESNI | FEATHER_CAP_X86_PCLMUL | FEATHER_CAP_X86_SSSE3)) ==
        (FEATHER_CAP_X86_AESNI | FEATHER_CAP_X86_PCLMUL | FEATHER_CAP_X86_SSSE3)) {
        rc = x86_aes_gcm_exec_ctx(ctx, nonce, nonce_len, aad, aad_len, in, len, out, tag_io, encrypt);
    } else
#else
    (void)caps;
#endif
    {
        rc = aes_gcm_exec_sw(ctx, nonce, nonce_len, aad, aad_len, in, len, out, tag_io, encrypt);
    }

    if (ctx == &local_copy) {
        fc_secure_wipe(&local_copy, sizeof(local_copy));
    }
    return rc;
}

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
) {
    return fc_aes_gcm_dispatch(ctx_buf, nonce, nonce_len, aad, aad_len, pt, pt_len, ct_out, tag_out, 1);
}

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
) {
    return fc_aes_gcm_dispatch(ctx_buf, nonce, nonce_len, aad, aad_len, ct, ct_len, pt_out, (uint8_t *)tag_in, 0);
}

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
) {
    fc_aes_gcm_ctx_t ctx;
    int32_t rc = feather_aes_gcm_key_init(&ctx, key, key_len);
    if (rc != FEATHER_CRYPTO_OK) {
        return rc;
    }
    rc = fc_aes_gcm_dispatch(&ctx, nonce, nonce_len, aad, aad_len, pt, pt_len, ct_out, tag_out, 1);
    fc_secure_wipe(&ctx, sizeof(ctx));
    return rc;
}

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
) {
    fc_aes_gcm_ctx_t ctx;
    int32_t rc = feather_aes_gcm_key_init(&ctx, key, key_len);
    if (rc != FEATHER_CRYPTO_OK) {
        return rc;
    }
    rc = fc_aes_gcm_dispatch(&ctx, nonce, nonce_len, aad, aad_len, ct, ct_len, pt_out, (uint8_t *)tag_in, 0);
    fc_secure_wipe(&ctx, sizeof(ctx));
    return rc;
}

FEATHER_COLD_OPT
static void aes_ctr_crypt_sw(const uint8_t rk[240], uint32_t nr,
                             uint8_t iv_inout[16], const uint8_t *in, size_t len, uint8_t *out) {
    uint64_t hi = fc_load_be64(iv_inout);
    uint64_t lo = fc_load_be64(iv_inout + 8u);
    size_t off = 0u;
    while (off < len) {
        uint8_t cbuf[16], ks[16];
        fc_store_be64(cbuf, hi);
        fc_store_be64(cbuf + 8u, lo);
        lo += 1ULL;
        if (lo == 0ULL) hi += 1ULL;
        aes_encrypt_block_sw(rk, nr, cbuf, ks);
        size_t take = (len - off >= 16u) ? 16u : (len - off);
        for (size_t i = 0u; i < take; i++) {
            out[off + i] = (uint8_t)(in[off + i] ^ ks[i]);
        }
        off += take;
    }
    fc_store_be64(iv_inout, hi);
    fc_store_be64(iv_inout + 8u, lo);
}

FEATHER_CRYPTO_API int32_t feather_aes_ctr_crypt(
    const uint8_t *key,
    size_t key_len,
    uint8_t iv_inout[16],
    const uint8_t *in,
    size_t len,
    uint8_t *out
) {
    if (key == NULL || iv_inout == NULL) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    if (len > 0u && (in == NULL || out == NULL)) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    uint8_t rk[240];
    uint32_t nr = 0u;
    int32_t rc = aes_expand_key(key, key_len, rk, &nr);
    if (rc != FEATHER_CRYPTO_OK) {
        return rc;
    }
    if (len == 0u) {
        fc_secure_wipe(rk, sizeof(rk));
        return FEATHER_CRYPTO_OK;
    }

    uint32_t caps = feather_crypto_caps();
#if FEATHER_ARM64_INTRINSICS
    if ((caps & FEATHER_CAP_ARM_AES) != 0u) {
        arm_aes_ctr_crypt(rk, nr, iv_inout, in, len, out);
    } else
#elif FEATHER_X86_64_INTRINSICS
    if ((caps & FEATHER_CAP_X86_AESNI) != 0u) {
        x86_aes_ctr_crypt(rk, nr, iv_inout, in, len, out);
    } else
#else
    (void)caps;
#endif
    {
        aes_ctr_crypt_sw(rk, nr, iv_inout, in, len, out);
    }

    fc_secure_wipe(rk, sizeof(rk));
    return FEATHER_CRYPTO_OK;
}

/* =========================================================================
 * OpenSSH ChaCha20-Poly1305 (64-bit LE Counter, 64-bit BE Seq Nonce)
 * ========================================================================= */

#define CHACHA_QR(a, b, c, d) do { \
    (a) += (b); (d) = fc_rotl32((d) ^ (a), 16u); \
    (c) += (d); (b) = fc_rotl32((b) ^ (c), 12u); \
    (a) += (b); (d) = fc_rotl32((d) ^ (a), 8u);  \
    (c) += (d); (b) = fc_rotl32((b) ^ (c), 7u);  \
} while (0)

static void chacha20_init_state(uint32_t st[16], const uint8_t key32[32], uint64_t seq, uint64_t counter) {
    uint8_t nonce8[8];
    fc_store_be64(nonce8, seq);

    st[0]  = 0x61707865u;
    st[1]  = 0x3320646eu;
    st[2]  = 0x79622d32u;
    st[3]  = 0x6b206574u;
    for (int i = 0; i < 8; i++) {
        st[4 + i] = fc_load_le32(key32 + (size_t)i * 4u);
    }
    st[12] = (uint32_t)(counter & 0xFFFFFFFFULL);
    st[13] = (uint32_t)(counter >> 32u);
    st[14] = fc_load_le32(nonce8 + 0u);
    st[15] = fc_load_le32(nonce8 + 4u);
}

FEATHER_COLD_OPT
static void chacha20_block_sw(const uint32_t st[16], uint8_t out[64]) {
    uint32_t x[16];
    memcpy(x, st, sizeof(x));

    for (int i = 0; i < 10; i++) {
        CHACHA_QR(x[0], x[4], x[8],  x[12]);
        CHACHA_QR(x[1], x[5], x[9],  x[13]);
        CHACHA_QR(x[2], x[6], x[10], x[14]);
        CHACHA_QR(x[3], x[7], x[11], x[15]);
        CHACHA_QR(x[0], x[5], x[10], x[15]);
        CHACHA_QR(x[1], x[6], x[11], x[12]);
        CHACHA_QR(x[2], x[7], x[8],  x[13]);
        CHACHA_QR(x[3], x[4], x[9],  x[14]);
    }
    for (int i = 0; i < 16; i++) {
        fc_store_le32(out + i * 4, x[i] + st[i]);
    }
}

#if FEATHER_ARM64_INTRINSICS

static inline uint32x4_t neon_rotl16(uint32x4_t v) {
    return vreinterpretq_u32_u16(vrev32q_u16(vreinterpretq_u16_u32(v)));
}

static inline uint32x4_t neon_rotl12(uint32x4_t v) {
    return vsriq_n_u32(vshlq_n_u32(v, 12), v, 20);
}

static inline uint32x4_t neon_rotl8(uint32x4_t v, uint8x16_t tbl) {
    return vreinterpretq_u32_u8(vqtbl1q_u8(vreinterpretq_u8_u32(v), tbl));
}

static inline uint32x4_t neon_rotl7(uint32x4_t v) {
    return vsriq_n_u32(vshlq_n_u32(v, 7), v, 25);
}

#define NEON_QR(a, b, c, d, tbl8) do { \
    (a) = vaddq_u32((a), (b)); (d) = neon_rotl16(veorq_u32((d), (a))); \
    (c) = vaddq_u32((c), (d)); (b) = neon_rotl12(veorq_u32((b), (c))); \
    (a) = vaddq_u32((a), (b)); (d) = neon_rotl8(veorq_u32((d), (a)), (tbl8)); \
    (c) = vaddq_u32((c), (d)); (b) = neon_rotl7(veorq_u32((b), (c)));  \
} while (0)

static inline void neon_xor_transpose4(uint32x4_t r0, uint32x4_t r1, uint32x4_t r2, uint32x4_t r3,
                                       const uint8_t *in, uint8_t *out, size_t col_off) {
    uint32x4_t t0 = vtrn1q_u32(r0, r1);
    uint32x4_t t1 = vtrn2q_u32(r0, r1);
    uint32x4_t t2 = vtrn1q_u32(r2, r3);
    uint32x4_t t3 = vtrn2q_u32(r2, r3);

    uint8x16_t b0 = vreinterpretq_u8_u64(vtrn1q_u64(vreinterpretq_u64_u32(t0), vreinterpretq_u64_u32(t2)));
    uint8x16_t b1 = vreinterpretq_u8_u64(vtrn1q_u64(vreinterpretq_u64_u32(t1), vreinterpretq_u64_u32(t3)));
    uint8x16_t b2 = vreinterpretq_u8_u64(vtrn2q_u64(vreinterpretq_u64_u32(t0), vreinterpretq_u64_u32(t2)));
    uint8x16_t b3 = vreinterpretq_u8_u64(vtrn2q_u64(vreinterpretq_u64_u32(t1), vreinterpretq_u64_u32(t3)));

    vst1q_u8(out + col_off + 0u,   veorq_u8(vld1q_u8(in + col_off + 0u),   b0));
    vst1q_u8(out + col_off + 64u,  veorq_u8(vld1q_u8(in + col_off + 64u),  b1));
    vst1q_u8(out + col_off + 128u, veorq_u8(vld1q_u8(in + col_off + 128u), b2));
    vst1q_u8(out + col_off + 192u, veorq_u8(vld1q_u8(in + col_off + 192u), b3));
}

FEATHER_NOINLINE
static size_t chacha20_xor_neon4(const uint32_t init[16], uint64_t *counter_io,
                                 const uint8_t *in, size_t len, uint8_t *out) {
    static const uint8_t kRotl8Tbl[16] = {
        3, 0, 1, 2,  7, 4, 5, 6,  11, 8, 9, 10,  15, 12, 13, 14
    };
    uint8x16_t tbl8 = vld1q_u8(kRotl8Tbl);
    uint64_t ctr = *counter_io;
    size_t off = 0u;

    /*
     * Only the 16 working state vectors x0..x15 + tbl8 stay live across the
     * 10 double-rounds (17 of 32 NEON registers), avoiding register spills.
     */
    while (off + 256u <= len) {
        uint32_t c_lo[4] = {
            (uint32_t)(ctr), (uint32_t)(ctr + 1ULL),
            (uint32_t)(ctr + 2ULL), (uint32_t)(ctr + 3ULL)
        };
        uint32_t c_hi[4] = {
            (uint32_t)(ctr >> 32u), (uint32_t)((ctr + 1ULL) >> 32u),
            (uint32_t)((ctr + 2ULL) >> 32u), (uint32_t)((ctr + 3ULL) >> 32u)
        };
        ctr += 4ULL;

        uint32x4_t x0  = vdupq_n_u32(init[0]);
        uint32x4_t x1  = vdupq_n_u32(init[1]);
        uint32x4_t x2  = vdupq_n_u32(init[2]);
        uint32x4_t x3  = vdupq_n_u32(init[3]);
        uint32x4_t x4  = vdupq_n_u32(init[4]);
        uint32x4_t x5  = vdupq_n_u32(init[5]);
        uint32x4_t x6  = vdupq_n_u32(init[6]);
        uint32x4_t x7  = vdupq_n_u32(init[7]);
        uint32x4_t x8  = vdupq_n_u32(init[8]);
        uint32x4_t x9  = vdupq_n_u32(init[9]);
        uint32x4_t x10 = vdupq_n_u32(init[10]);
        uint32x4_t x11 = vdupq_n_u32(init[11]);
        uint32x4_t x12 = vld1q_u32(c_lo);
        uint32x4_t x13 = vld1q_u32(c_hi);
        uint32x4_t x14 = vdupq_n_u32(init[14]);
        uint32x4_t x15 = vdupq_n_u32(init[15]);

        for (int r = 0; r < 10; r++) {
            NEON_QR(x0, x4, x8,  x12, tbl8);
            NEON_QR(x1, x5, x9,  x13, tbl8);
            NEON_QR(x2, x6, x10, x14, tbl8);
            NEON_QR(x3, x7, x11, x15, tbl8);
            NEON_QR(x0, x5, x10, x15, tbl8);
            NEON_QR(x1, x6, x11, x12, tbl8);
            NEON_QR(x2, x7, x8,  x13, tbl8);
            NEON_QR(x3, x4, x9,  x14, tbl8);
        }

        neon_xor_transpose4(vaddq_u32(x0, vdupq_n_u32(init[0])),   vaddq_u32(x1, vdupq_n_u32(init[1])),
                            vaddq_u32(x2, vdupq_n_u32(init[2])),   vaddq_u32(x3, vdupq_n_u32(init[3])),
                            in + off, out + off, 0u);
        neon_xor_transpose4(vaddq_u32(x4, vdupq_n_u32(init[4])),   vaddq_u32(x5, vdupq_n_u32(init[5])),
                            vaddq_u32(x6, vdupq_n_u32(init[6])),   vaddq_u32(x7, vdupq_n_u32(init[7])),
                            in + off, out + off, 16u);
        neon_xor_transpose4(vaddq_u32(x8, vdupq_n_u32(init[8])),   vaddq_u32(x9, vdupq_n_u32(init[9])),
                            vaddq_u32(x10, vdupq_n_u32(init[10])), vaddq_u32(x11, vdupq_n_u32(init[11])),
                            in + off, out + off, 32u);
        neon_xor_transpose4(vaddq_u32(x12, vld1q_u32(c_lo)),       vaddq_u32(x13, vld1q_u32(c_hi)),
                            vaddq_u32(x14, vdupq_n_u32(init[14])), vaddq_u32(x15, vdupq_n_u32(init[15])),
                            in + off, out + off, 48u);
        off += 256u;
    }

    *counter_io = ctr;
    return off;
}

#undef NEON_QR
#endif /* FEATHER_ARM64_INTRINSICS */

#if FEATHER_X86_64_INTRINSICS

static inline __m128i sse2_rotl32(__m128i v, int n) {
    return _mm_or_si128(_mm_slli_epi32(v, n), _mm_srli_epi32(v, 32 - n));
}

#define SSE2_QR(a, b, c, d) do { \
    (a) = _mm_add_epi32((a), (b)); (d) = sse2_rotl32(_mm_xor_si128((d), (a)), 16); \
    (c) = _mm_add_epi32((c), (d)); (b) = sse2_rotl32(_mm_xor_si128((b), (c)), 12); \
    (a) = _mm_add_epi32((a), (b)); (d) = sse2_rotl32(_mm_xor_si128((d), (a)), 8);  \
    (c) = _mm_add_epi32((c), (d)); (b) = sse2_rotl32(_mm_xor_si128((b), (c)), 7);  \
} while (0)

static inline void sse2_xor_transpose4(__m128i r0, __m128i r1, __m128i r2, __m128i r3,
                                       const uint8_t *in, uint8_t *out, size_t col_off) {
    __m128i t0 = _mm_unpacklo_epi32(r0, r1);
    __m128i t1 = _mm_unpackhi_epi32(r0, r1);
    __m128i t2 = _mm_unpacklo_epi32(r2, r3);
    __m128i t3 = _mm_unpackhi_epi32(r2, r3);

    __m128i b0 = _mm_unpacklo_epi64(t0, t2);
    __m128i b1 = _mm_unpackhi_epi64(t0, t2);
    __m128i b2 = _mm_unpacklo_epi64(t1, t3);
    __m128i b3 = _mm_unpackhi_epi64(t1, t3);

    _mm_storeu_si128((__m128i *)(void *)(out + col_off + 0u),
                     _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + col_off + 0u)), b0));
    _mm_storeu_si128((__m128i *)(void *)(out + col_off + 64u),
                     _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + col_off + 64u)), b1));
    _mm_storeu_si128((__m128i *)(void *)(out + col_off + 128u),
                     _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + col_off + 128u)), b2));
    _mm_storeu_si128((__m128i *)(void *)(out + col_off + 192u),
                     _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + col_off + 192u)), b3));
}

FEATHER_NOINLINE
static size_t chacha20_xor_sse2_4(const uint32_t init[16], uint64_t *counter_io,
                                  const uint8_t *in, size_t len, uint8_t *out) {
    uint64_t ctr = *counter_io;
    size_t off = 0u;

    while (off + 256u <= len) {
        __m128i i12 = _mm_set_epi32((int)(uint32_t)(ctr + 3ULL), (int)(uint32_t)(ctr + 2ULL),
                                    (int)(uint32_t)(ctr + 1ULL), (int)(uint32_t)(ctr));
        __m128i i13 = _mm_set_epi32((int)(uint32_t)((ctr + 3ULL) >> 32u), (int)(uint32_t)((ctr + 2ULL) >> 32u),
                                    (int)(uint32_t)((ctr + 1ULL) >> 32u), (int)(uint32_t)(ctr >> 32u));
        ctr += 4ULL;

        __m128i x0  = _mm_set1_epi32((int)init[0]);
        __m128i x1  = _mm_set1_epi32((int)init[1]);
        __m128i x2  = _mm_set1_epi32((int)init[2]);
        __m128i x3  = _mm_set1_epi32((int)init[3]);
        __m128i x4  = _mm_set1_epi32((int)init[4]);
        __m128i x5  = _mm_set1_epi32((int)init[5]);
        __m128i x6  = _mm_set1_epi32((int)init[6]);
        __m128i x7  = _mm_set1_epi32((int)init[7]);
        __m128i x8  = _mm_set1_epi32((int)init[8]);
        __m128i x9  = _mm_set1_epi32((int)init[9]);
        __m128i x10 = _mm_set1_epi32((int)init[10]);
        __m128i x11 = _mm_set1_epi32((int)init[11]);
        __m128i x12 = i12;
        __m128i x13 = i13;
        __m128i x14 = _mm_set1_epi32((int)init[14]);
        __m128i x15 = _mm_set1_epi32((int)init[15]);

        for (int r = 0; r < 10; r++) {
            SSE2_QR(x0, x4, x8,  x12);
            SSE2_QR(x1, x5, x9,  x13);
            SSE2_QR(x2, x6, x10, x14);
            SSE2_QR(x3, x7, x11, x15);
            SSE2_QR(x0, x5, x10, x15);
            SSE2_QR(x1, x6, x11, x12);
            SSE2_QR(x2, x7, x8,  x13);
            SSE2_QR(x3, x4, x9,  x14);
        }

        sse2_xor_transpose4(_mm_add_epi32(x0, _mm_set1_epi32((int)init[0])),
                            _mm_add_epi32(x1, _mm_set1_epi32((int)init[1])),
                            _mm_add_epi32(x2, _mm_set1_epi32((int)init[2])),
                            _mm_add_epi32(x3, _mm_set1_epi32((int)init[3])),
                            in + off, out + off, 0u);
        sse2_xor_transpose4(_mm_add_epi32(x4, _mm_set1_epi32((int)init[4])),
                            _mm_add_epi32(x5, _mm_set1_epi32((int)init[5])),
                            _mm_add_epi32(x6, _mm_set1_epi32((int)init[6])),
                            _mm_add_epi32(x7, _mm_set1_epi32((int)init[7])),
                            in + off, out + off, 16u);
        sse2_xor_transpose4(_mm_add_epi32(x8, _mm_set1_epi32((int)init[8])),
                            _mm_add_epi32(x9, _mm_set1_epi32((int)init[9])),
                            _mm_add_epi32(x10, _mm_set1_epi32((int)init[10])),
                            _mm_add_epi32(x11, _mm_set1_epi32((int)init[11])),
                            in + off, out + off, 32u);
        sse2_xor_transpose4(_mm_add_epi32(x12, i12),
                            _mm_add_epi32(x13, i13),
                            _mm_add_epi32(x14, _mm_set1_epi32((int)init[14])),
                            _mm_add_epi32(x15, _mm_set1_epi32((int)init[15])),
                            in + off, out + off, 48u);
        off += 256u;
    }

    *counter_io = ctr;
    return off;
}

#undef SSE2_QR
#endif /* FEATHER_X86_64_INTRINSICS */

static void chacha20_xor_stream(const uint8_t key32[32], uint64_t seq, uint64_t counter,
                                const uint8_t *in, size_t len, uint8_t *out) {
    if (len == 0u) {
        return;
    }
    uint32_t st[16];
    chacha20_init_state(st, key32, seq, counter);
    size_t off = 0u;

#if FEATHER_ARM64_INTRINSICS
    if (len >= 256u && (feather_crypto_caps() & FEATHER_CAP_ARM_NEON) != 0u) {
        off = chacha20_xor_neon4(st, &counter, in, len, out);
    }
#elif FEATHER_X86_64_INTRINSICS
    if (len >= 256u) {
        off = chacha20_xor_sse2_4(st, &counter, in, len, out);
    }
#endif

    while (off < len) {
        uint8_t ks[64];
        st[12] = (uint32_t)(counter & 0xFFFFFFFFULL);
        st[13] = (uint32_t)(counter >> 32u);
        counter += 1ULL;
        chacha20_block_sw(st, ks);
        size_t take = (len - off >= 64u) ? 64u : (len - off);
        for (size_t i = 0u; i < take; i++) {
            out[off + i] = (uint8_t)(in[off + i] ^ ks[i]);
        }
        off += take;
    }
    fc_secure_wipe(st, sizeof(st));
}

/* =========================================================================
 * Poly1305 (64-bit __uint128_t + Portable 32-bit Donna Radix-2^26 Fallback)
 * ========================================================================= */

#if !defined(__SIZEOF_INT128__) || defined(FEATHER_CRYPTO_TEST_HOOKS)
static void poly1305_mac_32(const uint8_t key32[32], const uint8_t *msg, size_t len, uint8_t tag[16]) {
    uint32_t r0 = (fc_load_le32(key32 + 0u))        & 0x3ffffffu;
    uint32_t r1 = (fc_load_le32(key32 + 3u) >> 2u)  & 0x3ffff03u;
    uint32_t r2 = (fc_load_le32(key32 + 6u) >> 4u)  & 0x3ffc0ffu;
    uint32_t r3 = (fc_load_le32(key32 + 9u) >> 6u)  & 0x3f03fffu;
    uint32_t r4 = (fc_load_le32(key32 + 12u) >> 8u) & 0x00fffffu;

    uint32_t s1 = r1 * 5u, s2 = r2 * 5u, s3 = r3 * 5u, s4 = r4 * 5u;
    uint32_t h0 = 0u, h1 = 0u, h2 = 0u, h3 = 0u, h4 = 0u;

    while (len > 0u) {
        uint8_t block[16];
        const uint8_t *bp;
        uint32_t hibit;
        if (len >= 16u) {
            bp = msg;
            hibit = (1u << 24u);
            msg += 16u;
            len -= 16u;
        } else {
            memset(block, 0, sizeof(block));
            memcpy(block, msg, len);
            block[len] = 1u;
            bp = block;
            hibit = 0u;
            len = 0u;
        }

        h0 += (fc_load_le32(bp + 0u))        & 0x3ffffffu;
        h1 += (fc_load_le32(bp + 3u) >> 2u)  & 0x3ffffffu;
        h2 += (fc_load_le32(bp + 6u) >> 4u)  & 0x3ffffffu;
        h3 += (fc_load_le32(bp + 9u) >> 6u)  & 0x3ffffffu;
        h4 += (fc_load_le32(bp + 12u) >> 8u) | hibit;

        uint64_t d0 = (uint64_t)h0 * r0 + (uint64_t)h1 * s4 + (uint64_t)h2 * s3 + (uint64_t)h3 * s2 + (uint64_t)h4 * s1;
        uint64_t d1 = (uint64_t)h0 * r1 + (uint64_t)h1 * r0 + (uint64_t)h2 * s4 + (uint64_t)h3 * s3 + (uint64_t)h4 * s2;
        uint64_t d2 = (uint64_t)h0 * r2 + (uint64_t)h1 * r1 + (uint64_t)h2 * r0 + (uint64_t)h3 * s4 + (uint64_t)h4 * s3;
        uint64_t d3 = (uint64_t)h0 * r3 + (uint64_t)h1 * r2 + (uint64_t)h2 * r1 + (uint64_t)h3 * r0 + (uint64_t)h4 * s4;
        uint64_t d4 = (uint64_t)h0 * r4 + (uint64_t)h1 * r3 + (uint64_t)h2 * r2 + (uint64_t)h3 * r1 + (uint64_t)h4 * r0;

        uint32_t c;
        c = (uint32_t)(d0 >> 26u); h0 = (uint32_t)d0 & 0x3ffffffu; d1 += c;
        c = (uint32_t)(d1 >> 26u); h1 = (uint32_t)d1 & 0x3ffffffu; d2 += c;
        c = (uint32_t)(d2 >> 26u); h2 = (uint32_t)d2 & 0x3ffffffu; d3 += c;
        c = (uint32_t)(d3 >> 26u); h3 = (uint32_t)d3 & 0x3ffffffu; d4 += c;
        c = (uint32_t)(d4 >> 26u); h4 = (uint32_t)d4 & 0x3ffffffu; h0 += c * 5u;
        c = h0 >> 26u;             h0 &= 0x3ffffffu;               h1 += c;
    }

    uint32_t c;
    c = h1 >> 26u; h1 &= 0x3ffffffu; h2 += c;
    c = h2 >> 26u; h2 &= 0x3ffffffu; h3 += c;
    c = h3 >> 26u; h3 &= 0x3ffffffu; h4 += c;
    c = h4 >> 26u; h4 &= 0x3ffffffu; h0 += c * 5u;
    c = h0 >> 26u; h0 &= 0x3ffffffu; h1 += c;

    uint32_t g0 = h0 + 5u; c = g0 >> 26u; g0 &= 0x3ffffffu;
    uint32_t g1 = h1 + c;  c = g1 >> 26u; g1 &= 0x3ffffffu;
    uint32_t g2 = h2 + c;  c = g2 >> 26u; g2 &= 0x3ffffffu;
    uint32_t g3 = h3 + c;  c = g3 >> 26u; g3 &= 0x3ffffffu;
    uint32_t g4 = h4 + c - (1u << 26u);

    uint32_t mask = (g4 >> 31u) - 1u;
    h0 = (h0 & ~mask) | (g0 & mask);
    h1 = (h1 & ~mask) | (g1 & mask);
    h2 = (h2 & ~mask) | (g2 & mask);
    h3 = (h3 & ~mask) | (g3 & mask);
    h4 = (h4 & ~mask) | (g4 & mask);

    h0 = (h0)       | (h1 << 26u);
    h1 = (h1 >> 6u) | (h2 << 20u);
    h2 = (h2 >> 12u)| (h3 << 14u);
    h3 = (h3 >> 18u)| (h4 << 8u);

    uint64_t f;
    f = (uint64_t)h0 + fc_load_le32(key32 + 16u);              h0 = (uint32_t)f;
    f = (uint64_t)h1 + fc_load_le32(key32 + 20u) + (f >> 32u); h1 = (uint32_t)f;
    f = (uint64_t)h2 + fc_load_le32(key32 + 24u) + (f >> 32u); h2 = (uint32_t)f;
    f = (uint64_t)h3 + fc_load_le32(key32 + 28u) + (f >> 32u); h3 = (uint32_t)f;

    fc_store_le32(tag + 0u,  h0);
    fc_store_le32(tag + 4u,  h1);
    fc_store_le32(tag + 8u,  h2);
    fc_store_le32(tag + 12u, h3);
}
#endif

#if defined(__SIZEOF_INT128__)
FEATHER_NOINLINE
static void poly1305_mac_64(const uint8_t key32[32], const uint8_t *msg, size_t len, uint8_t tag[16]) {
    typedef unsigned __int128 fc_u128;

    uint64_t r0 = fc_load_le64(key32 + 0u) & 0x0ffffffc0fffffffULL;
    uint64_t r1 = fc_load_le64(key32 + 8u) & 0x0ffffffc0ffffffcULL;
    uint64_t s1 = r1 + (r1 >> 2u);

    uint64_t h0 = 0ULL, h1 = 0ULL, h2 = 0ULL;

    while (len > 0u) {
        uint8_t block[16];
        uint64_t m0, m1, hibit;
        if (len >= 16u) {
            m0 = fc_load_le64(msg);
            m1 = fc_load_le64(msg + 8u);
            hibit = 1ULL;
            msg += 16u;
            len -= 16u;
        } else {
            memset(block, 0, sizeof(block));
            memcpy(block, msg, len);
            block[len] = 1u;
            m0 = fc_load_le64(block);
            m1 = fc_load_le64(block + 8u);
            hibit = 0ULL;
            len = 0u;
        }

        fc_u128 acc = (fc_u128)h0 + m0;
        h0 = (uint64_t)acc;
        acc = (fc_u128)h1 + m1 + (uint64_t)(acc >> 64u);
        h1 = (uint64_t)acc;
        h2 += hibit + (uint64_t)(acc >> 64u);

        fc_u128 d0 = (fc_u128)h0 * r0 + (fc_u128)h1 * s1;
        fc_u128 d1 = (fc_u128)h0 * r1 + (fc_u128)h1 * r0 + (fc_u128)h2 * s1;
        uint64_t d2 = h2 * r0;

        h0 = (uint64_t)d0;
        d1 += (d0 >> 64u);
        h1 = (uint64_t)d1;
        d2 += (uint64_t)(d1 >> 64u);

        uint64_t carry = (d2 >> 2u) * 5ULL;
        h2 = d2 & 3ULL;

        acc = (fc_u128)h0 + carry;
        h0 = (uint64_t)acc;
        acc = (fc_u128)h1 + (uint64_t)(acc >> 64u);
        h1 = (uint64_t)acc;
        h2 += (uint64_t)(acc >> 64u);
    }

    uint64_t carry = (h2 >> 2u) * 5ULL;
    h2 &= 3ULL;
    fc_u128 acc = (fc_u128)h0 + carry;
    h0 = (uint64_t)acc;
    acc = (fc_u128)h1 + (uint64_t)(acc >> 64u);
    h1 = (uint64_t)acc;
    h2 += (uint64_t)(acc >> 64u);

    fc_u128 g0 = (fc_u128)h0 + 5ULL;
    fc_u128 g1 = (fc_u128)h1 + (uint64_t)(g0 >> 64u);
    uint64_t g2 = h2 + (uint64_t)(g1 >> 64u);
    uint64_t mask = -(g2 >> 2u);
    h0 = (h0 & ~mask) | ((uint64_t)g0 & mask);
    h1 = (h1 & ~mask) | ((uint64_t)g1 & mask);

    uint64_t pad0 = fc_load_le64(key32 + 16u);
    uint64_t pad1 = fc_load_le64(key32 + 24u);
    fc_u128 f0 = (fc_u128)h0 + pad0;
    uint64_t f1 = h1 + pad1 + (uint64_t)(f0 >> 64u);
    fc_store_le64(tag + 0u, (uint64_t)f0);
    fc_store_le64(tag + 8u, f1);
}
#endif

static void poly1305_mac(const uint8_t key32[32], const uint8_t *msg, size_t len, uint8_t tag[16]) {
#if defined(__SIZEOF_INT128__)
    poly1305_mac_64(key32, msg, len, tag);
#else
    poly1305_mac_32(key32, msg, len, tag);
#endif
}

#ifdef FEATHER_CRYPTO_TEST_HOOKS
void feather_crypto_test_poly1305_32(const uint8_t key32[32], const uint8_t *msg, size_t len, uint8_t tag[16]) {
    poly1305_mac_32(key32, msg, len, tag);
}
#endif

FEATHER_CRYPTO_API int32_t feather_chacha20_poly1305_encrypt(
    const uint8_t key64[64],
    uint64_t seq,
    const uint8_t *pt,
    size_t pt_len,
    uint8_t *out_ct_tag
) {
    if (key64 == NULL || pt == NULL || out_ct_tag == NULL || pt_len < 4u) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }

    uint32_t st[16];
    uint8_t blk[64];

    chacha20_init_state(st, key64 + 32u, seq, 0ULL);
    chacha20_block_sw(st, blk);
    for (size_t i = 0u; i < 4u; i++) {
        out_ct_tag[i] = (uint8_t)(pt[i] ^ blk[i]);
    }

    chacha20_init_state(st, key64, seq, 0ULL);
    chacha20_block_sw(st, blk);

    if (pt_len > 4u) {
        chacha20_xor_stream(key64, seq, 1ULL, pt + 4u, pt_len - 4u, out_ct_tag + 4u);
    }

    poly1305_mac(blk, out_ct_tag, pt_len, out_ct_tag + pt_len);

    fc_secure_wipe(st, sizeof(st));
    fc_secure_wipe(blk, sizeof(blk));
    return FEATHER_CRYPTO_OK;
}

FEATHER_CRYPTO_API int32_t feather_chacha20_poly1305_decrypt(
    const uint8_t key64[64],
    uint64_t seq,
    const uint8_t *ct_tag,
    size_t ct_len,
    uint8_t *out_pt
) {
    if (key64 == NULL || ct_tag == NULL || out_pt == NULL || ct_len < 4u) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }

    uint32_t st[16];
    uint8_t blk[64];
    uint8_t expected_tag[16];

    chacha20_init_state(st, key64, seq, 0ULL);
    chacha20_block_sw(st, blk);
    poly1305_mac(blk, ct_tag, ct_len, expected_tag);

    int ok = fc_ct_memeq(expected_tag, ct_tag + ct_len, 16u);
    if (!ok) {
        fc_secure_wipe(st, sizeof(st));
        fc_secure_wipe(blk, sizeof(blk));
        return FEATHER_CRYPTO_ERR_AUTH_FAILED;
    }

    chacha20_init_state(st, key64 + 32u, seq, 0ULL);
    chacha20_block_sw(st, blk);
    for (size_t i = 0u; i < 4u; i++) {
        out_pt[i] = (uint8_t)(ct_tag[i] ^ blk[i]);
    }
    fc_secure_wipe(st, sizeof(st));
    fc_secure_wipe(blk, sizeof(blk));

    if (ct_len > 4u) {
        chacha20_xor_stream(key64, seq, 1ULL, ct_tag + 4u, ct_len - 4u, out_pt + 4u);
    }
    return FEATHER_CRYPTO_OK;
}

FEATHER_CRYPTO_API uint32_t feather_chacha20_poly1305_decrypt_len(
    const uint8_t key64[64],
    uint64_t seq,
    const uint8_t enc_len4[4]
) {
    if (key64 == NULL || enc_len4 == NULL) {
        return 0u;
    }
    uint32_t st[16];
    uint8_t blk[64];
    uint8_t dec[4];
    chacha20_init_state(st, key64 + 32u, seq, 0ULL);
    chacha20_block_sw(st, blk);
    for (size_t i = 0u; i < 4u; i++) {
        dec[i] = (uint8_t)(enc_len4[i] ^ blk[i]);
    }
    uint32_t result = fc_load_be32(dec);
    fc_secure_wipe(st, sizeof(st));
    fc_secure_wipe(blk, sizeof(blk));
    return result;
}

/* =========================================================================
 * SHA-256 (Standalone Self-Contained + ARMv8 HW Dispatch) & HMAC-SHA256
 * ========================================================================= */

#if defined(FEATHER_CRYPTO_STANDALONE) && FEATHER_CRYPTO_STANDALONE

static const uint32_t kFcSha256K[64] = {
    0x428a2f98u, 0x71374491u, 0xb5c0fbcfu, 0xe9b5dba5u,
    0x3956c25bu, 0x59f111f1u, 0x923f82a4u, 0xab1c5ed5u,
    0xd807aa98u, 0x12835b01u, 0x243185beu, 0x550c7dc3u,
    0x72be5d74u, 0x80deb1feu, 0x9bdc06a7u, 0xc19bf174u,
    0xe49b69c1u, 0xefbe4786u, 0x0fc19dc6u, 0x240ca1ccu,
    0x2de92c6fu, 0x4a7484aau, 0x5cb0a9dcu, 0x76f988dau,
    0x983e5152u, 0xa831c66du, 0xb00327c8u, 0xbf597fc7u,
    0xc6e00bf3u, 0xd5a79147u, 0x06ca6351u, 0x14292967u,
    0x27b70a85u, 0x2e1b2138u, 0x4d2c6dfcu, 0x53380d13u,
    0x650a7354u, 0x766a0abbu, 0x81c2c92eu, 0x92722c85u,
    0xa2bfe8a1u, 0xa81a664bu, 0xc24b8b70u, 0xc76c51a3u,
    0xd192e819u, 0xd6990624u, 0xf40e3585u, 0x106aa070u,
    0x19a4c116u, 0x1e376c08u, 0x2748774cu, 0x34b0bcb5u,
    0x391c0cb3u, 0x4ed8aa4au, 0x5b9cca4fu, 0x682e6ff3u,
    0x748f82eeu, 0x78a5636fu, 0x84c87814u, 0x8cc70208u,
    0x90befffau, 0xa4506cebu, 0xbef9a3f7u, 0xc67178f2u
};

typedef struct {
    uint32_t state[8];
    uint64_t total_bytes;
    uint8_t block[64];
    size_t block_len;
} fc_sha256_ctx_t;

FEATHER_COLD_OPT
static void fc_sha256_compress_sw(uint32_t state[8], const uint8_t block[64]) {
    uint32_t w[64];
    for (size_t i = 0u; i < 16u; i++) {
        w[i] = fc_load_be32(block + i * 4u);
    }
    for (size_t i = 16u; i < 64u; i++) {
        uint32_t s0 = fc_rotr32(w[i - 15u], 7u) ^ fc_rotr32(w[i - 15u], 18u) ^ (w[i - 15u] >> 3u);
        uint32_t s1 = fc_rotr32(w[i - 2u], 17u) ^ fc_rotr32(w[i - 2u], 19u) ^ (w[i - 2u] >> 10u);
        w[i] = w[i - 16u] + s0 + w[i - 7u] + s1;
    }

    uint32_t a = state[0], b = state[1], c = state[2], d = state[3];
    uint32_t e = state[4], f = state[5], g = state[6], h = state[7];

    for (size_t i = 0u; i < 64u; i++) {
        uint32_t S1 = fc_rotr32(e, 6u) ^ fc_rotr32(e, 11u) ^ fc_rotr32(e, 25u);
        uint32_t ch = (e & f) ^ ((~e) & g);
        uint32_t t1 = h + S1 + ch + kFcSha256K[i] + w[i];
        uint32_t S0 = fc_rotr32(a, 2u) ^ fc_rotr32(a, 13u) ^ fc_rotr32(a, 22u);
        uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
        uint32_t t2 = S0 + maj;

        h = g; g = f; f = e; e = d + t1;
        d = c; c = b; b = a; a = t1 + t2;
    }

    state[0] += a; state[1] += b; state[2] += c; state[3] += d;
    state[4] += e; state[5] += f; state[6] += g; state[7] += h;
}

#if FEATHER_ARM64_INTRINSICS
FEATHER_TARGET_ARM_CRYPTO
static void fc_sha256_compress_arm64(uint32_t state[8], const uint8_t *p, size_t nblocks) {
    uint32x4_t abcd = vld1q_u32(&state[0]);
    uint32x4_t efgh = vld1q_u32(&state[4]);

    while (nblocks-- > 0u) {
        uint32x4_t abcd_save = abcd;
        uint32x4_t efgh_save = efgh;

        uint32x4_t m0 = vreinterpretq_u32_u8(vrev32q_u8(vld1q_u8(p + 0u)));
        uint32x4_t m1 = vreinterpretq_u32_u8(vrev32q_u8(vld1q_u8(p + 16u)));
        uint32x4_t m2 = vreinterpretq_u32_u8(vrev32q_u8(vld1q_u8(p + 32u)));
        uint32x4_t m3 = vreinterpretq_u32_u8(vrev32q_u8(vld1q_u8(p + 48u)));
        p += 64u;

        uint32x4_t tmp, wk;
#define FC_SHA_R4(msg, ki) do { \
        wk = vaddq_u32((msg), vld1q_u32(&kFcSha256K[(ki)])); \
        tmp = abcd; \
        abcd = vsha256hq_u32(abcd, efgh, wk); \
        efgh = vsha256h2q_u32(efgh, tmp, wk); \
    } while (0)
#define FC_SHA_SCH(a0, a1, a2, a3) do { \
        (a0) = vsha256su0q_u32((a0), (a1)); \
        (a0) = vsha256su1q_u32((a0), (a2), (a3)); \
    } while (0)

        FC_SHA_R4(m0, 0u);  FC_SHA_SCH(m0, m1, m2, m3);
        FC_SHA_R4(m1, 4u);  FC_SHA_SCH(m1, m2, m3, m0);
        FC_SHA_R4(m2, 8u);  FC_SHA_SCH(m2, m3, m0, m1);
        FC_SHA_R4(m3, 12u); FC_SHA_SCH(m3, m0, m1, m2);

        FC_SHA_R4(m0, 16u); FC_SHA_SCH(m0, m1, m2, m3);
        FC_SHA_R4(m1, 20u); FC_SHA_SCH(m1, m2, m3, m0);
        FC_SHA_R4(m2, 24u); FC_SHA_SCH(m2, m3, m0, m1);
        FC_SHA_R4(m3, 28u); FC_SHA_SCH(m3, m0, m1, m2);

        FC_SHA_R4(m0, 32u); FC_SHA_SCH(m0, m1, m2, m3);
        FC_SHA_R4(m1, 36u); FC_SHA_SCH(m1, m2, m3, m0);
        FC_SHA_R4(m2, 40u); FC_SHA_SCH(m2, m3, m0, m1);
        FC_SHA_R4(m3, 44u); FC_SHA_SCH(m3, m0, m1, m2);

        FC_SHA_R4(m0, 48u);
        FC_SHA_R4(m1, 52u);
        FC_SHA_R4(m2, 56u);
        FC_SHA_R4(m3, 60u);

#undef FC_SHA_R4
#undef FC_SHA_SCH

        abcd = vaddq_u32(abcd, abcd_save);
        efgh = vaddq_u32(efgh, efgh_save);
    }

    vst1q_u32(&state[0], abcd);
    vst1q_u32(&state[4], efgh);
}
#endif

static void fc_sha256_compress_blocks(uint32_t state[8], const uint8_t *p, size_t nblocks) {
    if (nblocks == 0u) return;
#if FEATHER_ARM64_INTRINSICS
    if ((feather_crypto_caps() & FEATHER_CAP_ARM_SHA2) != 0u) {
        fc_sha256_compress_arm64(state, p, nblocks);
        return;
    }
#endif
    while (nblocks-- > 0u) {
        fc_sha256_compress_sw(state, p);
        p += 64u;
    }
}

static void fc_sha256_init(fc_sha256_ctx_t *ctx) {
    ctx->state[0] = 0x6a09e667u; ctx->state[1] = 0xbb67ae85u;
    ctx->state[2] = 0x3c6ef372u; ctx->state[3] = 0xa54ff53au;
    ctx->state[4] = 0x510e527fu; ctx->state[5] = 0x9b05688cu;
    ctx->state[6] = 0x1f83d9abu; ctx->state[7] = 0x5be0cd19u;
    ctx->total_bytes = 0ULL;
    ctx->block_len = 0u;
}

static void fc_sha256_update(fc_sha256_ctx_t *ctx, const void *data, size_t len) {
    if (data == NULL || len == 0u) return;
    const uint8_t *p = (const uint8_t *)data;
    ctx->total_bytes += (uint64_t)len;

    if (ctx->block_len > 0u) {
        size_t need = 64u - ctx->block_len;
        if (len < need) {
            memcpy(ctx->block + ctx->block_len, p, len);
            ctx->block_len += len;
            return;
        }
        memcpy(ctx->block + ctx->block_len, p, need);
        fc_sha256_compress_blocks(ctx->state, ctx->block, 1u);
        ctx->block_len = 0u;
        p += need;
        len -= need;
    }
    if (len >= 64u) {
        size_t nblocks = len / 64u;
        fc_sha256_compress_blocks(ctx->state, p, nblocks);
        p += nblocks * 64u;
        len -= nblocks * 64u;
    }
    if (len > 0u) {
        memcpy(ctx->block, p, len);
        ctx->block_len = len;
    }
}

static void fc_sha256_final(fc_sha256_ctx_t *ctx, uint8_t digest_out[32]) {
    uint64_t bit_len = ctx->total_bytes * 8ULL;
    ctx->block[ctx->block_len++] = 0x80u;
    if (ctx->block_len > 56u) {
        if (ctx->block_len < 64u) {
            memset(ctx->block + ctx->block_len, 0, 64u - ctx->block_len);
        }
        fc_sha256_compress_blocks(ctx->state, ctx->block, 1u);
        ctx->block_len = 0u;
    }
    if (ctx->block_len < 56u) {
        memset(ctx->block + ctx->block_len, 0, 56u - ctx->block_len);
    }
    fc_store_be64(ctx->block + 56u, bit_len);
    fc_sha256_compress_blocks(ctx->state, ctx->block, 1u);
    for (size_t i = 0u; i < 8u; i++) {
        fc_store_be32(digest_out + i * 4u, ctx->state[i]);
    }
}

#else

typedef feather_sha256_ctx_t fc_sha256_ctx_t;
#define fc_sha256_init   feather_sha256_init
#define fc_sha256_update feather_sha256_update
#define fc_sha256_final  feather_sha256_final

#endif /* FEATHER_CRYPTO_STANDALONE */

FEATHER_CRYPTO_API int32_t feather_hmac_sha256(
    const uint8_t *key,
    size_t key_len,
    const uint8_t *prefix,
    size_t prefix_len,
    const uint8_t *data,
    size_t data_len,
    uint8_t mac_out[32]
) {
    if (mac_out == NULL) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    if ((key_len > 0u && key == NULL) ||
        (prefix_len > 0u && prefix == NULL) ||
        (data_len > 0u && data == NULL)) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }

    uint8_t k_block[64], ipad[64], opad[64], inner_digest[32];
    fc_sha256_ctx_t ctx;

    memset(k_block, 0, sizeof(k_block));
    if (key_len > 64u) {
        fc_sha256_init(&ctx);
        fc_sha256_update(&ctx, key, key_len);
        fc_sha256_final(&ctx, k_block);
    } else if (key_len > 0u) {
        memcpy(k_block, key, key_len);
    }

    for (size_t i = 0u; i < 64u; i++) {
        ipad[i] = (uint8_t)(k_block[i] ^ 0x36u);
        opad[i] = (uint8_t)(k_block[i] ^ 0x5cu);
    }

    fc_sha256_init(&ctx);
    fc_sha256_update(&ctx, ipad, 64u);
    if (prefix_len > 0u) {
        fc_sha256_update(&ctx, prefix, prefix_len);
    }
    if (data_len > 0u) {
        fc_sha256_update(&ctx, data, data_len);
    }
    fc_sha256_final(&ctx, inner_digest);

    fc_sha256_init(&ctx);
    fc_sha256_update(&ctx, opad, 64u);
    fc_sha256_update(&ctx, inner_digest, 32u);
    fc_sha256_final(&ctx, mac_out);

    fc_secure_wipe(k_block, sizeof(k_block));
    fc_secure_wipe(ipad, sizeof(ipad));
    fc_secure_wipe(opad, sizeof(opad));
    fc_secure_wipe(inner_digest, sizeof(inner_digest));
    fc_secure_wipe(&ctx, sizeof(ctx));
    return FEATHER_CRYPTO_OK;
}
