#include "feather_extract.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

#if defined(__aarch64__) && (!defined(__BYTE_ORDER__) || __BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__)
#define FEATHER_ARM64_CRYPTO_CAPABLE 1
#include <arm_neon.h>
#include <sys/auxv.h>
#ifndef HWCAP_SHA2
#define HWCAP_SHA2 (1UL << 6)
#endif
#if defined(__clang__)
#define FEATHER_TARGET_CRYPTO __attribute__((target("crypto"), noinline))
#elif defined(__GNUC__)
#define FEATHER_TARGET_CRYPTO __attribute__((target("+crypto"), noinline))
#else
#define FEATHER_TARGET_CRYPTO
#endif
#else
#define FEATHER_ARM64_CRYPTO_CAPABLE 0
#if defined(__aarch64__)
#include <arm_neon.h>
#elif defined(__SSE2__)
#include <emmintrin.h>
#endif
#endif

/* Minimal Zstandard streaming decoder ABI (implemented in zstddeclib.c) */

typedef struct ZSTD_DCtx_s ZSTD_DStream;

typedef struct ZSTD_inBuffer_s {
    const void *src;
    size_t size;
    size_t pos;
} ZSTD_inBuffer;

typedef struct ZSTD_outBuffer_s {
    void *dst;
    size_t size;
    size_t pos;
} ZSTD_outBuffer;

extern ZSTD_DStream *ZSTD_createDStream(void);
extern size_t ZSTD_freeDStream(ZSTD_DStream *zds);
extern size_t ZSTD_initDStream(ZSTD_DStream *zds);
extern size_t ZSTD_decompressStream(ZSTD_DStream *zds, ZSTD_outBuffer *output, ZSTD_inBuffer *input);
extern unsigned ZSTD_isError(size_t code);
extern const char *ZSTD_getErrorName(size_t code);
extern size_t ZSTD_DStreamInSize(void);
extern size_t ZSTD_DStreamOutSize(void);

/* Constants */

#define TAR_BLOCK_SIZE            512u
#define SPARSE_PAGE_SIZE          4096u
#define IO_CHUNK_SIZE             (512u * 1024u)
#define SMALL_FILE_THRESHOLD      (256u * 1024u)
#define WRITER_BUDGET_BYTES       (16u * 1024u * 1024u)
#define WRITER_MIN_BUDGET_UNIT    4096u
#define DEFAULT_WORKER_THREADS    6
#define MIN_WORKER_THREADS        1
#define MAX_WORKER_THREADS        16
#define DEFAULT_PROGRESS_INTERVAL (1024u * 1024u)
#define MAX_EXT_HEADER_BYTES      65536u
#define FEATHER_PATH_MAX          4096u
#define MAX_PATH_SEGMENTS         256u
#define MAX_RESOLVE_STACK         512u
#define MAX_SYMLINK_HOPS          40
#define MAX_DELETE_DEPTH          256
#define RESOLVE_ARENA_SIZE        (32u * 1024u)
#define MAX_POOLED_PER_BUCKET     64u
#define DIRFD_CACHE_MAX_DEFAULT   64u
#define DIRFD_CACHE_MIN           8u
#define DIRFD_HASH_BUCKETS        128u
#define DIR_FLAG_NEWLY_CREATED    1u

#define NUM_BUF_BUCKETS           5u
static const size_t kBucketSizes[NUM_BUF_BUCKETS] = {
    1024u,
    4096u,
    16384u,
    65536u,
    SMALL_FILE_THRESHOLD
};

/* Error formatting and POSIX retry helpers */

static void set_error(char *err_buf, size_t err_buf_len, const char *fmt, ...) {
    if (err_buf == NULL || err_buf_len == 0) {
        return;
    }
    if (err_buf[0] != '\0') {
        return; /* preserve first error */
    }
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(err_buf, err_buf_len, fmt, ap);
    va_end(ap);
}

static int open_retry(const char *path, int flags, mode_t mode) {
    int fd;
    do {
        fd = open(path, flags, mode);
    } while (fd < 0 && errno == EINTR);
    return fd;
}

static int openat_retry(int dirfd, const char *path, int flags, mode_t mode) {
    int fd;
    do {
        fd = openat(dirfd, path, flags, mode);
    } while (fd < 0 && errno == EINTR);
    return fd;
}

static ssize_t read_retry(int fd, void *buf, size_t len) {
    ssize_t n;
    do {
        n = read(fd, buf, len);
    } while (n < 0 && errno == EINTR);
    return n;
}

static int write_all_retry(int fd, const uint8_t *buf, size_t len) {
    size_t off = 0;
    while (off < len) {
        ssize_t n = write(fd, buf + off, len - off);
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            return -1;
        }
        if (n == 0) {
            errno = EIO;
            return -1;
        }
        off += (size_t)n;
    }
    return 0;
}

static int fchmod_retry(int fd, mode_t mode) {
    int rc;
    do {
        rc = fchmod(fd, mode);
    } while (rc < 0 && errno == EINTR);
    return rc;
}

/*
 * Applies mode via fchmod(), falling back to (mode & 0777) when SUID/SGID/sticky
 * bits fail with EPERM/EINVAL/ENOTSUP (e.g. Android nosuid / SELinux mounts) so
 * regular permission and executable bits are never lost.
 */
static int fchmod_mode_safe(int fd, mode_t mode) {
    if (fchmod_retry(fd, mode) == 0) {
        return 0;
    }
    int saved = errno;
    if ((mode & 07000) != 0 && (saved == EPERM || saved == EINVAL || saved == ENOTSUP)) {
        if (fchmod_retry(fd, mode & 0777) == 0) {
            return 0;
        }
        saved = errno;
    }
    errno = saved;
    return -1;
}

static int ftruncate_retry(int fd, off_t length) {
    int rc;
    do {
        rc = ftruncate(fd, length);
    } while (rc < 0 && errno == EINTR);
    return rc;
}

static uint64_t monotonic_ms(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) {
        return 0ULL;
    }
    return (uint64_t)ts.tv_sec * 1000ULL + (uint64_t)(ts.tv_nsec / 1000000L);
}

/* Zero-dependency FIPS 180-4 streaming SHA-256 */

static const uint32_t kSha256K[64] = {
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

static inline uint32_t sha256_rotr32(uint32_t x, unsigned n) {
    return (x >> n) | (x << (32u - n));
}

static inline uint32_t sha256_load_be32(const uint8_t *p) {
    return ((uint32_t)p[0] << 24u) |
           ((uint32_t)p[1] << 16u) |
           ((uint32_t)p[2] << 8u)  |
           ((uint32_t)p[3]);
}

static inline void sha256_store_be32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)((v >> 24u) & 0xFFu);
    p[1] = (uint8_t)((v >> 16u) & 0xFFu);
    p[2] = (uint8_t)((v >> 8u) & 0xFFu);
    p[3] = (uint8_t)(v & 0xFFu);
}

static void sha256_compress(uint32_t state[8], const uint8_t block[64]) {
    uint32_t w[64];
    for (size_t i = 0; i < 16u; i++) {
        w[i] = sha256_load_be32(block + i * 4u);
    }
    for (size_t i = 16u; i < 64u; i++) {
        uint32_t s0 = sha256_rotr32(w[i - 15u], 7u) ^ sha256_rotr32(w[i - 15u], 18u) ^ (w[i - 15u] >> 3u);
        uint32_t s1 = sha256_rotr32(w[i - 2u], 17u) ^ sha256_rotr32(w[i - 2u], 19u) ^ (w[i - 2u] >> 10u);
        w[i] = w[i - 16u] + s0 + w[i - 7u] + s1;
    }

    uint32_t a = state[0];
    uint32_t b = state[1];
    uint32_t c = state[2];
    uint32_t d = state[3];
    uint32_t e = state[4];
    uint32_t f = state[5];
    uint32_t g = state[6];
    uint32_t h = state[7];

    for (size_t i = 0; i < 64u; i++) {
        uint32_t S1 = sha256_rotr32(e, 6u) ^ sha256_rotr32(e, 11u) ^ sha256_rotr32(e, 25u);
        uint32_t ch = (e & f) ^ ((~e) & g);
        uint32_t temp1 = h + S1 + ch + kSha256K[i] + w[i];
        uint32_t S0 = sha256_rotr32(a, 2u) ^ sha256_rotr32(a, 13u) ^ sha256_rotr32(a, 22u);
        uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
        uint32_t temp2 = S0 + maj;

        h = g;
        g = f;
        f = e;
        e = d + temp1;
        d = c;
        c = b;
        b = a;
        a = temp1 + temp2;
    }

    state[0] += a;
    state[1] += b;
    state[2] += c;
    state[3] += d;
    state[4] += e;
    state[5] += f;
    state[6] += g;
    state[7] += h;

    volatile uint32_t *vp = (volatile uint32_t *)w;
    for (size_t i = 0u; i < 64u; i++) {
        vp[i] = 0u;
    }
#if defined(__GNUC__) || defined(__clang__)
    __asm__ __volatile__("" : : "r"(vp) : "memory");
#endif
}

#if FEATHER_ARM64_CRYPTO_CAPABLE
static int sha256_arm64_hw_supported(void) {
    /* 0 = uninitialized, 1 = unsupported, 2 = supported */
    static int cached = 0;
    int val = __atomic_load_n(&cached, __ATOMIC_RELAXED);
    if (val != 0) {
        return val == 2;
    }
    unsigned long hwcap = getauxval(AT_HWCAP);
    int res = ((hwcap & (unsigned long)HWCAP_SHA2) != 0UL) ? 2 : 1;
    __atomic_store_n(&cached, res, __ATOMIC_RELAXED);
    return res == 2;
}

FEATHER_TARGET_CRYPTO
static void sha256_compress_blocks_arm64(uint32_t state[8], const uint8_t *p, size_t nblocks) {
    uint32x4_t abcd = vld1q_u32(&state[0]);
    uint32x4_t efgh = vld1q_u32(&state[4]);

    while (nblocks-- > 0u) {
        uint32x4_t abcd_save = abcd;
        uint32x4_t efgh_save = efgh;

        uint32x4_t msg0 = vreinterpretq_u32_u8(vrev32q_u8(vld1q_u8(p + 0u)));
        uint32x4_t msg1 = vreinterpretq_u32_u8(vrev32q_u8(vld1q_u8(p + 16u)));
        uint32x4_t msg2 = vreinterpretq_u32_u8(vrev32q_u8(vld1q_u8(p + 32u)));
        uint32x4_t msg3 = vreinterpretq_u32_u8(vrev32q_u8(vld1q_u8(p + 48u)));
        p += 64u;

        uint32x4_t tmp, wk;

#define FEATHER_SHA256_ROUND4(msg, k_idx) do {                \
        wk = vaddq_u32((msg), vld1q_u32(&kSha256K[(k_idx)])); \
        tmp = abcd;                                           \
        abcd = vsha256hq_u32(abcd, efgh, wk);                 \
        efgh = vsha256h2q_u32(efgh, tmp, wk);                 \
    } while (0)

#define FEATHER_SHA256_SCHED(m0, m1, m2, m3) do {             \
        (m0) = vsha256su0q_u32((m0), (m1));                   \
        (m0) = vsha256su1q_u32((m0), (m2), (m3));             \
    } while (0)

        /* Rounds 0..15 + schedule 16..31 */
        FEATHER_SHA256_ROUND4(msg0, 0u);  FEATHER_SHA256_SCHED(msg0, msg1, msg2, msg3);
        FEATHER_SHA256_ROUND4(msg1, 4u);  FEATHER_SHA256_SCHED(msg1, msg2, msg3, msg0);
        FEATHER_SHA256_ROUND4(msg2, 8u);  FEATHER_SHA256_SCHED(msg2, msg3, msg0, msg1);
        FEATHER_SHA256_ROUND4(msg3, 12u); FEATHER_SHA256_SCHED(msg3, msg0, msg1, msg2);

        /* Rounds 16..31 + schedule 32..47 */
        FEATHER_SHA256_ROUND4(msg0, 16u); FEATHER_SHA256_SCHED(msg0, msg1, msg2, msg3);
        FEATHER_SHA256_ROUND4(msg1, 20u); FEATHER_SHA256_SCHED(msg1, msg2, msg3, msg0);
        FEATHER_SHA256_ROUND4(msg2, 24u); FEATHER_SHA256_SCHED(msg2, msg3, msg0, msg1);
        FEATHER_SHA256_ROUND4(msg3, 28u); FEATHER_SHA256_SCHED(msg3, msg0, msg1, msg2);

        /* Rounds 32..47 + schedule 48..63 */
        FEATHER_SHA256_ROUND4(msg0, 32u); FEATHER_SHA256_SCHED(msg0, msg1, msg2, msg3);
        FEATHER_SHA256_ROUND4(msg1, 36u); FEATHER_SHA256_SCHED(msg1, msg2, msg3, msg0);
        FEATHER_SHA256_ROUND4(msg2, 40u); FEATHER_SHA256_SCHED(msg2, msg3, msg0, msg1);
        FEATHER_SHA256_ROUND4(msg3, 44u); FEATHER_SHA256_SCHED(msg3, msg0, msg1, msg2);

        /* Rounds 48..63 */
        FEATHER_SHA256_ROUND4(msg0, 48u);
        FEATHER_SHA256_ROUND4(msg1, 52u);
        FEATHER_SHA256_ROUND4(msg2, 56u);
        FEATHER_SHA256_ROUND4(msg3, 60u);

#undef FEATHER_SHA256_ROUND4
#undef FEATHER_SHA256_SCHED

        abcd = vaddq_u32(abcd, abcd_save);
        efgh = vaddq_u32(efgh, efgh_save);
    }

    vst1q_u32(&state[0], abcd);
    vst1q_u32(&state[4], efgh);
}
#endif

static void sha256_compress_blocks(uint32_t state[8], const uint8_t *p, size_t nblocks) {
    if (nblocks == 0u) {
        return;
    }
#if FEATHER_ARM64_CRYPTO_CAPABLE
    if (sha256_arm64_hw_supported()) {
        sha256_compress_blocks_arm64(state, p, nblocks);
        return;
    }
#endif
    while (nblocks-- > 0u) {
        sha256_compress(state, p);
        p += 64u;
    }
}

void feather_sha256_init(feather_sha256_ctx_t *ctx) {
    if (ctx == NULL) {
        return;
    }
    ctx->state[0] = 0x6a09e667u;
    ctx->state[1] = 0xbb67ae85u;
    ctx->state[2] = 0x3c6ef372u;
    ctx->state[3] = 0xa54ff53au;
    ctx->state[4] = 0x510e527fu;
    ctx->state[5] = 0x9b05688cu;
    ctx->state[6] = 0x1f83d9abu;
    ctx->state[7] = 0x5be0cd19u;
    ctx->total_bytes = 0ULL;
    ctx->block_len = 0u;
}

void feather_sha256_update(feather_sha256_ctx_t *ctx, const void *data, size_t len) {
    if (ctx == NULL || data == NULL || len == 0u) {
        return;
    }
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
        sha256_compress_blocks(ctx->state, ctx->block, 1u);
        ctx->block_len = 0u;
        p += need;
        len -= need;
    }

    if (len >= 64u) {
        size_t nblocks = len / 64u;
        sha256_compress_blocks(ctx->state, p, nblocks);
        p += nblocks * 64u;
        len -= nblocks * 64u;
    }

    if (len > 0u) {
        memcpy(ctx->block, p, len);
        ctx->block_len = len;
    }
}

void feather_sha256_final(feather_sha256_ctx_t *ctx, uint8_t digest_out[32]) {
    if (ctx == NULL || digest_out == NULL) {
        return;
    }
    uint64_t bit_len = ctx->total_bytes * 8ULL;

    ctx->block[ctx->block_len++] = 0x80u;
    if (ctx->block_len > 56u) {
        if (ctx->block_len < 64u) {
            memset(ctx->block + ctx->block_len, 0, 64u - ctx->block_len);
        }
        sha256_compress_blocks(ctx->state, ctx->block, 1u);
        ctx->block_len = 0u;
    }
    if (ctx->block_len < 56u) {
        memset(ctx->block + ctx->block_len, 0, 56u - ctx->block_len);
    }
    sha256_store_be32(ctx->block + 56u, (uint32_t)(bit_len >> 32u));
    sha256_store_be32(ctx->block + 60u, (uint32_t)(bit_len & 0xFFFFFFFFu));
    sha256_compress_blocks(ctx->state, ctx->block, 1u);

    for (size_t i = 0; i < 8u; i++) {
        sha256_store_be32(digest_out + i * 4u, ctx->state[i]);
    }
    ctx->block_len = 0u;
}

void feather_sha256_to_hex(const uint8_t digest[32], char hex_out[65]) {
    static const char kHex[] = "0123456789abcdef";
    if (digest == NULL || hex_out == NULL) {
        return;
    }
    for (size_t i = 0; i < 32u; i++) {
        hex_out[i * 2u] = kHex[(digest[i] >> 4u) & 0x0Fu];
        hex_out[i * 2u + 1u] = kHex[digest[i] & 0x0Fu];
    }
    hex_out[64] = '\0';
}

static int sha256_hex_nibble(char c) {
    if (c >= '0' && c <= '9') {
        return (int)(c - '0');
    }
    if (c >= 'a' && c <= 'f') {
        return (int)(c - 'a' + 10);
    }
    if (c >= 'A' && c <= 'F') {
        return (int)(c - 'A' + 10);
    }
    return -1;
}

