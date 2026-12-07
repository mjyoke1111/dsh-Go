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
#  if defined(__ARM_FEATURE_CRYPTO) || (defined(__ARM_FEATURE_AES) && defined(__ARM_FEATURE_SHA2))
#    define FEATHER_TARGET_ARM_CRYPTO        __attribute__((noinline))
#    define FEATHER_TARGET_ARM_CRYPTO_INLINE static inline __attribute__((always_inline))
#  elif defined(__clang__) && (__clang_major__ >= 12 || defined(__apple_build_version__))
#    define FEATHER_TARGET_ARM_CRYPTO        __attribute__((target("aes,sha2"), noinline))
#    define FEATHER_TARGET_ARM_CRYPTO_INLINE static inline __attribute__((target("aes,sha2"), always_inline))
#  elif defined(__clang__)
#    define FEATHER_TARGET_ARM_CRYPTO        __attribute__((target("crypto"), noinline))
#    define FEATHER_TARGET_ARM_CRYPTO_INLINE static inline __attribute__((target("crypto"), always_inline))
#  elif defined(__GNUC__)
#    define FEATHER_TARGET_ARM_CRYPTO        __attribute__((target("+crypto"), noinline))
#    define FEATHER_TARGET_ARM_CRYPTO_INLINE static inline __attribute__((target("+crypto"), always_inline))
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
#  if defined(_MSC_VER) && !defined(__clang__)
#    include <immintrin.h>
#    define FEATHER_TARGET_X86_AES_GCM        __declspec(noinline)
#    define FEATHER_TARGET_X86_AES_GCM_INLINE static __forceinline
#    define FEATHER_TARGET_X86_AES            __declspec(noinline)
#    define FEATHER_TARGET_X86_SSSE3          __declspec(noinline)
#    define FEATHER_TARGET_X86_SSSE3_INLINE   static __forceinline
#    define FEATHER_TARGET_X86_AVX2           __declspec(noinline)
#    define FEATHER_TARGET_X86_AVX2_INLINE    static __forceinline
#    define FEATHER_TARGET_X86_SHA            __declspec(noinline)
#    define FEATHER_NOINLINE                  __declspec(noinline)
#  else
#    if !defined(_MSC_VER)
#      include <cpuid.h>
#    endif
#    include <immintrin.h>
#    define FEATHER_TARGET_X86_AES_GCM        __attribute__((target("aes,pclmul,ssse3"), noinline))
#    define FEATHER_TARGET_X86_AES_GCM_INLINE static inline __attribute__((target("aes,pclmul,ssse3"), always_inline))
#    define FEATHER_TARGET_X86_AES            __attribute__((target("aes"), noinline))
#    define FEATHER_TARGET_X86_SSSE3          __attribute__((target("ssse3"), noinline))
#    define FEATHER_TARGET_X86_SSSE3_INLINE   static inline __attribute__((target("ssse3"), always_inline))
#    define FEATHER_TARGET_X86_AVX2           __attribute__((target("avx2"), noinline))
#    define FEATHER_TARGET_X86_AVX2_INLINE    static inline __attribute__((target("avx2"), always_inline))
#    define FEATHER_TARGET_X86_SHA            __attribute__((target("sha,sse4.1"), noinline))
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

static inline uint64_t fc_rotr64(uint64_t x, unsigned n) {
    return (x >> n) | (x << (64u - n));
}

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
    if (sysctlbyname("hw.optional.arm.FEAT_AES", &val, &sz, NULL, 0) == 0) {
        if (val != 0u) caps |= FEATHER_CAP_ARM_AES;
    }
#      if defined(__ARM_FEATURE_AES) || defined(__ARM_FEATURE_CRYPTO)
    else {
        caps |= FEATHER_CAP_ARM_AES;
    }
#      endif
    val = 0u;
    sz = sizeof(val);
    if (sysctlbyname("hw.optional.arm.FEAT_PMULL", &val, &sz, NULL, 0) == 0) {
        if (val != 0u) caps |= FEATHER_CAP_ARM_PMULL;
    }
#      if defined(__ARM_FEATURE_AES) || defined(__ARM_FEATURE_CRYPTO)
    else {
        caps |= FEATHER_CAP_ARM_PMULL;
    }
#      endif
    val = 0u;
    sz = sizeof(val);
    if (sysctlbyname("hw.optional.arm.FEAT_SHA256", &val, &sz, NULL, 0) == 0) {
        if (val != 0u) caps |= FEATHER_CAP_ARM_SHA2;
    }
#      if defined(__ARM_FEATURE_SHA2) || defined(__ARM_FEATURE_CRYPTO)
    else {
        caps |= FEATHER_CAP_ARM_SHA2;
    }
#      endif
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
    caps |= FEATHER_CAP_X86_SSE2;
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
    int has_sse41 = ((ecx & (1u << 19)) != 0u) ? 1 : 0;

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
        if (has_sse41 && (ebx7 & (1u << 29)) != 0u) {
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
 * Aligned Buffer Allocator, Wipeable Header Allocator & Secure Free
 * ========================================================================= */

#define FC_WIPEABLE_MAGIC 0x4657495055424631ULL

typedef union {
    struct {
        size_t size;
        uint64_t magic;
    } h;
    uint8_t pad[16];
} fc_wipeable_hdr_t;

typedef char fc_assert_wipeable_hdr_size[(sizeof(fc_wipeable_hdr_t) == 16u) ? 1 : -1];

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

FEATHER_CRYPTO_EXPORT void *feather_buf_alloc_wipeable(size_t size) {
    if (size == 0u || size > (SIZE_MAX - 48u)) {
        return NULL;
    }
    void *raw = feather_buf_alloc(size + sizeof(fc_wipeable_hdr_t));
    if (raw == NULL) {
        return NULL;
    }
    fc_wipeable_hdr_t hdr;
    memset(&hdr, 0, sizeof(hdr));
    hdr.h.size = size;
    hdr.h.magic = FC_WIPEABLE_MAGIC;
    memcpy(raw, &hdr, sizeof(hdr));
    return (uint8_t *)raw + sizeof(fc_wipeable_hdr_t);
}

FEATHER_CRYPTO_EXPORT void feather_buf_wipe_free_auto(void *ptr) {
    if (ptr == NULL) {
        return;
    }
    uint8_t *raw = (uint8_t *)ptr - sizeof(fc_wipeable_hdr_t);
    fc_wipeable_hdr_t hdr;
    memcpy(&hdr, raw, sizeof(hdr));
    if (hdr.h.magic == FC_WIPEABLE_MAGIC) {
        fc_secure_wipe(ptr, hdr.h.size);
        fc_secure_wipe(raw, sizeof(fc_wipeable_hdr_t));
    }
    feather_buf_free(raw);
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
    return (uint8_t)((x << 1u) ^ (uint8_t)((0u - (unsigned)(x >> 7u)) & 0x1bu));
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
        w[i] = fc_load_be32(key + (size_t)i * 4u);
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
        fc_store_be32(rk_bytes + (size_t)i * 4u, w[i]);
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

        const uint8_t *rkp = rk + (size_t)r * 16u;
        for (size_t c = 0u; c < 16u; c += 4u) {
            uint8_t a0 = t[c], a1 = t[c + 1u], a2 = t[c + 2u], a3 = t[c + 3u];
            uint8_t xr = (uint8_t)(a0 ^ a1 ^ a2 ^ a3);
            s[c]      = (uint8_t)(a0 ^ xr ^ aes_xtime((uint8_t)(a0 ^ a1)) ^ rkp[c]);
            s[c + 1u] = (uint8_t)(a1 ^ xr ^ aes_xtime((uint8_t)(a1 ^ a2)) ^ rkp[c + 1u]);
            s[c + 2u] = (uint8_t)(a2 ^ xr ^ aes_xtime((uint8_t)(a2 ^ a3)) ^ rkp[c + 2u]);
            s[c + 3u] = (uint8_t)(a3 ^ xr ^ aes_xtime((uint8_t)(a3 ^ a0)) ^ rkp[c + 3u]);
        }
    }

    const uint8_t *last_rk = rk + (size_t)nr * 16u;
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
    fc_secure_wipe(s, sizeof(s));
}

/* =========================================================================
 * AES-GCM Context (H..H^8 + Precomputed Reflected & Karatsuba Tables)
 * & Portable SW Fallback (4-bit Shoup GHASH)
 * ========================================================================= */

#define FC_GCM_MAGIC    0x4647434Du
#define FC_GCM_V2_MAGIC 0x46474332u

typedef struct {
    uint8_t rk[240];
    uint8_t h_pow[4][16];
    uint32_t nr;
    uint32_t magic;
    uint32_t flags;
    uint32_t reserved;
} fc_aes_gcm_ctx_v1_t;

typedef struct {
    uint8_t rk[240];
    uint8_t h_pow[8][16];
    uint8_t h_prep[8][16];
    uint8_t hpx[8][16];
    uint32_t nr;
    uint32_t magic;
    uint32_t flags;
    uint32_t reserved;
} fc_aes_gcm_ctx_t;

typedef char fc_assert_gcm_v1_ctx_size[(sizeof(fc_aes_gcm_ctx_v1_t) == FEATHER_AES_GCM_CTX_SIZE) ? 1 : -1];
typedef char fc_assert_gcm_v2_ctx_size[(sizeof(fc_aes_gcm_ctx_t) == FEATHER_AES_GCM_CTX_V2_SIZE) ? 1 : -1];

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
            uint64_t mask = 0ULL - (uint64_t)((byte_val >> bit) & 1u);
            z_hi ^= v_hi & mask;
            z_lo ^= v_lo & mask;
            uint64_t lsb = 0ULL - (v_lo & 1ULL);
            v_lo = (v_lo >> 1u) | (v_hi << 63u);
            v_hi = (v_hi >> 1u) ^ (lsb & 0xE100000000000000ULL);
        }
    }
    fc_store_be64(out, z_hi);
    fc_store_be64(out + 8u, z_lo);
}

static void ghash_prep_h_entry(const uint8_t h_bytes[16], uint8_t h_prep_out[16], uint8_t hpx_out[16]) {
    uint64_t h1 = fc_load_be64(h_bytes);
    uint64_t h0 = fc_load_be64(h_bytes + 8u);
    uint64_t mask = 0ULL - (h1 >> 63u);
    uint64_t r1 = ((h1 << 1u) | (h0 >> 63u)) ^ (mask & 0xC200000000000000ULL);
    uint64_t r0 = (h0 << 1u) ^ (mask & 1ULL);
    uint64_t rx = r0 ^ r1;
    fc_store_le64(h_prep_out, r0);
    fc_store_le64(h_prep_out + 8u, r1);
    fc_store_le64(hpx_out, rx);
    fc_store_le64(hpx_out + 8u, rx);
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
        uint64_t lsb = 0ULL - (p_lo & 1ULL);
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
            uint64_t nib = (word >> (unsigned)(i * 4)) & 0xFULL;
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
        fc_secure_wipe(pad, sizeof(pad));
    }
}

