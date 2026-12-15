#ifndef FEATHER_FAST_H
#define FEATHER_FAST_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define FEATHER_FAST_ABI_VERSION 1u

/** Returns the C-ABI version implemented by libfeather_fast. */
uint32_t feather_fast_abi_version(void);

/**
 * Strips ANSI/VT100 escape sequences (CSI, OSC, DCS/APC/PM/SOS, 2-byte ESC)
 * from `src[0..src_len]` into `dst[0..dst_cap]`.
 *
 * Returns the exact stripped byte length (if `dst == NULL` or `dst_cap` is smaller
 * than the returned length, at most `dst_cap` bytes are written and callers can
 * retry with a buffer of the returned size).
 */
size_t feather_fast_strip_ansi(
    const uint8_t *src,
    size_t src_len,
    uint8_t *dst,
    size_t dst_cap
);

/**
 * Searches ANSI/VT100 terminal log text `haystack[0..hay_len]` line-by-line
 * (stripping escape sequences on the fly with zero per-line allocations) for
 * `needle[0..needle_len]`.
 *
 * Writes 0-based matching line indices into `out_lines[0..out_cap]` and returns
 * the total count of matching lines.
 */
size_t feather_fast_search_ansi_stripped(
    const uint8_t *haystack,
    size_t hay_len,
    const uint8_t *needle,
    size_t needle_len,
    uint8_t case_insensitive,
    uint32_t *out_lines,
    size_t out_cap
);

/**
 * Compacts a streaming UTF-8 terminal/engine log buffer `src[0..src_len]` to
 * retain the newest tail within both `max_bytes` and `max_lines`, snapping
 * strictly to valid UTF-8 codepoint boundaries (and newline boundaries when
 * trimming by line count or whole lines fit).
 *
 * Writes at most `dst_cap` bytes to `dst` and returns the compacted byte length.
 */
size_t feather_fast_utf8_ring_compact(
    const uint8_t *src,
    size_t src_len,
    size_t max_bytes,
    size_t max_lines,
    uint8_t *dst,
    size_t dst_cap
);

/**
 * Computes the lowercase 64-byte hex SHA-256 digest of `data[0..len]` into
 * `out_hex64` (must point to at least 64 writable bytes; not NUL-terminated).
 *
 * Returns 0 on success, -1 on invalid arguments.
 */
int32_t feather_fast_sha256_hex(
    const uint8_t *data,
    size_t len,
    uint8_t *out_hex64
);

/**
 * Verifies a SHA256SUMS-formatted manifest (`<64-hex>  <relative-path>\n`)
 * against files rooted under `base_dir` using parallel Rayon worker threads.
 * Rejects path traversal (`..`) and absolute paths.
 *
 * Parameters:
 * - `threads == 0`: uses available CPU cores.
 *
 * Returns:
 * - `0`: all manifest entries verified cleanly (at least one entry checked).
 * - `> 0`: number of mismatched / missing / unsafe entries.
 * - `-1`: invalid pointer or UTF-8 argument.
 * - `-2`: manifest contained no valid entries or malformed line.
 */
int32_t feather_fast_verify_manifest(
    const uint8_t *manifest_utf8,
    size_t manifest_len,
    const uint8_t *base_dir_utf8,
    size_t base_dir_len,
    uint32_t threads
);

#ifdef __cplusplus
}
#endif

#endif /* FEATHER_FAST_H */