static int sha256_parse_hex(const char *hex, uint8_t out[32]) {
    if (hex == NULL || out == NULL) {
        return -1;
    }
    for (size_t i = 0; i < 32u; i++) {
        char c0 = hex[i * 2u];
        if (c0 == '\0') {
            return -1;
        }
        char c1 = hex[i * 2u + 1u];
        if (c1 == '\0') {
            return -1;
        }
        int hi = sha256_hex_nibble(c0);
        int lo = sha256_hex_nibble(c1);
        if (hi < 0 || lo < 0) {
            return -1;
        }
        out[i] = (uint8_t)(((unsigned)hi << 4u) | (unsigned)lo);
    }
    if (hex[64] != '\0') {
        return -1;
    }
    return 0;
}

static int sha256_digest_equal_ct(const uint8_t a[32], const uint8_t b[32]) {
    volatile uint8_t diff = 0u;
    for (size_t i = 0; i < 32u; i++) {
        diff = (uint8_t)(diff | (uint8_t)(a[i] ^ b[i]));
    }
    return diff == 0u;
}

/* Open-addressing string hash set (verified_parents / created_dirs / written) */

#define STRSET_TOMBSTONE ((char *)(uintptr_t)1)

typedef struct {
    char *key;
    uint64_t hash;
    size_t len;
    uint8_t flags;
} strset_slot_t;

typedef struct {
    strset_slot_t *slots;
    size_t cap;
    size_t count;
    size_t tombstones;
} strset_t;

static uint64_t fnv1a_hash(const char *s, size_t len) {
    uint64_t h = 14695981039346656037ULL;
    for (size_t i = 0; i < len; i++) {
        h ^= (uint8_t)s[i];
        h *= 1099511628211ULL;
    }
    return h;
}

static int strset_init(strset_t *set, size_t initial_cap) {
    size_t cap = 64u;
    while (cap < initial_cap) {
        if (cap > SIZE_MAX / 2u) {
            return -1;
        }
        cap <<= 1u;
    }
    set->slots = (strset_slot_t *)calloc(cap, sizeof(strset_slot_t));
    if (set->slots == NULL) {
        set->cap = 0;
        set->count = 0;
        set->tombstones = 0;
        return -1;
    }
    set->cap = cap;
    set->count = 0;
    set->tombstones = 0;
    return 0;
}

static void strset_free(strset_t *set) {
    if (set->slots != NULL) {
        for (size_t i = 0; i < set->cap; i++) {
            char *k = set->slots[i].key;
            if (k != NULL && k != STRSET_TOMBSTONE) {
                free(k);
            }
        }
        free(set->slots);
    }
    set->slots = NULL;
    set->cap = 0;
    set->count = 0;
    set->tombstones = 0;
}

static int strset_rehash(strset_t *set, size_t new_cap) {
    strset_slot_t *new_slots = (strset_slot_t *)calloc(new_cap, sizeof(strset_slot_t));
    if (new_slots == NULL) {
        return -1;
    }
    size_t mask = new_cap - 1u;
    for (size_t i = 0; i < set->cap; i++) {
        char *k = set->slots[i].key;
        if (k == NULL || k == STRSET_TOMBSTONE) {
            continue;
        }
        size_t idx = (size_t)(set->slots[i].hash & mask);
        while (new_slots[idx].key != NULL) {
            idx = (idx + 1u) & mask;
        }
        new_slots[idx] = set->slots[i];
    }
    free(set->slots);
    set->slots = new_slots;
    set->cap = new_cap;
    set->tombstones = 0;
    return 0;
}

static int strset_get_flags(const strset_t *set, const char *key, size_t len, uint8_t *flags_out) {
    if (set->count == 0 || set->cap == 0) {
        return 0;
    }
    uint64_t h = fnv1a_hash(key, len);
    size_t mask = set->cap - 1u;
    size_t idx = (size_t)(h & mask);
    for (;;) {
        const strset_slot_t *slot = &set->slots[idx];
        if (slot->key == NULL) {
            return 0;
        }
        if (slot->key != STRSET_TOMBSTONE &&
            slot->hash == h &&
            slot->len == len &&
            memcmp(slot->key, key, len) == 0) {
            if (flags_out != NULL) {
                *flags_out = slot->flags;
            }
            return 1;
        }
        idx = (idx + 1u) & mask;
    }
}

static int strset_contains(const strset_t *set, const char *key, size_t len) {
    return strset_get_flags(set, key, len, NULL);
}

/* Returns 1 if newly inserted, 0 if already present, -1 on OOM. */
static int strset_add_flags(strset_t *set, const char *key, size_t len, uint8_t flags) {
    if (set->cap == 0) {
        if (strset_init(set, 64u) != 0) {
            return -1;
        }
    }
    if ((set->count + set->tombstones + 1u) * 10u >= set->cap * 7u) {
        size_t next_cap = (set->count * 10u >= set->cap * 5u) ? (set->cap << 1u) : set->cap;
        if (next_cap < set->cap) {
            return -1;
        }
        if (strset_rehash(set, next_cap) != 0) {
            return -1;
        }
    }
    uint64_t h = fnv1a_hash(key, len);
    size_t mask = set->cap - 1u;
    size_t idx = (size_t)(h & mask);
    size_t first_tomb = SIZE_MAX;

    for (;;) {
        strset_slot_t *slot = &set->slots[idx];
        if (slot->key == NULL) {
            size_t dst = (first_tomb != SIZE_MAX) ? first_tomb : idx;
            char *dup = (char *)malloc(len + 1u);
            if (dup == NULL) {
                return -1;
            }
            memcpy(dup, key, len);
            dup[len] = '\0';
            if (set->slots[dst].key == STRSET_TOMBSTONE) {
                set->tombstones--;
            }
            set->slots[dst].key = dup;
            set->slots[dst].hash = h;
            set->slots[dst].len = len;
            set->slots[dst].flags = flags;
            set->count++;
            return 1;
        }
        if (slot->key == STRSET_TOMBSTONE) {
            if (first_tomb == SIZE_MAX) {
                first_tomb = idx;
            }
        } else if (slot->hash == h && slot->len == len && memcmp(slot->key, key, len) == 0) {
            return 0;
        }
        idx = (idx + 1u) & mask;
    }
}

static int strset_add(strset_t *set, const char *key, size_t len) {
    return strset_add_flags(set, key, len, 0u);
}

static void strset_evict_prefix(strset_t *set, const char *prefix, size_t prefix_len) {
    if (set->count == 0 || set->cap == 0) {
        return;
    }
    for (size_t i = 0; i < set->cap; i++) {
        strset_slot_t *slot = &set->slots[i];
        char *k = slot->key;
        if (k == NULL || k == STRSET_TOMBSTONE) {
            continue;
        }
        if ((slot->len == prefix_len && memcmp(k, prefix, prefix_len) == 0) ||
            (slot->len > prefix_len && k[prefix_len] == '/' && memcmp(k, prefix, prefix_len) == 0)) {
            free(k);
            slot->key = STRSET_TOMBSTONE;
            slot->len = 0;
            slot->hash = 0;
            slot->flags = 0u;
            set->count--;
            set->tombstones++;
        }
    }
}

/* Refcounted directory FD LRU cache (openat/mkdirat/symlinkat/fstatat/unlinkat) */

typedef struct dirfd_entry {
    int fd;
    int refcount;                /* atomic refcount: 1 owned by cache + 1 per in-flight writer job */
    char *path;
    size_t path_len;
    uint64_t hash;
    struct dirfd_entry *lru_prev;
    struct dirfd_entry *lru_next;
    struct dirfd_entry *hash_next;
} dirfd_entry_t;

typedef struct {
    dirfd_entry_t *buckets[DIRFD_HASH_BUCKETS];
    dirfd_entry_t *lru_head;
    dirfd_entry_t *lru_tail;
    size_t count;
    size_t max_entries;
} dirfd_cache_t;

static inline void dirfd_entry_retain(dirfd_entry_t *e) {
    if (e != NULL) {
        __atomic_fetch_add(&e->refcount, 1, __ATOMIC_RELAXED);
    }
}

static void dirfd_entry_release(dirfd_entry_t *e) {
    if (e == NULL) {
        return;
    }
    if (__atomic_sub_fetch(&e->refcount, 1, __ATOMIC_ACQ_REL) == 0) {
        if (e->fd >= 0) {
            close(e->fd);
            e->fd = -1;
        }
        free(e->path);
        free(e);
    }
}

static void dirfd_cache_init(dirfd_cache_t *cache) {
    memset(cache, 0, sizeof(*cache));
    size_t cap = DIRFD_CACHE_MAX_DEFAULT;
    struct rlimit rl;
    if (getrlimit(RLIMIT_NOFILE, &rl) == 0 && rl.rlim_cur != RLIM_INFINITY) {
        size_t by_rlim = (size_t)(rl.rlim_cur / 8u);
        if (by_rlim < cap) {
            cap = by_rlim;
        }
    }
    if (cap < DIRFD_CACHE_MIN) {
        cap = DIRFD_CACHE_MIN;
    }
    cache->max_entries = cap;
}

static void dirfd_cache_unlink(dirfd_cache_t *cache, dirfd_entry_t *e) {
    size_t b = (size_t)(e->hash & (DIRFD_HASH_BUCKETS - 1u));
    dirfd_entry_t **pp = &cache->buckets[b];
    while (*pp != NULL) {
        if (*pp == e) {
            *pp = e->hash_next;
            break;
        }
        pp = &(*pp)->hash_next;
    }
    e->hash_next = NULL;

    if (e->lru_prev != NULL) {
        e->lru_prev->lru_next = e->lru_next;
    } else if (cache->lru_head == e) {
        cache->lru_head = e->lru_next;
    }
    if (e->lru_next != NULL) {
        e->lru_next->lru_prev = e->lru_prev;
    } else if (cache->lru_tail == e) {
        cache->lru_tail = e->lru_prev;
    }
    e->lru_prev = NULL;
    e->lru_next = NULL;
    if (cache->count > 0u) {
        cache->count--;
    }
}

static void dirfd_cache_move_to_head(dirfd_cache_t *cache, dirfd_entry_t *e) {
    if (cache->lru_head == e) {
        return;
    }
    if (e->lru_prev != NULL) {
        e->lru_prev->lru_next = e->lru_next;
    }
    if (e->lru_next != NULL) {
        e->lru_next->lru_prev = e->lru_prev;
    } else if (cache->lru_tail == e) {
        cache->lru_tail = e->lru_prev;
    }
    e->lru_prev = NULL;
    e->lru_next = cache->lru_head;
    if (cache->lru_head != NULL) {
        cache->lru_head->lru_prev = e;
    } else {
        cache->lru_tail = e;
    }
    cache->lru_head = e;
}

static void dirfd_cache_evict_tail(dirfd_cache_t *cache) {
    dirfd_entry_t *victim = cache->lru_tail;
    if (victim == NULL) {
        return;
    }
    dirfd_cache_unlink(cache, victim);
    dirfd_entry_release(victim);
}

static void dirfd_cache_evict_half(dirfd_cache_t *cache) {
    if (cache->count == 0u) {
        return;
    }
    size_t evict_n = (cache->count + 1u) / 2u;
    for (size_t i = 0u; i < evict_n; i++) {
        dirfd_cache_evict_tail(cache);
    }
    if (cache->count > 0u && cache->max_entries > cache->count) {
        cache->max_entries = cache->count;
    }
}

static dirfd_entry_t *dirfd_cache_lookup(dirfd_cache_t *cache, const char *path, size_t len) {
    if (cache->count == 0u || path == NULL || len == 0u) {
        return NULL;
    }
    uint64_t h = fnv1a_hash(path, len);
    size_t b = (size_t)(h & (DIRFD_HASH_BUCKETS - 1u));
    for (dirfd_entry_t *cur = cache->buckets[b]; cur != NULL; cur = cur->hash_next) {
        if (cur->hash == h && cur->path_len == len && memcmp(cur->path, path, len) == 0) {
            dirfd_cache_move_to_head(cache, cur);
            return cur;
        }
    }
    return NULL;
}

static dirfd_entry_t *dirfd_cache_get_or_open(dirfd_cache_t *cache, const char *path, size_t len) {
    if (cache->max_entries == 0u || path == NULL || len == 0u || len >= FEATHER_PATH_MAX) {
        return NULL;
    }
    dirfd_entry_t *hit = dirfd_cache_lookup(cache, path, len);
    if (hit != NULL) {
        return hit;
    }

    char path_buf[FEATHER_PATH_MAX];
    const char *open_path = path;
    if (path[len] != '\0') {
        memcpy(path_buf, path, len);
        path_buf[len] = '\0';
        open_path = path_buf;
    }

    int fd = open_retry(open_path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC, 0);
    if (fd < 0 && (errno == EMFILE || errno == ENFILE) && cache->count > 0u) {
        dirfd_cache_evict_half(cache);
        fd = open_retry(open_path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC, 0);
    }
    if (fd < 0) {
        return NULL;
    }

    dirfd_entry_t *e = (dirfd_entry_t *)calloc(1u, sizeof(dirfd_entry_t));
    char *dup = (char *)malloc(len + 1u);
    if (e == NULL || dup == NULL) {
        free(e);
        free(dup);
        close(fd);
        return NULL;
    }
    memcpy(dup, open_path, len);
    dup[len] = '\0';

    if (cache->count >= cache->max_entries) {
        dirfd_cache_evict_tail(cache);
    }

    uint64_t h = fnv1a_hash(dup, len);
    size_t b = (size_t)(h & (DIRFD_HASH_BUCKETS - 1u));
    e->fd = fd;
    e->refcount = 1;
    e->path = dup;
    e->path_len = len;
    e->hash = h;
    e->hash_next = cache->buckets[b];
    cache->buckets[b] = e;
    e->lru_prev = NULL;
    e->lru_next = cache->lru_head;
    if (cache->lru_head != NULL) {
        cache->lru_head->lru_prev = e;
    } else {
        cache->lru_tail = e;
    }
    cache->lru_head = e;
    cache->count++;
    return e;
}

static void dirfd_cache_evict_prefix(dirfd_cache_t *cache, const char *prefix, size_t prefix_len) {
    if (cache->count == 0u || prefix == NULL || prefix_len == 0u) {
        return;
    }
    dirfd_entry_t *cur = cache->lru_head;
    while (cur != NULL) {
        dirfd_entry_t *next = cur->lru_next;
        if ((cur->path_len == prefix_len && memcmp(cur->path, prefix, prefix_len) == 0) ||
            (cur->path_len > prefix_len && cur->path[prefix_len] == '/' &&
             memcmp(cur->path, prefix, prefix_len) == 0)) {
            dirfd_cache_unlink(cache, cur);
            dirfd_entry_release(cur);
        }
        cur = next;
    }
}

static void dirfd_cache_destroy(dirfd_cache_t *cache) {
    dirfd_entry_t *cur = cache->lru_head;
    while (cur != NULL) {
        dirfd_entry_t *next = cur->lru_next;
        cur->lru_prev = NULL;
        cur->lru_next = NULL;
        cur->hash_next = NULL;
        dirfd_entry_release(cur);
        cur = next;
    }
    memset(cache->buckets, 0, sizeof(cache->buckets));
    cache->lru_head = NULL;
    cache->lru_tail = NULL;
    cache->count = 0u;
}

static int split_parent_leaf(
    const char *path,
    size_t path_len,
    size_t *parent_len_out,
    const char **leaf_out,
    size_t *leaf_len_out
) {
    for (size_t i = path_len; i > 0u; i--) {
        if (path[i - 1u] == '/') {
            size_t plen = i - 1u;
            size_t llen = path_len - i;
            if (plen == 0u || llen == 0u) {
                return 0;
            }
            *parent_len_out = plen;
            *leaf_out = path + i;
            *leaf_len_out = llen;
            return 1;
        }
    }
    return 0;
}

/* Deferred directory mode queue */

typedef struct {
    char *path;
    size_t len;
    mode_t mode;
} deferred_dir_t;

typedef struct {
    deferred_dir_t *items;
    size_t count;
    size_t cap;
} deferred_dir_list_t;

static int deferred_dir_push(deferred_dir_list_t *list, const char *path, size_t len, mode_t mode) {
    if (list->count == list->cap) {
        size_t next_cap = (list->cap == 0) ? 256u : (list->cap * 2u);
        if (next_cap < list->cap || next_cap > SIZE_MAX / sizeof(deferred_dir_t)) {
            return -1;
        }
        deferred_dir_t *next = (deferred_dir_t *)realloc(list->items, next_cap * sizeof(deferred_dir_t));
        if (next == NULL) {
            return -1;
        }
        list->items = next;
        list->cap = next_cap;
    }
    if (len == SIZE_MAX) {
        return -1;
    }
    char *dup = (char *)malloc(len + 1u);
    if (dup == NULL) {
        return -1;
    }
    memcpy(dup, path, len);
    dup[len] = '\0';
    list->items[list->count].path = dup;
    list->items[list->count].len = len;
    list->items[list->count].mode = mode;
    list->count++;
    return 0;
}

static void deferred_dir_free(deferred_dir_list_t *list) {
    if (list->items != NULL) {
        for (size_t i = 0; i < list->count; i++) {
            free(list->items[i].path);
        }
        free(list->items);
    }
    list->items = NULL;
    list->count = 0;
    list->cap = 0;
}

/* Bounded multi-threaded POSIX small-file writer pool */

typedef struct pooled_buf {
    struct pooled_buf *next;
} pooled_buf_t;