FEATHER_COLD_OPT
static int32_t aes_gcm_exec_sw(const fc_aes_gcm_ctx_t *ctx, const uint8_t *nonce, size_t nonce_len,
                               const uint8_t *aad, size_t aad_len, const uint8_t *in, size_t len,
                               uint8_t *out, uint8_t *tag_io, int encrypt) {
    fc_ghash_tbl4_t tbl;
    ghash_build_tbl4(&tbl, ctx->h_pow[0]);

    uint8_t j0[16], s0[16], ctr[16], ks[16], expected[16];
    memset(ks, 0, sizeof(ks));
    memset(expected, 0, sizeof(expected));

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

    memcpy(ctr, j0, 16u);
    uint32_t c32 = fc_load_be32(ctr + 12u) + 1u;

    int32_t rc = FEATHER_CRYPTO_OK;
    if (!encrypt) {
        if (len > 0u) {
            ghash_update_sw(&tbl, &y_hi, &y_lo, in, len);
        }
        y_hi ^= (uint64_t)aad_len * 8ULL;
        y_lo ^= (uint64_t)len * 8ULL;
        ghash_mul_tbl4(&tbl, &y_hi, &y_lo);

        fc_store_be64(expected, y_hi ^ fc_load_be64(s0));
        fc_store_be64(expected + 8u, y_lo ^ fc_load_be64(s0 + 8u));
        if (!fc_ct_memeq(expected, tag_io, 16u)) {
            rc = FEATHER_CRYPTO_ERR_AUTH_FAILED;
            goto cleanup;
        }
    }

    size_t off = 0u;
    while (off < len) {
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
                fc_secure_wipe(pad, sizeof(pad));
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

cleanup:
    fc_secure_wipe(&tbl, sizeof(tbl));
    fc_secure_wipe(j0, sizeof(j0));
    fc_secure_wipe(s0, sizeof(s0));
    fc_secure_wipe(ctr, sizeof(ctr));
    fc_secure_wipe(ks, sizeof(ks));
    fc_secure_wipe(expected, sizeof(expected));
    return rc;
}

/* =========================================================================
 * ARMv8 Crypto Extension (8-way Pipelined AES + PMULL) Hardware Backend
 * ========================================================================= */

#if FEATHER_ARM64_INTRINSICS

FEATHER_TARGET_ARM_CRYPTO_INLINE uint64x2_t arm_bswap128(uint8x16_t v) {
    uint8x16_t r = vrev64q_u8(v);
    return vreinterpretq_u64_u8(vextq_u8(r, r, 8));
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

#define ARM_PMULL_LO(a_u64, h_p64) \
    vreinterpretq_u64_p128(vmull_p64(vgetq_lane_p64(vreinterpretq_p64_u64((a_u64)), 0), vgetq_lane_p64((h_p64), 0)))
#define ARM_PMULL_HI(a_u64, h_p64) \
    vreinterpretq_u64_p128(vmull_high_p64(vreinterpretq_p64_u64((a_u64)), (h_p64)))
#define ARM_PMULL_KAR(a_u64, hpx_p64) \
    vreinterpretq_u64_p128(vmull_p64(vgetq_lane_p64(vreinterpretq_p64_u64(veorq_u64((a_u64), vextq_u64((a_u64), (a_u64), 1))), 0), (hpx_p64)))

FEATHER_TARGET_ARM_CRYPTO_INLINE uint64x2_t arm_ghash_mul1(uint64x2_t y, poly64x2_t h1, poly64_t hpx1) {
    uint64x2_t lo  = ARM_PMULL_LO(y, h1);
    uint64x2_t hi  = ARM_PMULL_HI(y, h1);
    uint64x2_t kar = ARM_PMULL_KAR(y, hpx1);
    uint64x2_t mid = veorq_u64(kar, veorq_u64(lo, hi));
    uint64x2_t zero = vdupq_n_u64(0ULL);
    return arm_ghash_reduce(veorq_u64(lo, vextq_u64(zero, mid, 1)),
                            veorq_u64(hi, vextq_u64(mid, zero, 1)));
}

FEATHER_TARGET_ARM_CRYPTO_INLINE uint64x2_t arm_ghash_mul4(
    uint64x2_t y, uint64x2_t x0, uint64x2_t x1, uint64x2_t x2, uint64x2_t x3,
    const poly64x2_t hp[8], const poly64_t hpx[8]
) {
    uint64x2_t a0 = veorq_u64(y, x0);
    uint64x2_t lo  = ARM_PMULL_LO(a0, hp[3]);
    uint64x2_t hi  = ARM_PMULL_HI(a0, hp[3]);
    uint64x2_t kar = ARM_PMULL_KAR(a0, hpx[3]);

    lo  = veorq_u64(lo,  ARM_PMULL_LO(x1, hp[2]));
    hi  = veorq_u64(hi,  ARM_PMULL_HI(x1, hp[2]));
    kar = veorq_u64(kar, ARM_PMULL_KAR(x1, hpx[2]));

    lo  = veorq_u64(lo,  ARM_PMULL_LO(x2, hp[1]));
    hi  = veorq_u64(hi,  ARM_PMULL_HI(x2, hp[1]));
    kar = veorq_u64(kar, ARM_PMULL_KAR(x2, hpx[1]));

    lo  = veorq_u64(lo,  ARM_PMULL_LO(x3, hp[0]));
    hi  = veorq_u64(hi,  ARM_PMULL_HI(x3, hp[0]));
    kar = veorq_u64(kar, ARM_PMULL_KAR(x3, hpx[0]));

    uint64x2_t mid = veorq_u64(kar, veorq_u64(lo, hi));
    uint64x2_t zero = vdupq_n_u64(0ULL);
    return arm_ghash_reduce(veorq_u64(lo, vextq_u64(zero, mid, 1)),
                            veorq_u64(hi, vextq_u64(mid, zero, 1)));
}

FEATHER_TARGET_ARM_CRYPTO_INLINE uint64x2_t arm_ghash_mul8(
    uint64x2_t y,
    uint64x2_t x0, uint64x2_t x1, uint64x2_t x2, uint64x2_t x3,
    uint64x2_t x4, uint64x2_t x5, uint64x2_t x6, uint64x2_t x7,
    const poly64x2_t hp[8], const poly64_t hpx[8]
) {
    uint64x2_t a0 = veorq_u64(y, x0);
    uint64x2_t lo  = ARM_PMULL_LO(a0, hp[7]);
    uint64x2_t hi  = ARM_PMULL_HI(a0, hp[7]);
    uint64x2_t kar = ARM_PMULL_KAR(a0, hpx[7]);

    lo  = veorq_u64(lo,  ARM_PMULL_LO(x1, hp[6]));
    hi  = veorq_u64(hi,  ARM_PMULL_HI(x1, hp[6]));
    kar = veorq_u64(kar, ARM_PMULL_KAR(x1, hpx[6]));

    lo  = veorq_u64(lo,  ARM_PMULL_LO(x2, hp[5]));
    hi  = veorq_u64(hi,  ARM_PMULL_HI(x2, hp[5]));
    kar = veorq_u64(kar, ARM_PMULL_KAR(x2, hpx[5]));

    lo  = veorq_u64(lo,  ARM_PMULL_LO(x3, hp[4]));
    hi  = veorq_u64(hi,  ARM_PMULL_HI(x3, hp[4]));
    kar = veorq_u64(kar, ARM_PMULL_KAR(x3, hpx[4]));

    lo  = veorq_u64(lo,  ARM_PMULL_LO(x4, hp[3]));
    hi  = veorq_u64(hi,  ARM_PMULL_HI(x4, hp[3]));
    kar = veorq_u64(kar, ARM_PMULL_KAR(x4, hpx[3]));

    lo  = veorq_u64(lo,  ARM_PMULL_LO(x5, hp[2]));
    hi  = veorq_u64(hi,  ARM_PMULL_HI(x5, hp[2]));
    kar = veorq_u64(kar, ARM_PMULL_KAR(x5, hpx[2]));

    lo  = veorq_u64(lo,  ARM_PMULL_LO(x6, hp[1]));
    hi  = veorq_u64(hi,  ARM_PMULL_HI(x6, hp[1]));
    kar = veorq_u64(kar, ARM_PMULL_KAR(x6, hpx[1]));

    lo  = veorq_u64(lo,  ARM_PMULL_LO(x7, hp[0]));
    hi  = veorq_u64(hi,  ARM_PMULL_HI(x7, hp[0]));
    kar = veorq_u64(kar, ARM_PMULL_KAR(x7, hpx[0]));

    uint64x2_t mid = veorq_u64(kar, veorq_u64(lo, hi));
    uint64x2_t zero = vdupq_n_u64(0ULL);
    return arm_ghash_reduce(veorq_u64(lo, vextq_u64(zero, mid, 1)),
                            veorq_u64(hi, vextq_u64(mid, zero, 1)));
}

#undef ARM_PMULL_LO
#undef ARM_PMULL_HI
#undef ARM_PMULL_KAR

FEATHER_TARGET_ARM_CRYPTO_INLINE uint64x2_t arm_ghash_bytes(
    uint64x2_t y, const poly64x2_t hp[8], const poly64_t hpx[8],
    const uint8_t *data, size_t len
) {
    while (len >= 128u) {
        y = arm_ghash_mul8(y,
                           arm_bswap128(vld1q_u8(data + 0u)),
                           arm_bswap128(vld1q_u8(data + 16u)),
                           arm_bswap128(vld1q_u8(data + 32u)),
                           arm_bswap128(vld1q_u8(data + 48u)),
                           arm_bswap128(vld1q_u8(data + 64u)),
                           arm_bswap128(vld1q_u8(data + 80u)),
                           arm_bswap128(vld1q_u8(data + 96u)),
                           arm_bswap128(vld1q_u8(data + 112u)),
                           hp, hpx);
        data += 128u;
        len -= 128u;
    }
    while (len >= 64u) {
        y = arm_ghash_mul4(y,
                           arm_bswap128(vld1q_u8(data + 0u)),
                           arm_bswap128(vld1q_u8(data + 16u)),
                           arm_bswap128(vld1q_u8(data + 32u)),
                           arm_bswap128(vld1q_u8(data + 48u)),
                           hp, hpx);
        data += 64u;
        len -= 64u;
    }
    while (len >= 16u) {
        y = arm_ghash_mul1(veorq_u64(y, arm_bswap128(vld1q_u8(data))), hp[0], hpx[0]);
        data += 16u;
        len -= 16u;
    }
    if (len > 0u) {
        uint8_t pad[16];
        memset(pad, 0, sizeof(pad));
        memcpy(pad, data, len);
        y = arm_ghash_mul1(veorq_u64(y, arm_bswap128(vld1q_u8(pad))), hp[0], hpx[0]);
        fc_secure_wipe(pad, sizeof(pad));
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

FEATHER_TARGET_ARM_CRYPTO_INLINE void arm_aes_enc8(
    const uint8x16_t *rk, uint32_t nr,
    uint8x16_t *s0, uint8x16_t *s1, uint8x16_t *s2, uint8x16_t *s3,
    uint8x16_t *s4, uint8x16_t *s5, uint8x16_t *s6, uint8x16_t *s7
) {
    uint8x16_t b0 = *s0, b1 = *s1, b2 = *s2, b3 = *s3;
    uint8x16_t b4 = *s4, b5 = *s5, b6 = *s6, b7 = *s7;
    for (uint32_t r = 0u; r < nr - 1u; r++) {
        uint8x16_t k = rk[r];
        b0 = vaesmcq_u8(vaeseq_u8(b0, k));
        b1 = vaesmcq_u8(vaeseq_u8(b1, k));
        b2 = vaesmcq_u8(vaeseq_u8(b2, k));
        b3 = vaesmcq_u8(vaeseq_u8(b3, k));
        b4 = vaesmcq_u8(vaeseq_u8(b4, k));
        b5 = vaesmcq_u8(vaeseq_u8(b5, k));
        b6 = vaesmcq_u8(vaeseq_u8(b6, k));
        b7 = vaesmcq_u8(vaeseq_u8(b7, k));
    }
    uint8x16_t k_pen = rk[nr - 1u];
    uint8x16_t k_end = rk[nr];
    *s0 = veorq_u8(vaeseq_u8(b0, k_pen), k_end);
    *s1 = veorq_u8(vaeseq_u8(b1, k_pen), k_end);
    *s2 = veorq_u8(vaeseq_u8(b2, k_pen), k_end);
    *s3 = veorq_u8(vaeseq_u8(b3, k_pen), k_end);
    *s4 = veorq_u8(vaeseq_u8(b4, k_pen), k_end);
    *s5 = veorq_u8(vaeseq_u8(b5, k_pen), k_end);
    *s6 = veorq_u8(vaeseq_u8(b6, k_pen), k_end);
    *s7 = veorq_u8(vaeseq_u8(b7, k_pen), k_end);
}

FEATHER_TARGET_ARM_CRYPTO_INLINE uint8x16_t arm_set_gcm_ctr(uint8x16_t base, uint32_t c32) {
    return vreinterpretq_u8_u32(vsetq_lane_u32(__builtin_bswap32(c32), vreinterpretq_u32_u8(base), 3));
}

FEATHER_TARGET_ARM_CRYPTO
static void arm_aes_encrypt_block_single(const uint8_t rk_bytes[240], uint32_t nr,
                                         const uint8_t in[16], uint8_t out[16]) {
    uint8x16_t rk[15];
    for (uint32_t r = 0u; r <= nr; r++) {
        rk[r] = vld1q_u8(rk_bytes + (size_t)r * 16u);
    }
    vst1q_u8(out, arm_aes_enc1(rk, nr, vld1q_u8(in)));
    fc_secure_wipe(rk, sizeof(rk));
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
        rk[r] = vld1q_u8(ctx->rk + (size_t)r * 16u);
    }

    poly64x2_t hp[8];
    poly64_t hpx[8];
    for (int i = 0; i < 8; i++) {
        hp[i] = vreinterpretq_p64_u8(vld1q_u8(ctx->h_prep[i]));
        hpx[i] = (poly64_t)fc_load_le64(ctx->hpx[i]);
    }

    uint8_t j0_bytes[16], expected[16], ks_bytes[16], pad[16];
    memset(expected, 0, sizeof(expected));
    memset(ks_bytes, 0, sizeof(ks_bytes));
    memset(pad, 0, sizeof(pad));

    if (nonce_len == 12u) {
        memcpy(j0_bytes, nonce, 12u);
        j0_bytes[12] = 0u; j0_bytes[13] = 0u; j0_bytes[14] = 0u; j0_bytes[15] = 1u;
    } else {
        uint64x2_t jy = arm_ghash_bytes(vdupq_n_u64(0ULL), hp, hpx, nonce, nonce_len);
        uint64x2_t jlen = vcombine_u64(vcreate_u64((uint64_t)nonce_len * 8ULL), vcreate_u64(0ULL));
        jy = arm_ghash_mul1(veorq_u64(jy, jlen), hp[0], hpx[0]);
        vst1q_u8(j0_bytes, vreinterpretq_u8_u64(arm_bswap128(vreinterpretq_u8_u64(jy))));
    }

    uint8x16_t j0 = vld1q_u8(j0_bytes);
    uint8x16_t s0 = arm_aes_enc1(rk, nr, j0);
    uint32_t c32 = fc_load_be32(j0_bytes + 12u) + 1u;

    uint64x2_t y = vdupq_n_u64(0ULL);
    if (aad_len > 0u) {
        y = arm_ghash_bytes(y, hp, hpx, aad, aad_len);
    }

    int32_t rc = FEATHER_CRYPTO_OK;
    if (!encrypt) {
        /* Authenticate ciphertext completely BEFORE modifying out. */
        if (len > 0u) {
            y = arm_ghash_bytes(y, hp, hpx, in, len);
        }
        uint64x2_t len_blk = vcombine_u64(vcreate_u64((uint64_t)len * 8ULL),
                                          vcreate_u64((uint64_t)aad_len * 8ULL));
        y = arm_ghash_mul1(veorq_u64(y, len_blk), hp[0], hpx[0]);

        vst1q_u8(expected, veorq_u8(vreinterpretq_u8_u64(arm_bswap128(vreinterpretq_u8_u64(y))), s0));
        if (!fc_ct_memeq(expected, tag_io, 16u)) {
            rc = FEATHER_CRYPTO_ERR_AUTH_FAILED;
            goto cleanup;
        }
    }

    size_t off = 0u;
    if (encrypt) {
        while (off + 128u <= len) {
            uint8x16_t k0 = arm_set_gcm_ctr(j0, c32);
            uint8x16_t k1 = arm_set_gcm_ctr(j0, c32 + 1u);
            uint8x16_t k2 = arm_set_gcm_ctr(j0, c32 + 2u);
            uint8x16_t k3 = arm_set_gcm_ctr(j0, c32 + 3u);
            uint8x16_t k4 = arm_set_gcm_ctr(j0, c32 + 4u);
            uint8x16_t k5 = arm_set_gcm_ctr(j0, c32 + 5u);
            uint8x16_t k6 = arm_set_gcm_ctr(j0, c32 + 6u);
            uint8x16_t k7 = arm_set_gcm_ctr(j0, c32 + 7u);
            c32 += 8u;
            arm_aes_enc8(rk, nr, &k0, &k1, &k2, &k3, &k4, &k5, &k6, &k7);

            uint8x16_t c0 = veorq_u8(vld1q_u8(in + off + 0u),   k0);
            uint8x16_t c1 = veorq_u8(vld1q_u8(in + off + 16u),  k1);
            uint8x16_t c2 = veorq_u8(vld1q_u8(in + off + 32u),  k2);
            uint8x16_t c3 = veorq_u8(vld1q_u8(in + off + 48u),  k3);
            uint8x16_t c4 = veorq_u8(vld1q_u8(in + off + 64u),  k4);
            uint8x16_t c5 = veorq_u8(vld1q_u8(in + off + 80u),  k5);
            uint8x16_t c6 = veorq_u8(vld1q_u8(in + off + 96u),  k6);
            uint8x16_t c7 = veorq_u8(vld1q_u8(in + off + 112u), k7);

            vst1q_u8(out + off + 0u,   c0);
            vst1q_u8(out + off + 16u,  c1);
            vst1q_u8(out + off + 32u,  c2);
            vst1q_u8(out + off + 48u,  c3);
            vst1q_u8(out + off + 64u,  c4);
            vst1q_u8(out + off + 80u,  c5);
            vst1q_u8(out + off + 96u,  c6);
            vst1q_u8(out + off + 112u, c7);

            y = arm_ghash_mul8(y,
                               arm_bswap128(c0), arm_bswap128(c1), arm_bswap128(c2), arm_bswap128(c3),
                               arm_bswap128(c4), arm_bswap128(c5), arm_bswap128(c6), arm_bswap128(c7),
                               hp, hpx);
            off += 128u;
        }
        while (off + 64u <= len) {
            uint8x16_t k0 = arm_set_gcm_ctr(j0, c32);
            uint8x16_t k1 = arm_set_gcm_ctr(j0, c32 + 1u);
            uint8x16_t k2 = arm_set_gcm_ctr(j0, c32 + 2u);
            uint8x16_t k3 = arm_set_gcm_ctr(j0, c32 + 3u);
            c32 += 4u;
            arm_aes_enc4(rk, nr, &k0, &k1, &k2, &k3);

            uint8x16_t c0 = veorq_u8(vld1q_u8(in + off + 0u),  k0);
            uint8x16_t c1 = veorq_u8(vld1q_u8(in + off + 16u), k1);
            uint8x16_t c2 = veorq_u8(vld1q_u8(in + off + 32u), k2);
            uint8x16_t c3 = veorq_u8(vld1q_u8(in + off + 48u), k3);

            vst1q_u8(out + off + 0u,  c0);
            vst1q_u8(out + off + 16u, c1);
            vst1q_u8(out + off + 32u, c2);
            vst1q_u8(out + off + 48u, c3);

            y = arm_ghash_mul4(y, arm_bswap128(c0), arm_bswap128(c1), arm_bswap128(c2), arm_bswap128(c3),
                               hp, hpx);
            off += 64u;
        }
    } else {
        while (off + 128u <= len) {
            uint8x16_t k0 = arm_set_gcm_ctr(j0, c32);
            uint8x16_t k1 = arm_set_gcm_ctr(j0, c32 + 1u);
            uint8x16_t k2 = arm_set_gcm_ctr(j0, c32 + 2u);
            uint8x16_t k3 = arm_set_gcm_ctr(j0, c32 + 3u);
            uint8x16_t k4 = arm_set_gcm_ctr(j0, c32 + 4u);
            uint8x16_t k5 = arm_set_gcm_ctr(j0, c32 + 5u);
            uint8x16_t k6 = arm_set_gcm_ctr(j0, c32 + 6u);
            uint8x16_t k7 = arm_set_gcm_ctr(j0, c32 + 7u);
            c32 += 8u;
            arm_aes_enc8(rk, nr, &k0, &k1, &k2, &k3, &k4, &k5, &k6, &k7);

            vst1q_u8(out + off + 0u,   veorq_u8(vld1q_u8(in + off + 0u),   k0));
            vst1q_u8(out + off + 16u,  veorq_u8(vld1q_u8(in + off + 16u),  k1));
            vst1q_u8(out + off + 32u,  veorq_u8(vld1q_u8(in + off + 32u),  k2));
            vst1q_u8(out + off + 48u,  veorq_u8(vld1q_u8(in + off + 48u),  k3));
            vst1q_u8(out + off + 64u,  veorq_u8(vld1q_u8(in + off + 64u),  k4));
            vst1q_u8(out + off + 80u,  veorq_u8(vld1q_u8(in + off + 80u),  k5));
            vst1q_u8(out + off + 96u,  veorq_u8(vld1q_u8(in + off + 96u),  k6));
            vst1q_u8(out + off + 112u, veorq_u8(vld1q_u8(in + off + 112u), k7));
            off += 128u;
        }
        while (off + 64u <= len) {
            uint8x16_t k0 = arm_set_gcm_ctr(j0, c32);
            uint8x16_t k1 = arm_set_gcm_ctr(j0, c32 + 1u);
            uint8x16_t k2 = arm_set_gcm_ctr(j0, c32 + 2u);
            uint8x16_t k3 = arm_set_gcm_ctr(j0, c32 + 3u);
            c32 += 4u;
            arm_aes_enc4(rk, nr, &k0, &k1, &k2, &k3);

            vst1q_u8(out + off + 0u,  veorq_u8(vld1q_u8(in + off + 0u),  k0));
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
            y = arm_ghash_mul1(veorq_u64(y, arm_bswap128(blk)), hp[0], hpx[0]);
        }
        off += 16u;
    }

    if (off < len) {
        size_t rem = len - off;
        vst1q_u8(ks_bytes, arm_aes_enc1(rk, nr, arm_set_gcm_ctr(j0, c32)));
        memset(pad, 0, sizeof(pad));
        for (size_t i = 0u; i < rem; i++) {
            uint8_t b = (uint8_t)(in[off + i] ^ ks_bytes[i]);
            out[off + i] = b;
            pad[i] = b;
        }
        if (encrypt) {
            y = arm_ghash_mul1(veorq_u64(y, arm_bswap128(vld1q_u8(pad))), hp[0], hpx[0]);
        }
    }

    if (encrypt) {
        uint64x2_t len_blk = vcombine_u64(vcreate_u64((uint64_t)len * 8ULL),
                                          vcreate_u64((uint64_t)aad_len * 8ULL));
        y = arm_ghash_mul1(veorq_u64(y, len_blk), hp[0], hpx[0]);
        vst1q_u8(tag_io, veorq_u8(vreinterpretq_u8_u64(arm_bswap128(vreinterpretq_u8_u64(y))), s0));
    }

cleanup:
    fc_secure_wipe(rk, sizeof(rk));
    fc_secure_wipe(j0_bytes, sizeof(j0_bytes));
    fc_secure_wipe(expected, sizeof(expected));
    fc_secure_wipe(ks_bytes, sizeof(ks_bytes));
    fc_secure_wipe(pad, sizeof(pad));
    return rc;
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
        rk[r] = vld1q_u8(rk_bytes + (size_t)r * 16u);
    }

    uint64_t hi = fc_load_be64(iv_inout);
    uint64_t lo = fc_load_be64(iv_inout + 8u);
    size_t off = 0u;

    while (off + 128u <= len) {
        uint8x16_t k0 = arm_ctr128_vec(hi, lo); lo += 1ULL; if (lo == 0ULL) hi += 1ULL;
        uint8x16_t k1 = arm_ctr128_vec(hi, lo); lo += 1ULL; if (lo == 0ULL) hi += 1ULL;
        uint8x16_t k2 = arm_ctr128_vec(hi, lo); lo += 1ULL; if (lo == 0ULL) hi += 1ULL;
        uint8x16_t k3 = arm_ctr128_vec(hi, lo); lo += 1ULL; if (lo == 0ULL) hi += 1ULL;
        uint8x16_t k4 = arm_ctr128_vec(hi, lo); lo += 1ULL; if (lo == 0ULL) hi += 1ULL;
        uint8x16_t k5 = arm_ctr128_vec(hi, lo); lo += 1ULL; if (lo == 0ULL) hi += 1ULL;
        uint8x16_t k6 = arm_ctr128_vec(hi, lo); lo += 1ULL; if (lo == 0ULL) hi += 1ULL;
        uint8x16_t k7 = arm_ctr128_vec(hi, lo); lo += 1ULL; if (lo == 0ULL) hi += 1ULL;

        arm_aes_enc8(rk, nr, &k0, &k1, &k2, &k3, &k4, &k5, &k6, &k7);
        vst1q_u8(out + off + 0u,   veorq_u8(vld1q_u8(in + off + 0u),   k0));
        vst1q_u8(out + off + 16u,  veorq_u8(vld1q_u8(in + off + 16u),  k1));
        vst1q_u8(out + off + 32u,  veorq_u8(vld1q_u8(in + off + 32u),  k2));
        vst1q_u8(out + off + 48u,  veorq_u8(vld1q_u8(in + off + 48u),  k3));
        vst1q_u8(out + off + 64u,  veorq_u8(vld1q_u8(in + off + 64u),  k4));
        vst1q_u8(out + off + 80u,  veorq_u8(vld1q_u8(in + off + 80u),  k5));
        vst1q_u8(out + off + 96u,  veorq_u8(vld1q_u8(in + off + 96u),  k6));
        vst1q_u8(out + off + 112u, veorq_u8(vld1q_u8(in + off + 112u), k7));
        off += 128u;
    }

    while (off + 64u <= len) {
        uint8x16_t k0 = arm_ctr128_vec(hi, lo); lo += 1ULL; if (lo == 0ULL) hi += 1ULL;
        uint8x16_t k1 = arm_ctr128_vec(hi, lo); lo += 1ULL; if (lo == 0ULL) hi += 1ULL;
        uint8x16_t k2 = arm_ctr128_vec(hi, lo); lo += 1ULL; if (lo == 0ULL) hi += 1ULL;
        uint8x16_t k3 = arm_ctr128_vec(hi, lo); lo += 1ULL; if (lo == 0ULL) hi += 1ULL;

        arm_aes_enc4(rk, nr, &k0, &k1, &k2, &k3);
        vst1q_u8(out + off + 0u,  veorq_u8(vld1q_u8(in + off + 0u),  k0));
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
        fc_secure_wipe(ks, sizeof(ks));
    }

    fc_store_be64(iv_inout, hi);
    fc_store_be64(iv_inout + 8u, lo);
    fc_secure_wipe(rk, sizeof(rk));
}

#endif /* FEATHER_ARM64_INTRINSICS */

/* =========================================================================
 * x86_64 Hardware Backend (8-way Pipelined AES-NI + PCLMULQDQ + SSSE3)
 * ========================================================================= */

#if FEATHER_X86_64_INTRINSICS

FEATHER_TARGET_X86_AES_GCM_INLINE __m128i x86_bswap128(__m128i v) {
    const __m128i mask = _mm_set_epi8(0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15);
    return _mm_shuffle_epi8(v, mask);
}

FEATHER_TARGET_X86_AES_GCM_INLINE __m128i x86_ghash_reduce(__m128i w_lo, __m128i w_hi) {
    const __m128i poly = _mm_set_epi64x(0LL, (long long)0xC200000000000000ULL);
    __m128i r1 = _mm_clmulepi64_si128(w_lo, poly, 0x00);
    __m128i t1 = _mm_xor_si128(_mm_shuffle_epi32(w_lo, 0x4E), r1);
    __m128i r2 = _mm_clmulepi64_si128(t1, poly, 0x00);
    __m128i t2 = _mm_xor_si128(_mm_shuffle_epi32(t1, 0x4E), r2);
    return _mm_xor_si128(w_hi, t2);
}

FEATHER_TARGET_X86_AES_GCM_INLINE __m128i x86_ghash_mul1(__m128i y, __m128i h, __m128i hpx) {
    __m128i lo = _mm_clmulepi64_si128(y, h, 0x00);
    __m128i hi = _mm_clmulepi64_si128(y, h, 0x11);
    __m128i yx = _mm_xor_si128(y, _mm_shuffle_epi32(y, 0x4E));
    __m128i mid = _mm_xor_si128(_mm_clmulepi64_si128(yx, hpx, 0x00), _mm_xor_si128(lo, hi));
    return x86_ghash_reduce(_mm_xor_si128(lo, _mm_slli_si128(mid, 8)),
                            _mm_xor_si128(hi, _mm_srli_si128(mid, 8)));
}

#define X86_GHASH_ACC(x_var, hp_k, hpx_k) do { \
    lo  = _mm_xor_si128(lo,  _mm_clmulepi64_si128((x_var), (hp_k), 0x00)); \
    hi  = _mm_xor_si128(hi,  _mm_clmulepi64_si128((x_var), (hp_k), 0x11)); \
    kar = _mm_xor_si128(kar, _mm_clmulepi64_si128(_mm_xor_si128((x_var), _mm_shuffle_epi32((x_var), 0x4E)), (hpx_k), 0x00)); \
} while (0)

FEATHER_TARGET_X86_AES_GCM_INLINE __m128i x86_ghash_mul4(
    __m128i y, __m128i x0, __m128i x1, __m128i x2, __m128i x3,
    const __m128i hp[8], const __m128i hpx[8]
) {
    __m128i a0 = _mm_xor_si128(y, x0);
    __m128i lo  = _mm_clmulepi64_si128(a0, hp[3], 0x00);
    __m128i hi  = _mm_clmulepi64_si128(a0, hp[3], 0x11);
    __m128i kar = _mm_clmulepi64_si128(_mm_xor_si128(a0, _mm_shuffle_epi32(a0, 0x4E)), hpx[3], 0x00);

    X86_GHASH_ACC(x1, hp[2], hpx[2]);
    X86_GHASH_ACC(x2, hp[1], hpx[1]);
    X86_GHASH_ACC(x3, hp[0], hpx[0]);

    __m128i mid = _mm_xor_si128(kar, _mm_xor_si128(lo, hi));
    return x86_ghash_reduce(_mm_xor_si128(lo, _mm_slli_si128(mid, 8)),
                            _mm_xor_si128(hi, _mm_srli_si128(mid, 8)));
}

FEATHER_TARGET_X86_AES_GCM_INLINE __m128i x86_ghash_mul8(
    __m128i y,
    __m128i x0, __m128i x1, __m128i x2, __m128i x3,
    __m128i x4, __m128i x5, __m128i x6, __m128i x7,
    const __m128i hp[8], const __m128i hpx[8]
) {
    __m128i a0 = _mm_xor_si128(y, x0);
    __m128i lo  = _mm_clmulepi64_si128(a0, hp[7], 0x00);
    __m128i hi  = _mm_clmulepi64_si128(a0, hp[7], 0x11);
    __m128i kar = _mm_clmulepi64_si128(_mm_xor_si128(a0, _mm_shuffle_epi32(a0, 0x4E)), hpx[7], 0x00);

    X86_GHASH_ACC(x1, hp[6], hpx[6]);
    X86_GHASH_ACC(x2, hp[5], hpx[5]);
    X86_GHASH_ACC(x3, hp[4], hpx[4]);
    X86_GHASH_ACC(x4, hp[3], hpx[3]);
    X86_GHASH_ACC(x5, hp[2], hpx[2]);
    X86_GHASH_ACC(x6, hp[1], hpx[1]);
    X86_GHASH_ACC(x7, hp[0], hpx[0]);

    __m128i mid = _mm_xor_si128(kar, _mm_xor_si128(lo, hi));
    return x86_ghash_reduce(_mm_xor_si128(lo, _mm_slli_si128(mid, 8)),
                            _mm_xor_si128(hi, _mm_srli_si128(mid, 8)));
}

#undef X86_GHASH_ACC

FEATHER_TARGET_X86_AES_GCM_INLINE __m128i x86_ghash_bytes(
    __m128i y, const __m128i hp[8], const __m128i hpx[8],
    const uint8_t *data, size_t len
) {
    while (len >= 128u) {
        __m128i x0 = x86_bswap128(_mm_loadu_si128((const __m128i *)(const void *)(data + 0u)));
        __m128i x1 = x86_bswap128(_mm_loadu_si128((const __m128i *)(const void *)(data + 16u)));
        __m128i x2 = x86_bswap128(_mm_loadu_si128((const __m128i *)(const void *)(data + 32u)));
        __m128i x3 = x86_bswap128(_mm_loadu_si128((const __m128i *)(const void *)(data + 48u)));
        __m128i x4 = x86_bswap128(_mm_loadu_si128((const __m128i *)(const void *)(data + 64u)));
        __m128i x5 = x86_bswap128(_mm_loadu_si128((const __m128i *)(const void *)(data + 80u)));
        __m128i x6 = x86_bswap128(_mm_loadu_si128((const __m128i *)(const void *)(data + 96u)));
        __m128i x7 = x86_bswap128(_mm_loadu_si128((const __m128i *)(const void *)(data + 112u)));
        y = x86_ghash_mul8(y, x0, x1, x2, x3, x4, x5, x6, x7, hp, hpx);
        data += 128u;
        len -= 128u;
    }
    while (len >= 64u) {
        __m128i x0 = x86_bswap128(_mm_loadu_si128((const __m128i *)(const void *)(data + 0u)));
        __m128i x1 = x86_bswap128(_mm_loadu_si128((const __m128i *)(const void *)(data + 16u)));
        __m128i x2 = x86_bswap128(_mm_loadu_si128((const __m128i *)(const void *)(data + 32u)));
        __m128i x3 = x86_bswap128(_mm_loadu_si128((const __m128i *)(const void *)(data + 48u)));
        y = x86_ghash_mul4(y, x0, x1, x2, x3, hp, hpx);
        data += 64u;
        len -= 64u;
    }
    while (len >= 16u) {
        __m128i x = x86_bswap128(_mm_loadu_si128((const __m128i *)(const void *)data));
        y = x86_ghash_mul1(_mm_xor_si128(y, x), hp[0], hpx[0]);
        data += 16u;
        len -= 16u;
    }
    if (len > 0u) {
        uint8_t pad[16];
        memset(pad, 0, sizeof(pad));
        memcpy(pad, data, len);
        __m128i x = x86_bswap128(_mm_loadu_si128((const __m128i *)(const void *)pad));
        y = x86_ghash_mul1(_mm_xor_si128(y, x), hp[0], hpx[0]);
        fc_secure_wipe(pad, sizeof(pad));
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

#define X86_AES_ENC8(rk, nr, s0, s1, s2, s3, s4, s5, s6, s7) do { \
    __m128i _k0 = (rk)[0]; \
    __m128i _b0 = _mm_xor_si128((s0), _k0); \
    __m128i _b1 = _mm_xor_si128((s1), _k0); \
    __m128i _b2 = _mm_xor_si128((s2), _k0); \
    __m128i _b3 = _mm_xor_si128((s3), _k0); \
    __m128i _b4 = _mm_xor_si128((s4), _k0); \
    __m128i _b5 = _mm_xor_si128((s5), _k0); \
    __m128i _b6 = _mm_xor_si128((s6), _k0); \
    __m128i _b7 = _mm_xor_si128((s7), _k0); \
    for (uint32_t _r = 1u; _r < (nr); _r++) { \
        __m128i _k = (rk)[_r]; \
        _b0 = _mm_aesenc_si128(_b0, _k); \
        _b1 = _mm_aesenc_si128(_b1, _k); \
        _b2 = _mm_aesenc_si128(_b2, _k); \
        _b3 = _mm_aesenc_si128(_b3, _k); \
        _b4 = _mm_aesenc_si128(_b4, _k); \
        _b5 = _mm_aesenc_si128(_b5, _k); \
        _b6 = _mm_aesenc_si128(_b6, _k); \
        _b7 = _mm_aesenc_si128(_b7, _k); \
    } \
    __m128i _kend = (rk)[(nr)]; \
    (s0) = _mm_aesenclast_si128(_b0, _kend); \
    (s1) = _mm_aesenclast_si128(_b1, _kend); \
    (s2) = _mm_aesenclast_si128(_b2, _kend); \
    (s3) = _mm_aesenclast_si128(_b3, _kend); \
    (s4) = _mm_aesenclast_si128(_b4, _kend); \
    (s5) = _mm_aesenclast_si128(_b5, _kend); \
    (s6) = _mm_aesenclast_si128(_b6, _kend); \
    (s7) = _mm_aesenclast_si128(_b7, _kend); \
} while (0)

FEATHER_TARGET_X86_AES
static void x86_aes_encrypt_block_single(const uint8_t rk_bytes[240], uint32_t nr,
                                         const uint8_t in[16], uint8_t out[16]) {
    __m128i rk[15];
    for (uint32_t r = 0u; r <= nr; r++) {
        rk[r] = _mm_loadu_si128((const __m128i *)(const void *)(rk_bytes + (size_t)r * 16u));
    }
    __m128i s = _mm_loadu_si128((const __m128i *)(const void *)in);
    X86_AES_ENC1(rk, nr, s);
    _mm_storeu_si128((__m128i *)(void *)out, s);
    fc_secure_wipe(rk, sizeof(rk));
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
        rk[r] = _mm_loadu_si128((const __m128i *)(const void *)(ctx->rk + (size_t)r * 16u));
    }

    __m128i hp[8], hpx[8];
    for (int i = 0; i < 8; i++) {
        hp[i] = _mm_loadu_si128((const __m128i *)(const void *)ctx->h_prep[i]);
        hpx[i] = _mm_loadu_si128((const __m128i *)(const void *)ctx->hpx[i]);
    }

    uint8_t j0_bytes[16], expected[16], ks_bytes[16], pad[16];
    memset(expected, 0, sizeof(expected));
    memset(ks_bytes, 0, sizeof(ks_bytes));
    memset(pad, 0, sizeof(pad));

    if (nonce_len == 12u) {
        memcpy(j0_bytes, nonce, 12u);
        j0_bytes[12] = 0u; j0_bytes[13] = 0u; j0_bytes[14] = 0u; j0_bytes[15] = 1u;
    } else {
        __m128i jy = x86_ghash_bytes(_mm_setzero_si128(), hp, hpx, nonce, nonce_len);
        __m128i jlen = _mm_set_epi64x(0LL, (long long)((uint64_t)nonce_len * 8ULL));
        jy = x86_ghash_mul1(_mm_xor_si128(jy, jlen), hp[0], hpx[0]);
        _mm_storeu_si128((__m128i *)(void *)j0_bytes, x86_bswap128(jy));
    }

    __m128i j0_vec = _mm_loadu_si128((const __m128i *)(const void *)j0_bytes);
    __m128i s0 = j0_vec;
    X86_AES_ENC1(rk, nr, s0);

    /* Keep lane 3 counter in LE for single-instruction 32-bit increment + pshufb. */
    const __m128i ctr_swap = _mm_set_epi8(12, 13, 14, 15, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0);
    const __m128i ctr_one  = _mm_set_epi32(1, 0, 0, 0);
    __m128i ctr_le = _mm_add_epi32(_mm_shuffle_epi8(j0_vec, ctr_swap), ctr_one);

    __m128i y = _mm_setzero_si128();
    if (aad_len > 0u) {
        y = x86_ghash_bytes(y, hp, hpx, aad, aad_len);
    }

    int32_t rc = FEATHER_CRYPTO_OK;
    if (!encrypt) {
        if (len > 0u) {
            y = x86_ghash_bytes(y, hp, hpx, in, len);
        }
        __m128i len_blk = _mm_set_epi64x((long long)((uint64_t)aad_len * 8ULL), (long long)((uint64_t)len * 8ULL));
        y = x86_ghash_mul1(_mm_xor_si128(y, len_blk), hp[0], hpx[0]);

        _mm_storeu_si128((__m128i *)(void *)expected, _mm_xor_si128(x86_bswap128(y), s0));
        if (!fc_ct_memeq(expected, tag_io, 16u)) {
            rc = FEATHER_CRYPTO_ERR_AUTH_FAILED;
            goto cleanup;
        }
    }

    size_t off = 0u;
    while (off + 128u <= len) {
        __m128i k0 = _mm_shuffle_epi8(ctr_le, ctr_swap); ctr_le = _mm_add_epi32(ctr_le, ctr_one);
        __m128i k1 = _mm_shuffle_epi8(ctr_le, ctr_swap); ctr_le = _mm_add_epi32(ctr_le, ctr_one);
        __m128i k2 = _mm_shuffle_epi8(ctr_le, ctr_swap); ctr_le = _mm_add_epi32(ctr_le, ctr_one);
        __m128i k3 = _mm_shuffle_epi8(ctr_le, ctr_swap); ctr_le = _mm_add_epi32(ctr_le, ctr_one);
        __m128i k4 = _mm_shuffle_epi8(ctr_le, ctr_swap); ctr_le = _mm_add_epi32(ctr_le, ctr_one);
        __m128i k5 = _mm_shuffle_epi8(ctr_le, ctr_swap); ctr_le = _mm_add_epi32(ctr_le, ctr_one);
        __m128i k6 = _mm_shuffle_epi8(ctr_le, ctr_swap); ctr_le = _mm_add_epi32(ctr_le, ctr_one);
        __m128i k7 = _mm_shuffle_epi8(ctr_le, ctr_swap); ctr_le = _mm_add_epi32(ctr_le, ctr_one);
        X86_AES_ENC8(rk, nr, k0, k1, k2, k3, k4, k5, k6, k7);

        __m128i c0 = _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off + 0u)),   k0);
        __m128i c1 = _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off + 16u)),  k1);
        __m128i c2 = _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off + 32u)),  k2);
        __m128i c3 = _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off + 48u)),  k3);
        __m128i c4 = _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off + 64u)),  k4);
        __m128i c5 = _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off + 80u)),  k5);
        __m128i c6 = _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off + 96u)),  k6);
        __m128i c7 = _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off + 112u)), k7);

        _mm_storeu_si128((__m128i *)(void *)(out + off + 0u),   c0);
        _mm_storeu_si128((__m128i *)(void *)(out + off + 16u),  c1);
        _mm_storeu_si128((__m128i *)(void *)(out + off + 32u),  c2);
        _mm_storeu_si128((__m128i *)(void *)(out + off + 48u),  c3);
        _mm_storeu_si128((__m128i *)(void *)(out + off + 64u),  c4);
        _mm_storeu_si128((__m128i *)(void *)(out + off + 80u),  c5);
        _mm_storeu_si128((__m128i *)(void *)(out + off + 96u),  c6);
        _mm_storeu_si128((__m128i *)(void *)(out + off + 112u), c7);

        if (encrypt) {
            y = x86_ghash_mul8(y,
                               x86_bswap128(c0), x86_bswap128(c1), x86_bswap128(c2), x86_bswap128(c3),
                               x86_bswap128(c4), x86_bswap128(c5), x86_bswap128(c6), x86_bswap128(c7),
                               hp, hpx);
        }
        off += 128u;
    }

    while (off + 64u <= len) {
        __m128i k0 = _mm_shuffle_epi8(ctr_le, ctr_swap); ctr_le = _mm_add_epi32(ctr_le, ctr_one);
        __m128i k1 = _mm_shuffle_epi8(ctr_le, ctr_swap); ctr_le = _mm_add_epi32(ctr_le, ctr_one);
        __m128i k2 = _mm_shuffle_epi8(ctr_le, ctr_swap); ctr_le = _mm_add_epi32(ctr_le, ctr_one);
        __m128i k3 = _mm_shuffle_epi8(ctr_le, ctr_swap); ctr_le = _mm_add_epi32(ctr_le, ctr_one);
        X86_AES_ENC4(rk, nr, k0, k1, k2, k3);

        __m128i c0 = _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off + 0u)),  k0);
        __m128i c1 = _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off + 16u)), k1);
        __m128i c2 = _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off + 32u)), k2);
        __m128i c3 = _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off + 48u)), k3);

        _mm_storeu_si128((__m128i *)(void *)(out + off + 0u),  c0);
        _mm_storeu_si128((__m128i *)(void *)(out + off + 16u), c1);
        _mm_storeu_si128((__m128i *)(void *)(out + off + 32u), c2);
        _mm_storeu_si128((__m128i *)(void *)(out + off + 48u), c3);

        if (encrypt) {
            y = x86_ghash_mul4(y, x86_bswap128(c0), x86_bswap128(c1), x86_bswap128(c2), x86_bswap128(c3), hp, hpx);
        }
        off += 64u;
    }

    while (off + 16u <= len) {
        __m128i ks = _mm_shuffle_epi8(ctr_le, ctr_swap);
        ctr_le = _mm_add_epi32(ctr_le, ctr_one);
        X86_AES_ENC1(rk, nr, ks);
        __m128i cb = _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off)), ks);
        _mm_storeu_si128((__m128i *)(void *)(out + off), cb);
        if (encrypt) {
            y = x86_ghash_mul1(_mm_xor_si128(y, x86_bswap128(cb)), hp[0], hpx[0]);
        }
        off += 16u;
    }

    if (off < len) {
        size_t rem = len - off;
        __m128i ks = _mm_shuffle_epi8(ctr_le, ctr_swap);
        X86_AES_ENC1(rk, nr, ks);
        _mm_storeu_si128((__m128i *)(void *)ks_bytes, ks);
        memset(pad, 0, sizeof(pad));
        for (size_t i = 0u; i < rem; i++) {
            uint8_t b = (uint8_t)(in[off + i] ^ ks_bytes[i]);
            out[off + i] = b;
            pad[i] = b;
        }
        if (encrypt) {
            y = x86_ghash_mul1(_mm_xor_si128(y, x86_bswap128(_mm_loadu_si128((const __m128i *)(const void *)pad))), hp[0], hpx[0]);
        }
    }

    if (encrypt) {
        __m128i len_blk = _mm_set_epi64x((long long)((uint64_t)aad_len * 8ULL), (long long)((uint64_t)len * 8ULL));
        y = x86_ghash_mul1(_mm_xor_si128(y, len_blk), hp[0], hpx[0]);
        _mm_storeu_si128((__m128i *)(void *)tag_io, _mm_xor_si128(x86_bswap128(y), s0));
    }

