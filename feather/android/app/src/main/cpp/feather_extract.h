#ifndef FEATHER_EXTRACT_H
#define FEATHER_EXTRACT_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    FEATHER_EXTRACT_OK = 0,
    FEATHER_EXTRACT_CANCELLED = 1,
    FEATHER_EXTRACT_ERR_INVALID_ARG = -1,
    FEATHER_EXTRACT_ERR_IO = -2,
    FEATHER_EXTRACT_ERR_ZSTD = -3,
    FEATHER_EXTRACT_ERR_TAR = -4,
    FEATHER_EXTRACT_ERR_OOM = -5,
    FEATHER_EXTRACT_ERR_SECURITY = -6,
    FEATHER_EXTRACT_ERR_THREAD = -7,
    FEATHER_EXTRACT_ERR_CHECKSUM = -8
} feather_extract_status_t;

/*
 * Periodic progress and cancellation callback invoked on the calling thread
 * (never from background writer threads).
 * Return 0 to continue extraction, or any non-zero value to abort cleanly.
 */
typedef int (*feather_extract_progress_cb)(
    uint64_t bytes_read,
    uint64_t total_bytes,
    uint64_t entries_extracted,
    void *user_data
);

typedef struct {
    int worker_threads;                   /* <= 0 uses default (6); clamped to [1, 16] */
    uint64_t progress_interval_bytes;     /* 0 uses default (1 MiB) */
    feather_extract_progress_cb progress_cb;
    void *progress_user_data;
    const char *expected_sha256_hex;      /* optional 64-char hex (case-insensitive); NULL disables verification */
} feather_extract_options_t;

typedef struct {
    uint64_t bytes_read;
    uint64_t total_bytes;
    uint64_t uncompressed_bytes;
    uint64_t entries_extracted;
    uint64_t files_written;
    uint64_t dirs_created;
    uint64_t symlinks_created;
    uint64_t hardlinks_copied;
    uint64_t entries_skipped;
    uint64_t elapsed_ms;
    char computed_sha256[65];             /* NUL-terminated lowercase 64-char hex of all bytes read from archive_path */
} feather_extract_stats_t;

/*
 * Zero-dependency FIPS 180-4 SHA-256 streaming context (hidden visibility in
 * libfeather_extract.so; exposed in this header for C unit test verification).
 */
typedef struct {
    uint32_t state[8];
    uint64_t total_bytes;
    uint8_t block[64];
    size_t block_len;
} feather_sha256_ctx_t;

void feather_sha256_init(feather_sha256_ctx_t *ctx);
void feather_sha256_update(feather_sha256_ctx_t *ctx, const void *data, size_t len);
void feather_sha256_final(feather_sha256_ctx_t *ctx, uint8_t digest_out[32]);
void feather_sha256_to_hex(const uint8_t digest[32], char hex_out[65]);

/*
 * Streams a Zstandard-compressed tar archive (.tar.zst) from archive_path into
 * dest_dir with full Tar-Slip/symlink security parity and multi-threaded small-file
 * POSIX writes.
 *
 * Returns FEATHER_EXTRACT_OK (0) on success, FEATHER_EXTRACT_CANCELLED (1) when
 * aborted by progress_cb, or a negative feather_extract_status_t error code.
 * On non-OK return, writes a NUL-terminated description to err_buf if provided.
 */
int feather_extract_zstd_tar(
    const char *archive_path,
    const char *dest_dir,
    const feather_extract_options_t *options,
    feather_extract_stats_t *stats_out,
    char *err_buf,
    size_t err_buf_len
);

#ifdef __cplusplus
}
#endif

#endif /* FEATHER_EXTRACT_H */