typedef struct writer_job {
    struct writer_job *next;
    dirfd_entry_t *dirfd_entry; /* optional refcounted parent dirfd (NULL -> path is full path) */
    char *path;                 /* leaf name if dirfd_entry != NULL, else full canonical path */
    uint8_t *data;
    size_t size;
    size_t buf_cap;
    size_t budget_cost;
    mode_t mode;
} writer_job_t;

typedef struct {
    pthread_mutex_t mu;
    pthread_cond_t cv_not_empty;
    pthread_cond_t cv_space;
    pthread_cond_t cv_drained;
    int sync_initialized;

    pthread_t *threads;
    int target_threads;
    int started_threads;

    writer_job_t *head;
    writer_job_t *tail;
    size_t queued_bytes;
    size_t pending_jobs;
    int waiting_workers;
    int waiting_space;
    int waiting_drained;
    int shutdown; /* 0=running, 1=graceful drain, 2=immediate abort */
    int abort;    /* atomic flag set on immediate abort / error */

    int error_code; /* published with __ATOMIC_RELEASE under mu, read with __ATOMIC_ACQUIRE */
    char error_msg[256];

    pooled_buf_t *buckets[NUM_BUF_BUCKETS];
    size_t bucket_counts[NUM_BUF_BUCKETS];
} writer_pool_t;

static int bucket_index_for_size(size_t size) {
    for (int i = 0; i < (int)NUM_BUF_BUCKETS; i++) {
        if (size <= kBucketSizes[i]) {
            return i;
        }
    }
    return (int)NUM_BUF_BUCKETS - 1;
}

static int bucket_index_for_cap(size_t cap) {
    for (int i = 0; i < (int)NUM_BUF_BUCKETS; i++) {
        if (cap == kBucketSizes[i]) {
            return i;
        }
    }
    return -1;
}

/* Must be called with pool->mu held. */
static void pool_return_buf_locked(writer_pool_t *pool, uint8_t *buf, size_t cap) {
    if (buf == NULL) {
        return;
    }
    int idx = bucket_index_for_cap(cap);
    if (idx >= 0 && pool->bucket_counts[idx] < MAX_POOLED_PER_BUCKET && cap >= sizeof(pooled_buf_t)) {
        pooled_buf_t *node = (pooled_buf_t *)(void *)buf;
        node->next = pool->buckets[idx];
        pool->buckets[idx] = node;
        pool->bucket_counts[idx]++;
    } else {
        free(buf);
    }
}

static int write_small_file_posix(
    int dirfd,
    const char *path,
    const uint8_t *data,
    size_t size,
    mode_t mode,
    char *err_buf,
    size_t err_buf_len
) {
    int fd = (dirfd >= 0)
        ? openat_retry(dirfd, path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, mode & 0777)
        : open_retry(path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, mode & 0777);
    if (fd < 0) {
        set_error(err_buf, err_buf_len, "open('%s') failed: %s", path, strerror(errno));
        return FEATHER_EXTRACT_ERR_IO;
    }
    if (size > 0 && write_all_retry(fd, data, size) != 0) {
        int saved = errno;
        close(fd);
        set_error(err_buf, err_buf_len, "write('%s') failed: %s", path, strerror(saved));
        return FEATHER_EXTRACT_ERR_IO;
    }
    if (fchmod_mode_safe(fd, mode) != 0) {
        int saved = errno;
        if (saved != EPERM && saved != ENOTSUP && saved != EROFS && saved != EINVAL) {
            close(fd);
            set_error(err_buf, err_buf_len, "fchmod('%s') failed: %s", path, strerror(saved));
            return FEATHER_EXTRACT_ERR_IO;
        }
    }
    if (close(fd) != 0 && errno != EINTR) {
        set_error(err_buf, err_buf_len, "close('%s') failed: %s", path, strerror(errno));
        return FEATHER_EXTRACT_ERR_IO;
    }
    return FEATHER_EXTRACT_OK;
}

static void *writer_worker_main(void *arg) {
    writer_pool_t *pool = (writer_pool_t *)arg;
    for (;;) {
        pthread_mutex_lock(&pool->mu);
        while (pool->head == NULL && pool->shutdown == 0 &&
               __atomic_load_n(&pool->abort, __ATOMIC_ACQUIRE) == 0) {
            pool->waiting_workers++;
            pthread_cond_wait(&pool->cv_not_empty, &pool->mu);
            pool->waiting_workers--;
        }
        if (pool->shutdown == 2 || __atomic_load_n(&pool->abort, __ATOMIC_ACQUIRE) != 0) {
            pthread_mutex_unlock(&pool->mu);
            break;
        }
        if (pool->head == NULL && pool->shutdown == 1) {
            pthread_mutex_unlock(&pool->mu);
            break;
        }
        writer_job_t *job = pool->head;
        pool->head = job->next;
        if (pool->head == NULL) {
            pool->tail = NULL;
        }
        pthread_mutex_unlock(&pool->mu);

        char local_err[256];
        local_err[0] = '\0';
        int dfd = (job->dirfd_entry != NULL) ? job->dirfd_entry->fd : -1;
        int rc = write_small_file_posix(dfd, job->path, job->data, job->size, job->mode, local_err, sizeof(local_err));
        dirfd_entry_release(job->dirfd_entry);

        pthread_mutex_lock(&pool->mu);
        if (rc != FEATHER_EXTRACT_OK && pool->error_code == 0) {
            snprintf(pool->error_msg, sizeof(pool->error_msg), "%s", local_err);
            __atomic_store_n(&pool->error_code, rc, __ATOMIC_RELEASE);
            __atomic_store_n(&pool->abort, 1, __ATOMIC_RELEASE);
            pool->shutdown = 2;
            pthread_cond_broadcast(&pool->cv_not_empty);
            pthread_cond_broadcast(&pool->cv_space);
            pthread_cond_broadcast(&pool->cv_drained);
        }
        pool_return_buf_locked(pool, job->data, job->buf_cap);
        pool->queued_bytes -= job->budget_cost;
        pool->pending_jobs--;
        if (pool->waiting_space > 0) {
            pthread_cond_signal(&pool->cv_space);
        }
        if (pool->pending_jobs == 0 && pool->waiting_drained > 0) {
            pthread_cond_broadcast(&pool->cv_drained);
        }
        pthread_mutex_unlock(&pool->mu);

        free(job->path);
        free(job);
    }
    return NULL;
}

static void writer_pool_init_struct(writer_pool_t *pool, int worker_threads) {
    memset(pool, 0, sizeof(*pool));
    if (worker_threads <= 0) {
        worker_threads = DEFAULT_WORKER_THREADS;
    }
    if (worker_threads < MIN_WORKER_THREADS) {
        worker_threads = MIN_WORKER_THREADS;
    }
    if (worker_threads > MAX_WORKER_THREADS) {
        worker_threads = MAX_WORKER_THREADS;
    }
    pool->target_threads = worker_threads;
}

static int writer_pool_ensure_started(writer_pool_t *pool, char *err_buf, size_t err_buf_len) {
    if (pool->started_threads > 0) {
        return FEATHER_EXTRACT_OK;
    }
    if (!pool->sync_initialized) {
        if (pthread_mutex_init(&pool->mu, NULL) != 0) {
            set_error(err_buf, err_buf_len, "pthread_mutex_init failed");
            return FEATHER_EXTRACT_ERR_THREAD;
        }
        if (pthread_cond_init(&pool->cv_not_empty, NULL) != 0) {
            pthread_mutex_destroy(&pool->mu);
            set_error(err_buf, err_buf_len, "pthread_cond_init(not_empty) failed");
            return FEATHER_EXTRACT_ERR_THREAD;
        }
        if (pthread_cond_init(&pool->cv_space, NULL) != 0) {
            pthread_cond_destroy(&pool->cv_not_empty);
            pthread_mutex_destroy(&pool->mu);
            set_error(err_buf, err_buf_len, "pthread_cond_init(space) failed");
            return FEATHER_EXTRACT_ERR_THREAD;
        }
        if (pthread_cond_init(&pool->cv_drained, NULL) != 0) {
            pthread_cond_destroy(&pool->cv_space);
            pthread_cond_destroy(&pool->cv_not_empty);
            pthread_mutex_destroy(&pool->mu);
            set_error(err_buf, err_buf_len, "pthread_cond_init(drained) failed");
            return FEATHER_EXTRACT_ERR_THREAD;
        }
        pool->sync_initialized = 1;
    }
    pool->threads = (pthread_t *)calloc((size_t)pool->target_threads, sizeof(pthread_t));
    if (pool->threads == NULL) {
        set_error(err_buf, err_buf_len, "Out of memory allocating writer pool threads");
        return FEATHER_EXTRACT_ERR_OOM;
    }
    for (int i = 0; i < pool->target_threads; i++) {
        int rc = pthread_create(&pool->threads[i], NULL, writer_worker_main, pool);
        if (rc != 0) {
            if (pool->started_threads > 0) {
                /* Keep running with the threads already created rather than failing if at least 1 started. */
                break;
            }
            set_error(err_buf, err_buf_len, "pthread_create failed: %s", strerror(rc));
            return FEATHER_EXTRACT_ERR_THREAD;
        }
        pool->started_threads++;
    }
    return FEATHER_EXTRACT_OK;
}

static int writer_pool_check_error(writer_pool_t *pool, char *err_buf, size_t err_buf_len) {
    int rc = __atomic_load_n(&pool->error_code, __ATOMIC_ACQUIRE);
    if (__builtin_expect(rc == 0, 1)) {
        return FEATHER_EXTRACT_OK;
    }
    if (!pool->sync_initialized) {
        return rc;
    }
    pthread_mutex_lock(&pool->mu);
    rc = pool->error_code;
    if (rc != 0) {
        set_error(err_buf, err_buf_len, "%s", pool->error_msg);
    }
    pthread_mutex_unlock(&pool->mu);
    return rc;
}

static void writer_pool_abort(writer_pool_t *pool) {
    __atomic_store_n(&pool->abort, 1, __ATOMIC_RELEASE);
    if (!pool->sync_initialized) {
        return;
    }
    pthread_mutex_lock(&pool->mu);
    pool->shutdown = 2;
    pthread_cond_broadcast(&pool->cv_not_empty);
    pthread_cond_broadcast(&pool->cv_space);
    pthread_cond_broadcast(&pool->cv_drained);
    pthread_mutex_unlock(&pool->mu);
}

static int writer_pool_acquire_buf(
    writer_pool_t *pool,
    size_t size,
    uint8_t **buf_out,
    size_t *cap_out,
    size_t *cost_out,
    char *err_buf,
    size_t err_buf_len
) {
    int rc = writer_pool_ensure_started(pool, err_buf, err_buf_len);
    if (rc != FEATHER_EXTRACT_OK) {
        return rc;
    }

    size_t cap = 0;
    int bucket = -1;
    if (size > 0) {
        bucket = bucket_index_for_size(size);
        cap = kBucketSizes[bucket];
    }
    size_t cost = (cap > 0) ? cap : WRITER_MIN_BUDGET_UNIT;

    pthread_mutex_lock(&pool->mu);
    while (pool->queued_bytes + cost > WRITER_BUDGET_BYTES &&
           pool->pending_jobs > 0 &&
           pool->error_code == 0 &&
           pool->shutdown == 0) {
        pool->waiting_space++;
        pthread_cond_wait(&pool->cv_space, &pool->mu);
        pool->waiting_space--;
    }
    if (pool->error_code != 0) {
        rc = pool->error_code;
        set_error(err_buf, err_buf_len, "%s", pool->error_msg);
        pthread_mutex_unlock(&pool->mu);
        return rc;
    }

    uint8_t *buf = NULL;
    if (bucket >= 0 && pool->buckets[bucket] != NULL) {
        pooled_buf_t *node = pool->buckets[bucket];
        pool->buckets[bucket] = node->next;
        pool->bucket_counts[bucket]--;
        buf = (uint8_t *)(void *)node;
    }
    pool->queued_bytes += cost;
    pthread_mutex_unlock(&pool->mu);

    if (cap > 0 && buf == NULL) {
        buf = (uint8_t *)malloc(cap);
        if (buf == NULL) {
            pthread_mutex_lock(&pool->mu);
            pool->queued_bytes -= cost;
            if (pool->waiting_space > 0) {
                pthread_cond_signal(&pool->cv_space);
            }
            pthread_mutex_unlock(&pool->mu);
            set_error(err_buf, err_buf_len, "Out of memory allocating small-file buffer (%zu bytes)", cap);
            return FEATHER_EXTRACT_ERR_OOM;
        }
    }

    *buf_out = buf;
    *cap_out = cap;
    *cost_out = cost;
    return FEATHER_EXTRACT_OK;
}

static void writer_pool_cancel_reservation(writer_pool_t *pool, uint8_t *buf, size_t cap, size_t cost) {
    if (!pool->sync_initialized) {
        free(buf);
        return;
    }
    pthread_mutex_lock(&pool->mu);
    pool_return_buf_locked(pool, buf, cap);
    if (pool->queued_bytes >= cost) {
        pool->queued_bytes -= cost;
    } else {
        pool->queued_bytes = 0;
    }
    if (pool->waiting_space > 0) {
        pthread_cond_signal(&pool->cv_space);
    }
    pthread_mutex_unlock(&pool->mu);
}

static int writer_pool_submit(
    writer_pool_t *pool,
    dirfd_entry_t *owned_dirfd,
    char *owned_path,
    uint8_t *buf,
    size_t size,
    size_t cap,
    size_t cost,
    mode_t mode,
    char *err_buf,
    size_t err_buf_len
) {
    writer_job_t *job = (writer_job_t *)malloc(sizeof(writer_job_t));
    if (job == NULL) {
        dirfd_entry_release(owned_dirfd);
        free(owned_path);
        writer_pool_cancel_reservation(pool, buf, cap, cost);
        set_error(err_buf, err_buf_len, "Out of memory allocating writer job");
        return FEATHER_EXTRACT_ERR_OOM;
    }
    job->next = NULL;
    job->dirfd_entry = owned_dirfd;
    job->path = owned_path;
    job->data = buf;
    job->size = size;
    job->buf_cap = cap;
    job->budget_cost = cost;
    job->mode = mode;

    pthread_mutex_lock(&pool->mu);
    if (pool->error_code != 0) {
        int rc = pool->error_code;
        set_error(err_buf, err_buf_len, "%s", pool->error_msg);
        pool_return_buf_locked(pool, buf, cap);
        pool->queued_bytes -= cost;
        if (pool->waiting_space > 0) {
            pthread_cond_signal(&pool->cv_space);
        }
        pthread_mutex_unlock(&pool->mu);
        dirfd_entry_release(owned_dirfd);
        free(owned_path);
        free(job);
        return rc;
    }
    if (pool->tail != NULL) {
        pool->tail->next = job;
    } else {
        pool->head = job;
    }
    pool->tail = job;
    pool->pending_jobs++;
    if (pool->waiting_workers > 0) {
        pthread_cond_signal(&pool->cv_not_empty);
    }
    pthread_mutex_unlock(&pool->mu);
    return FEATHER_EXTRACT_OK;
}

static int writer_pool_flush(writer_pool_t *pool, char *err_buf, size_t err_buf_len) {
    if (!pool->sync_initialized) {
        return FEATHER_EXTRACT_OK;
    }
    pthread_mutex_lock(&pool->mu);
    while (pool->pending_jobs > 0 && pool->error_code == 0 && pool->shutdown == 0) {
        pool->waiting_drained++;
        pthread_cond_wait(&pool->cv_drained, &pool->mu);
        pool->waiting_drained--;
    }
    int rc = pool->error_code;
    if (rc != 0) {
        set_error(err_buf, err_buf_len, "%s", pool->error_msg);
    }
    pthread_mutex_unlock(&pool->mu);
    return rc;
}

static void writer_pool_destroy(writer_pool_t *pool, int abort_now) {
    if (abort_now) {
        __atomic_store_n(&pool->abort, 1, __ATOMIC_RELEASE);
    }
    if (pool->sync_initialized) {
        pthread_mutex_lock(&pool->mu);
        pool->shutdown = abort_now ? 2 : 1;
        pthread_cond_broadcast(&pool->cv_not_empty);
        pthread_cond_broadcast(&pool->cv_space);
        pthread_cond_broadcast(&pool->cv_drained);
        pthread_mutex_unlock(&pool->mu);

        for (int i = 0; i < pool->started_threads; i++) {
            pthread_join(pool->threads[i], NULL);
        }

        /* All worker threads have exited; free any remaining queued jobs & buffers. */
        writer_job_t *job = pool->head;
        while (job != NULL) {
            writer_job_t *next = job->next;
            dirfd_entry_release(job->dirfd_entry);
            free(job->path);
            free(job->data);
            free(job);
            job = next;
        }
        pool->head = NULL;
        pool->tail = NULL;

        for (size_t b = 0; b < NUM_BUF_BUCKETS; b++) {
            pooled_buf_t *node = pool->buckets[b];
            while (node != NULL) {
                pooled_buf_t *next = node->next;
                free(node);
                node = next;
            }
            pool->buckets[b] = NULL;
            pool->bucket_counts[b] = 0;
        }

        pthread_cond_destroy(&pool->cv_drained);
        pthread_cond_destroy(&pool->cv_space);
        pthread_cond_destroy(&pool->cv_not_empty);
        pthread_mutex_destroy(&pool->mu);
        pool->sync_initialized = 0;
    }
    free(pool->threads);
    pool->threads = NULL;
    pool->started_threads = 0;
}

/* Tar state machine context and helpers */

typedef enum {
    TAR_STATE_HEADER = 0,
    TAR_STATE_EXT_DATA,
    TAR_STATE_SMALL_FILE,
    TAR_STATE_LARGE_FILE,
    TAR_STATE_SKIP,
    TAR_STATE_EOF
} tar_state_t;