cleanup:
    fc_secure_wipe(rk, sizeof(rk));
    fc_secure_wipe(j0_bytes, sizeof(j0_bytes));
    fc_secure_wipe(expected, sizeof(expected));
    fc_secure_wipe(ks_bytes, sizeof(ks_bytes));
    fc_secure_wipe(pad, sizeof(pad));
    return rc;
}

FEATHER_TARGET_X86_AES
static void x86_aes_ctr_crypt(const uint8_t rk_bytes[240], uint32_t nr,
                              uint8_t iv_inout[16], const uint8_t *in, size_t len, uint8_t *out) {
    __m128i rk[15];
    for (uint32_t r = 0u; r <= nr; r++) {
        rk[r] = _mm_loadu_si128((const __m128i *)(const void *)(rk_bytes + (size_t)r * 16u));
    }

    uint64_t hi = fc_load_be64(iv_inout);
    uint64_t lo = fc_load_be64(iv_inout + 8u);
    size_t off = 0u;
    uint8_t cbuf[128];
    uint8_t ks_bytes[16];
    memset(ks_bytes, 0, sizeof(ks_bytes));

    while (off + 128u <= len) {
        for (size_t b = 0u; b < 8u; b++) {
            fc_store_be64(cbuf + b * 16u, hi);
            fc_store_be64(cbuf + b * 16u + 8u, lo);
            lo += 1ULL;
            if (lo == 0ULL) hi += 1ULL;
        }
        __m128i k0 = _mm_loadu_si128((const __m128i *)(const void *)(cbuf + 0u));
        __m128i k1 = _mm_loadu_si128((const __m128i *)(const void *)(cbuf + 16u));
        __m128i k2 = _mm_loadu_si128((const __m128i *)(const void *)(cbuf + 32u));
        __m128i k3 = _mm_loadu_si128((const __m128i *)(const void *)(cbuf + 48u));
        __m128i k4 = _mm_loadu_si128((const __m128i *)(const void *)(cbuf + 64u));
        __m128i k5 = _mm_loadu_si128((const __m128i *)(const void *)(cbuf + 80u));
        __m128i k6 = _mm_loadu_si128((const __m128i *)(const void *)(cbuf + 96u));
        __m128i k7 = _mm_loadu_si128((const __m128i *)(const void *)(cbuf + 112u));
        X86_AES_ENC8(rk, nr, k0, k1, k2, k3, k4, k5, k6, k7);
        _mm_storeu_si128((__m128i *)(void *)(out + off + 0u),
                         _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off + 0u)), k0));
        _mm_storeu_si128((__m128i *)(void *)(out + off + 16u),
                         _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off + 16u)), k1));
        _mm_storeu_si128((__m128i *)(void *)(out + off + 32u),
                         _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off + 32u)), k2));
        _mm_storeu_si128((__m128i *)(void *)(out + off + 48u),
                         _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off + 48u)), k3));
        _mm_storeu_si128((__m128i *)(void *)(out + off + 64u),
                         _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off + 64u)), k4));
        _mm_storeu_si128((__m128i *)(void *)(out + off + 80u),
                         _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off + 80u)), k5));
        _mm_storeu_si128((__m128i *)(void *)(out + off + 96u),
                         _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off + 96u)), k6));
        _mm_storeu_si128((__m128i *)(void *)(out + off + 112u),
                         _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off + 112u)), k7));
        off += 128u;
    }

    while (off + 64u <= len) {
        for (size_t b = 0u; b < 4u; b++) {
            fc_store_be64(cbuf + b * 16u, hi);
            fc_store_be64(cbuf + b * 16u + 8u, lo);
            lo += 1ULL;
            if (lo == 0ULL) hi += 1ULL;
        }
        __m128i k0 = _mm_loadu_si128((const __m128i *)(const void *)(cbuf + 0u));
        __m128i k1 = _mm_loadu_si128((const __m128i *)(const void *)(cbuf + 16u));
        __m128i k2 = _mm_loadu_si128((const __m128i *)(const void *)(cbuf + 32u));
        __m128i k3 = _mm_loadu_si128((const __m128i *)(const void *)(cbuf + 48u));
        X86_AES_ENC4(rk, nr, k0, k1, k2, k3);
        _mm_storeu_si128((__m128i *)(void *)(out + off + 0u),
                         _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off + 0u)), k0));
        _mm_storeu_si128((__m128i *)(void *)(out + off + 16u),
                         _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off + 16u)), k1));
        _mm_storeu_si128((__m128i *)(void *)(out + off + 32u),
                         _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off + 32u)), k2));
        _mm_storeu_si128((__m128i *)(void *)(out + off + 48u),
                         _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off + 48u)), k3));
        off += 64u;
    }

    while (off + 16u <= len) {
        fc_store_be64(cbuf, hi);
        fc_store_be64(cbuf + 8u, lo);
        lo += 1ULL;
        if (lo == 0ULL) hi += 1ULL;
        __m128i ks = _mm_loadu_si128((const __m128i *)(const void *)cbuf);
        X86_AES_ENC1(rk, nr, ks);
        _mm_storeu_si128((__m128i *)(void *)(out + off),
                         _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + off)), ks));
        off += 16u;
    }

    if (off < len) {
        size_t rem = len - off;
        fc_store_be64(cbuf, hi);
        fc_store_be64(cbuf + 8u, lo);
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
    fc_secure_wipe(rk, sizeof(rk));
    fc_secure_wipe(cbuf, sizeof(cbuf));
    fc_secure_wipe(ks_bytes, sizeof(ks_bytes));
}

#undef X86_AES_ENC1
#undef X86_AES_ENC4
#undef X86_AES_ENC8

#endif /* FEATHER_X86_64_INTRINSICS */

/* =========================================================================
 * Public AES-GCM (v1 Legacy 320B ABI & v2 8-Way 640B ABI) & Pre-Keyed AES-CTR
 * ========================================================================= */

static void fc_aes_encrypt_block_dispatch(const uint8_t rk[240], uint32_t nr,
                                          const uint8_t in[16], uint8_t out[16]) {
    uint32_t caps = feather_crypto_caps();
#if FEATHER_ARM64_INTRINSICS
    if ((caps & FEATHER_CAP_ARM_AES) != 0u) {
        arm_aes_encrypt_block_single(rk, nr, in, out);
        return;
    }
#elif FEATHER_X86_64_INTRINSICS
    if ((caps & FEATHER_CAP_X86_AESNI) != 0u) {
        x86_aes_encrypt_block_single(rk, nr, in, out);
        return;
    }
#else
    (void)caps;
#endif
    aes_encrypt_block_sw(rk, nr, in, out);
}

static int32_t fc_aes_gcm_validate_args(
    const void *ctx_buf,
    const uint8_t *nonce, size_t nonce_len,
    const uint8_t *aad, size_t aad_len,
    const uint8_t *in, size_t len,
    uint8_t *out, uint8_t *tag_io
) {
    if (ctx_buf == NULL || nonce == NULL || nonce_len == 0u || tag_io == NULL) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    if ((aad_len > 0u && aad == NULL) || (len > 0u && (in == NULL || out == NULL))) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    /* NIST SP 800-38D limits: P <= 2^39 - 256 bits, A <= 2^64 - 1 bits, IV <= 2^64 - 1 bits. */
    if ((uint64_t)len > 0xFFFFFFFE0ULL ||
        (uint64_t)aad_len > 0x1FFFFFFFFFFFFFFFULL ||
        (uint64_t)nonce_len > 0x1FFFFFFFFFFFFFFFULL) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    return FEATHER_CRYPTO_OK;
}

static int32_t fc_aes_gcm_exec_v2(
    const fc_aes_gcm_ctx_t *ctx,
    uint32_t caps,
    const uint8_t *nonce, size_t nonce_len,
    const uint8_t *aad, size_t aad_len,
    const uint8_t *in, size_t len,
    uint8_t *out, uint8_t *tag_io, int encrypt
) {
#if FEATHER_ARM64_INTRINSICS
    if ((caps & (FEATHER_CAP_ARM_AES | FEATHER_CAP_ARM_PMULL)) ==
        (FEATHER_CAP_ARM_AES | FEATHER_CAP_ARM_PMULL)) {
        return arm_aes_gcm_exec_ctx(ctx, nonce, nonce_len, aad, aad_len, in, len, out, tag_io, encrypt);
    }
#elif FEATHER_X86_64_INTRINSICS
    if ((caps & (FEATHER_CAP_X86_AESNI | FEATHER_CAP_X86_PCLMUL | FEATHER_CAP_X86_SSSE3)) ==
        (FEATHER_CAP_X86_AESNI | FEATHER_CAP_X86_PCLMUL | FEATHER_CAP_X86_SSSE3)) {
        return x86_aes_gcm_exec_ctx(ctx, nonce, nonce_len, aad, aad_len, in, len, out, tag_io, encrypt);
    }
#else
    (void)caps;
#endif
    return aes_gcm_exec_sw(ctx, nonce, nonce_len, aad, aad_len, in, len, out, tag_io, encrypt);
}

FEATHER_CRYPTO_EXPORT size_t feather_aes_gcm_ctx_size(void) {
    return sizeof(fc_aes_gcm_ctx_v1_t);
}

FEATHER_CRYPTO_API int32_t feather_aes_gcm_key_init(
    void *ctx_buf,
    const uint8_t *key,
    size_t key_len
) {
    if (ctx_buf == NULL || key == NULL) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    fc_aes_gcm_ctx_v1_t local;
    memset(&local, 0, sizeof(local));

    int32_t rc = aes_expand_key(key, key_len, local.rk, &local.nr);
    if (rc != FEATHER_CRYPTO_OK) {
        fc_secure_wipe(&local, sizeof(local));
        return rc;
    }

    uint8_t zero[16];
    memset(zero, 0, sizeof(zero));
    fc_aes_encrypt_block_dispatch(local.rk, local.nr, zero, local.h_pow[0]);
    for (int i = 1; i < 4; i++) {
        ghash_gf128_mul_sw(local.h_pow[i - 1], local.h_pow[0], local.h_pow[i]);
    }
    local.magic = FC_GCM_MAGIC;

    memcpy(ctx_buf, &local, sizeof(local));
    fc_secure_wipe(&local, sizeof(local));
    return FEATHER_CRYPTO_OK;
}

FEATHER_CRYPTO_EXPORT size_t feather_aes_gcm_ctx_size_v2(void) {
    return sizeof(fc_aes_gcm_ctx_t);
}

FEATHER_CRYPTO_EXPORT int32_t feather_aes_gcm_key_init_v2(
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
        fc_secure_wipe(&local, sizeof(local));
        return rc;
    }

    uint8_t zero[16];
    memset(zero, 0, sizeof(zero));
    fc_aes_encrypt_block_dispatch(local.rk, local.nr, zero, local.h_pow[0]);
    for (int i = 1; i < 8; i++) {
        ghash_gf128_mul_sw(local.h_pow[i - 1], local.h_pow[0], local.h_pow[i]);
    }
    for (int i = 0; i < 8; i++) {
        ghash_prep_h_entry(local.h_pow[i], local.h_prep[i], local.hpx[i]);
    }
    local.magic = FC_GCM_V2_MAGIC;

    memcpy(ctx_buf, &local, sizeof(local));
    fc_secure_wipe(&local, sizeof(local));
    return FEATHER_CRYPTO_OK;
}

static int32_t fc_aes_gcm_dispatch_v1(
    const void *ctx_buf,
    const uint8_t *nonce, size_t nonce_len,
    const uint8_t *aad, size_t aad_len,
    const uint8_t *in, size_t len,
    uint8_t *out, uint8_t *tag_io, int encrypt
) {
    int32_t rc = fc_aes_gcm_validate_args(ctx_buf, nonce, nonce_len, aad, aad_len, in, len, out, tag_io);
    if (rc != FEATHER_CRYPTO_OK) {
        return rc;
    }

    fc_aes_gcm_ctx_v1_t local_v1;
    memcpy(&local_v1, ctx_buf, sizeof(local_v1));
    if (local_v1.magic != FC_GCM_MAGIC ||
        (local_v1.nr != 10u && local_v1.nr != 12u && local_v1.nr != 14u)) {
        fc_secure_wipe(&local_v1, sizeof(local_v1));
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }

    fc_aes_gcm_ctx_t local_v2;
    memset(&local_v2, 0, sizeof(local_v2));
    memcpy(local_v2.rk, local_v1.rk, sizeof(local_v2.rk));
    memcpy(local_v2.h_pow, local_v1.h_pow, sizeof(local_v1.h_pow));
    local_v2.nr = local_v1.nr;
    local_v2.magic = FC_GCM_V2_MAGIC;

    uint32_t caps = feather_crypto_caps();
    int use_hw = 0;
#if FEATHER_ARM64_INTRINSICS
    use_hw = ((caps & (FEATHER_CAP_ARM_AES | FEATHER_CAP_ARM_PMULL)) ==
              (FEATHER_CAP_ARM_AES | FEATHER_CAP_ARM_PMULL));
#elif FEATHER_X86_64_INTRINSICS
    use_hw = ((caps & (FEATHER_CAP_X86_AESNI | FEATHER_CAP_X86_PCLMUL | FEATHER_CAP_X86_SSSE3)) ==
              (FEATHER_CAP_X86_AESNI | FEATHER_CAP_X86_PCLMUL | FEATHER_CAP_X86_SSSE3));
#endif
    if (use_hw) {
        for (int i = 4; i < 8; i++) {
            ghash_gf128_mul_sw(local_v2.h_pow[i - 1], local_v2.h_pow[0], local_v2.h_pow[i]);
        }
        for (int i = 0; i < 8; i++) {
            ghash_prep_h_entry(local_v2.h_pow[i], local_v2.h_prep[i], local_v2.hpx[i]);
        }
    }

    rc = fc_aes_gcm_exec_v2(&local_v2, caps, nonce, nonce_len, aad, aad_len, in, len, out, tag_io, encrypt);
    fc_secure_wipe(&local_v2, sizeof(local_v2));
    fc_secure_wipe(&local_v1, sizeof(local_v1));
    return rc;
}

static int32_t fc_aes_gcm_dispatch_v2(
    const void *ctx_buf,
    const uint8_t *nonce, size_t nonce_len,
    const uint8_t *aad, size_t aad_len,
    const uint8_t *in, size_t len,
    uint8_t *out, uint8_t *tag_io, int encrypt
) {
    int32_t rc = fc_aes_gcm_validate_args(ctx_buf, nonce, nonce_len, aad, aad_len, in, len, out, tag_io);
    if (rc != FEATHER_CRYPTO_OK) {
        return rc;
    }

    fc_aes_gcm_ctx_t local_copy;
    memcpy(&local_copy, ctx_buf, sizeof(local_copy));
    if (local_copy.magic != FC_GCM_V2_MAGIC ||
        (local_copy.nr != 10u && local_copy.nr != 12u && local_copy.nr != 14u)) {
        fc_secure_wipe(&local_copy, sizeof(local_copy));
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }

    rc = fc_aes_gcm_exec_v2(&local_copy, feather_crypto_caps(), nonce, nonce_len,
                            aad, aad_len, in, len, out, tag_io, encrypt);
    fc_secure_wipe(&local_copy, sizeof(local_copy));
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
    return fc_aes_gcm_dispatch_v1(ctx_buf, nonce, nonce_len, aad, aad_len, pt, pt_len, ct_out, tag_out, 1);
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
    return fc_aes_gcm_dispatch_v1(ctx_buf, nonce, nonce_len, aad, aad_len, ct, ct_len, pt_out, (uint8_t *)tag_in, 0);
}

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
) {
    return fc_aes_gcm_dispatch_v2(ctx_buf, nonce, nonce_len, aad, aad_len, pt, pt_len, ct_out, tag_out, 1);
}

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
) {
    return fc_aes_gcm_dispatch_v2(ctx_buf, nonce, nonce_len, aad, aad_len, ct, ct_len, pt_out, (uint8_t *)tag_in, 0);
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
    int32_t rc = feather_aes_gcm_key_init_v2(&ctx, key, key_len);
    if (rc != FEATHER_CRYPTO_OK) {
        return rc;
    }
    rc = fc_aes_gcm_dispatch_v2(&ctx, nonce, nonce_len, aad, aad_len, pt, pt_len, ct_out, tag_out, 1);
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
    int32_t rc = feather_aes_gcm_key_init_v2(&ctx, key, key_len);
    if (rc != FEATHER_CRYPTO_OK) {
        return rc;
    }
    rc = fc_aes_gcm_dispatch_v2(&ctx, nonce, nonce_len, aad, aad_len, ct, ct_len, pt_out, (uint8_t *)tag_in, 0);
    fc_secure_wipe(&ctx, sizeof(ctx));
    return rc;
}

FEATHER_COLD_OPT
static void aes_ctr_crypt_sw(const uint8_t rk[240], uint32_t nr,
                             uint8_t iv_inout[16], const uint8_t *in, size_t len, uint8_t *out) {
    uint64_t hi = fc_load_be64(iv_inout);
    uint64_t lo = fc_load_be64(iv_inout + 8u);
    size_t off = 0u;
    uint8_t cbuf[16], ks[16];
    memset(ks, 0, sizeof(ks));
    while (off < len) {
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
    fc_secure_wipe(cbuf, sizeof(cbuf));
    fc_secure_wipe(ks, sizeof(ks));
}

static void fc_aes_ctr_blocks_dispatch(const uint8_t rk[240], uint32_t nr,
                                       uint8_t iv_inout[16], const uint8_t *in, size_t len, uint8_t *out) {
    if (len == 0u) return;
    uint32_t caps = feather_crypto_caps();
#if FEATHER_ARM64_INTRINSICS
    if ((caps & FEATHER_CAP_ARM_AES) != 0u) {
        arm_aes_ctr_crypt(rk, nr, iv_inout, in, len, out);
        return;
    }
#elif FEATHER_X86_64_INTRINSICS
    if ((caps & FEATHER_CAP_X86_AESNI) != 0u) {
        x86_aes_ctr_crypt(rk, nr, iv_inout, in, len, out);
        return;
    }
#else
    (void)caps;
#endif
    aes_ctr_crypt_sw(rk, nr, iv_inout, in, len, out);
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
    if (len > 0u) {
        fc_aes_ctr_blocks_dispatch(rk, nr, iv_inout, in, len, out);
    }
    fc_secure_wipe(rk, sizeof(rk));
    return FEATHER_CRYPTO_OK;
}

#define FC_CTR_MAGIC 0x46435452u

typedef struct {
    uint8_t rk[240];
    uint8_t iv[16];
    uint8_t ks[16];
    uint32_t nr;
    uint32_t ks_used;
    uint32_t magic;
    uint32_t reserved[5];
} fc_aes_ctr_ctx_t;

typedef char fc_assert_ctr_ctx_size[(sizeof(fc_aes_ctr_ctx_t) == FEATHER_AES_CTR_CTX_SIZE) ? 1 : -1];

FEATHER_CRYPTO_EXPORT size_t feather_aes_ctr_ctx_size(void) {
    return sizeof(fc_aes_ctr_ctx_t);
}

FEATHER_CRYPTO_EXPORT int32_t feather_aes_ctr_ctx_init(
    void *ctx_buf,
    const uint8_t *key,
    size_t key_len,
    const uint8_t iv[16]
) {
    if (ctx_buf == NULL || key == NULL || iv == NULL) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    fc_aes_ctr_ctx_t local;
    memset(&local, 0, sizeof(local));
    int32_t rc = aes_expand_key(key, key_len, local.rk, &local.nr);
    if (rc != FEATHER_CRYPTO_OK) {
        fc_secure_wipe(&local, sizeof(local));
        return rc;
    }
    memcpy(local.iv, iv, 16u);
    local.ks_used = 0u;
    local.magic = FC_CTR_MAGIC;
    memcpy(ctx_buf, &local, sizeof(local));
    fc_secure_wipe(&local, sizeof(local));
    return FEATHER_CRYPTO_OK;
}

FEATHER_CRYPTO_EXPORT int32_t feather_aes_ctr_ctx_set_iv(
    void *ctx_buf,
    const uint8_t iv[16]
) {
    if (ctx_buf == NULL || iv == NULL) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    fc_aes_ctr_ctx_t local;
    memcpy(&local, ctx_buf, sizeof(local));
    if (local.magic != FC_CTR_MAGIC || (local.nr != 10u && local.nr != 12u && local.nr != 14u)) {
        fc_secure_wipe(&local, sizeof(local));
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    memcpy(local.iv, iv, 16u);
    fc_secure_wipe(local.ks, sizeof(local.ks));
    local.ks_used = 0u;
    memcpy(ctx_buf, &local, sizeof(local));
    fc_secure_wipe(&local, sizeof(local));
    return FEATHER_CRYPTO_OK;
}

static int32_t fc_aes_ctr_ctx_crypt_internal(fc_aes_ctr_ctx_t *ctx,
                                             const uint8_t *in, size_t len, uint8_t *out) {
    if (ctx->magic != FC_CTR_MAGIC ||
        (ctx->nr != 10u && ctx->nr != 12u && ctx->nr != 14u) ||
        ctx->ks_used > 16u) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    if (len == 0u) {
        return FEATHER_CRYPTO_OK;
    }

    size_t off = 0u;
    /* Consume any buffered partial-block keystream first. */
    if (ctx->ks_used > 0u && ctx->ks_used < 16u) {
        size_t avail = 16u - (size_t)ctx->ks_used;
        size_t take = (len < avail) ? len : avail;
        for (size_t i = 0u; i < take; i++) {
            out[i] = (uint8_t)(in[i] ^ ctx->ks[(size_t)ctx->ks_used + i]);
        }
        ctx->ks_used = (uint32_t)(ctx->ks_used + (uint32_t)take);
        if (ctx->ks_used == 16u) {
            fc_secure_wipe(ctx->ks, sizeof(ctx->ks));
            ctx->ks_used = 0u;
        }
        off += take;
        if (off == len) {
            return FEATHER_CRYPTO_OK;
        }
    }

    size_t rem_total = len - off;
    size_t full_bytes = rem_total & ~(size_t)15u;
    if (full_bytes > 0u) {
        fc_aes_ctr_blocks_dispatch(ctx->rk, ctx->nr, ctx->iv, in + off, full_bytes, out + off);
        off += full_bytes;
    }

    if (off < len) {
        size_t tail = len - off;
        fc_aes_encrypt_block_dispatch(ctx->rk, ctx->nr, ctx->iv, ctx->ks);
        uint64_t hi = fc_load_be64(ctx->iv);
        uint64_t lo = fc_load_be64(ctx->iv + 8u);
        lo += 1ULL;
        if (lo == 0ULL) hi += 1ULL;
        fc_store_be64(ctx->iv, hi);
        fc_store_be64(ctx->iv + 8u, lo);

        for (size_t i = 0u; i < tail; i++) {
            out[off + i] = (uint8_t)(in[off + i] ^ ctx->ks[i]);
        }
        ctx->ks_used = (uint32_t)tail;
    }

    return FEATHER_CRYPTO_OK;
}

FEATHER_CRYPTO_EXPORT int32_t feather_aes_ctr_ctx_crypt(
    void *ctx_buf,
    const uint8_t *in,
    size_t len,
    uint8_t *out
) {
    if (ctx_buf == NULL) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    if (len > 0u && (in == NULL || out == NULL)) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    fc_aes_ctr_ctx_t local;
    memcpy(&local, ctx_buf, sizeof(local));
    int32_t rc = fc_aes_ctr_ctx_crypt_internal(&local, in, len, out);
    if (rc == FEATHER_CRYPTO_OK) {
        memcpy(ctx_buf, &local, sizeof(local));
    }
    fc_secure_wipe(&local, sizeof(local));
    return rc;
}

FEATHER_CRYPTO_EXPORT void feather_aes_ctr_ctx_wipe(void *ctx_buf) {
    if (ctx_buf == NULL) {
        return;
    }
    fc_secure_wipe(ctx_buf, sizeof(fc_aes_ctr_ctx_t));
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
    for (size_t i = 0u; i < 8u; i++) {
        st[4u + i] = fc_load_le32(key32 + i * 4u);
    }
    st[12] = (uint32_t)(counter & 0xFFFFFFFFULL);
    st[13] = (uint32_t)(counter >> 32u);
    st[14] = fc_load_le32(nonce8 + 0u);
    st[15] = fc_load_le32(nonce8 + 4u);
}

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
    for (size_t i = 0u; i < 16u; i++) {
        fc_store_le32(out + i * 4u, x[i] + st[i]);
    }
    fc_secure_wipe(x, sizeof(x));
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

#define SSE2_QR(a, b, c, d) do { \
    (a) = _mm_add_epi32((a), (b)); (d) = sse2_rotl32(_mm_xor_si128((d), (a)), 16); \
    (c) = _mm_add_epi32((c), (d)); (b) = sse2_rotl32(_mm_xor_si128((b), (c)), 12); \
    (a) = _mm_add_epi32((a), (b)); (d) = sse2_rotl32(_mm_xor_si128((d), (a)), 8);  \
    (c) = _mm_add_epi32((c), (d)); (b) = sse2_rotl32(_mm_xor_si128((b), (c)), 7);  \
} while (0)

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

#define SSSE3_QR(a, b, c, d, r16, r8) do { \
    (a) = _mm_add_epi32((a), (b)); (d) = _mm_shuffle_epi8(_mm_xor_si128((d), (a)), (r16)); \
    (c) = _mm_add_epi32((c), (d)); (b) = sse2_rotl32(_mm_xor_si128((b), (c)), 12);         \
    (a) = _mm_add_epi32((a), (b)); (d) = _mm_shuffle_epi8(_mm_xor_si128((d), (a)), (r8));  \
    (c) = _mm_add_epi32((c), (d)); (b) = sse2_rotl32(_mm_xor_si128((b), (c)), 7);          \
} while (0)