typedef struct {
    const char *ptr;
    size_t len;
} slice_t;

typedef struct {
    char *root_canonical;
    size_t root_len;
    int fresh_root;

    strset_t verified_parents;
    strset_t created_dirs;
    strset_t written_paths;
    deferred_dir_list_t deferred_dirs;
    dirfd_cache_t dirfd_cache;

    writer_pool_t pool;

    /* Path resolver scratch arena (heap-allocated once to keep stack small) */
    char *resolve_arena;

    /* Tar parser state */
    tar_state_t state;
    uint8_t header_buf[TAR_BLOCK_SIZE];
    size_t header_pos;
    int zero_blocks;

    /* Extended header pending metadata */
    char *long_name;
    size_t long_name_len;
    char *long_link;
    size_t long_link_len;
    char *pax_path;
    size_t pax_path_len;
    char *pax_link;
    size_t pax_link_len;
    int pax_has_size;
    int64_t pax_size;

    /* Currently reading extended header payload ('L', 'K', 'x') */
    char ext_type;
    uint8_t *ext_buf;
    size_t ext_size;
    size_t ext_pos;
    uint64_t ext_pad;

    /* Currently reading small file payload */
    dirfd_entry_t *cur_small_dirfd;
    char *cur_small_path;
    uint8_t *cur_small_buf;
    size_t cur_small_size;
    size_t cur_small_pos;
    size_t cur_small_cap;
    size_t cur_small_cost;
    mode_t cur_small_mode;
    uint64_t cur_small_pad;

    /* Currently streaming large file payload */
    int large_fd;
    uint64_t large_total_size;
    uint64_t large_remaining;
    uint64_t large_pad;
    mode_t large_mode;
    uint8_t large_page_buf[SPARSE_PAGE_SIZE];
    size_t large_page_len;
    int large_has_trailing_hole;

    /* Skipping bytes */
    uint64_t skip_remaining;

    /* Stats & Error */
    feather_extract_stats_t stats;
    char *err_buf;
    size_t err_buf_len;
} extract_ctx_t;

static void clear_pending_ext(extract_ctx_t *ctx) {
    free(ctx->long_name);
    ctx->long_name = NULL;
    ctx->long_name_len = 0;

    free(ctx->long_link);
    ctx->long_link = NULL;
    ctx->long_link_len = 0;

    free(ctx->pax_path);
    ctx->pax_path = NULL;
    ctx->pax_path_len = 0;

    free(ctx->pax_link);
    ctx->pax_link = NULL;
    ctx->pax_link_len = 0;

    ctx->pax_has_size = 0;
    ctx->pax_size = 0;
}

static uint64_t tar_pad_bytes(uint64_t size) {
    uint64_t rem = size & (TAR_BLOCK_SIZE - 1u);
    return (rem == 0) ? 0u : (TAR_BLOCK_SIZE - rem);
}

static int is_zero_block_512(const uint8_t *blk) {
    uint64_t acc = 0;
    for (size_t i = 0; i < TAR_BLOCK_SIZE; i += 8u) {
        uint64_t w;
        memcpy(&w, blk + i, 8u);
        acc |= w;
        if (acc != 0) {
            return 0;
        }
    }
    return 1;
}

static int is_zero_page_4k(const uint8_t *p) {
#if defined(__aarch64__)
    for (size_t i = 0; i < SPARSE_PAGE_SIZE; i += 64u) {
        uint8x16_t v0 = vld1q_u8(p + i);
        uint8x16_t v1 = vld1q_u8(p + i + 16u);
        uint8x16_t v2 = vld1q_u8(p + i + 32u);
        uint8x16_t v3 = vld1q_u8(p + i + 48u);
        uint8x16_t acc = vorrq_u8(vorrq_u8(v0, v1), vorrq_u8(v2, v3));
        if (vmaxvq_u32(vreinterpretq_u32_u8(acc)) != 0u) {
            return 0;
        }
    }
    return 1;
#elif defined(__SSE2__)
    const __m128i zero = _mm_setzero_si128();
    for (size_t i = 0; i < SPARSE_PAGE_SIZE; i += 64u) {
        __m128i v0, v1, v2, v3;
        memcpy(&v0, p + i, 16u);
        memcpy(&v1, p + i + 16u, 16u);
        memcpy(&v2, p + i + 32u, 16u);
        memcpy(&v3, p + i + 48u, 16u);
        __m128i acc = _mm_or_si128(_mm_or_si128(v0, v1), _mm_or_si128(v2, v3));
        if (_mm_movemask_epi8(_mm_cmpeq_epi8(acc, zero)) != 0xFFFF) {
            return 0;
        }
    }
    return 1;
#else
    uint64_t acc = 0;
    for (size_t i = 0; i < SPARSE_PAGE_SIZE; i += 32u) {
        uint64_t w0, w1, w2, w3;
        memcpy(&w0, p + i, 8u);
        memcpy(&w1, p + i + 8u, 8u);
        memcpy(&w2, p + i + 16u, 8u);
        memcpy(&w3, p + i + 24u, 8u);
        acc |= w0 | w1 | w2 | w3;
        if (acc != 0) {
            return 0;
        }
    }
    return 1;
#endif
}

/*
 * Parse tar octal or GNU base-256 number field safely without signed-shift UB.
 * Returns 0 on success (with *out possibly negative for negative GNU base-256),
 * or -1 on malformed/overflowing field.
 */
static int parse_tar_number(const uint8_t *buf, size_t len, int64_t *out) {
    if (len == 0) {
        *out = 0;
        return 0;
    }
    if ((buf[0] & 0x80u) != 0) {
        /* GNU base-256 two's complement */
        if ((buf[0] & 0x40u) != 0) {
            *out = -1;
            return 0;
        }
        uint64_t v = (uint64_t)(buf[0] & 0x7Fu);
        for (size_t i = 1; i < len; i++) {
            if (v > (UINT64_MAX >> 8u)) {
                return -1;
            }
            v = (v << 8u) | (uint64_t)buf[i];
        }
        if (v > (uint64_t)INT64_MAX) {
            return -1;
        }
        *out = (int64_t)v;
        return 0;
    }

    size_t i = 0;
    while (i < len && (buf[i] == ' ' || buf[i] == '\0')) {
        i++;
    }
    uint64_t v = 0;
    int saw_digit = 0;
    for (; i < len; i++) {
        uint8_t c = buf[i];
        if (c == '\0' || c == ' ') {
            break;
        }
        if (c < '0' || c > '7') {
            return -1;
        }
        saw_digit = 1;
        uint64_t d = (uint64_t)(c - '0');
        if (v > ((uint64_t)INT64_MAX - d) / 8u) {
            return -1;
        }
        v = (v << 3u) | d;
    }
    *out = saw_digit ? (int64_t)v : 0;
    return 0;
}

static int verify_tar_checksum(const uint8_t *hdr) {
    int64_t expected = 0;
    if (parse_tar_number(hdr + 148, 8, &expected) != 0 || expected < 0) {
        return 0;
    }
    uint32_t unsigned_sum = 8u * (uint32_t)' ';
    int32_t signed_sum = 8 * (int32_t)' ';
    for (size_t i = 0u; i < 148u; i++) {
        unsigned_sum += (uint32_t)hdr[i];
        signed_sum += (int32_t)(int8_t)hdr[i];
    }
    for (size_t i = 156u; i < TAR_BLOCK_SIZE; i++) {
        unsigned_sum += (uint32_t)hdr[i];
        signed_sum += (int32_t)(int8_t)hdr[i];
    }
    return (expected == (int64_t)unsigned_sum || expected == (int64_t)signed_sum);
}

static size_t tar_cstr_len(const uint8_t *buf, size_t max_len) {
    size_t n = 0;
    while (n < max_len && buf[n] != 0) {
        n++;
    }
    return n;
}

/* Parse PAX extended header records: "<len> <key>=<value>\n". */
static int parse_pax_records(extract_ctx_t *ctx, const uint8_t *data, size_t size) {
    size_t i = 0;
    while (i < size) {
        size_t sp = i;
        while (sp < size && data[sp] != ' ') {
            sp++;
        }
        if (sp == i || sp >= size) {
            break;
        }
        uint64_t rec_len = 0;
        int bad_len = 0;
        for (size_t j = i; j < sp; j++) {
            uint8_t c = data[j];
            if (c < '0' || c > '9') {
                bad_len = 1;
                break;
            }
            if (rec_len > (UINT64_MAX - 9u) / 10u) {
                bad_len = 1;
                break;
            }
            rec_len = rec_len * 10u + (uint64_t)(c - '0');
        }
        if (bad_len || rec_len < (uint64_t)(sp - i) + 2u || rec_len > (uint64_t)(size - i)) {
            break;
        }
        size_t kv_start = sp + 1u;
        size_t kv_len = (size_t)rec_len - (sp - i) - 2u; /* exclude trailing '\n' */
        if (data[i + (size_t)rec_len - 1u] != '\n') {
            break;
        }
        const uint8_t *eq = (const uint8_t *)memchr(data + kv_start, '=', kv_len);
        if (eq != NULL && eq > data + kv_start) {
            size_t key_len = (size_t)(eq - (data + kv_start));
            const uint8_t *val = eq + 1u;
            size_t val_len = kv_len - key_len - 1u;

            if (key_len == 4u && memcmp(data + kv_start, "path", 4u) == 0) {
                char *copy = (char *)malloc(val_len + 1u);
                if (copy == NULL) {
                    set_error(ctx->err_buf, ctx->err_buf_len, "Out of memory storing PAX path");
                    return FEATHER_EXTRACT_ERR_OOM;
                }
                memcpy(copy, val, val_len);
                copy[val_len] = '\0';
                free(ctx->pax_path);
                ctx->pax_path = copy;
                ctx->pax_path_len = val_len;
            } else if (key_len == 8u && memcmp(data + kv_start, "linkpath", 8u) == 0) {
                char *copy = (char *)malloc(val_len + 1u);
                if (copy == NULL) {
                    set_error(ctx->err_buf, ctx->err_buf_len, "Out of memory storing PAX linkpath");
                    return FEATHER_EXTRACT_ERR_OOM;
                }
                memcpy(copy, val, val_len);
                copy[val_len] = '\0';
                free(ctx->pax_link);
                ctx->pax_link = copy;
                ctx->pax_link_len = val_len;
            } else if (key_len == 4u && memcmp(data + kv_start, "size", 4u) == 0) {
                if (val_len == 0) {
                    set_error(ctx->err_buf, ctx->err_buf_len, "Empty PAX size record");
                    return FEATHER_EXTRACT_ERR_TAR;
                }
                if (val[0] == '-') {
                    set_error(ctx->err_buf, ctx->err_buf_len, "Negative PAX tar entry size");
                    return FEATHER_EXTRACT_ERR_TAR;
                }
                uint64_t parsed = 0;
                for (size_t k = 0; k < val_len; k++) {
                    if (val[k] < '0' || val[k] > '9') {
                        set_error(ctx->err_buf, ctx->err_buf_len, "Malformed PAX size record");
                        return FEATHER_EXTRACT_ERR_TAR;
                    }
                    uint64_t d = (uint64_t)(val[k] - '0');
                    if (parsed > ((uint64_t)INT64_MAX - d) / 10u) {
                        set_error(ctx->err_buf, ctx->err_buf_len, "Overflowing PAX size record");
                        return FEATHER_EXTRACT_ERR_TAR;
                    }
                    parsed = parsed * 10u + d;
                }
                if (parsed > (uint64_t)(INT64_MAX - (int64_t)TAR_BLOCK_SIZE)) {
                    set_error(ctx->err_buf, ctx->err_buf_len, "Overflowing PAX size record");
                    return FEATHER_EXTRACT_ERR_TAR;
                }
                ctx->pax_has_size = 1;
                ctx->pax_size = (int64_t)parsed;
            }
        }
        i += (size_t)rec_len;
    }
    return FEATHER_EXTRACT_OK;
}

/* Safe recursive delete, cache eviction, and path canonicalizer */

static void evict_path_prefix(extract_ctx_t *ctx, const char *path, size_t len) {
    strset_evict_prefix(&ctx->verified_parents, path, len);
    strset_evict_prefix(&ctx->created_dirs, path, len);
    dirfd_cache_evict_prefix(&ctx->dirfd_cache, path, len);
}

/* Deletes file, symlink, or directory tree strictly without following symlinks. */
static int delete_path_safely(const char *path, int depth) {
    if (depth > MAX_DELETE_DEPTH) {
        errno = ELOOP;
        return -1;
    }
    struct stat st;
    if (lstat(path, &st) != 0) {
        return (errno == ENOENT) ? 0 : -1;
    }
    if (!S_ISDIR(st.st_mode)) {
        return (unlink(path) == 0 || errno == ENOENT) ? 0 : -1;
    }

    int dfd = open_retry(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC, 0);
    if (dfd < 0) {
        if (errno == ENOENT) {
            return 0;
        }
        if (errno == EACCES) {
            /* Restore owner rwx only if lstat still confirms it is a real directory. */
            if (lstat(path, &st) == 0 && S_ISDIR(st.st_mode)) {
                (void)chmod(path, 0700);
                dfd = open_retry(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC, 0);
            }
        }
        if (dfd < 0) {
            return (errno == ENOENT) ? 0 : -1;
        }
    }

    /*
     * Ensure owner rwx on the opened directory fd itself (e.g. 0555 read-only dirs
     * open with O_RDONLY without error, but unlinkat()/rmdir() inside them fail
     * with EACCES unless owner write bit is restored via fchmod).
     */
    struct stat dst;
    if (fstat(dfd, &dst) != 0 || (dst.st_mode & 0700) != 0700) {
        (void)fchmod_retry(dfd, 0700);
    }

    DIR *dir = fdopendir(dfd);
    if (dir == NULL) {
        int saved = errno;
        close(dfd);
        errno = saved;
        return -1;
    }

    int rc = 0;
    struct dirent *ent;
    size_t base_len = strlen(path);
    while ((ent = readdir(dir)) != NULL) {
        if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0) {
            continue;
        }
        struct stat cst;
        if (fstatat(dfd, ent->d_name, &cst, AT_SYMLINK_NOFOLLOW) != 0) {
            if (errno == ENOENT) {
                continue;
            }
            rc = -1;
            break;
        }
        if (S_ISDIR(cst.st_mode)) {
            size_t name_len = strlen(ent->d_name);
            size_t child_len = base_len + 1u + name_len;
            char *child = (char *)malloc(child_len + 1u);
            if (child == NULL) {
                errno = ENOMEM;
                rc = -1;
                break;
            }
            memcpy(child, path, base_len);
            child[base_len] = '/';
            memcpy(child + base_len + 1u, ent->d_name, name_len + 1u);
            rc = delete_path_safely(child, depth + 1);
            free(child);
            if (rc != 0) {
                break;
            }
        } else {
            if (unlinkat(dfd, ent->d_name, 0) != 0 && errno != ENOENT) {
                rc = -1;
                break;
            }
        }
    }

    closedir(dir);
    if (rc != 0) {
        return -1;
    }
    return (rmdir(path) == 0 || errno == ENOENT) ? 0 : -1;
}

static int delete_if_exists_always(extract_ctx_t *ctx, const char *path, size_t path_len) {
    size_t parent_len = 0u;
    const char *leaf = NULL;
    size_t leaf_len = 0u;
    dirfd_entry_t *parent_entry = NULL;
    if (split_parent_leaf(path, path_len, &parent_len, &leaf, &leaf_len)) {
        parent_entry = dirfd_cache_lookup(&ctx->dirfd_cache, path, parent_len);
    }

    struct stat st;
    int stat_rc = (parent_entry != NULL)
        ? fstatat(parent_entry->fd, leaf, &st, AT_SYMLINK_NOFOLLOW)
        : lstat(path, &st);
    if (stat_rc != 0) {
        if (errno == ENOENT) {
            return FEATHER_EXTRACT_OK;
        }
        set_error(ctx->err_buf, ctx->err_buf_len, "lstat('%s') failed: %s", path, strerror(errno));
        return FEATHER_EXTRACT_ERR_IO;
    }
    if (S_ISDIR(st.st_mode)) {
        int rc = writer_pool_flush(&ctx->pool, ctx->err_buf, ctx->err_buf_len);
        if (rc != FEATHER_EXTRACT_OK) {
            return rc;
        }
        /* Evict cached dirFDs under this directory before removing it. */
        dirfd_cache_evict_prefix(&ctx->dirfd_cache, path, path_len);
        if (delete_path_safely(path, 0) != 0) {
            set_error(ctx->err_buf, ctx->err_buf_len, "Failed to remove directory '%s': %s", path, strerror(errno));
            return FEATHER_EXTRACT_ERR_IO;
        }
        evict_path_prefix(ctx, path, path_len);
        strset_evict_prefix(&ctx->written_paths, path, path_len);
    } else {
        int unl_rc = (parent_entry != NULL) ? unlinkat(parent_entry->fd, leaf, 0) : unlink(path);
        if (unl_rc != 0 && errno != ENOENT) {
            set_error(ctx->err_buf, ctx->err_buf_len, "unlink('%s') failed: %s", path, strerror(errno));
            return FEATHER_EXTRACT_ERR_IO;
        }
    }
    return FEATHER_EXTRACT_OK;
}