FEATHER_TARGET_X86_SSSE3
static size_t chacha20_xor_ssse3_4(const uint32_t init[16], uint64_t *counter_io,
                                   const uint8_t *in, size_t len, uint8_t *out) {
    const __m128i rot16 = _mm_setr_epi8(2, 3, 0, 1, 6, 7, 4, 5, 10, 11, 8, 9, 14, 15, 12, 13);
    const __m128i rot8  = _mm_setr_epi8(3, 0, 1, 2, 7, 4, 5, 6, 11, 8, 9, 10, 15, 12, 13, 14);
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
            SSSE3_QR(x0, x4, x8,  x12, rot16, rot8);
            SSSE3_QR(x1, x5, x9,  x13, rot16, rot8);
            SSSE3_QR(x2, x6, x10, x14, rot16, rot8);
            SSSE3_QR(x3, x7, x11, x15, rot16, rot8);
            SSSE3_QR(x0, x5, x10, x15, rot16, rot8);
            SSSE3_QR(x1, x6, x11, x12, rot16, rot8);
            SSSE3_QR(x2, x7, x8,  x13, rot16, rot8);
            SSSE3_QR(x3, x4, x9,  x14, rot16, rot8);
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

#undef SSSE3_QR

FEATHER_TARGET_X86_AVX2_INLINE __m256i avx2_rotl32(__m256i v, int n) {
    return _mm256_or_si256(_mm256_slli_epi32(v, n), _mm256_srli_epi32(v, 32 - n));
}

FEATHER_TARGET_X86_AVX2_INLINE void avx2_xor_transpose8(
    __m256i r0, __m256i r1, __m256i r2, __m256i r3,
    const uint8_t *in, uint8_t *out, size_t col_off
) {
    __m256i t0 = _mm256_unpacklo_epi32(r0, r1);
    __m256i t1 = _mm256_unpackhi_epi32(r0, r1);
    __m256i t2 = _mm256_unpacklo_epi32(r2, r3);
    __m256i t3 = _mm256_unpackhi_epi32(r2, r3);

    __m256i b0 = _mm256_unpacklo_epi64(t0, t2);
    __m256i b1 = _mm256_unpackhi_epi64(t0, t2);
    __m256i b2 = _mm256_unpacklo_epi64(t1, t3);
    __m256i b3 = _mm256_unpackhi_epi64(t1, t3);

    _mm_storeu_si128((__m128i *)(void *)(out + col_off + 0u),
                     _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + col_off + 0u)),
                                   _mm256_castsi256_si128(b0)));
    _mm_storeu_si128((__m128i *)(void *)(out + col_off + 64u),
                     _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + col_off + 64u)),
                                   _mm256_castsi256_si128(b1)));
    _mm_storeu_si128((__m128i *)(void *)(out + col_off + 128u),
                     _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + col_off + 128u)),
                                   _mm256_castsi256_si128(b2)));
    _mm_storeu_si128((__m128i *)(void *)(out + col_off + 192u),
                     _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + col_off + 192u)),
                                   _mm256_castsi256_si128(b3)));

    _mm_storeu_si128((__m128i *)(void *)(out + col_off + 256u),
                     _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + col_off + 256u)),
                                   _mm256_extracti128_si256(b0, 1)));
    _mm_storeu_si128((__m128i *)(void *)(out + col_off + 320u),
                     _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + col_off + 320u)),
                                   _mm256_extracti128_si256(b1, 1)));
    _mm_storeu_si128((__m128i *)(void *)(out + col_off + 384u),
                     _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + col_off + 384u)),
                                   _mm256_extracti128_si256(b2, 1)));
    _mm_storeu_si128((__m128i *)(void *)(out + col_off + 448u),
                     _mm_xor_si128(_mm_loadu_si128((const __m128i *)(const void *)(in + col_off + 448u)),
                                   _mm256_extracti128_si256(b3, 1)));
}

#define AVX2_QR(a, b, c, d, r16, r8) do { \
    (a) = _mm256_add_epi32((a), (b)); (d) = _mm256_shuffle_epi8(_mm256_xor_si256((d), (a)), (r16)); \
    (c) = _mm256_add_epi32((c), (d)); (b) = avx2_rotl32(_mm256_xor_si256((b), (c)), 12);            \
    (a) = _mm256_add_epi32((a), (b)); (d) = _mm256_shuffle_epi8(_mm256_xor_si256((d), (a)), (r8));  \
    (c) = _mm256_add_epi32((c), (d)); (b) = avx2_rotl32(_mm256_xor_si256((b), (c)), 7);             \
} while (0)

FEATHER_TARGET_X86_AVX2
static size_t chacha20_xor_avx2_8(const uint32_t init[16], uint64_t *counter_io,
                                  const uint8_t *in, size_t len, uint8_t *out) {
    const __m256i rot16 = _mm256_setr_epi8(
        2, 3, 0, 1, 6, 7, 4, 5, 10, 11, 8, 9, 14, 15, 12, 13,
        2, 3, 0, 1, 6, 7, 4, 5, 10, 11, 8, 9, 14, 15, 12, 13
    );
    const __m256i rot8 = _mm256_setr_epi8(
        3, 0, 1, 2, 7, 4, 5, 6, 11, 8, 9, 10, 15, 12, 13, 14,
        3, 0, 1, 2, 7, 4, 5, 6, 11, 8, 9, 10, 15, 12, 13, 14
    );
    uint64_t ctr = *counter_io;
    size_t off = 0u;

    while (off + 512u <= len) {
        __m256i i12 = _mm256_setr_epi32(
            (int)(uint32_t)(ctr + 0ULL), (int)(uint32_t)(ctr + 1ULL),
            (int)(uint32_t)(ctr + 2ULL), (int)(uint32_t)(ctr + 3ULL),
            (int)(uint32_t)(ctr + 4ULL), (int)(uint32_t)(ctr + 5ULL),
            (int)(uint32_t)(ctr + 6ULL), (int)(uint32_t)(ctr + 7ULL)
        );
        __m256i i13 = _mm256_setr_epi32(
            (int)(uint32_t)((ctr + 0ULL) >> 32u), (int)(uint32_t)((ctr + 1ULL) >> 32u),
            (int)(uint32_t)((ctr + 2ULL) >> 32u), (int)(uint32_t)((ctr + 3ULL) >> 32u),
            (int)(uint32_t)((ctr + 4ULL) >> 32u), (int)(uint32_t)((ctr + 5ULL) >> 32u),
            (int)(uint32_t)((ctr + 6ULL) >> 32u), (int)(uint32_t)((ctr + 7ULL) >> 32u)
        );
        ctr += 8ULL;

        __m256i x0  = _mm256_set1_epi32((int)init[0]);
        __m256i x1  = _mm256_set1_epi32((int)init[1]);
        __m256i x2  = _mm256_set1_epi32((int)init[2]);
        __m256i x3  = _mm256_set1_epi32((int)init[3]);
        __m256i x4  = _mm256_set1_epi32((int)init[4]);
        __m256i x5  = _mm256_set1_epi32((int)init[5]);
        __m256i x6  = _mm256_set1_epi32((int)init[6]);
        __m256i x7  = _mm256_set1_epi32((int)init[7]);
        __m256i x8  = _mm256_set1_epi32((int)init[8]);
        __m256i x9  = _mm256_set1_epi32((int)init[9]);
        __m256i x10 = _mm256_set1_epi32((int)init[10]);
        __m256i x11 = _mm256_set1_epi32((int)init[11]);
        __m256i x12 = i12;
        __m256i x13 = i13;
        __m256i x14 = _mm256_set1_epi32((int)init[14]);
        __m256i x15 = _mm256_set1_epi32((int)init[15]);

        for (int r = 0; r < 10; r++) {
            AVX2_QR(x0, x4, x8,  x12, rot16, rot8);
            AVX2_QR(x1, x5, x9,  x13, rot16, rot8);
            AVX2_QR(x2, x6, x10, x14, rot16, rot8);
            AVX2_QR(x3, x7, x11, x15, rot16, rot8);
            AVX2_QR(x0, x5, x10, x15, rot16, rot8);
            AVX2_QR(x1, x6, x11, x12, rot16, rot8);
            AVX2_QR(x2, x7, x8,  x13, rot16, rot8);
            AVX2_QR(x3, x4, x9,  x14, rot16, rot8);
        }

        avx2_xor_transpose8(_mm256_add_epi32(x0, _mm256_set1_epi32((int)init[0])),
                            _mm256_add_epi32(x1, _mm256_set1_epi32((int)init[1])),
                            _mm256_add_epi32(x2, _mm256_set1_epi32((int)init[2])),
                            _mm256_add_epi32(x3, _mm256_set1_epi32((int)init[3])),
                            in + off, out + off, 0u);
        avx2_xor_transpose8(_mm256_add_epi32(x4, _mm256_set1_epi32((int)init[4])),
                            _mm256_add_epi32(x5, _mm256_set1_epi32((int)init[5])),
                            _mm256_add_epi32(x6, _mm256_set1_epi32((int)init[6])),
                            _mm256_add_epi32(x7, _mm256_set1_epi32((int)init[7])),
                            in + off, out + off, 16u);
        avx2_xor_transpose8(_mm256_add_epi32(x8, _mm256_set1_epi32((int)init[8])),
                            _mm256_add_epi32(x9, _mm256_set1_epi32((int)init[9])),
                            _mm256_add_epi32(x10, _mm256_set1_epi32((int)init[10])),
                            _mm256_add_epi32(x11, _mm256_set1_epi32((int)init[11])),
                            in + off, out + off, 32u);
        avx2_xor_transpose8(_mm256_add_epi32(x12, i12),
                            _mm256_add_epi32(x13, i13),
                            _mm256_add_epi32(x14, _mm256_set1_epi32((int)init[14])),
                            _mm256_add_epi32(x15, _mm256_set1_epi32((int)init[15])),
                            in + off, out + off, 48u);
        off += 512u;
    }

    *counter_io = ctr;
    _mm256_zeroupper();
    return off;
}

#undef AVX2_QR
#endif /* FEATHER_X86_64_INTRINSICS */

static void chacha20_xor_stream(const uint8_t key32[32], uint64_t seq, uint64_t counter,
                                const uint8_t *in, size_t len, uint8_t *out) {
    if (len == 0u) {
        return;
    }
    uint32_t st[16];
    uint8_t ks[64];
    memset(ks, 0, sizeof(ks));
    chacha20_init_state(st, key32, seq, counter);
    size_t off = 0u;
    uint32_t caps = feather_crypto_caps();

#if FEATHER_ARM64_INTRINSICS
    if (len >= 256u && (caps & FEATHER_CAP_ARM_NEON) != 0u) {
        off = chacha20_xor_neon4(st, &counter, in, len, out);
    }
#elif FEATHER_X86_64_INTRINSICS
    if (len - off >= 512u && (caps & FEATHER_CAP_X86_AVX2) != 0u) {
        off += chacha20_xor_avx2_8(st, &counter, in + off, len - off, out + off);
    }
    if (len - off >= 256u && (caps & FEATHER_CAP_X86_SSSE3) != 0u) {
        off += chacha20_xor_ssse3_4(st, &counter, in + off, len - off, out + off);
    } else if (len - off >= 256u && (caps & FEATHER_CAP_X86_SSE2) != 0u) {
        off += chacha20_xor_sse2_4(st, &counter, in + off, len - off, out + off);
    }
#else
    (void)caps;
#endif

    while (off < len) {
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
    fc_secure_wipe(ks, sizeof(ks));
}

/* =========================================================================
 * Poly1305 (64-bit __uint128_t / MSVC _umul128 + Portable 32-bit Fallback)
 * ========================================================================= */

#if (!defined(__SIZEOF_INT128__) && !(defined(_MSC_VER) && defined(_M_X64))) || defined(FEATHER_CRYPTO_TEST_HOOKS)
static void poly1305_mac_32(const uint8_t key32[32], const uint8_t *msg, size_t len, uint8_t tag[16]) {
    uint32_t r0 = (fc_load_le32(key32 + 0u))        & 0x3ffffffu;
    uint32_t r1 = (fc_load_le32(key32 + 3u) >> 2u)  & 0x3ffff03u;
    uint32_t r2 = (fc_load_le32(key32 + 6u) >> 4u)  & 0x3ffc0ffu;
    uint32_t r3 = (fc_load_le32(key32 + 9u) >> 6u)  & 0x3f03fffu;
    uint32_t r4 = (fc_load_le32(key32 + 12u) >> 8u) & 0x00fffffu;

    uint32_t s1 = r1 * 5u, s2 = r2 * 5u, s3 = r3 * 5u, s4 = r4 * 5u;
    uint32_t h0 = 0u, h1 = 0u, h2 = 0u, h3 = 0u, h4 = 0u;
    uint8_t block[16];
    memset(block, 0, sizeof(block));

    while (len > 0u) {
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
    fc_secure_wipe(block, sizeof(block));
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
    uint8_t block[16];
    memset(block, 0, sizeof(block));

    while (len > 0u) {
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
    uint64_t mask = 0ULL - (g2 >> 2u);
    h0 = (h0 & ~mask) | ((uint64_t)g0 & mask);
    h1 = (h1 & ~mask) | ((uint64_t)g1 & mask);

    uint64_t pad0 = fc_load_le64(key32 + 16u);
    uint64_t pad1 = fc_load_le64(key32 + 24u);
    fc_u128 f0 = (fc_u128)h0 + pad0;
    uint64_t f1 = h1 + pad1 + (uint64_t)(f0 >> 64u);
    fc_store_le64(tag + 0u, (uint64_t)f0);
    fc_store_le64(tag + 8u, f1);
    fc_secure_wipe(block, sizeof(block));
}
#elif defined(_MSC_VER) && defined(_M_X64)
static inline void fc_msvc_muladd128(uint64_t a, uint64_t b, uint64_t *lo, uint64_t *hi) {
    uint64_t p_hi = 0ULL;
    uint64_t p_lo = _umul128(a, b, &p_hi);
    unsigned char c = _addcarry_u64(0, *lo, p_lo, lo);
    (void)_addcarry_u64(c, *hi, p_hi, hi);
}

FEATHER_NOINLINE
static void poly1305_mac_64(const uint8_t key32[32], const uint8_t *msg, size_t len, uint8_t tag[16]) {
    uint64_t r0 = fc_load_le64(key32 + 0u) & 0x0ffffffc0fffffffULL;
    uint64_t r1 = fc_load_le64(key32 + 8u) & 0x0ffffffc0ffffffcULL;
    uint64_t s1 = r1 + (r1 >> 2u);

    uint64_t h0 = 0ULL, h1 = 0ULL, h2 = 0ULL;
    uint8_t block[16];
    memset(block, 0, sizeof(block));

    while (len > 0u) {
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

        unsigned char c = _addcarry_u64(0, h0, m0, &h0);
        c = _addcarry_u64(c, h1, m1, &h1);
        h2 += hibit + (uint64_t)c;

        uint64_t d0_lo = 0ULL, d0_hi = 0ULL;
        uint64_t d1_lo = 0ULL, d1_hi = 0ULL;
        fc_msvc_muladd128(h0, r0, &d0_lo, &d0_hi);
        fc_msvc_muladd128(h1, s1, &d0_lo, &d0_hi);

        fc_msvc_muladd128(h0, r1, &d1_lo, &d1_hi);
        fc_msvc_muladd128(h1, r0, &d1_lo, &d1_hi);
        fc_msvc_muladd128(h2, s1, &d1_lo, &d1_hi);
        uint64_t d2 = h2 * r0;

        h0 = d0_lo;
        c = _addcarry_u64(0, d1_lo, d0_hi, &h1);
        d2 += d1_hi + (uint64_t)c;

        uint64_t carry = (d2 >> 2u) * 5ULL;
        h2 = d2 & 3ULL;
        c = _addcarry_u64(0, h0, carry, &h0);
        c = _addcarry_u64(c, h1, 0ULL, &h1);
        h2 += (uint64_t)c;
    }

    uint64_t carry = (h2 >> 2u) * 5ULL;
    h2 &= 3ULL;
    unsigned char c = _addcarry_u64(0, h0, carry, &h0);
    c = _addcarry_u64(c, h1, 0ULL, &h1);
    h2 += (uint64_t)c;

    uint64_t g0 = 0ULL, g1 = 0ULL;
    c = _addcarry_u64(0, h0, 5ULL, &g0);
    c = _addcarry_u64(c, h1, 0ULL, &g1);
    uint64_t g2 = h2 + (uint64_t)c;
    uint64_t mask = 0ULL - (g2 >> 2u);
    h0 = (h0 & ~mask) | (g0 & mask);
    h1 = (h1 & ~mask) | (g1 & mask);

    uint64_t f0 = 0ULL, f1 = 0ULL;
    c = _addcarry_u64(0, h0, fc_load_le64(key32 + 16u), &f0);
    (void)_addcarry_u64(c, h1, fc_load_le64(key32 + 24u), &f1);
    fc_store_le64(tag + 0u, f0);
    fc_store_le64(tag + 8u, f1);
    fc_secure_wipe(block, sizeof(block));
}
#endif

static void poly1305_mac(const uint8_t key32[32], const uint8_t *msg, size_t len, uint8_t tag[16]) {
#if defined(__SIZEOF_INT128__) || (defined(_MSC_VER) && defined(_M_X64))
    poly1305_mac_64(key32, msg, len, tag);
#else
    poly1305_mac_32(key32, msg, len, tag);
#endif
}

#ifdef FEATHER_CRYPTO_TEST_HOOKS
void feather_crypto_test_poly1305_32(const uint8_t key32[32], const uint8_t *msg, size_t len, uint8_t tag[16]) {
    poly1305_mac_32(key32, msg, len, tag);
}
void feather_crypto_test_poly1305_default(const uint8_t key32[32], const uint8_t *msg, size_t len, uint8_t tag[16]) {
    poly1305_mac(key32, msg, len, tag);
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
    fc_secure_wipe(expected_tag, sizeof(expected_tag));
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
    fc_secure_wipe(dec, sizeof(dec));
    return result;
}

/* =========================================================================
 * SHA-256 (Standalone: ARMv8 SHA2 / x86_64 SHA-NI / Fast SW) & SHA-512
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

static void fc_sha256_compress_sw(uint32_t state[8], const uint8_t *p, size_t nblocks) {
    uint32_t w[64];
    while (nblocks-- > 0u) {
        for (size_t i = 0u; i < 16u; i++) {
            w[i] = fc_load_be32(p + i * 4u);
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
        p += 64u;
    }
    fc_secure_wipe(w, sizeof(w));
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

#if FEATHER_X86_64_INTRINSICS
FEATHER_TARGET_X86_SHA
static void fc_sha256_compress_x86_sha(uint32_t state[8], const uint8_t *p, size_t nblocks) {
    const __m128i shuf_mask = _mm_setr_epi8(
        3, 2, 1, 0,  7, 6, 5, 4,  11, 10, 9, 8,  15, 14, 13, 12
    );

    /* Pack state into SHA-NI layout: state0=[F,E,B,A], state1=[H,G,D,C] (lane0..lane3). */
    __m128i tmp    = _mm_shuffle_epi32(_mm_loadu_si128((const __m128i *)(const void *)&state[0]), 0xB1);
    __m128i state1 = _mm_shuffle_epi32(_mm_loadu_si128((const __m128i *)(const void *)&state[4]), 0x1B);
    __m128i state0 = _mm_alignr_epi8(tmp, state1, 8);
    state1         = _mm_blend_epi16(state1, tmp, 0xF0);

    while (nblocks-- > 0u) {
        __m128i abef_save = state0;
        __m128i cdgh_save = state1;

        __m128i msg0 = _mm_shuffle_epi8(_mm_loadu_si128((const __m128i *)(const void *)(p + 0u)),  shuf_mask);
        __m128i msg1 = _mm_shuffle_epi8(_mm_loadu_si128((const __m128i *)(const void *)(p + 16u)), shuf_mask);
        __m128i msg2 = _mm_shuffle_epi8(_mm_loadu_si128((const __m128i *)(const void *)(p + 32u)), shuf_mask);
        __m128i msg3 = _mm_shuffle_epi8(_mm_loadu_si128((const __m128i *)(const void *)(p + 48u)), shuf_mask);
        p += 64u;

        __m128i msg;

#define FC_X86_SHA_R4(m_var, ki) do { \
        msg = _mm_add_epi32((m_var), _mm_loadu_si128((const __m128i *)(const void *)&kFcSha256K[(ki)])); \
        state1 = _mm_sha256rnds2_epu32(state1, state0, msg); \
        msg = _mm_shuffle_epi32(msg, 0x0E); \
        state0 = _mm_sha256rnds2_epu32(state0, state1, msg); \
    } while (0)

        /* Rounds 0..15 */
        FC_X86_SHA_R4(msg0, 0u);
        FC_X86_SHA_R4(msg1, 4u);
        msg0 = _mm_sha256msg1_epu32(msg0, msg1);
        FC_X86_SHA_R4(msg2, 8u);
        msg1 = _mm_sha256msg1_epu32(msg1, msg2);
        FC_X86_SHA_R4(msg3, 12u);
        tmp  = _mm_alignr_epi8(msg3, msg2, 4);
        msg0 = _mm_add_epi32(msg0, tmp);
        msg0 = _mm_sha256msg2_epu32(msg0, msg3);
        msg2 = _mm_sha256msg1_epu32(msg2, msg3);

        /* Rounds 16..31 */
        FC_X86_SHA_R4(msg0, 16u);
        tmp  = _mm_alignr_epi8(msg0, msg3, 4);
        msg1 = _mm_add_epi32(msg1, tmp);
        msg1 = _mm_sha256msg2_epu32(msg1, msg0);
        msg3 = _mm_sha256msg1_epu32(msg3, msg0);

        FC_X86_SHA_R4(msg1, 20u);
        tmp  = _mm_alignr_epi8(msg1, msg0, 4);
        msg2 = _mm_add_epi32(msg2, tmp);
        msg2 = _mm_sha256msg2_epu32(msg2, msg1);
        msg0 = _mm_sha256msg1_epu32(msg0, msg1);

        FC_X86_SHA_R4(msg2, 24u);
        tmp  = _mm_alignr_epi8(msg2, msg1, 4);
        msg3 = _mm_add_epi32(msg3, tmp);
        msg3 = _mm_sha256msg2_epu32(msg3, msg2);
        msg1 = _mm_sha256msg1_epu32(msg1, msg2);

        FC_X86_SHA_R4(msg3, 28u);
        tmp  = _mm_alignr_epi8(msg3, msg2, 4);
        msg0 = _mm_add_epi32(msg0, tmp);
        msg0 = _mm_sha256msg2_epu32(msg0, msg3);
        msg2 = _mm_sha256msg1_epu32(msg2, msg3);

        /* Rounds 32..47 */
        FC_X86_SHA_R4(msg0, 32u);
        tmp  = _mm_alignr_epi8(msg0, msg3, 4);
        msg1 = _mm_add_epi32(msg1, tmp);
        msg1 = _mm_sha256msg2_epu32(msg1, msg0);
        msg3 = _mm_sha256msg1_epu32(msg3, msg0);

        FC_X86_SHA_R4(msg1, 36u);
        tmp  = _mm_alignr_epi8(msg1, msg0, 4);
        msg2 = _mm_add_epi32(msg2, tmp);
        msg2 = _mm_sha256msg2_epu32(msg2, msg1);
        msg0 = _mm_sha256msg1_epu32(msg0, msg1);

        FC_X86_SHA_R4(msg2, 40u);
        tmp  = _mm_alignr_epi8(msg2, msg1, 4);
        msg3 = _mm_add_epi32(msg3, tmp);
        msg3 = _mm_sha256msg2_epu32(msg3, msg2);
        msg1 = _mm_sha256msg1_epu32(msg1, msg2);

        FC_X86_SHA_R4(msg3, 44u);
        tmp  = _mm_alignr_epi8(msg3, msg2, 4);
        msg0 = _mm_add_epi32(msg0, tmp);
        msg0 = _mm_sha256msg2_epu32(msg0, msg3);
        msg2 = _mm_sha256msg1_epu32(msg2, msg3);

        /* Rounds 48..63 */
        FC_X86_SHA_R4(msg0, 48u);
        tmp  = _mm_alignr_epi8(msg0, msg3, 4);
        msg1 = _mm_add_epi32(msg1, tmp);
        msg1 = _mm_sha256msg2_epu32(msg1, msg0);
        msg3 = _mm_sha256msg1_epu32(msg3, msg0);

        FC_X86_SHA_R4(msg1, 52u);
        tmp  = _mm_alignr_epi8(msg1, msg0, 4);
        msg2 = _mm_add_epi32(msg2, tmp);
        msg2 = _mm_sha256msg2_epu32(msg2, msg1);

        FC_X86_SHA_R4(msg2, 56u);
        tmp  = _mm_alignr_epi8(msg2, msg1, 4);
        msg3 = _mm_add_epi32(msg3, tmp);
        msg3 = _mm_sha256msg2_epu32(msg3, msg2);

        FC_X86_SHA_R4(msg3, 60u);

#undef FC_X86_SHA_R4

        state0 = _mm_add_epi32(state0, abef_save);
        state1 = _mm_add_epi32(state1, cdgh_save);
    }

    tmp    = _mm_shuffle_epi32(state0, 0x1B);
    state1 = _mm_shuffle_epi32(state1, 0xB1);
    state0 = _mm_blend_epi16(tmp, state1, 0xF0);
    state1 = _mm_alignr_epi8(state1, tmp, 8);
    _mm_storeu_si128((__m128i *)(void *)&state[0], state0);
    _mm_storeu_si128((__m128i *)(void *)&state[4], state1);
}
#endif

static void fc_sha256_compress_blocks(uint32_t state[8], const uint8_t *p, size_t nblocks) {
    if (nblocks == 0u) return;
#if FEATHER_ARM64_INTRINSICS
    if ((feather_crypto_caps() & FEATHER_CAP_ARM_SHA2) != 0u) {
        fc_sha256_compress_arm64(state, p, nblocks);
        return;
    }
#elif FEATHER_X86_64_INTRINSICS
    if ((feather_crypto_caps() & FEATHER_CAP_X86_SHA) != 0u) {
        fc_sha256_compress_x86_sha(state, p, nblocks);
        return;
    }
#endif
    fc_sha256_compress_sw(state, p, nblocks);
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

FEATHER_CRYPTO_EXPORT int32_t feather_sha256(
    const uint8_t *data,
    size_t len,
    uint8_t digest_out[32]
) {
    if (digest_out == NULL || (len > 0u && data == NULL)) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    fc_sha256_ctx_t ctx;
    fc_sha256_init(&ctx);
    if (len > 0u) {
        fc_sha256_update(&ctx, data, len);
    }
    fc_sha256_final(&ctx, digest_out);
    fc_secure_wipe(&ctx, sizeof(ctx));
    return FEATHER_CRYPTO_OK;
}

/* FIPS 180-4 SHA-512 (Fast 64-bit C11) */

static const uint64_t kFcSha512K[80] = {
    0x428a2f98d728ae22ULL, 0x7137449123ef65cdULL, 0xb5c0fbcfec4d3b2fULL, 0xe9b5dba58189dbbcULL,
    0x3956c25bf348b538ULL, 0x59f111f1b605d019ULL, 0x923f82a4af194f9bULL, 0xab1c5ed5da6d8118ULL,
    0xd807aa98a3030242ULL, 0x12835b0145706fbeULL, 0x243185be4ee4b28cULL, 0x550c7dc3d5ffb4e2ULL,
    0x72be5d74f27b896fULL, 0x80deb1fe3b1696b1ULL, 0x9bdc06a725c71235ULL, 0xc19bf174cf692694ULL,
    0xe49b69c19ef14ad2ULL, 0xefbe4786384f25e3ULL, 0x0fc19dc68b8cd5b5ULL, 0x240ca1cc77ac9c65ULL,
    0x2de92c6f592b0275ULL, 0x4a7484aa6ea6e483ULL, 0x5cb0a9dcbd41fbd4ULL, 0x76f988da831153b5ULL,
    0x983e5152ee66dfabULL, 0xa831c66d2db43210ULL, 0xb00327c898fb213fULL, 0xbf597fc7beef0ee4ULL,
    0xc6e00bf33da88fc2ULL, 0xd5a79147930aa725ULL, 0x06ca6351e003826fULL, 0x142929670a0e6e70ULL,
    0x27b70a8546d22ffcULL, 0x2e1b21385c26c926ULL, 0x4d2c6dfc5ac42aedULL, 0x53380d139d95b3dfULL,
    0x650a73548baf63deULL, 0x766a0abb3c77b2a8ULL, 0x81c2c92e47edaee6ULL, 0x92722c851482353bULL,
    0xa2bfe8a14cf10364ULL, 0xa81a664bbc423001ULL, 0xc24b8b70d0f89791ULL, 0xc76c51a30654be30ULL,
    0xd192e819d6ef5218ULL, 0xd69906245565a910ULL, 0xf40e35855771202aULL, 0x106aa07032bbd1b8ULL,
    0x19a4c116b8d2d0c8ULL, 0x1e376c085141ab53ULL, 0x2748774cdf8eeb99ULL, 0x34b0bcb5e19b48a8ULL,
    0x391c0cb3c5c95a63ULL, 0x4ed8aa4ae3418acbULL, 0x5b9cca4f7763e373ULL, 0x682e6ff3d6b2b8a3ULL,
    0x748f82ee5defb2fcULL, 0x78a5636f43172f60ULL, 0x84c87814a1f0ab72ULL, 0x8cc702081a6439ecULL,
    0x90befffa23631e28ULL, 0xa4506cebde82bde9ULL, 0xbef9a3f7b2c67915ULL, 0xc67178f2e372532bULL,
    0xca273eceea26619cULL, 0xd186b8c721c0c207ULL, 0xeada7dd6cde0eb1eULL, 0xf57d4f7fee6ed178ULL,
    0x06f067aa72176fbaULL, 0x0a637dc5a2c898a6ULL, 0x113f9804bef90daeULL, 0x1b710b35131c471bULL,
    0x28db77f523047d84ULL, 0x32caab7b40c72493ULL, 0x3c9ebe0a15c9bebcULL, 0x431d67c49c100d4cULL,
    0x4cc5d4becb3e42b6ULL, 0x597f299cfc657e2aULL, 0x5fcb6fab3ad6faecULL, 0x6c44198c4a475817ULL
};

typedef struct {
    uint64_t state[8];
    uint64_t total_lo;
    uint64_t total_hi;
    uint8_t block[128];
    size_t block_len;
} fc_sha512_ctx_t;

static void fc_sha512_compress_blocks(uint64_t state[8], const uint8_t *p, size_t nblocks) {
    uint64_t w[80];
    while (nblocks-- > 0u) {
        for (size_t i = 0u; i < 16u; i++) {
            w[i] = fc_load_be64(p + i * 8u);
        }
        for (size_t i = 16u; i < 80u; i++) {
            uint64_t s0 = fc_rotr64(w[i - 15u], 1u) ^ fc_rotr64(w[i - 15u], 8u) ^ (w[i - 15u] >> 7u);
            uint64_t s1 = fc_rotr64(w[i - 2u], 19u) ^ fc_rotr64(w[i - 2u], 61u) ^ (w[i - 2u] >> 6u);
            w[i] = w[i - 16u] + s0 + w[i - 7u] + s1;
        }

        uint64_t a = state[0], b = state[1], c = state[2], d = state[3];
        uint64_t e = state[4], f = state[5], g = state[6], h = state[7];

        for (size_t i = 0u; i < 80u; i++) {
            uint64_t S1 = fc_rotr64(e, 14u) ^ fc_rotr64(e, 18u) ^ fc_rotr64(e, 41u);
            uint64_t ch = (e & f) ^ ((~e) & g);
            uint64_t t1 = h + S1 + ch + kFcSha512K[i] + w[i];
            uint64_t S0 = fc_rotr64(a, 28u) ^ fc_rotr64(a, 34u) ^ fc_rotr64(a, 39u);
            uint64_t maj = (a & b) ^ (a & c) ^ (b & c);
            uint64_t t2 = S0 + maj;

            h = g; g = f; f = e; e = d + t1;
            d = c; c = b; b = a; a = t1 + t2;
        }

        state[0] += a; state[1] += b; state[2] += c; state[3] += d;
        state[4] += e; state[5] += f; state[6] += g; state[7] += h;
        p += 128u;
    }
    fc_secure_wipe(w, sizeof(w));
}

static void fc_sha512_init(fc_sha512_ctx_t *ctx) {
    ctx->state[0] = 0x6a09e667f3bcc908ULL; ctx->state[1] = 0xbb67ae8584caa73bULL;
    ctx->state[2] = 0x3c6ef372fe94f82bULL; ctx->state[3] = 0xa54ff53a5f1d36f1ULL;
    ctx->state[4] = 0x510e527fade682d1ULL; ctx->state[5] = 0x9b05688c2b3e6c1fULL;
    ctx->state[6] = 0x1f83d9abfb41bd6bULL; ctx->state[7] = 0x5be0cd19137e2179ULL;
    ctx->total_lo = 0ULL;
    ctx->total_hi = 0ULL;
    ctx->block_len = 0u;
}

static void fc_sha512_update(fc_sha512_ctx_t *ctx, const void *data, size_t len) {
    if (data == NULL || len == 0u) return;
    const uint8_t *p = (const uint8_t *)data;
    uint64_t prev_lo = ctx->total_lo;
    ctx->total_lo += (uint64_t)len;
    if (ctx->total_lo < prev_lo) {
        ctx->total_hi += 1ULL;
    }

    if (ctx->block_len > 0u) {
        size_t need = 128u - ctx->block_len;
        if (len < need) {
            memcpy(ctx->block + ctx->block_len, p, len);
            ctx->block_len += len;
            return;
        }
        memcpy(ctx->block + ctx->block_len, p, need);
        fc_sha512_compress_blocks(ctx->state, ctx->block, 1u);
        ctx->block_len = 0u;
        p += need;
        len -= need;
    }
    if (len >= 128u) {
        size_t nblocks = len / 128u;
        fc_sha512_compress_blocks(ctx->state, p, nblocks);
        p += nblocks * 128u;
        len -= nblocks * 128u;
    }
    if (len > 0u) {
        memcpy(ctx->block, p, len);
        ctx->block_len = len;
    }
}

static void fc_sha512_final(fc_sha512_ctx_t *ctx, uint8_t digest_out[64]) {
    uint64_t bit_lo = ctx->total_lo << 3u;
    uint64_t bit_hi = (ctx->total_hi << 3u) | (ctx->total_lo >> 61u);

    ctx->block[ctx->block_len++] = 0x80u;
    if (ctx->block_len > 112u) {
        if (ctx->block_len < 128u) {
            memset(ctx->block + ctx->block_len, 0, 128u - ctx->block_len);
        }
        fc_sha512_compress_blocks(ctx->state, ctx->block, 1u);
        ctx->block_len = 0u;
    }
    if (ctx->block_len < 112u) {
        memset(ctx->block + ctx->block_len, 0, 112u - ctx->block_len);
    }
    fc_store_be64(ctx->block + 112u, bit_hi);
    fc_store_be64(ctx->block + 120u, bit_lo);
    fc_sha512_compress_blocks(ctx->state, ctx->block, 1u);

    for (size_t i = 0u; i < 8u; i++) {
        fc_store_be64(digest_out + i * 8u, ctx->state[i]);
    }
}

FEATHER_CRYPTO_EXPORT int32_t feather_sha512(
    const uint8_t *data,
    size_t len,
    uint8_t digest_out[64]
) {
    if (digest_out == NULL || (len > 0u && data == NULL)) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    fc_sha512_ctx_t ctx;
    fc_sha512_init(&ctx);
    if (len > 0u) {
        fc_sha512_update(&ctx, data, len);
    }
    fc_sha512_final(&ctx, digest_out);
    fc_secure_wipe(&ctx, sizeof(ctx));
    return FEATHER_CRYPTO_OK;
}

/* =========================================================================
 * Pre-Keyed HMAC-SHA256 & HMAC-SHA512 (Midstate-Cached) + One-Shot Wrappers
 * ========================================================================= */

#define FC_HMAC256_MAGIC 0x46483235u
#define FC_HMAC512_MAGIC 0x46483531u

typedef struct {
    uint32_t inner_state[8];
    uint32_t outer_state[8];
    uint32_t magic;
    uint32_t reserved[3];
} fc_hmac_sha256_ctx_t;

typedef struct {
    uint64_t inner_state[8];
    uint64_t outer_state[8];
    uint32_t magic;
    uint32_t reserved[3];
} fc_hmac_sha512_ctx_t;

typedef char fc_assert_hmac256_ctx_size[(sizeof(fc_hmac_sha256_ctx_t) == FEATHER_HMAC_SHA256_CTX_SIZE) ? 1 : -1];
typedef char fc_assert_hmac512_ctx_size[(sizeof(fc_hmac_sha512_ctx_t) == FEATHER_HMAC_SHA512_CTX_SIZE) ? 1 : -1];

FEATHER_CRYPTO_EXPORT size_t feather_hmac_sha256_ctx_size(void) {
    return sizeof(fc_hmac_sha256_ctx_t);
}

FEATHER_CRYPTO_EXPORT int32_t feather_hmac_sha256_ctx_init(
    void *ctx_buf,
    const uint8_t *key,
    size_t key_len
) {
    if (ctx_buf == NULL || (key_len > 0u && key == NULL)) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    uint8_t k_block[64], ipad[64], opad[64];
    fc_sha256_ctx_t sha;
    fc_hmac_sha256_ctx_t local;

    memset(k_block, 0, sizeof(k_block));
    memset(&local, 0, sizeof(local));

    if (key_len > 64u) {
        fc_sha256_init(&sha);
        fc_sha256_update(&sha, key, key_len);
        fc_sha256_final(&sha, k_block);
    } else if (key_len > 0u) {
        memcpy(k_block, key, key_len);
    }

    for (size_t i = 0u; i < 64u; i++) {
        ipad[i] = (uint8_t)(k_block[i] ^ 0x36u);
        opad[i] = (uint8_t)(k_block[i] ^ 0x5cu);
    }

    fc_sha256_init(&sha);
    fc_sha256_update(&sha, ipad, 64u);
    memcpy(local.inner_state, sha.state, sizeof(local.inner_state));

    fc_sha256_init(&sha);
    fc_sha256_update(&sha, opad, 64u);
    memcpy(local.outer_state, sha.state, sizeof(local.outer_state));

    local.magic = FC_HMAC256_MAGIC;
    memcpy(ctx_buf, &local, sizeof(local));

    fc_secure_wipe(k_block, sizeof(k_block));
    fc_secure_wipe(ipad, sizeof(ipad));
    fc_secure_wipe(opad, sizeof(opad));
    fc_secure_wipe(&sha, sizeof(sha));
    fc_secure_wipe(&local, sizeof(local));
    return FEATHER_CRYPTO_OK;
}

static int32_t fc_hmac_sha256_compute_internal(
    const fc_hmac_sha256_ctx_t *hctx,
    const uint8_t *prefix,
    size_t prefix_len,
    const uint8_t *data,
    size_t data_len,
    uint8_t mac_out[32]
) {
    if (hctx->magic != FC_HMAC256_MAGIC) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }

    fc_sha256_ctx_t sha;
    uint8_t inner_digest[32];

    memcpy(sha.state, hctx->inner_state, sizeof(sha.state));
    sha.total_bytes = 64ULL;
    sha.block_len = 0u;
    if (prefix_len > 0u) {
        fc_sha256_update(&sha, prefix, prefix_len);
    }
    if (data_len > 0u) {
        fc_sha256_update(&sha, data, data_len);
    }
    fc_sha256_final(&sha, inner_digest);

    memcpy(sha.state, hctx->outer_state, sizeof(sha.state));
    sha.total_bytes = 64ULL;
    sha.block_len = 0u;
    fc_sha256_update(&sha, inner_digest, 32u);
    fc_sha256_final(&sha, mac_out);

    fc_secure_wipe(&sha, sizeof(sha));
    fc_secure_wipe(inner_digest, sizeof(inner_digest));
    return FEATHER_CRYPTO_OK;
}

FEATHER_CRYPTO_EXPORT int32_t feather_hmac_sha256_ctx_compute(
    const void *ctx_buf,
    const uint8_t *prefix,
    size_t prefix_len,
    const uint8_t *data,
    size_t data_len,
    uint8_t mac_out[32]
) {
    if (ctx_buf == NULL || mac_out == NULL ||
        (prefix_len > 0u && prefix == NULL) ||
        (data_len > 0u && data == NULL)) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    fc_hmac_sha256_ctx_t local;
    memcpy(&local, ctx_buf, sizeof(local));
    int32_t rc = fc_hmac_sha256_compute_internal(&local, prefix, prefix_len, data, data_len, mac_out);
    fc_secure_wipe(&local, sizeof(local));
    return rc;
}

FEATHER_CRYPTO_EXPORT void feather_hmac_sha256_ctx_wipe(void *ctx_buf) {
    if (ctx_buf == NULL) {
        return;
    }
    fc_secure_wipe(ctx_buf, sizeof(fc_hmac_sha256_ctx_t));
}

FEATHER_CRYPTO_API int32_t feather_hmac_sha256(
    const uint8_t *key,
    size_t key_len,
    const uint8_t *prefix,
    size_t prefix_len,
    const uint8_t *data,
    size_t data_len,
    uint8_t mac_out[32]
) {
    if (mac_out == NULL ||
        (key_len > 0u && key == NULL) ||
        (prefix_len > 0u && prefix == NULL) ||
        (data_len > 0u && data == NULL)) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    fc_hmac_sha256_ctx_t ctx;
    int32_t rc = feather_hmac_sha256_ctx_init(&ctx, key, key_len);
    if (rc == FEATHER_CRYPTO_OK) {
        rc = fc_hmac_sha256_compute_internal(&ctx, prefix, prefix_len, data, data_len, mac_out);
    }
    fc_secure_wipe(&ctx, sizeof(ctx));
    return rc;
}

FEATHER_CRYPTO_EXPORT size_t feather_hmac_sha512_ctx_size(void) {
    return sizeof(fc_hmac_sha512_ctx_t);
}

FEATHER_CRYPTO_EXPORT int32_t feather_hmac_sha512_ctx_init(
    void *ctx_buf,
    const uint8_t *key,
    size_t key_len
) {
    if (ctx_buf == NULL || (key_len > 0u && key == NULL)) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    uint8_t k_block[128], ipad[128], opad[128];
    fc_sha512_ctx_t sha;
    fc_hmac_sha512_ctx_t local;

    memset(k_block, 0, sizeof(k_block));
    memset(&local, 0, sizeof(local));

    if (key_len > 128u) {
        fc_sha512_init(&sha);
        fc_sha512_update(&sha, key, key_len);
        fc_sha512_final(&sha, k_block);
    } else if (key_len > 0u) {
        memcpy(k_block, key, key_len);
    }

    for (size_t i = 0u; i < 128u; i++) {
        ipad[i] = (uint8_t)(k_block[i] ^ 0x36u);
        opad[i] = (uint8_t)(k_block[i] ^ 0x5cu);
    }

    fc_sha512_init(&sha);
    fc_sha512_update(&sha, ipad, 128u);
    memcpy(local.inner_state, sha.state, sizeof(local.inner_state));

    fc_sha512_init(&sha);
    fc_sha512_update(&sha, opad, 128u);
    memcpy(local.outer_state, sha.state, sizeof(local.outer_state));

    local.magic = FC_HMAC512_MAGIC;
    memcpy(ctx_buf, &local, sizeof(local));

    fc_secure_wipe(k_block, sizeof(k_block));
    fc_secure_wipe(ipad, sizeof(ipad));
    fc_secure_wipe(opad, sizeof(opad));
    fc_secure_wipe(&sha, sizeof(sha));
    fc_secure_wipe(&local, sizeof(local));
    return FEATHER_CRYPTO_OK;
}

static int32_t fc_hmac_sha512_compute_internal(
    const fc_hmac_sha512_ctx_t *hctx,
    const uint8_t *prefix,
    size_t prefix_len,
    const uint8_t *data,
    size_t data_len,
    uint8_t mac_out[64]
) {
    if (hctx->magic != FC_HMAC512_MAGIC) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }

    fc_sha512_ctx_t sha;
    uint8_t inner_digest[64];

    memcpy(sha.state, hctx->inner_state, sizeof(sha.state));
    sha.total_lo = 128ULL;
    sha.total_hi = 0ULL;
    sha.block_len = 0u;
    if (prefix_len > 0u) {
        fc_sha512_update(&sha, prefix, prefix_len);
    }
    if (data_len > 0u) {
        fc_sha512_update(&sha, data, data_len);
    }
    fc_sha512_final(&sha, inner_digest);

    memcpy(sha.state, hctx->outer_state, sizeof(sha.state));
    sha.total_lo = 128ULL;
    sha.total_hi = 0ULL;
    sha.block_len = 0u;
    fc_sha512_update(&sha, inner_digest, 64u);
    fc_sha512_final(&sha, mac_out);

    fc_secure_wipe(&sha, sizeof(sha));
    fc_secure_wipe(inner_digest, sizeof(inner_digest));
    return FEATHER_CRYPTO_OK;
}