static int is_within_root(const extract_ctx_t *ctx, const char *path, size_t len) {
    if (len < ctx->root_len) {
        return 0;
    }
    if (memcmp(path, ctx->root_canonical, ctx->root_len) != 0) {
        return 0;
    }
    if (len == ctx->root_len) {
        return 1;
    }
    if (ctx->root_len == 1u && ctx->root_canonical[0] == '/') {
        return 1;
    }
    return path[ctx->root_len] == '/';
}

/*
 * Resolves a tar archive entry path into a canonical path strictly inside
 * ctx->root_canonical.
 *
 * Security invariants:
 * - Rejects embedded NUL bytes, leading '/' (absolute paths), and '..' segments.
 * - Normalizes empty and '.' segments.
 * - Resolves any symlinks in parent components iteratively with a 40-hop limit,
 *   rejecting any relative or absolute symlink target escaping root_canonical.
 * - Caches ONLY symlink-free parent chains in verified_parents so prefix eviction
 *   on symlink creation remains airtight.
 *
 * Returns:
 *   1  -> resolved cleanly into out_path (with *out_len_ptr set)
 *   0  -> safely rejected/skipped (unsafe path or root entry '.')
 *  -1  -> fatal error (OOM)
 */
static int resolve_entry_path(
    extract_ctx_t *ctx,
    const char *raw,
    size_t raw_len,
    char *out_path,
    size_t out_cap,
    size_t *out_len_ptr
) {
    if (raw == NULL || raw_len == 0) {
        return 0;
    }
    if (memchr(raw, '\0', raw_len) != NULL) {
        return 0; /* Embedded NUL byte rejected */
    }
    if (raw[0] == '/') {
        return 0; /* Absolute path rejected */
    }

    slice_t segs[MAX_PATH_SEGMENTS];
    size_t seg_count = 0;

    size_t pos = 0;
    while (pos < raw_len) {
        size_t slash = pos;
        while (slash < raw_len && raw[slash] != '/') {
            slash++;
        }
        size_t part_len = slash - pos;
        if (part_len == 0 || (part_len == 1u && raw[pos] == '.')) {
            /* Skip empty and '.' segments */
        } else if (part_len == 2u && raw[pos] == '.' && raw[pos + 1u] == '.') {
            return 0; /* '..' traversal segment rejected */
        } else {
            if (seg_count >= MAX_PATH_SEGMENTS) {
                return 0; /* Excessively deep path rejected */
            }
            segs[seg_count].ptr = raw + pos;
            segs[seg_count].len = part_len;
            seg_count++;
        }
        pos = (slash < raw_len) ? (slash + 1u) : raw_len;
    }

    if (seg_count == 0) {
        return 0; /* Root entry '.' skipped */
    }

    slice_t leaf = segs[seg_count - 1u];

    if (seg_count == 1u) {
        size_t need = ctx->root_len + 1u + leaf.len;
        if (need >= out_cap) {
            return 0;
        }
        memcpy(out_path, ctx->root_canonical, ctx->root_len);
        out_path[ctx->root_len] = '/';
        memcpy(out_path + ctx->root_len + 1u, leaf.ptr, leaf.len);
        out_path[need] = '\0';
        *out_len_ptr = need;
        return 1;
    }

    /* Build expected canonical parent path */
    char expected_parent[FEATHER_PATH_MAX];
    size_t exp_len = ctx->root_len;
    if (exp_len >= sizeof(expected_parent)) {
        return 0;
    }
    memcpy(expected_parent, ctx->root_canonical, exp_len);
    for (size_t i = 0; i < seg_count - 1u; i++) {
        if (exp_len + 1u + segs[i].len >= sizeof(expected_parent)) {
            return 0;
        }
        expected_parent[exp_len++] = '/';
        memcpy(expected_parent + exp_len, segs[i].ptr, segs[i].len);
        exp_len += segs[i].len;
    }
    expected_parent[exp_len] = '\0';

    /* O(1) Fast path: verified symlink-free parent already cached */
    if (strset_contains(&ctx->verified_parents, expected_parent, exp_len)) {
        size_t need = exp_len + 1u + leaf.len;
        if (need >= out_cap) {
            return 0;
        }
        memcpy(out_path, expected_parent, exp_len);
        out_path[exp_len] = '/';
        memcpy(out_path + exp_len + 1u, leaf.ptr, leaf.len);
        out_path[need] = '\0';
        *out_len_ptr = need;
        return 1;
    }

    /* Slow path: iterative component-by-component symlink-aware resolution */
    slice_t stack[MAX_RESOLVE_STACK];
    size_t stack_top = 0;
    size_t arena_used = 0;

    for (size_t i = seg_count - 1u; i > 0; i--) {
        if (stack_top >= MAX_RESOLVE_STACK) {
            return 0;
        }
        stack[stack_top++] = segs[i - 1u];
    }

    char cur[FEATHER_PATH_MAX];
    size_t cur_len = ctx->root_len;
    memcpy(cur, ctx->root_canonical, cur_len);
    cur[cur_len] = '\0';

    int symlink_free = 1;
    int nonexistent = 0;
    int symlinks_followed = 0;

    while (stack_top > 0) {
        slice_t comp = stack[--stack_top];
        if (comp.len == 0 || (comp.len == 1u && comp.ptr[0] == '.')) {
            continue;
        }
        if (comp.len == 2u && comp.ptr[0] == '.' && comp.ptr[1] == '.') {
            if (cur_len <= ctx->root_len) {
                return 0; /* Symlink target attempted '..' escape above root_canonical */
            }
            while (cur_len > ctx->root_len && cur[cur_len - 1u] != '/') {
                cur_len--;
            }
            if (cur_len > ctx->root_len && cur[cur_len - 1u] == '/') {
                cur_len--;
            }
            cur[cur_len] = '\0';
            /* Going back up may re-enter existing filesystem nodes; re-enable lstat checks. */
            nonexistent = 0;
            continue;
        }

        size_t prev_len = cur_len;
        if (cur_len + 1u + comp.len >= sizeof(cur)) {
            return 0;
        }
        cur[cur_len++] = '/';
        memcpy(cur + cur_len, comp.ptr, comp.len);
        cur_len += comp.len;
        cur[cur_len] = '\0';

        if (!nonexistent) {
            struct stat st;
            if (lstat(cur, &st) == 0) {
                if (S_ISLNK(st.st_mode)) {
                    symlink_free = 0;
                    if (++symlinks_followed > MAX_SYMLINK_HOPS) {
                        return 0; /* Symlink loop rejected */
                    }
                    char link_buf[FEATHER_PATH_MAX];
                    ssize_t n = readlink(cur, link_buf, sizeof(link_buf) - 1u);
                    if (n <= 0 || (size_t)n >= sizeof(link_buf) - 1u) {
                        return 0;
                    }
                    link_buf[n] = '\0';
                    size_t link_len = (size_t)n;

                    const char *to_push = link_buf;
                    size_t to_push_len = link_len;

                    if (link_buf[0] == '/') {
                        /* Absolute symlink target must stay strictly within root_canonical */
                        if (link_len == ctx->root_len &&
                            memcmp(link_buf, ctx->root_canonical, ctx->root_len) == 0) {
                            cur_len = ctx->root_len;
                            memcpy(cur, ctx->root_canonical, cur_len);
                            cur[cur_len] = '\0';
                            to_push_len = 0;
                        } else if (link_len > ctx->root_len &&
                                   memcmp(link_buf, ctx->root_canonical, ctx->root_len) == 0 &&
                                   link_buf[ctx->root_len] == '/') {
                            cur_len = ctx->root_len;
                            memcpy(cur, ctx->root_canonical, cur_len);
                            cur[cur_len] = '\0';
                            to_push = link_buf + ctx->root_len + 1u;
                            to_push_len = link_len - ctx->root_len - 1u;
                        } else {
                            return 0; /* Absolute symlink escaping root_canonical rejected */
                        }
                    } else {
                        /* Relative symlink resolves against parent directory */
                        cur_len = prev_len;
                        cur[cur_len] = '\0';
                    }

                    if (to_push_len > 0) {
                        if (arena_used + to_push_len + 1u > RESOLVE_ARENA_SIZE) {
                            return 0; /* Symlink expansion bomb rejected */
                        }
                        char *stored = ctx->resolve_arena + arena_used;
                        memcpy(stored, to_push, to_push_len);
                        stored[to_push_len] = '\0';
                        arena_used += to_push_len + 1u;

                        /* Split target into components and push in reverse so first component is on top */
                        slice_t parts[MAX_PATH_SEGMENTS];
                        size_t part_count = 0;
                        size_t p = 0;
                        while (p < to_push_len) {
                            size_t sl = p;
                            while (sl < to_push_len && stored[sl] != '/') {
                                sl++;
                            }
                            if (sl > p) {
                                if (part_count >= MAX_PATH_SEGMENTS) {
                                    return 0;
                                }
                                parts[part_count].ptr = stored + p;
                                parts[part_count].len = sl - p;
                                part_count++;
                            }
                            p = (sl < to_push_len) ? (sl + 1u) : to_push_len;
                        }
                        if (stack_top + part_count > MAX_RESOLVE_STACK) {
                            return 0;
                        }
                        for (size_t k = part_count; k > 0; k--) {
                            stack[stack_top++] = parts[k - 1u];
                        }
                    }
                } else if (!S_ISDIR(st.st_mode)) {
                    symlink_free = 0;
                }
            } else if (errno == ENOENT) {
                nonexistent = 1;
            } else {
                symlink_free = 0;
                nonexistent = 1;
            }
        }
    }

    if (!is_within_root(ctx, cur, cur_len)) {
        return 0;
    }

    /* Cache ONLY symlink-free chains matching expected_parent (prefix-closed so
     * checking direct target membership suffices before symlink creation). */
    if (symlink_free && cur_len == exp_len && memcmp(cur, expected_parent, exp_len) == 0) {
        size_t p_end = exp_len;
        while (p_end > ctx->root_len) {
            int add_rc = strset_add(&ctx->verified_parents, expected_parent, p_end);
            if (add_rc < 0) {
                set_error(ctx->err_buf, ctx->err_buf_len, "Out of memory updating verified_parents");
                return -1;
            }
            if (add_rc == 0) {
                break;
            }
            while (p_end > ctx->root_len && expected_parent[p_end - 1u] != '/') {
                p_end--;
            }
            if (p_end > ctx->root_len && expected_parent[p_end - 1u] == '/') {
                p_end--;
            }
        }
    }

    size_t need = cur_len + 1u + leaf.len;
    if (need >= out_cap) {
        return 0;
    }
    memcpy(out_path, cur, cur_len);
    out_path[cur_len] = '/';
    memcpy(out_path + cur_len + 1u, leaf.ptr, leaf.len);
    out_path[need] = '\0';
    *out_len_ptr = need;
    return 1;
}

static int is_dir_newly_created(const extract_ctx_t *ctx, const char *dir_path, size_t dir_len) {
    uint8_t flags = 0u;
    if (!strset_get_flags(&ctx->created_dirs, dir_path, dir_len, &flags)) {
        return 0;
    }
    return (flags & DIR_FLAG_NEWLY_CREATED) != 0u;
}

static int ensure_dir(extract_ctx_t *ctx, const char *dir_path, size_t dir_len) {
    if (dir_len == ctx->root_len && memcmp(dir_path, ctx->root_canonical, ctx->root_len) == 0) {
        return FEATHER_EXTRACT_OK;
    }
    if (strset_contains(&ctx->created_dirs, dir_path, dir_len)) {
        return FEATHER_EXTRACT_OK;
    }
    if (dir_len >= FEATHER_PATH_MAX) {
        set_error(ctx->err_buf, ctx->err_buf_len, "Directory path exceeds limit");
        return FEATHER_EXTRACT_ERR_IO;
    }

    char buf[FEATHER_PATH_MAX];
    memcpy(buf, dir_path, dir_len + 1u);

    size_t pos = ctx->root_len;
    if (buf[pos] == '/') {
        pos++;
    }

    while (pos <= dir_len) {
        size_t comp_start = pos;
        while (pos < dir_len && buf[pos] != '/') {
            pos++;
        }
        char saved = buf[pos];
        buf[pos] = '\0';

        if (!strset_contains(&ctx->created_dirs, buf, pos)) {
            if (strset_contains(&ctx->written_paths, buf, pos)) {
                /* Flush in-flight small files if a prior entry touched this exact path (e.g. file 'foo' before 'foo/bar'). */
                int flush_rc = writer_pool_flush(&ctx->pool, ctx->err_buf, ctx->err_buf_len);
                if (flush_rc != FEATHER_EXTRACT_OK) {
                    return flush_rc;
                }
            }
            dirfd_entry_t *parent_entry = (comp_start > 1u)
                ? dirfd_cache_lookup(&ctx->dirfd_cache, buf, comp_start - 1u)
                : NULL;
            const char *leaf = buf + comp_start;
            int mk_rc = (parent_entry != NULL)
                ? mkdirat(parent_entry->fd, leaf, 0755)
                : mkdir(buf, 0755);
            if (mk_rc == 0) {
                if (strset_add_flags(&ctx->created_dirs, buf, pos, DIR_FLAG_NEWLY_CREATED) < 0 ||
                    strset_add(&ctx->written_paths, buf, pos) < 0) {
                    set_error(ctx->err_buf, ctx->err_buf_len, "Out of memory tracking created directory");
                    return FEATHER_EXTRACT_ERR_OOM;
                }
            } else if (errno == EEXIST) {
                struct stat st;
                int st_rc = (parent_entry != NULL)
                    ? fstatat(parent_entry->fd, leaf, &st, AT_SYMLINK_NOFOLLOW)
                    : lstat(buf, &st);
                if (st_rc != 0) {
                    set_error(ctx->err_buf, ctx->err_buf_len, "lstat('%s') failed: %s", buf, strerror(errno));
                    return FEATHER_EXTRACT_ERR_IO;
                }
                if (!S_ISDIR(st.st_mode)) {
                    set_error(ctx->err_buf, ctx->err_buf_len, "Non-directory path component exists at '%s'", buf);
                    return FEATHER_EXTRACT_ERR_IO;
                }
                if ((st.st_mode & 0700) != 0700) {
                    /* Existing read-only directory (e.g. from Layer 1): temporarily allow owner rwx and restore later. */
                    int dfd = (parent_entry != NULL)
                        ? openat_retry(parent_entry->fd, leaf, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC, 0)
                        : open_retry(buf, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC, 0);
                    if (dfd >= 0) {
                        (void)fchmod_retry(dfd, (mode_t)((st.st_mode & 0777) | 0700));
                        close(dfd);
                        if (deferred_dir_push(&ctx->deferred_dirs, buf, pos, (mode_t)(st.st_mode & 07777)) != 0) {
                            set_error(ctx->err_buf, ctx->err_buf_len, "Out of memory recording existing dir mode");
                            return FEATHER_EXTRACT_ERR_OOM;
                        }
                    }
                }
                if (strset_add_flags(&ctx->created_dirs, buf, pos, 0u) < 0 ||
                    strset_add(&ctx->written_paths, buf, pos) < 0) {
                    set_error(ctx->err_buf, ctx->err_buf_len, "Out of memory tracking existing directory");
                    return FEATHER_EXTRACT_ERR_OOM;
                }
            } else {
                set_error(ctx->err_buf, ctx->err_buf_len, "mkdir('%s') failed: %s", buf, strerror(errno));
                return FEATHER_EXTRACT_ERR_IO;
            }
        }

        buf[pos] = saved;
        if (saved == '\0') {
            break;
        }
        pos++;
    }
    return FEATHER_EXTRACT_OK;
}

static int ensure_parent_dir(extract_ctx_t *ctx, const char *target_path, size_t target_len) {
    const char *last_slash = NULL;
    for (size_t i = target_len; i > 0; i--) {
        if (target_path[i - 1u] == '/') {
            last_slash = target_path + (i - 1u);
            break;
        }
    }
    if (last_slash == NULL) {
        return FEATHER_EXTRACT_OK;
    }
    size_t parent_len = (size_t)(last_slash - target_path);
    if (parent_len <= ctx->root_len) {
        return FEATHER_EXTRACT_OK;
    }
    char parent[FEATHER_PATH_MAX];
    if (parent_len >= sizeof(parent)) {
        set_error(ctx->err_buf, ctx->err_buf_len, "Parent path exceeds limit");
        return FEATHER_EXTRACT_ERR_IO;
    }
    memcpy(parent, target_path, parent_len);
    parent[parent_len] = '\0';
    return ensure_dir(ctx, parent, parent_len);
}

/* Large file streaming with 4 KiB sparse zero-hole skipping */

static int large_file_write_aligned_pages(extract_ctx_t *ctx, const uint8_t *data, size_t len) {
    if (len == 0u) {
        return FEATHER_EXTRACT_OK;
    }
    size_t off = 0u;
    int cur_zero = is_zero_page_4k(data);
    while (off < len) {
        size_t run = SPARSE_PAGE_SIZE;
        int next_zero = 0;
        if (cur_zero) {
            while (off + run < len) {
                next_zero = is_zero_page_4k(data + off + run);
                if (!next_zero) {
                    break;
                }
                run += SPARSE_PAGE_SIZE;
            }
            if (lseek(ctx->large_fd, (off_t)run, SEEK_CUR) == (off_t)-1) {
                set_error(ctx->err_buf, ctx->err_buf_len, "lseek sparse hole failed: %s", strerror(errno));
                return FEATHER_EXTRACT_ERR_IO;
            }
            ctx->large_has_trailing_hole = 1;
        } else {
            while (off + run < len) {
                next_zero = is_zero_page_4k(data + off + run);
                if (next_zero) {
                    break;
                }
                run += SPARSE_PAGE_SIZE;
            }
            if (write_all_retry(ctx->large_fd, data + off, run) != 0) {
                set_error(ctx->err_buf, ctx->err_buf_len, "write large file failed: %s", strerror(errno));
                return FEATHER_EXTRACT_ERR_IO;
            }
            ctx->large_has_trailing_hole = 0;
        }
        off += run;
        cur_zero = next_zero;
    }
    return FEATHER_EXTRACT_OK;
}