FEATHER_CRYPTO_EXPORT int32_t feather_hmac_sha512_ctx_compute(
    const void *ctx_buf,
    const uint8_t *prefix,
    size_t prefix_len,
    const uint8_t *data,
    size_t data_len,
    uint8_t mac_out[64]
) {
    if (ctx_buf == NULL || mac_out == NULL ||
        (prefix_len > 0u && prefix == NULL) ||
        (data_len > 0u && data == NULL)) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    fc_hmac_sha512_ctx_t local;
    memcpy(&local, ctx_buf, sizeof(local));
    int32_t rc = fc_hmac_sha512_compute_internal(&local, prefix, prefix_len, data, data_len, mac_out);
    fc_secure_wipe(&local, sizeof(local));
    return rc;
}

FEATHER_CRYPTO_EXPORT void feather_hmac_sha512_ctx_wipe(void *ctx_buf) {
    if (ctx_buf == NULL) {
        return;
    }
    fc_secure_wipe(ctx_buf, sizeof(fc_hmac_sha512_ctx_t));
}

FEATHER_CRYPTO_EXPORT int32_t feather_hmac_sha512(
    const uint8_t *key,
    size_t key_len,
    const uint8_t *prefix,
    size_t prefix_len,
    const uint8_t *data,
    size_t data_len,
    uint8_t mac_out[64]
) {
    if (mac_out == NULL ||
        (key_len > 0u && key == NULL) ||
        (prefix_len > 0u && prefix == NULL) ||
        (data_len > 0u && data == NULL)) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    fc_hmac_sha512_ctx_t ctx;
    int32_t rc = feather_hmac_sha512_ctx_init(&ctx, key, key_len);
    if (rc == FEATHER_CRYPTO_OK) {
        rc = fc_hmac_sha512_compute_internal(&ctx, prefix, prefix_len, data, data_len, mac_out);
    }
    fc_secure_wipe(&ctx, sizeof(ctx));
    return rc;
}

/* =========================================================================
 * Fused AES-CTR + HMAC-SHA256/SHA512-ETM (Single-Call Zero-Copy Path)
 * ========================================================================= */

FEATHER_CRYPTO_EXPORT int32_t feather_aes_ctr_hmac_etm_encrypt(
    void *ctr_ctx_buf,
    const void *hmac_ctx_buf,
    uint32_t seq,
    const uint8_t pkt_len4[4],
    const uint8_t *pt,
    size_t len,
    uint8_t *ct_out,
    uint8_t mac_out[32]
) {
    if (ctr_ctx_buf == NULL || hmac_ctx_buf == NULL || pkt_len4 == NULL || mac_out == NULL) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    if (len > 0u && (pt == NULL || ct_out == NULL)) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }

    fc_hmac_sha256_ctx_t hmac_local;
    memcpy(&hmac_local, hmac_ctx_buf, sizeof(hmac_local));
    if (hmac_local.magic != FC_HMAC256_MAGIC) {
        fc_secure_wipe(&hmac_local, sizeof(hmac_local));
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }

    int32_t rc = feather_aes_ctr_ctx_crypt(ctr_ctx_buf, pt, len, ct_out);
    if (rc == FEATHER_CRYPTO_OK) {
        uint8_t hdr8[8];
        fc_store_be32(hdr8, seq);
        memcpy(hdr8 + 4u, pkt_len4, 4u);
        rc = fc_hmac_sha256_compute_internal(&hmac_local, hdr8, 8u, ct_out, len, mac_out);
    }
    fc_secure_wipe(&hmac_local, sizeof(hmac_local));
    return rc;
}

FEATHER_CRYPTO_EXPORT int32_t feather_aes_ctr_hmac_etm_decrypt(
    void *ctr_ctx_buf,
    const void *hmac_ctx_buf,
    uint32_t seq,
    const uint8_t pkt_len4[4],
    const uint8_t *ct,
    size_t len,
    const uint8_t mac_in[32],
    uint8_t *pt_out
) {
    if (ctr_ctx_buf == NULL || hmac_ctx_buf == NULL || pkt_len4 == NULL || mac_in == NULL) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    if (len > 0u && (ct == NULL || pt_out == NULL)) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }

    uint8_t hdr8[8];
    uint8_t expected_mac[32];
    fc_store_be32(hdr8, seq);
    memcpy(hdr8 + 4u, pkt_len4, 4u);

    int32_t rc = feather_hmac_sha256_ctx_compute(hmac_ctx_buf, hdr8, 8u, ct, len, expected_mac);
    if (rc != FEATHER_CRYPTO_OK) {
        fc_secure_wipe(expected_mac, sizeof(expected_mac));
        return rc;
    }
    int ok = fc_ct_memeq(expected_mac, mac_in, 32u);
    fc_secure_wipe(expected_mac, sizeof(expected_mac));
    if (!ok) {
        return FEATHER_CRYPTO_ERR_AUTH_FAILED;
    }
    return feather_aes_ctr_ctx_crypt(ctr_ctx_buf, ct, len, pt_out);
}

FEATHER_CRYPTO_EXPORT int32_t feather_aes_ctr_hmac512_etm_encrypt(
    void *ctr_ctx_buf,
    const void *hmac512_ctx_buf,
    uint32_t seq,
    const uint8_t pkt_len4[4],
    const uint8_t *pt,
    size_t len,
    uint8_t *ct_out,
    uint8_t mac_out[64]
) {
    if (ctr_ctx_buf == NULL || hmac512_ctx_buf == NULL || pkt_len4 == NULL || mac_out == NULL) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    if (len > 0u && (pt == NULL || ct_out == NULL)) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }

    fc_hmac_sha512_ctx_t hmac_local;
    memcpy(&hmac_local, hmac512_ctx_buf, sizeof(hmac_local));
    if (hmac_local.magic != FC_HMAC512_MAGIC) {
        fc_secure_wipe(&hmac_local, sizeof(hmac_local));
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }

    int32_t rc = feather_aes_ctr_ctx_crypt(ctr_ctx_buf, pt, len, ct_out);
    if (rc == FEATHER_CRYPTO_OK) {
        uint8_t hdr8[8];
        fc_store_be32(hdr8, seq);
        memcpy(hdr8 + 4u, pkt_len4, 4u);
        rc = fc_hmac_sha512_compute_internal(&hmac_local, hdr8, 8u, ct_out, len, mac_out);
    }
    fc_secure_wipe(&hmac_local, sizeof(hmac_local));
    return rc;
}

FEATHER_CRYPTO_EXPORT int32_t feather_aes_ctr_hmac512_etm_decrypt(
    void *ctr_ctx_buf,
    const void *hmac512_ctx_buf,
    uint32_t seq,
    const uint8_t pkt_len4[4],
    const uint8_t *ct,
    size_t len,
    const uint8_t mac_in[64],
    uint8_t *pt_out
) {
    if (ctr_ctx_buf == NULL || hmac512_ctx_buf == NULL || pkt_len4 == NULL || mac_in == NULL) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    if (len > 0u && (ct == NULL || pt_out == NULL)) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }

    uint8_t hdr8[8];
    uint8_t expected_mac[64];
    fc_store_be32(hdr8, seq);
    memcpy(hdr8 + 4u, pkt_len4, 4u);

    int32_t rc = feather_hmac_sha512_ctx_compute(hmac512_ctx_buf, hdr8, 8u, ct, len, expected_mac);
    if (rc != FEATHER_CRYPTO_OK) {
        fc_secure_wipe(expected_mac, sizeof(expected_mac));
        return rc;
    }
    int ok = fc_ct_memeq(expected_mac, mac_in, 64u);
    fc_secure_wipe(expected_mac, sizeof(expected_mac));
    if (!ok) {
        return FEATHER_CRYPTO_ERR_AUTH_FAILED;
    }
    return feather_aes_ctr_ctx_crypt(ctr_ctx_buf, ct, len, pt_out);
}

/* =========================================================================
 * X25519 (RFC 7748 Constant-Time Montgomery Ladder, 64-bit & 32-bit)
 * ========================================================================= */

#if defined(__SIZEOF_INT128__)

typedef uint64_t fc_fe51[5];

#define FC_FE51_MASK 0x7ffffffffffffULL

static void fe51_frombytes(fc_fe51 h, const uint8_t s[32]) {
    h[0] = (fc_load_le64(s + 0u))        & FC_FE51_MASK;
    h[1] = (fc_load_le64(s + 6u)  >> 3u) & FC_FE51_MASK;
    h[2] = (fc_load_le64(s + 12u) >> 6u) & FC_FE51_MASK;
    h[3] = (fc_load_le64(s + 19u) >> 1u) & FC_FE51_MASK;
    h[4] = (fc_load_le64(s + 24u) >> 12u) & FC_FE51_MASK; /* masks bit 255 per RFC 7748 */
}

static inline void fe51_add(fc_fe51 h, const fc_fe51 f, const fc_fe51 g) {
    h[0] = f[0] + g[0];
    h[1] = f[1] + g[1];
    h[2] = f[2] + g[2];
    h[3] = f[3] + g[3];
    h[4] = f[4] + g[4];
}

static inline void fe51_sub(fc_fe51 h, const fc_fe51 f, const fc_fe51 g) {
    /* Add 4p in radix 2^51 to prevent unsigned underflow. */
    h[0] = (f[0] + ((1ULL << 53u) - 76ULL)) - g[0];
    h[1] = (f[1] + ((1ULL << 53u) - 4ULL))  - g[1];
    h[2] = (f[2] + ((1ULL << 53u) - 4ULL))  - g[2];
    h[3] = (f[3] + ((1ULL << 53u) - 4ULL))  - g[3];
    h[4] = (f[4] + ((1ULL << 53u) - 4ULL))  - g[4];
}

static inline void fe51_cswap(fc_fe51 f, fc_fe51 g, uint64_t swap) {
    uint64_t mask = 0ULL - (swap & 1ULL);
    for (int i = 0; i < 5; i++) {
        uint64_t x = mask & (f[i] ^ g[i]);
        f[i] ^= x;
        g[i] ^= x;
    }
}

static void fe51_mul(fc_fe51 h, const fc_fe51 f, const fc_fe51 g) {
    typedef unsigned __int128 fc_u128;

    uint64_t f0 = f[0], f1 = f[1], f2 = f[2], f3 = f[3], f4 = f[4];
    uint64_t g0 = g[0], g1 = g[1], g2 = g[2], g3 = g[3], g4 = g[4];
    uint64_t g1_19 = g1 * 19ULL;
    uint64_t g2_19 = g2 * 19ULL;
    uint64_t g3_19 = g3 * 19ULL;
    uint64_t g4_19 = g4 * 19ULL;

    fc_u128 t0 = (fc_u128)f0 * g0 + (fc_u128)f1 * g4_19 + (fc_u128)f2 * g3_19 + (fc_u128)f3 * g2_19 + (fc_u128)f4 * g1_19;
    fc_u128 t1 = (fc_u128)f0 * g1 + (fc_u128)f1 * g0    + (fc_u128)f2 * g4_19 + (fc_u128)f3 * g3_19 + (fc_u128)f4 * g2_19;
    fc_u128 t2 = (fc_u128)f0 * g2 + (fc_u128)f1 * g1    + (fc_u128)f2 * g0    + (fc_u128)f3 * g4_19 + (fc_u128)f4 * g3_19;
    fc_u128 t3 = (fc_u128)f0 * g3 + (fc_u128)f1 * g2    + (fc_u128)f2 * g1    + (fc_u128)f3 * g0    + (fc_u128)f4 * g4_19;
    fc_u128 t4 = (fc_u128)f0 * g4 + (fc_u128)f1 * g3    + (fc_u128)f2 * g2    + (fc_u128)f3 * g1    + (fc_u128)f4 * g0;

    uint64_t c;
    c = (uint64_t)(t0 >> 51u); h[0] = (uint64_t)t0 & FC_FE51_MASK; t1 += c;
    c = (uint64_t)(t1 >> 51u); h[1] = (uint64_t)t1 & FC_FE51_MASK; t2 += c;
    c = (uint64_t)(t2 >> 51u); h[2] = (uint64_t)t2 & FC_FE51_MASK; t3 += c;
    c = (uint64_t)(t3 >> 51u); h[3] = (uint64_t)t3 & FC_FE51_MASK; t4 += c;
    c = (uint64_t)(t4 >> 51u); h[4] = (uint64_t)t4 & FC_FE51_MASK; h[0] += c * 19ULL;
    c = h[0] >> 51u;           h[0] &= FC_FE51_MASK;               h[1] += c;
}