static int large_file_feed(extract_ctx_t *ctx, const uint8_t *data, size_t len) {
    size_t pos = 0;
    if (ctx->large_page_len > 0) {
        size_t need = SPARSE_PAGE_SIZE - ctx->large_page_len;
        size_t take = (len < need) ? len : need;
        memcpy(ctx->large_page_buf + ctx->large_page_len, data, take);
        ctx->large_page_len += take;
        pos += take;

        if (ctx->large_page_len == SPARSE_PAGE_SIZE) {
            int rc = large_file_write_aligned_pages(ctx, ctx->large_page_buf, SPARSE_PAGE_SIZE);
            if (rc != FEATHER_EXTRACT_OK) {
                return rc;
            }
            ctx->large_page_len = 0;
        }
    }

    size_t rem = len - pos;
    if (rem >= SPARSE_PAGE_SIZE) {
        size_t aligned = rem & ~(size_t)(SPARSE_PAGE_SIZE - 1u);
        int rc = large_file_write_aligned_pages(ctx, data + pos, aligned);
        if (rc != FEATHER_EXTRACT_OK) {
            return rc;
        }
        pos += aligned;
        rem -= aligned;
    }

    if (rem > 0) {
        memcpy(ctx->large_page_buf, data + pos, rem);
        ctx->large_page_len = rem;
    }
    return FEATHER_EXTRACT_OK;
}

static int large_file_finish(extract_ctx_t *ctx) {
    if (ctx->large_page_len > 0) {
        if (write_all_retry(ctx->large_fd, ctx->large_page_buf, ctx->large_page_len) != 0) {
            set_error(ctx->err_buf, ctx->err_buf_len, "write large file tail failed: %s", strerror(errno));
            close(ctx->large_fd);
            ctx->large_fd = -1;
            return FEATHER_EXTRACT_ERR_IO;
        }
        ctx->large_page_len = 0;
        ctx->large_has_trailing_hole = 0;
    } else if (ctx->large_has_trailing_hole && ctx->large_total_size > 0) {
        if (ftruncate_retry(ctx->large_fd, (off_t)ctx->large_total_size) != 0) {
            set_error(ctx->err_buf, ctx->err_buf_len, "ftruncate sparse tail failed: %s", strerror(errno));
            close(ctx->large_fd);
            ctx->large_fd = -1;
            return FEATHER_EXTRACT_ERR_IO;
        }
    }

    if (fchmod_mode_safe(ctx->large_fd, ctx->large_mode) != 0) {
        int saved = errno;
        if (saved != EPERM && saved != ENOTSUP && saved != EROFS && saved != EINVAL) {
            close(ctx->large_fd);
            ctx->large_fd = -1;
            set_error(ctx->err_buf, ctx->err_buf_len, "fchmod large file failed: %s", strerror(saved));
            return FEATHER_EXTRACT_ERR_IO;
        }
    }

    if (close(ctx->large_fd) != 0 && errno != EINTR) {
        ctx->large_fd = -1;
        set_error(ctx->err_buf, ctx->err_buf_len, "close large file failed: %s", strerror(errno));
        return FEATHER_EXTRACT_ERR_IO;
    }
    ctx->large_fd = -1;
    ctx->stats.files_written++;
    ctx->stats.entries_extracted++;
    return FEATHER_EXTRACT_OK;
}

/* Tar header dispatch */

static int copy_hardlink_file(
    extract_ctx_t *ctx,
    const char *src_path,
    int dst_dirfd,
    const char *dst_leaf,
    const char *dst_path,
    mode_t mode
) {
    int src_fd = open_retry(src_path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC, 0);
    if (src_fd < 0) {
        set_error(ctx->err_buf, ctx->err_buf_len, "open hardlink source '%s' failed: %s", src_path, strerror(errno));
        return FEATHER_EXTRACT_ERR_IO;
    }
    int dst_fd = (dst_dirfd >= 0 && dst_leaf != NULL)
        ? openat_retry(dst_dirfd, dst_leaf, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, mode & 0777)
        : open_retry(dst_path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, mode & 0777);
    if (dst_fd < 0) {
        int saved = errno;
        close(src_fd);
        set_error(ctx->err_buf, ctx->err_buf_len, "open hardlink target '%s' failed: %s", dst_path, strerror(saved));
        return FEATHER_EXTRACT_ERR_IO;
    }

    uint8_t buf[65536];
    for (;;) {
        ssize_t n = read_retry(src_fd, buf, sizeof(buf));
        if (n < 0) {
            int saved = errno;
            close(src_fd);
            close(dst_fd);
            set_error(ctx->err_buf, ctx->err_buf_len, "read hardlink source failed: %s", strerror(saved));
            return FEATHER_EXTRACT_ERR_IO;
        }
        if (n == 0) {
            break;
        }
        if (write_all_retry(dst_fd, buf, (size_t)n) != 0) {
            int saved = errno;
            close(src_fd);
            close(dst_fd);
            set_error(ctx->err_buf, ctx->err_buf_len, "write hardlink target failed: %s", strerror(saved));
            return FEATHER_EXTRACT_ERR_IO;
        }
    }

    close(src_fd);
    if (fchmod_mode_safe(dst_fd, mode) != 0) {
        int saved = errno;
        if (saved != EPERM && saved != ENOTSUP && saved != EROFS && saved != EINVAL) {
            close(dst_fd);
            set_error(ctx->err_buf, ctx->err_buf_len, "fchmod hardlink target failed: %s", strerror(saved));
            return FEATHER_EXTRACT_ERR_IO;
        }
    }
    if (close(dst_fd) != 0 && errno != EINTR) {
        set_error(ctx->err_buf, ctx->err_buf_len, "close hardlink target failed: %s", strerror(errno));
        return FEATHER_EXTRACT_ERR_IO;
    }
    return FEATHER_EXTRACT_OK;
}

static int handle_tar_header(extract_ctx_t *ctx, const uint8_t *hdr) {
    int rc = writer_pool_check_error(&ctx->pool, ctx->err_buf, ctx->err_buf_len);
    if (rc != FEATHER_EXTRACT_OK) {
        return rc;
    }

    if (is_zero_block_512(hdr)) {
        if (++ctx->zero_blocks >= 2) {
            ctx->state = TAR_STATE_EOF;
        }
        return FEATHER_EXTRACT_OK;
    }
    ctx->zero_blocks = 0;

    char type = (char)hdr[156];

    int64_t hdr_size = 0;
    if (parse_tar_number(hdr + 124, 12, &hdr_size) != 0) {
        set_error(ctx->err_buf, ctx->err_buf_len, "Invalid tar entry size field");
        return FEATHER_EXTRACT_ERR_TAR;
    }
    if (hdr_size < 0) {
        set_error(ctx->err_buf, ctx->err_buf_len, "Negative tar entry size");
        return FEATHER_EXTRACT_ERR_TAR;
    }
    if (!verify_tar_checksum(hdr)) {
        set_error(ctx->err_buf, ctx->err_buf_len, "Invalid tar header checksum");
        return FEATHER_EXTRACT_ERR_TAR;
    }
    if (hdr_size > INT64_MAX - (int64_t)TAR_BLOCK_SIZE) {
        set_error(ctx->err_buf, ctx->err_buf_len, "Overflowing tar entry size");
        return FEATHER_EXTRACT_ERR_TAR;
    }

    /* Handle GNU / PAX extended headers strictly using their own hdr_size (never a pending PAX size) */
    if (type == 'L' || type == 'K' || type == 'x') {
        if (hdr_size < 1 || (uint64_t)hdr_size > MAX_EXT_HEADER_BYTES) {
            set_error(ctx->err_buf, ctx->err_buf_len, "Invalid tar extended header length: %lld", (long long)hdr_size);
            return FEATHER_EXTRACT_ERR_TAR;
        }
        free(ctx->ext_buf);
        ctx->ext_buf = (uint8_t *)malloc((size_t)hdr_size + 1u);
        if (ctx->ext_buf == NULL) {
            set_error(ctx->err_buf, ctx->err_buf_len, "Out of memory allocating extended header buffer");
            return FEATHER_EXTRACT_ERR_OOM;
        }
        ctx->ext_type = type;
        ctx->ext_size = (size_t)hdr_size;
        ctx->ext_pos = 0;
        ctx->ext_pad = tar_pad_bytes((uint64_t)hdr_size);
        ctx->state = TAR_STATE_EXT_DATA;
        return FEATHER_EXTRACT_OK;
    }
    if (type == 'g') {
        /* Global PAX header: safely skip payload + padding */
        uint64_t total_skip = (uint64_t)hdr_size + tar_pad_bytes((uint64_t)hdr_size);
        if (total_skip > 0) {
            ctx->skip_remaining = total_skip;
            ctx->state = TAR_STATE_SKIP;
        }
        return FEATHER_EXTRACT_OK;
    }

    int64_t size = ctx->pax_has_size ? ctx->pax_size : hdr_size;
    if (size < 0) {
        set_error(ctx->err_buf, ctx->err_buf_len, "Negative PAX tar entry size");
        return FEATHER_EXTRACT_ERR_TAR;
    }
    if (size > INT64_MAX - (int64_t)TAR_BLOCK_SIZE) {
        set_error(ctx->err_buf, ctx->err_buf_len, "Overflowing PAX tar entry size");
        return FEATHER_EXTRACT_ERR_TAR;
    }

    int64_t mode_val = 0;
    if (parse_tar_number(hdr + 100, 8, &mode_val) != 0 || mode_val < 0) {
        mode_val = 0;
    }
    int raw_mode = (int)(mode_val & 0xFFF);

    /* Determine effective entry name (PAX > GNU longname > USTAR prefix+name) */
    char hdr_name_buf[260];
    const char *name_ptr = NULL;
    size_t name_len = 0;
    if (ctx->pax_path != NULL) {
        name_ptr = ctx->pax_path;
        name_len = ctx->pax_path_len;
    } else if (ctx->long_name != NULL) {
        name_ptr = ctx->long_name;
        name_len = ctx->long_name_len;
    } else {
        size_t base_nlen = tar_cstr_len(hdr, 100);
        size_t pref_len = (memcmp(hdr + 257, "ustar", 5) == 0) ? tar_cstr_len(hdr + 345, 155) : 0;
        if (pref_len > 0) {
            memcpy(hdr_name_buf, hdr + 345, pref_len);
            hdr_name_buf[pref_len] = '/';
            memcpy(hdr_name_buf + pref_len + 1u, hdr, base_nlen);
            name_len = pref_len + 1u + base_nlen;
            hdr_name_buf[name_len] = '\0';
            name_ptr = hdr_name_buf;
        } else {
            memcpy(hdr_name_buf, hdr, base_nlen);
            hdr_name_buf[base_nlen] = '\0';
            name_ptr = hdr_name_buf;
            name_len = base_nlen;
        }
    }

    /* Determine effective link target (PAX > GNU longlink > header linkname) */
    char hdr_link_buf[104];
    const char *link_ptr = NULL;
    size_t link_len = 0;
    if (ctx->pax_link != NULL) {
        link_ptr = ctx->pax_link;
        link_len = ctx->pax_link_len;
    } else if (ctx->long_link != NULL) {
        link_ptr = ctx->long_link;
        link_len = ctx->long_link_len;
    } else {
        link_len = tar_cstr_len(hdr + 157, 100);
        memcpy(hdr_link_buf, hdr + 157, link_len);
        hdr_link_buf[link_len] = '\0';
        link_ptr = hdr_link_buf;
    }

    char target[FEATHER_PATH_MAX];
    size_t target_len = 0;
    int resolved = resolve_entry_path(ctx, name_ptr, name_len, target, sizeof(target), &target_len);
    if (resolved < 0) {
        clear_pending_ext(ctx);
        return FEATHER_EXTRACT_ERR_OOM;
    }
    if (resolved == 0) {
        clear_pending_ext(ctx);
        ctx->stats.entries_skipped++;
        uint64_t total_skip = (uint64_t)size + tar_pad_bytes((uint64_t)size);
        if (total_skip > 0) {
            ctx->skip_remaining = total_skip;
            ctx->state = TAR_STATE_SKIP;
        }
        return FEATHER_EXTRACT_OK;
    }

    /* Copy link target to local buffer before clearing extended headers */
    char *link_copy = NULL;
    if (type == '1' || type == '2') {
        if (link_len > 0 && memchr(link_ptr, '\0', link_len) == NULL) {
            link_copy = (char *)malloc(link_len + 1u);
            if (link_copy == NULL) {
                clear_pending_ext(ctx);
                set_error(ctx->err_buf, ctx->err_buf_len, "Out of memory copying link target");
                return FEATHER_EXTRACT_ERR_OOM;
            }
            memcpy(link_copy, link_ptr, link_len);
            link_copy[link_len] = '\0';
        }
    }
    clear_pending_ext(ctx);

    if (type == '5') {
        /* Directory */
        mode_t eff_mode = (raw_mode == 0) ? (mode_t)0755 : (mode_t)raw_mode;
        size_t parent_len = 0u;
        const char *leaf = NULL;
        size_t leaf_len = 0u;
        int has_parent = split_parent_leaf(target, target_len, &parent_len, &leaf, &leaf_len);
        int parent_newly_created = (has_parent && is_dir_newly_created(ctx, target, parent_len));
        if ((!ctx->fresh_root && !parent_newly_created) ||
            strset_contains(&ctx->written_paths, target, target_len)) {
            rc = writer_pool_flush(&ctx->pool, ctx->err_buf, ctx->err_buf_len);
            if (rc != FEATHER_EXTRACT_OK) {
                return rc;
            }
            dirfd_entry_t *parent_entry = has_parent
                ? dirfd_cache_lookup(&ctx->dirfd_cache, target, parent_len)
                : NULL;
            struct stat st;
            int st_rc = (parent_entry != NULL)
                ? fstatat(parent_entry->fd, leaf, &st, AT_SYMLINK_NOFOLLOW)
                : lstat(target, &st);
            if (st_rc == 0 && !S_ISDIR(st.st_mode)) {
                int unl_rc = (parent_entry != NULL)
                    ? unlinkat(parent_entry->fd, leaf, 0)
                    : unlink(target);
                if (unl_rc != 0 && errno != ENOENT) {
                    set_error(ctx->err_buf, ctx->err_buf_len, "unlink('%s') failed: %s", target, strerror(errno));
                    return FEATHER_EXTRACT_ERR_IO;
                }
                evict_path_prefix(ctx, target, target_len);
            }
        }
        rc = ensure_dir(ctx, target, target_len);
        if (rc != FEATHER_EXTRACT_OK) {
            return rc;
        }
        if (deferred_dir_push(&ctx->deferred_dirs, target, target_len, eff_mode) != 0) {
            set_error(ctx->err_buf, ctx->err_buf_len, "Out of memory recording deferred dir mode");
            return FEATHER_EXTRACT_ERR_OOM;
        }
        ctx->stats.dirs_created++;
        ctx->stats.entries_extracted++;
        uint64_t total_skip = (uint64_t)size + tar_pad_bytes((uint64_t)size);
        if (total_skip > 0) {
            ctx->skip_remaining = total_skip;
            ctx->state = TAR_STATE_SKIP;
        }
        return FEATHER_EXTRACT_OK;
    }

    if (type == '2') {
        /* Symlink */
        if (link_copy != NULL) {
            rc = ensure_parent_dir(ctx, target, target_len);
            if (rc != FEATHER_EXTRACT_OK) {
                free(link_copy);
                return rc;
            }
            size_t parent_len = 0u;
            const char *leaf = NULL;
            size_t leaf_len = 0u;
            int has_parent = split_parent_leaf(target, target_len, &parent_len, &leaf, &leaf_len);
            dirfd_entry_t *parent_entry = has_parent
                ? dirfd_cache_get_or_open(&ctx->dirfd_cache, target, parent_len)
                : NULL;

            /*
             * Avoid stalling the async writer pool and walking hash tables when
             * creating a fresh symlink that does not collide with any cached
             * parent/directory/written entry or pre-existing path on disk.
             */
            int cache_hit =
                strset_contains(&ctx->verified_parents, target, target_len) ||
                strset_contains(&ctx->created_dirs, target, target_len) ||
                strset_contains(&ctx->written_paths, target, target_len) ||
                (dirfd_cache_lookup(&ctx->dirfd_cache, target, target_len) != NULL);
            int exists_on_disk = 0;
            if (!cache_hit) {
                struct stat st;
                int st_rc = (parent_entry != NULL)
                    ? fstatat(parent_entry->fd, leaf, &st, AT_SYMLINK_NOFOLLOW)
                    : lstat(target, &st);
                if (st_rc == 0) {
                    exists_on_disk = 1;
                } else if (errno != ENOENT) {
                    set_error(ctx->err_buf, ctx->err_buf_len, "lstat('%s') failed: %s", target, strerror(errno));
                    free(link_copy);
                    return FEATHER_EXTRACT_ERR_IO;
                }
            }

            if (cache_hit || exists_on_disk) {
                rc = writer_pool_flush(&ctx->pool, ctx->err_buf, ctx->err_buf_len);
                if (rc != FEATHER_EXTRACT_OK) {
                    free(link_copy);
                    return rc;
                }
                rc = delete_if_exists_always(ctx, target, target_len);
                if (rc != FEATHER_EXTRACT_OK) {
                    free(link_copy);
                    return rc;
                }
                evict_path_prefix(ctx, target, target_len);
                parent_entry = has_parent
                    ? dirfd_cache_get_or_open(&ctx->dirfd_cache, target, parent_len)
                    : NULL;
            }

            int sym_rc = (parent_entry != NULL)
                ? symlinkat(link_copy, parent_entry->fd, leaf)
                : symlink(link_copy, target);
            if (sym_rc != 0) {
                set_error(ctx->err_buf, ctx->err_buf_len, "symlink('%s' -> '%s') failed: %s", target, link_copy, strerror(errno));
                free(link_copy);
                return FEATHER_EXTRACT_ERR_IO;
            }
            if (strset_add(&ctx->written_paths, target, target_len) < 0) {
                free(link_copy);
                set_error(ctx->err_buf, ctx->err_buf_len, "Out of memory recording symlink path");
                return FEATHER_EXTRACT_ERR_OOM;
            }
            ctx->stats.symlinks_created++;
            ctx->stats.entries_extracted++;
        } else {
            ctx->stats.entries_skipped++;
        }
        free(link_copy);
        uint64_t total_skip = (uint64_t)size + tar_pad_bytes((uint64_t)size);
        if (total_skip > 0) {
            ctx->skip_remaining = total_skip;
            ctx->state = TAR_STATE_SKIP;
        }
        return FEATHER_EXTRACT_OK;
    }

    if (type == '1') {
        /* Hardlink (validated and materialized as a safe regular file copy) */
        rc = writer_pool_flush(&ctx->pool, ctx->err_buf, ctx->err_buf_len);
        if (rc != FEATHER_EXTRACT_OK) {
            free(link_copy);
            return rc;
        }
        int copied = 0;
        if (link_copy != NULL) {
            char src_path[FEATHER_PATH_MAX];
            size_t src_len = 0;
            int src_res = resolve_entry_path(ctx, link_copy, link_len, src_path, sizeof(src_path), &src_len);
            if (src_res < 0) {
                free(link_copy);
                return FEATHER_EXTRACT_ERR_OOM;
            }
            if (src_res > 0) {
                struct stat sst;
                if (lstat(src_path, &sst) == 0 && !S_ISLNK(sst.st_mode) && S_ISREG(sst.st_mode)) {
                    char *real_src = realpath(src_path, NULL);
                    if (real_src != NULL) {
                        size_t real_len = strlen(real_src);
                        int strictly_inside = (real_len > ctx->root_len &&
                                               memcmp(real_src, ctx->root_canonical, ctx->root_len) == 0 &&
                                               real_src[ctx->root_len] == '/');
                        if (strictly_inside) {
                            rc = ensure_parent_dir(ctx, target, target_len);
                            if (rc != FEATHER_EXTRACT_OK) {
                                free(real_src);
                                free(link_copy);
                                return rc;
                            }
                            if (strcmp(real_src, target) == 0) {
                                copied = 1;
                            } else {
                                rc = delete_if_exists_always(ctx, target, target_len);
                                if (rc != FEATHER_EXTRACT_OK) {
                                    free(real_src);
                                    free(link_copy);
                                    return rc;
                                }
                                mode_t src_mode = (mode_t)(sst.st_mode & 07777);
                                mode_t eff_mode = (raw_mode != 0)
                                    ? (mode_t)raw_mode
                                    : ((src_mode != 0) ? src_mode : (mode_t)0644);
                                size_t hl_parent_len = 0u;
                                const char *hl_leaf = NULL;
                                size_t hl_leaf_len = 0u;
                                dirfd_entry_t *hl_parent = split_parent_leaf(target, target_len, &hl_parent_len, &hl_leaf, &hl_leaf_len)
                                    ? dirfd_cache_get_or_open(&ctx->dirfd_cache, target, hl_parent_len)
                                    : NULL;
                                rc = copy_hardlink_file(
                                    ctx,
                                    real_src,
                                    (hl_parent != NULL) ? hl_parent->fd : -1,
                                    hl_leaf,
                                    target,
                                    eff_mode
                                );
                                if (rc != FEATHER_EXTRACT_OK) {
                                    free(real_src);
                                    free(link_copy);
                                    return rc;
                                }
                                if (strset_add(&ctx->written_paths, target, target_len) < 0) {
                                    free(real_src);
                                    free(link_copy);
                                    set_error(ctx->err_buf, ctx->err_buf_len, "Out of memory recording hardlink path");
                                    return FEATHER_EXTRACT_ERR_OOM;
                                }
                                copied = 1;
                            }
                        }
                        free(real_src);
                    }
                }
            }
        }
        free(link_copy);
        if (copied) {
            ctx->stats.hardlinks_copied++;
            ctx->stats.entries_extracted++;
        } else {
            ctx->stats.entries_skipped++;
        }
        uint64_t total_skip = (uint64_t)size + tar_pad_bytes((uint64_t)size);
        if (total_skip > 0) {
            ctx->skip_remaining = total_skip;
            ctx->state = TAR_STATE_SKIP;
        }
        return FEATHER_EXTRACT_OK;
    }

    if (type == '0' || type == '\0' || type == '7') {
        /* Regular file */
        mode_t eff_mode = (raw_mode == 0) ? (mode_t)0644 : (mode_t)raw_mode;
        rc = ensure_parent_dir(ctx, target, target_len);
        if (rc != FEATHER_EXTRACT_OK) {
            return rc;
        }

        size_t parent_len = 0u;
        const char *leaf = NULL;
        size_t leaf_len = 0u;
        int has_parent = split_parent_leaf(target, target_len, &parent_len, &leaf, &leaf_len);
        int parent_newly_created = (has_parent && is_dir_newly_created(ctx, target, parent_len));

        int added = strset_add(&ctx->written_paths, target, target_len);
        if (added < 0) {
            set_error(ctx->err_buf, ctx->err_buf_len, "Out of memory recording written file path");
            return FEATHER_EXTRACT_ERR_OOM;
        }
        if ((!ctx->fresh_root && !parent_newly_created) || added == 0) {
            /*
             * Flush writer pool only when this path was already touched in the
             * current extraction (added == 0); pre-existing files/symlinks on a
             * non-fresh root (e.g. Schema-2 Layer 2 overlay) can be unlinked
             * safely without serializing parallel small-file workers, while
             * pre-existing directories flush inside delete_if_exists_always().
             * When parent_newly_created == 1 and added == 1, the parent directory
             * was created empty in this run and this path has not been seen yet,
             * so skipping lstat/unlink preserves 100% security parity.
             */
            if (added == 0) {
                rc = writer_pool_flush(&ctx->pool, ctx->err_buf, ctx->err_buf_len);
                if (rc != FEATHER_EXTRACT_OK) {
                    return rc;
                }
            }
            rc = delete_if_exists_always(ctx, target, target_len);
            if (rc != FEATHER_EXTRACT_OK) {
                return rc;
            }
            if (strset_add(&ctx->written_paths, target, target_len) < 0) {
                set_error(ctx->err_buf, ctx->err_buf_len, "Out of memory re-recording file path");
                return FEATHER_EXTRACT_ERR_OOM;
            }
        }

        dirfd_entry_t *parent_entry = has_parent
            ? dirfd_cache_get_or_open(&ctx->dirfd_cache, target, parent_len)
            : NULL;

        if (size == 0) {
            /*
             * Inline 0-byte regular file creation directly on the reader thread:
             * parent dir exists and any prior collision at `target` was already
             * flushed/removed above, avoiding async job allocation + mutex traffic.
             */
            rc = writer_pool_check_error(&ctx->pool, ctx->err_buf, ctx->err_buf_len);
            if (rc != FEATHER_EXTRACT_OK) {
                return rc;
            }
            int fd = (parent_entry != NULL)
                ? openat_retry(parent_entry->fd, leaf, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, eff_mode & 0777)
                : open_retry(target, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, eff_mode & 0777);
            if (fd < 0 && (errno == EMFILE || errno == ENFILE)) {
                rc = writer_pool_flush(&ctx->pool, ctx->err_buf, ctx->err_buf_len);
                if (rc != FEATHER_EXTRACT_OK) {
                    return rc;
                }
                if (ctx->dirfd_cache.count > 0u) {
                    dirfd_cache_evict_half(&ctx->dirfd_cache);
                }
                fd = open_retry(target, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, eff_mode & 0777);
            }
            if (fd < 0) {
                set_error(ctx->err_buf, ctx->err_buf_len, "open('%s') failed: %s", target, strerror(errno));
                return FEATHER_EXTRACT_ERR_IO;
            }
            if (fchmod_mode_safe(fd, eff_mode) != 0) {
                int saved = errno;
                if (saved != EPERM && saved != ENOTSUP && saved != EROFS && saved != EINVAL) {
                    close(fd);
                    set_error(ctx->err_buf, ctx->err_buf_len, "fchmod('%s') failed: %s", target, strerror(saved));
                    return FEATHER_EXTRACT_ERR_IO;
                }
            }
            if (close(fd) != 0 && errno != EINTR) {
                set_error(ctx->err_buf, ctx->err_buf_len, "close('%s') failed: %s", target, strerror(errno));
                return FEATHER_EXTRACT_ERR_IO;
            }
            ctx->stats.files_written++;
            ctx->stats.entries_extracted++;
            return FEATHER_EXTRACT_OK;
        }

        if ((uint64_t)size <= SMALL_FILE_THRESHOLD) {
            uint8_t *buf = NULL;
            size_t cap = 0;
            size_t cost = 0;
            rc = writer_pool_acquire_buf(&ctx->pool, (size_t)size, &buf, &cap, &cost, ctx->err_buf, ctx->err_buf_len);
            if (rc != FEATHER_EXTRACT_OK) {
                return rc;
            }
            const char *job_name = (parent_entry != NULL) ? leaf : target;
            size_t job_name_len = (parent_entry != NULL) ? leaf_len : target_len;
            char *owned_path = (char *)malloc(job_name_len + 1u);
            if (owned_path == NULL) {
                writer_pool_cancel_reservation(&ctx->pool, buf, cap, cost);
                set_error(ctx->err_buf, ctx->err_buf_len, "Out of memory duplicating file path");
                return FEATHER_EXTRACT_ERR_OOM;
            }
            memcpy(owned_path, job_name, job_name_len + 1u);
            if (parent_entry != NULL) {
                dirfd_entry_retain(parent_entry);
            }

            ctx->cur_small_dirfd = parent_entry;
            ctx->cur_small_path = owned_path;
            ctx->cur_small_buf = buf;
            ctx->cur_small_size = (size_t)size;
            ctx->cur_small_pos = 0;
            ctx->cur_small_cap = cap;
            ctx->cur_small_cost = cost;
            ctx->cur_small_mode = eff_mode;
            ctx->cur_small_pad = tar_pad_bytes((uint64_t)size);
            ctx->state = TAR_STATE_SMALL_FILE;
            return FEATHER_EXTRACT_OK;
        }

        /* Large file (> 256 KiB): stream directly with sparse zero-page skip */
        int fd = (parent_entry != NULL)
            ? openat_retry(parent_entry->fd, leaf, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, eff_mode & 0777)
            : open_retry(target, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, eff_mode & 0777);
        if (fd < 0 && (errno == EMFILE || errno == ENFILE)) {
            rc = writer_pool_flush(&ctx->pool, ctx->err_buf, ctx->err_buf_len);
            if (rc != FEATHER_EXTRACT_OK) {
                return rc;
            }
            if (ctx->dirfd_cache.count > 0u) {
                dirfd_cache_evict_half(&ctx->dirfd_cache);
            }
            fd = open_retry(target, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, eff_mode & 0777);
        }
        if (fd < 0) {
            set_error(ctx->err_buf, ctx->err_buf_len, "open('%s') failed: %s", target, strerror(errno));
            return FEATHER_EXTRACT_ERR_IO;
        }
        ctx->large_fd = fd;
        ctx->large_total_size = (uint64_t)size;
        ctx->large_remaining = (uint64_t)size;
        ctx->large_pad = tar_pad_bytes((uint64_t)size);
        ctx->large_mode = eff_mode;
        ctx->large_page_len = 0;
        ctx->large_has_trailing_hole = 0;
        ctx->state = TAR_STATE_LARGE_FILE;
        return FEATHER_EXTRACT_OK;
    }

    /* Device nodes ('3', '4'), FIFOs ('6'), and unknown entry types: safely skip */
    ctx->stats.entries_skipped++;
    uint64_t total_skip = (uint64_t)size + tar_pad_bytes((uint64_t)size);
    if (total_skip > 0) {
        ctx->skip_remaining = total_skip;
        ctx->state = TAR_STATE_SKIP;
    }
    return FEATHER_EXTRACT_OK;
}

static int finalize_ext_data(extract_ctx_t *ctx) {
    size_t len = ctx->ext_size;
    if (ctx->ext_type == 'L' || ctx->ext_type == 'K') {
        /* Trim trailing NUL terminators while preserving any embedded NUL bytes for rejection */
        while (len > 0 && ctx->ext_buf[len - 1u] == 0) {
            len--;
        }
        char *copy = (char *)malloc(len + 1u);
        if (copy == NULL) {
            set_error(ctx->err_buf, ctx->err_buf_len, "Out of memory storing GNU extended name");
            return FEATHER_EXTRACT_ERR_OOM;
        }
        memcpy(copy, ctx->ext_buf, len);
        copy[len] = '\0';
        if (ctx->ext_type == 'L') {
            free(ctx->long_name);
            ctx->long_name = copy;
            ctx->long_name_len = len;
        } else {
            free(ctx->long_link);
            ctx->long_link = copy;
            ctx->long_link_len = len;
        }
    } else if (ctx->ext_type == 'x') {
        int rc = parse_pax_records(ctx, ctx->ext_buf, len);
        if (rc != FEATHER_EXTRACT_OK) {
            return rc;
        }
    }

    free(ctx->ext_buf);
    ctx->ext_buf = NULL;
    ctx->ext_size = 0;
    ctx->ext_pos = 0;

    if (ctx->ext_pad > 0) {
        ctx->skip_remaining = ctx->ext_pad;
        ctx->ext_pad = 0;
        ctx->state = TAR_STATE_SKIP;
    } else {
        ctx->state = TAR_STATE_HEADER;
    }
    return FEATHER_EXTRACT_OK;
}

static int tar_feed_chunk(extract_ctx_t *ctx, const uint8_t *data, size_t len) {
    size_t pos = 0;
    while (pos < len) {
        size_t avail = len - pos;
        const uint8_t *cur = data + pos;

        switch (ctx->state) {
            case TAR_STATE_EOF:
                return FEATHER_EXTRACT_OK;

            case TAR_STATE_HEADER: {
                if (ctx->header_pos == 0 && avail >= TAR_BLOCK_SIZE) {
                    /* Zero-copy fast path for aligned 512-byte header */
                    pos += TAR_BLOCK_SIZE;
                    int rc = handle_tar_header(ctx, cur);
                    if (rc != FEATHER_EXTRACT_OK) {
                        return rc;
                    }
                } else {
                    size_t need = TAR_BLOCK_SIZE - ctx->header_pos;
                    size_t take = (avail < need) ? avail : need;
                    memcpy(ctx->header_buf + ctx->header_pos, cur, take);
                    ctx->header_pos += take;
                    pos += take;
                    if (ctx->header_pos == TAR_BLOCK_SIZE) {
                        ctx->header_pos = 0;
                        int rc = handle_tar_header(ctx, ctx->header_buf);
                        if (rc != FEATHER_EXTRACT_OK) {
                            return rc;
                        }
                    }
                }
                break;
            }

            case TAR_STATE_EXT_DATA: {
                size_t need = ctx->ext_size - ctx->ext_pos;
                size_t take = (avail < need) ? avail : need;
                memcpy(ctx->ext_buf + ctx->ext_pos, cur, take);
                ctx->ext_pos += take;
                pos += take;
                if (ctx->ext_pos == ctx->ext_size) {
                    int rc = finalize_ext_data(ctx);
                    if (rc != FEATHER_EXTRACT_OK) {
                        return rc;
                    }
                }
                break;
            }

            case TAR_STATE_SMALL_FILE: {
                size_t need = ctx->cur_small_size - ctx->cur_small_pos;
                size_t take = (avail < need) ? avail : need;
                memcpy(ctx->cur_small_buf + ctx->cur_small_pos, cur, take);
                ctx->cur_small_pos += take;
                pos += take;
                if (ctx->cur_small_pos == ctx->cur_small_size) {
                    dirfd_entry_t *owned_dirfd = ctx->cur_small_dirfd;
                    char *owned_path = ctx->cur_small_path;
                    uint8_t *buf = ctx->cur_small_buf;
                    size_t fsize = ctx->cur_small_size;
                    size_t cap = ctx->cur_small_cap;
                    size_t cost = ctx->cur_small_cost;
                    mode_t mode = ctx->cur_small_mode;
                    uint64_t pad = ctx->cur_small_pad;

                    ctx->cur_small_dirfd = NULL;
                    ctx->cur_small_path = NULL;
                    ctx->cur_small_buf = NULL;
                    ctx->cur_small_size = 0;
                    ctx->cur_small_pos = 0;
                    ctx->cur_small_cap = 0;
                    ctx->cur_small_cost = 0;
                    ctx->cur_small_pad = 0;

                    int rc = writer_pool_submit(
                        &ctx->pool, owned_dirfd, owned_path, buf, fsize, cap, cost, mode,
                        ctx->err_buf, ctx->err_buf_len
                    );
                    if (rc != FEATHER_EXTRACT_OK) {
                        return rc;
                    }
                    ctx->stats.files_written++;
                    ctx->stats.entries_extracted++;

                    if (pad > 0) {
                        ctx->skip_remaining = pad;
                        ctx->state = TAR_STATE_SKIP;
                    } else {
                        ctx->state = TAR_STATE_HEADER;
                    }
                }
                break;
            }

            case TAR_STATE_LARGE_FILE: {
                size_t take = (ctx->large_remaining < (uint64_t)avail)
                    ? (size_t)ctx->large_remaining
                    : avail;
                int rc = large_file_feed(ctx, cur, take);
                if (rc != FEATHER_EXTRACT_OK) {
                    return rc;
                }
                ctx->large_remaining -= (uint64_t)take;
                pos += take;
                if (ctx->large_remaining == 0) {
                    rc = large_file_finish(ctx);
                    if (rc != FEATHER_EXTRACT_OK) {
                        return rc;
                    }
                    if (ctx->large_pad > 0) {
                        ctx->skip_remaining = ctx->large_pad;
                        ctx->large_pad = 0;
                        ctx->state = TAR_STATE_SKIP;
                    } else {
                        ctx->state = TAR_STATE_HEADER;
                    }
                }
                break;
            }

            case TAR_STATE_SKIP: {
                size_t take = (ctx->skip_remaining < (uint64_t)avail)
                    ? (size_t)ctx->skip_remaining
                    : avail;
                ctx->skip_remaining -= (uint64_t)take;
                pos += take;
                if (ctx->skip_remaining == 0) {
                    ctx->state = TAR_STATE_HEADER;
                }
                break;
            }
        }
    }
    return FEATHER_EXTRACT_OK;
}