static void fe51_sq(fc_fe51 h, const fc_fe51 f) {
    typedef unsigned __int128 fc_u128;

    uint64_t f0 = f[0], f1 = f[1], f2 = f[2], f3 = f[3], f4 = f[4];
    uint64_t f0_2 = f0 * 2ULL;
    uint64_t f1_2 = f1 * 2ULL;
    uint64_t f1_38 = f1 * 38ULL;
    uint64_t f2_38 = f2 * 38ULL;
    uint64_t f3_19 = f3 * 19ULL;
    uint64_t f3_38 = f3 * 38ULL;
    uint64_t f4_19 = f4 * 19ULL;

    fc_u128 t0 = (fc_u128)f0 * f0    + (fc_u128)f1_38 * f4 + (fc_u128)f2_38 * f3;
    fc_u128 t1 = (fc_u128)f0_2 * f1  + (fc_u128)f2_38 * f4 + (fc_u128)f3_19 * f3;
    fc_u128 t2 = (fc_u128)f0_2 * f2  + (fc_u128)f1 * f1    + (fc_u128)f3_38 * f4;
    fc_u128 t3 = (fc_u128)f0_2 * f3  + (fc_u128)f1_2 * f2  + (fc_u128)f4_19 * f4;
    fc_u128 t4 = (fc_u128)f0_2 * f4  + (fc_u128)f1_2 * f3  + (fc_u128)f2 * f2;

    uint64_t c;
    c = (uint64_t)(t0 >> 51u); h[0] = (uint64_t)t0 & FC_FE51_MASK; t1 += c;
    c = (uint64_t)(t1 >> 51u); h[1] = (uint64_t)t1 & FC_FE51_MASK; t2 += c;
    c = (uint64_t)(t2 >> 51u); h[2] = (uint64_t)t2 & FC_FE51_MASK; t3 += c;
    c = (uint64_t)(t3 >> 51u); h[3] = (uint64_t)t3 & FC_FE51_MASK; t4 += c;
    c = (uint64_t)(t4 >> 51u); h[4] = (uint64_t)t4 & FC_FE51_MASK; h[0] += c * 19ULL;
    c = h[0] >> 51u;           h[0] &= FC_FE51_MASK;               h[1] += c;
}

static void fe51_mul_a24(fc_fe51 h, const fc_fe51 f) {
    typedef unsigned __int128 fc_u128;
    const uint64_t a24 = 121665ULL; /* (486662 - 2) / 4 per RFC 7748 Section 5 */

    fc_u128 t0 = (fc_u128)f[0] * a24;
    fc_u128 t1 = (fc_u128)f[1] * a24;
    fc_u128 t2 = (fc_u128)f[2] * a24;
    fc_u128 t3 = (fc_u128)f[3] * a24;
    fc_u128 t4 = (fc_u128)f[4] * a24;

    uint64_t c;
    c = (uint64_t)(t0 >> 51u); h[0] = (uint64_t)t0 & FC_FE51_MASK; t1 += c;
    c = (uint64_t)(t1 >> 51u); h[1] = (uint64_t)t1 & FC_FE51_MASK; t2 += c;
    c = (uint64_t)(t2 >> 51u); h[2] = (uint64_t)t2 & FC_FE51_MASK; t3 += c;
    c = (uint64_t)(t3 >> 51u); h[3] = (uint64_t)t3 & FC_FE51_MASK; t4 += c;
    c = (uint64_t)(t4 >> 51u); h[4] = (uint64_t)t4 & FC_FE51_MASK; h[0] += c * 19ULL;
    c = h[0] >> 51u;           h[0] &= FC_FE51_MASK;               h[1] += c;
}

static void fe51_sq_n(fc_fe51 h, const fc_fe51 f, int n) {
    fe51_sq(h, f);
    for (int i = 1; i < n; i++) {
        fe51_sq(h, h);
    }
}

static void fe51_invert(fc_fe51 out, const fc_fe51 z) {
    fc_fe51 t0, t1, t2, t3;

    fe51_sq(t0, z);             /* z^2 */
    fe51_sq(t1, t0);            /* z^4 */
    fe51_sq(t1, t1);            /* z^8 */
    fe51_mul(t1, z, t1);        /* z^9 */
    fe51_mul(t0, t0, t1);       /* z^11 */
    fe51_sq(t2, t0);            /* z^22 */
    fe51_mul(t1, t1, t2);       /* z^(2^5 - 1) */
    fe51_sq_n(t2, t1, 5);       /* z^(2^10 - 2^5) */
    fe51_mul(t1, t2, t1);       /* z^(2^10 - 1) */
    fe51_sq_n(t2, t1, 10);      /* z^(2^20 - 2^10) */
    fe51_mul(t2, t2, t1);       /* z^(2^20 - 1) */
    fe51_sq_n(t3, t2, 20);      /* z^(2^40 - 2^20) */
    fe51_mul(t2, t3, t2);       /* z^(2^40 - 1) */
    fe51_sq_n(t2, t2, 10);      /* z^(2^50 - 2^10) */
    fe51_mul(t1, t2, t1);       /* z^(2^50 - 1) */
    fe51_sq_n(t2, t1, 50);      /* z^(2^100 - 2^50) */
    fe51_mul(t2, t2, t1);       /* z^(2^100 - 1) */
    fe51_sq_n(t3, t2, 100);     /* z^(2^200 - 2^100) */
    fe51_mul(t2, t3, t2);       /* z^(2^200 - 1) */
    fe51_sq_n(t2, t2, 50);      /* z^(2^250 - 2^50) */
    fe51_mul(t1, t2, t1);       /* z^(2^250 - 1) */
    fe51_sq_n(t1, t1, 5);       /* z^(2^255 - 2^5) */
    fe51_mul(out, t1, t0);      /* z^(2^255 - 21) = z^(p - 2) */

    fc_secure_wipe(t0, sizeof(t0));
    fc_secure_wipe(t1, sizeof(t1));
    fc_secure_wipe(t2, sizeof(t2));
    fc_secure_wipe(t3, sizeof(t3));
}

static void fe51_tobytes(uint8_t s[32], const fc_fe51 h_in) {
    uint64_t h0 = h_in[0], h1 = h_in[1], h2 = h_in[2], h3 = h_in[3], h4 = h_in[4];
    uint64_t c;

    for (int pass = 0; pass < 2; pass++) {
        c = h0 >> 51u; h0 &= FC_FE51_MASK; h1 += c;
        c = h1 >> 51u; h1 &= FC_FE51_MASK; h2 += c;
        c = h2 >> 51u; h2 &= FC_FE51_MASK; h3 += c;
        c = h3 >> 51u; h3 &= FC_FE51_MASK; h4 += c;
        c = h4 >> 51u; h4 &= FC_FE51_MASK; h0 += c * 19ULL;
    }

    /* Constant-time canonical reduction mod (2^255 - 19). */
    uint64_t q = (h0 + 19ULL) >> 51u;
    q = (h1 + q) >> 51u;
    q = (h2 + q) >> 51u;
    q = (h3 + q) >> 51u;
    q = (h4 + q) >> 51u;

    h0 += 19ULL * q;
    c = h0 >> 51u; h0 &= FC_FE51_MASK; h1 += c;
    c = h1 >> 51u; h1 &= FC_FE51_MASK; h2 += c;
    c = h2 >> 51u; h2 &= FC_FE51_MASK; h3 += c;
    c = h3 >> 51u; h3 &= FC_FE51_MASK; h4 += c;
    h4 &= FC_FE51_MASK;

    fc_store_le64(s + 0u,  h0 | (h1 << 51u));
    fc_store_le64(s + 8u,  (h1 >> 13u) | (h2 << 38u));
    fc_store_le64(s + 16u, (h2 >> 26u) | (h3 << 25u));
    fc_store_le64(s + 24u, (h3 >> 39u) | (h4 << 12u));
}

static void x25519_scalarmult_64(uint8_t out[32], const uint8_t scalar[32], const uint8_t point[32]) {
    uint8_t e[32];
    memcpy(e, scalar, 32u);
    e[0]  &= 248u;
    e[31] &= 127u;
    e[31] |= 64u;

    fc_fe51 x1, x2, z2, x3, z3;
    fc_fe51 a, aa, b, bb, ee, c, d, da, cb, tmp;

    fe51_frombytes(x1, point);
    memset(x2, 0, sizeof(x2)); x2[0] = 1ULL;
    memset(z2, 0, sizeof(z2));
    memcpy(x3, x1, sizeof(x3));
    memset(z3, 0, sizeof(z3)); z3[0] = 1ULL;

    uint64_t swap = 0ULL;
    for (int t = 254; t >= 0; t--) {
        uint64_t kt = (uint64_t)((e[(unsigned)t >> 3u] >> ((unsigned)t & 7u)) & 1u);
        swap ^= kt;
        fe51_cswap(x2, x3, swap);
        fe51_cswap(z2, z3, swap);
        swap = kt;

        fe51_add(a, x2, z2);
        fe51_sq(aa, a);
        fe51_sub(b, x2, z2);
        fe51_sq(bb, b);
        fe51_sub(ee, aa, bb);
        fe51_add(c, x3, z3);
        fe51_sub(d, x3, z3);
        fe51_mul(da, d, a);
        fe51_mul(cb, c, b);

        fe51_add(tmp, da, cb);
        fe51_sq(x3, tmp);
        fe51_sub(tmp, da, cb);
        fe51_sq(z3, tmp);
        fe51_mul(z3, z3, x1);

        fe51_mul(x2, aa, bb);
        fe51_mul_a24(tmp, ee);
        fe51_add(tmp, aa, tmp);
        fe51_mul(z2, ee, tmp);
    }

    fe51_cswap(x2, x3, swap);
    fe51_cswap(z2, z3, swap);

    fe51_invert(z2, z2);
    fe51_mul(x2, x2, z2);
    fe51_tobytes(out, x2);

    fc_secure_wipe(e, sizeof(e));
    fc_secure_wipe(x1, sizeof(x1));
    fc_secure_wipe(x2, sizeof(x2));
    fc_secure_wipe(z2, sizeof(z2));
    fc_secure_wipe(x3, sizeof(x3));
    fc_secure_wipe(z3, sizeof(z3));
    fc_secure_wipe(a, sizeof(a));
    fc_secure_wipe(aa, sizeof(aa));
    fc_secure_wipe(b, sizeof(b));
    fc_secure_wipe(bb, sizeof(bb));
    fc_secure_wipe(ee, sizeof(ee));
    fc_secure_wipe(c, sizeof(c));
    fc_secure_wipe(d, sizeof(d));
    fc_secure_wipe(da, sizeof(da));
    fc_secure_wipe(cb, sizeof(cb));
    fc_secure_wipe(tmp, sizeof(tmp));
}

#endif /* __SIZEOF_INT128__ */

#if !defined(__SIZEOF_INT128__) || defined(FEATHER_CRYPTO_TEST_HOOKS)

/* Portable 32-bit-friendly unsigned radix-2^16 GF(2^255 - 19) arithmetic (zero signed UB). */
typedef uint64_t fc_fe16[16];

static void fe16_frombytes(fc_fe16 h, const uint8_t s[32]) {
    for (size_t i = 0u; i < 16u; i++) {
        h[i] = (uint64_t)s[i * 2u] | ((uint64_t)s[i * 2u + 1u] << 8u);
    }
    h[15] &= 0x7fffULL; /* mask bit 255 per RFC 7748 */
}

static inline void fe16_add(fc_fe16 h, const fc_fe16 f, const fc_fe16 g) {
    for (int i = 0; i < 16; i++) {
        h[i] = f[i] + g[i];
    }
}

static inline void fe16_sub(fc_fe16 h, const fc_fe16 f, const fc_fe16 g) {
    /* Add 8p = 4*(2^256 - 38) to guarantee non-negative unsigned limbs. */
    h[0] = (f[0] + 0x3ff68ULL) - g[0];
    for (int i = 1; i < 16; i++) {
        h[i] = (f[i] + 0x3fffcULL) - g[i];
    }
}

static inline void fe16_cswap(fc_fe16 f, fc_fe16 g, uint64_t swap) {
    uint64_t mask = 0ULL - (swap & 1ULL);
    for (int i = 0; i < 16; i++) {
        uint64_t x = mask & (f[i] ^ g[i]);
        f[i] ^= x;
        g[i] ^= x;
    }
}

static void fe16_mul(fc_fe16 h, const fc_fe16 f, const fc_fe16 g) {
    uint64_t t[31];
    memset(t, 0, sizeof(t));
    for (int i = 0; i < 16; i++) {
        for (int j = 0; j < 16; j++) {
            t[i + j] += f[i] * g[j];
        }
    }
    for (int i = 0; i < 15; i++) {
        t[i] += 38ULL * t[i + 16];
    }
    for (int pass = 0; pass < 2; pass++) {
        uint64_t c = 0ULL;
        for (int i = 0; i < 16; i++) {
            uint64_t v = t[i] + c;
            t[i] = v & 0xffffULL;
            c = v >> 16u;
        }
        t[0] += c * 38ULL;
    }
    for (int i = 0; i < 16; i++) {
        h[i] = t[i];
    }
}

static void fe16_sq(fc_fe16 h, const fc_fe16 f) {
    fe16_mul(h, f, f);
}

static void fe16_tobytes(uint8_t s[32], const fc_fe16 h_in) {
    uint64_t t[16];
    for (int i = 0; i < 16; i++) {
        t[i] = h_in[i];
    }
    for (int pass = 0; pass < 3; pass++) {
        uint64_t c = 0ULL;
        for (int i = 0; i < 16; i++) {
            uint64_t v = t[i] + c;
            t[i] = v & 0xffffULL;
            c = v >> 16u;
        }
        t[0] += c * 38ULL;
    }
    /* Fold bit 255 into limb 0 so total value < 2^255. */
    for (int pass = 0; pass < 2; pass++) {
        uint64_t top = t[15] >> 15u;
        t[15] &= 0x7fffULL;
        uint64_t c = top * 19ULL;
        for (int i = 0; i < 15; i++) {
            uint64_t v = t[i] + c;
            t[i] = v & 0xffffULL;
            c = v >> 16u;
        }
        t[15] += c;
    }

    /* Constant-time canonical reduction mod (2^255 - 19). */
    uint64_t q = (t[0] + 19ULL) >> 16u;
    for (int i = 1; i < 15; i++) {
        q = (t[i] + q) >> 16u;
    }
    q = (t[15] + q) >> 15u;

    uint64_t c = 19ULL * q;
    for (int i = 0; i < 15; i++) {
        uint64_t v = t[i] + c;
        t[i] = v & 0xffffULL;
        c = v >> 16u;
    }
    t[15] = (t[15] + c) & 0x7fffULL;

    for (size_t i = 0u; i < 16u; i++) {
        s[i * 2u]      = (uint8_t)(t[i] & 0xffu);
        s[i * 2u + 1u] = (uint8_t)(t[i] >> 8u);
    }
    fc_secure_wipe(t, sizeof(t));
}

static void fe16_invert(fc_fe16 out, const fc_fe16 z) {
    fc_fe16 c;
    memcpy(c, z, sizeof(c));
    for (int a = 253; a >= 0; a--) {
        fe16_sq(c, c);
        if (a != 2 && a != 4) {
            fe16_mul(c, c, z);
        }
    }
    memcpy(out, c, sizeof(c));
    fc_secure_wipe(c, sizeof(c));
}

static void x25519_scalarmult_32(uint8_t out[32], const uint8_t scalar[32], const uint8_t point[32]) {
    uint8_t e[32];
    memcpy(e, scalar, 32u);
    e[0]  &= 248u;
    e[31] &= 127u;
    e[31] |= 64u;

    fc_fe16 x1, x2, z2, x3, z3;
    fc_fe16 a, aa, b, bb, ee, c, d, da, cb, tmp, a24;

    fe16_frombytes(x1, point);
    memset(x2, 0, sizeof(x2)); x2[0] = 1ULL;
    memset(z2, 0, sizeof(z2));
    memcpy(x3, x1, sizeof(x3));
    memset(z3, 0, sizeof(z3)); z3[0] = 1ULL;
    memset(a24, 0, sizeof(a24));
    a24[0] = 0xdb41ULL; /* 121665 = 0x1db41 */
    a24[1] = 0x0001ULL;

    uint64_t swap = 0ULL;
    for (int t = 254; t >= 0; t--) {
        uint64_t kt = (uint64_t)((e[(unsigned)t >> 3u] >> ((unsigned)t & 7u)) & 1u);
        swap ^= kt;
        fe16_cswap(x2, x3, swap);
        fe16_cswap(z2, z3, swap);
        swap = kt;

        fe16_add(a, x2, z2);
        fe16_sq(aa, a);
        fe16_sub(b, x2, z2);
        fe16_sq(bb, b);
        fe16_sub(ee, aa, bb);
        fe16_add(c, x3, z3);
        fe16_sub(d, x3, z3);
        fe16_mul(da, d, a);
        fe16_mul(cb, c, b);

        fe16_add(tmp, da, cb);
        fe16_sq(x3, tmp);
        fe16_sub(tmp, da, cb);
        fe16_sq(z3, tmp);
        fe16_mul(z3, z3, x1);

        fe16_mul(x2, aa, bb);
        fe16_mul(tmp, ee, a24);
        fe16_add(tmp, aa, tmp);
        fe16_mul(z2, ee, tmp);
    }

    fe16_cswap(x2, x3, swap);
    fe16_cswap(z2, z3, swap);

    fe16_invert(z2, z2);
    fe16_mul(x2, x2, z2);
    fe16_tobytes(out, x2);

    fc_secure_wipe(e, sizeof(e));
    fc_secure_wipe(x1, sizeof(x1));
    fc_secure_wipe(x2, sizeof(x2));
    fc_secure_wipe(z2, sizeof(z2));
    fc_secure_wipe(x3, sizeof(x3));
    fc_secure_wipe(z3, sizeof(z3));
    fc_secure_wipe(a, sizeof(a));
    fc_secure_wipe(aa, sizeof(aa));
    fc_secure_wipe(b, sizeof(b));
    fc_secure_wipe(bb, sizeof(bb));
    fc_secure_wipe(ee, sizeof(ee));
    fc_secure_wipe(c, sizeof(c));
    fc_secure_wipe(d, sizeof(d));
    fc_secure_wipe(da, sizeof(da));
    fc_secure_wipe(cb, sizeof(cb));
    fc_secure_wipe(tmp, sizeof(tmp));
}

#ifdef FEATHER_CRYPTO_TEST_HOOKS
void feather_crypto_test_x25519_32(uint8_t out32[32], const uint8_t scalar[32], const uint8_t point[32]) {
    x25519_scalarmult_32(out32, scalar, point);
}
#endif

#endif /* !__SIZEOF_INT128__ || FEATHER_CRYPTO_TEST_HOOKS */

static void fc_x25519_scalarmult(uint8_t out[32], const uint8_t scalar[32], const uint8_t point[32]) {
#if defined(__SIZEOF_INT128__)
    x25519_scalarmult_64(out, scalar, point);
#else
    x25519_scalarmult_32(out, scalar, point);
#endif
}

FEATHER_CRYPTO_EXPORT int32_t feather_x25519_public_key(
    uint8_t out32[32],
    const uint8_t priv32[32]
) {
    if (out32 == NULL || priv32 == NULL) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    static const uint8_t kBasepoint[32] = { 9u };
    fc_x25519_scalarmult(out32, priv32, kBasepoint);
    return FEATHER_CRYPTO_OK;
}

FEATHER_CRYPTO_EXPORT int32_t feather_x25519_shared_secret(
    uint8_t out32[32],
    const uint8_t priv32[32],
    const uint8_t peer32[32]
) {
    if (out32 == NULL || priv32 == NULL || peer32 == NULL) {
        return FEATHER_CRYPTO_ERR_INVALID_ARG;
    }
    uint8_t secret[32];
    fc_x25519_scalarmult(secret, priv32, peer32);

    volatile uint8_t acc = 0u;
    for (size_t i = 0u; i < 32u; i++) {
        acc = (uint8_t)(acc | secret[i]);
    }
    if (acc == 0u) {
        fc_secure_wipe(secret, sizeof(secret));
        memset(out32, 0, 32u);
        return FEATHER_CRYPTO_ERR_LOW_ORDER;
    }
    memcpy(out32, secret, 32u);
    fc_secure_wipe(secret, sizeof(secret));
    return FEATHER_CRYPTO_OK;
}