/* Deferred directory mode application (post-extraction) */

static void apply_deferred_dir_modes(extract_ctx_t *ctx) {
    strset_t applied;
    int track_applied = (strset_init(&applied, ctx->deferred_dirs.count + 16u) == 0);

    for (size_t i = ctx->deferred_dirs.count; i > 0; i--) {
        const deferred_dir_t *item = &ctx->deferred_dirs.items[i - 1u];
        if (track_applied && strset_contains(&applied, item->path, item->len)) {
            continue;
        }
        /* Fast-path: reuse still-open verified O_DIRECTORY|O_NOFOLLOW fd from dirfd_cache. */
        dirfd_entry_t *cached = dirfd_cache_lookup(&ctx->dirfd_cache, item->path, item->len);
        if (cached != NULL && cached->fd >= 0) {
            (void)fchmod_mode_safe(cached->fd, item->mode);
        } else {
            /* O_DIRECTORY | O_NOFOLLOW atomically rejects symlinks (ELOOP) and non-dirs (ENOTDIR). */
            int dfd = open_retry(item->path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC, 0);
            if (dfd >= 0) {
                (void)fchmod_mode_safe(dfd, item->mode);
                close(dfd);
            }
        }
        if (track_applied) {
            (void)strset_add(&applied, item->path, item->len);
        }
    }

    if (track_applied) {
        strset_free(&applied);
    }
}

static int check_dir_is_empty(const char *path) {
    DIR *d = opendir(path);
    if (d == NULL) {
        return 0;
    }
    int is_empty = 1;
    struct dirent *ent;
    while ((ent = readdir(d)) != NULL) {
        if (strcmp(ent->d_name, ".") != 0 && strcmp(ent->d_name, "..") != 0) {
            is_empty = 0;
            break;
        }
    }
    closedir(d);
    return is_empty;
}

/* Public entrypoint: feather_extract_zstd_tar */

int feather_extract_zstd_tar(
    const char *archive_path,
    const char *dest_dir,
    const feather_extract_options_t *options,
    feather_extract_stats_t *stats_out,
    char *err_buf,
    size_t err_buf_len
) {
    if (err_buf != NULL && err_buf_len > 0) {
        err_buf[0] = '\0';
    }
    if (stats_out != NULL) {
        memset(stats_out, 0, sizeof(*stats_out));
    }
    if (archive_path == NULL || archive_path[0] == '\0' || dest_dir == NULL || dest_dir[0] == '\0') {
        set_error(err_buf, err_buf_len, "archive_path and dest_dir must be non-empty");
        return FEATHER_EXTRACT_ERR_INVALID_ARG;
    }

    int has_expected_sha256 = 0;
    uint8_t expected_digest[32];
    char expected_hex_norm[65];
    expected_hex_norm[0] = '\0';
    if (options != NULL && options->expected_sha256_hex != NULL) {
        if (sha256_parse_hex(options->expected_sha256_hex, expected_digest) != 0) {
            set_error(err_buf, err_buf_len, "Invalid expected_sha256_hex: must be 64 hex characters");
            return FEATHER_EXTRACT_ERR_INVALID_ARG;
        }
        feather_sha256_to_hex(expected_digest, expected_hex_norm);
        has_expected_sha256 = 1;
    }

    uint64_t start_ms = monotonic_ms();

    int worker_threads = (options != NULL) ? options->worker_threads : DEFAULT_WORKER_THREADS;
    uint64_t progress_interval = (options != NULL && options->progress_interval_bytes > 0)
        ? options->progress_interval_bytes
        : DEFAULT_PROGRESS_INTERVAL;
    feather_extract_progress_cb progress_cb = (options != NULL) ? options->progress_cb : NULL;
    void *progress_user_data = (options != NULL) ? options->progress_user_data : NULL;

    extract_ctx_t ctx;
    memset(&ctx, 0, sizeof(ctx));
    ctx.large_fd = -1;
    ctx.err_buf = err_buf;
    ctx.err_buf_len = err_buf_len;
    dirfd_cache_init(&ctx.dirfd_cache);
    writer_pool_init_struct(&ctx.pool, worker_threads);

    feather_sha256_ctx_t sha_ctx;
    feather_sha256_init(&sha_ctx);
    int sha_finalized = 0;

    int archive_fd = -1;
    ZSTD_DStream *dstream = NULL;
    uint8_t *in_buf = NULL;
    uint8_t *out_buf = NULL;
    int status = FEATHER_EXTRACT_OK;

    /* Ensure destination directory exists and resolve its canonical root path */
    struct stat dest_st;
    if (stat(dest_dir, &dest_st) != 0) {
        if (errno == ENOENT) {
            if (mkdir(dest_dir, 0755) != 0 && errno != EEXIST) {
                set_error(err_buf, err_buf_len, "mkdir('%s') failed: %s", dest_dir, strerror(errno));
                status = FEATHER_EXTRACT_ERR_IO;
                goto cleanup;
            }
            if (stat(dest_dir, &dest_st) != 0) {
                set_error(err_buf, err_buf_len, "stat('%s') failed: %s", dest_dir, strerror(errno));
                status = FEATHER_EXTRACT_ERR_IO;
                goto cleanup;
            }
        } else {
            set_error(err_buf, err_buf_len, "stat('%s') failed: %s", dest_dir, strerror(errno));
            status = FEATHER_EXTRACT_ERR_IO;
            goto cleanup;
        }
    }
    if (!S_ISDIR(dest_st.st_mode)) {
        set_error(err_buf, err_buf_len, "Destination '%s' is not a directory", dest_dir);
        status = FEATHER_EXTRACT_ERR_INVALID_ARG;
        goto cleanup;
    }

    ctx.root_canonical = realpath(dest_dir, NULL);
    if (ctx.root_canonical == NULL) {
        set_error(err_buf, err_buf_len, "realpath('%s') failed: %s", dest_dir, strerror(errno));
        status = FEATHER_EXTRACT_ERR_IO;
        goto cleanup;
    }
    ctx.root_len = strlen(ctx.root_canonical);
    while (ctx.root_len > 1u && ctx.root_canonical[ctx.root_len - 1u] == '/') {
        ctx.root_canonical[--ctx.root_len] = '\0';
    }
    ctx.fresh_root = check_dir_is_empty(ctx.root_canonical);

    ctx.resolve_arena = (char *)malloc(RESOLVE_ARENA_SIZE);
    if (ctx.resolve_arena == NULL ||
        strset_init(&ctx.verified_parents, 1024u) != 0 ||
        strset_init(&ctx.created_dirs, 1024u) != 0 ||
        strset_init(&ctx.written_paths, 4096u) != 0) {
        set_error(err_buf, err_buf_len, "Out of memory initializing extraction tables");
        status = FEATHER_EXTRACT_ERR_OOM;
        goto cleanup;
    }

    archive_fd = open_retry(archive_path, O_RDONLY | O_CLOEXEC, 0);
    if (archive_fd < 0) {
        set_error(err_buf, err_buf_len, "open('%s') failed: %s", archive_path, strerror(errno));
        status = FEATHER_EXTRACT_ERR_IO;
        goto cleanup;
    }
#ifdef POSIX_FADV_SEQUENTIAL
    (void)posix_fadvise(archive_fd, 0, 0, POSIX_FADV_SEQUENTIAL);
#endif

    struct stat arc_st;
    if (fstat(archive_fd, &arc_st) == 0 && arc_st.st_size > 0) {
        ctx.stats.total_bytes = (uint64_t)arc_st.st_size;
    }

    size_t in_cap = ZSTD_DStreamInSize();
    if (in_cap < IO_CHUNK_SIZE) {
        in_cap = IO_CHUNK_SIZE;
    }
    size_t out_cap = ZSTD_DStreamOutSize();
    if (out_cap < IO_CHUNK_SIZE) {
        out_cap = IO_CHUNK_SIZE;
    }

    in_buf = (uint8_t *)malloc(in_cap);
    out_buf = (uint8_t *)malloc(out_cap);
    dstream = ZSTD_createDStream();
    if (in_buf == NULL || out_buf == NULL || dstream == NULL) {
        set_error(err_buf, err_buf_len, "Out of memory allocating Zstd streaming decoder");
        status = FEATHER_EXTRACT_ERR_OOM;
        goto cleanup;
    }

    size_t zret = ZSTD_initDStream(dstream);
    if (ZSTD_isError(zret)) {
        set_error(err_buf, err_buf_len, "ZSTD_initDStream failed: %s", ZSTD_getErrorName(zret));
        status = FEATHER_EXTRACT_ERR_ZSTD;
        goto cleanup;
    }

    uint64_t last_progress_bytes = 0;
    uint64_t last_progress_uncomp = 0;
    const uint64_t uncomp_poll_interval = 4u * 1024u * 1024u;
    size_t last_zstd_ret = 0;
    int saw_input = 0;

    for (;;) {
        ssize_t nread = read_retry(archive_fd, in_buf, in_cap);
        if (nread < 0) {
            set_error(err_buf, err_buf_len, "read('%s') failed: %s", archive_path, strerror(errno));
            status = FEATHER_EXTRACT_ERR_IO;
            goto cleanup;
        }
        if (nread == 0) {
            break;
        }

        saw_input = 1;
        feather_sha256_update(&sha_ctx, in_buf, (size_t)nread);
        ctx.stats.bytes_read += (uint64_t)nread;

        if (progress_cb != NULL &&
            (ctx.stats.bytes_read - last_progress_bytes >= progress_interval)) {
            last_progress_bytes = ctx.stats.bytes_read;
            last_progress_uncomp = ctx.stats.uncompressed_bytes;
            if (progress_cb(ctx.stats.bytes_read, ctx.stats.total_bytes, ctx.stats.entries_extracted, progress_user_data) != 0) {
                set_error(err_buf, err_buf_len, "Native zstd tar extraction cancelled");
                status = FEATHER_EXTRACT_CANCELLED;
                goto cleanup;
            }
        }

        ZSTD_inBuffer input = { in_buf, (size_t)nread, 0 };
        while (input.pos < input.size) {
            for (;;) {
                ZSTD_outBuffer output = { out_buf, out_cap, 0 };
                last_zstd_ret = ZSTD_decompressStream(dstream, &output, &input);
                if (ZSTD_isError(last_zstd_ret)) {
                    set_error(
                        err_buf,
                        err_buf_len,
                        "Zstd decompression failed (%u): %s",
                        (unsigned)(0u - (unsigned)last_zstd_ret),
                        ZSTD_getErrorName(last_zstd_ret)
                    );
                    status = FEATHER_EXTRACT_ERR_ZSTD;
                    goto cleanup;
                }

                if (output.pos > 0) {
                    ctx.stats.uncompressed_bytes += (uint64_t)output.pos;
                    status = tar_feed_chunk(&ctx, out_buf, output.pos);
                    if (status != FEATHER_EXTRACT_OK) {
                        goto cleanup;
                    }
                }

                if (progress_cb != NULL &&
                    (ctx.stats.uncompressed_bytes - last_progress_uncomp >= uncomp_poll_interval)) {
                    last_progress_bytes = ctx.stats.bytes_read;
                    last_progress_uncomp = ctx.stats.uncompressed_bytes;
                    if (progress_cb(ctx.stats.bytes_read, ctx.stats.total_bytes, ctx.stats.entries_extracted, progress_user_data) != 0) {
                        set_error(err_buf, err_buf_len, "Native zstd tar extraction cancelled");
                        status = FEATHER_EXTRACT_CANCELLED;
                        goto cleanup;
                    }
                }

                /* If output filled completely while decoder still has buffered bytes, flush again. */
                if (output.pos == output.size && last_zstd_ret > 0) {
                    continue;
                }
                break;
            }
        }
    }

    /* Finalize full-file SHA-256 across all bytes read from archive_path */
    uint8_t computed_digest[32];
    feather_sha256_final(&sha_ctx, computed_digest);
    sha_finalized = 1;
    feather_sha256_to_hex(computed_digest, ctx.stats.computed_sha256);

    if (!saw_input) {
        set_error(err_buf, err_buf_len, "Empty zstd archive");
        status = FEATHER_EXTRACT_ERR_ZSTD;
        goto cleanup;
    }
    if (last_zstd_ret != 0) {
        set_error(err_buf, err_buf_len, "Truncated zstd frame");
        status = FEATHER_EXTRACT_ERR_ZSTD;
        goto cleanup;
    }
    if (ctx.state != TAR_STATE_EOF &&
        !(ctx.state == TAR_STATE_HEADER && ctx.header_pos == 0)) {
        set_error(err_buf, err_buf_len, "Truncated tar archive stream");
        status = FEATHER_EXTRACT_ERR_TAR;
        goto cleanup;
    }

    /* Early checksum fail-fast BEFORE flushing queued small-file writes to flash */
    if (has_expected_sha256 && !sha256_digest_equal_ct(computed_digest, expected_digest)) {
        writer_pool_abort(&ctx.pool);
        set_error(
            err_buf,
            err_buf_len,
            "Archive SHA-256 mismatch: expected %s, got %s",
            expected_hex_norm,
            ctx.stats.computed_sha256
        );
        status = FEATHER_EXTRACT_ERR_CHECKSUM;
        goto cleanup;
    }

    status = writer_pool_flush(&ctx.pool, err_buf, err_buf_len);
    if (status != FEATHER_EXTRACT_OK) {
        goto cleanup;
    }

    /* Final cancellation check before committing deferred directory permissions */
    if (progress_cb != NULL) {
        if (progress_cb(ctx.stats.bytes_read, ctx.stats.total_bytes, ctx.stats.entries_extracted, progress_user_data) != 0) {
            set_error(err_buf, err_buf_len, "Native zstd tar extraction cancelled");
            status = FEATHER_EXTRACT_CANCELLED;
            goto cleanup;
        }
    }

    apply_deferred_dir_modes(&ctx);

cleanup:
    if (!sha_finalized) {
        uint8_t partial_digest[32];
        feather_sha256_final(&sha_ctx, partial_digest);
        feather_sha256_to_hex(partial_digest, ctx.stats.computed_sha256);
        sha_finalized = 1;
    }
    if (ctx.large_fd >= 0) {
        close(ctx.large_fd);
        ctx.large_fd = -1;
    }
    if (ctx.cur_small_dirfd != NULL || ctx.cur_small_buf != NULL || ctx.cur_small_path != NULL) {
        dirfd_entry_release(ctx.cur_small_dirfd);
        ctx.cur_small_dirfd = NULL;
        writer_pool_cancel_reservation(&ctx.pool, ctx.cur_small_buf, ctx.cur_small_cap, ctx.cur_small_cost);
        free(ctx.cur_small_path);
        ctx.cur_small_path = NULL;
        ctx.cur_small_buf = NULL;
    }

    writer_pool_destroy(&ctx.pool, status != FEATHER_EXTRACT_OK);
    dirfd_cache_destroy(&ctx.dirfd_cache);

    free(ctx.ext_buf);
    clear_pending_ext(&ctx);
    deferred_dir_free(&ctx.deferred_dirs);
    strset_free(&ctx.verified_parents);
    strset_free(&ctx.created_dirs);
    strset_free(&ctx.written_paths);
    free(ctx.resolve_arena);
    free(ctx.root_canonical);

    if (dstream != NULL) {
        ZSTD_freeDStream(dstream);
    }
    free(out_buf);
    free(in_buf);
    if (archive_fd >= 0) {
#ifdef POSIX_FADV_DONTNEED
        (void)posix_fadvise(archive_fd, 0, 0, POSIX_FADV_DONTNEED);
#endif
        close(archive_fd);
    }

    {
        uint64_t end_ms = monotonic_ms();
        ctx.stats.elapsed_ms = (end_ms >= start_ms) ? (end_ms - start_ms) : 0ULL;
    }

    if (stats_out != NULL) {
        *stats_out = ctx.stats;
    }
    return status;
}
