#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#ifndef _FILE_OFFSET_BITS
#define _FILE_OFFSET_BITS 64
#endif

#include "feather_extract.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

/* Minimal test assertions and temp directory helpers */

static int g_tests_run = 0;
static int g_tests_passed = 0;

#define ASSERT_TRUE(cond) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: assertion failed: %s\n", __FILE__, __LINE__, #cond); \
        exit(1); \
    } \
} while (0)

#define ASSERT_EQ_INT(expected, actual) do { \
    long long _e = (long long)(expected); \
    long long _a = (long long)(actual); \
    if (_e != _a) { \
        fprintf(stderr, "FAIL [%s:%d]: expected %lld, got %lld (%s vs %s)\n", \
                __FILE__, __LINE__, _e, _a, #expected, #actual); \
        exit(1); \
    } \
} while (0)

static int rm_rf_test(const char *path) {
    struct stat st;
    if (lstat(path, &st) != 0) {
        return 0;
    }
    if (!S_ISDIR(st.st_mode)) {
        return unlink(path);
    }
    (void)chmod(path, 0700);
    DIR *d = opendir(path);
    if (!d) {
        return -1;
    }
    struct dirent *ent;
    while ((ent = readdir(d)) != NULL) {
        if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0) {
            continue;
        }
        char child[4096];
        snprintf(child, sizeof(child), "%s/%s", path, ent->d_name);
        rm_rf_test(child);
    }
    closedir(d);
    return rmdir(path);
}

static void make_temp_dir(char *buf, size_t cap) {
    snprintf(buf, cap, "/tmp/feather_extract_test_XXXXXX");
    ASSERT_TRUE(mkdtemp(buf) != NULL);
}

static int file_exists_lstat(const char *path) {
    struct stat st;
    return lstat(path, &st) == 0;
}

static char *read_file_all(const char *path, size_t *len_out) {
    int fd = open(path, O_RDONLY);
    if (fd < 0) return NULL;
    struct stat st;
    if (fstat(fd, &st) != 0) {
        close(fd);
        return NULL;
    }
    size_t sz = (size_t)st.st_size;
    char *buf = (char *)malloc(sz + 1u);
    ASSERT_TRUE(buf != NULL);
    size_t off = 0;
    while (off < sz) {
        ssize_t n = read(fd, buf + off, sz - off);
        ASSERT_TRUE(n > 0);
        off += (size_t)n;
    }
    buf[sz] = '\0';
    close(fd);
    if (len_out) *len_out = sz;
    return buf;
}

static void write_file_all(const char *path, const void *data, size_t len, mode_t mode) {
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, mode);
    ASSERT_TRUE(fd >= 0);
    size_t off = 0;
    while (off < len) {
        ssize_t n = write(fd, (const uint8_t *)data + off, len - off);
        ASSERT_TRUE(n > 0);
        off += (size_t)n;
    }
    ASSERT_TRUE(fchmod(fd, mode) == 0);
    ASSERT_TRUE(close(fd) == 0);
}

/* Dynamic byte buffer, tar builder, and RFC 8878 Zstd raw frame writer */

typedef struct {
    uint8_t *data;
    size_t len;
    size_t cap;
} bytebuf_t;

static void bb_init(bytebuf_t *b) {
    b->data = NULL;
    b->len = 0;
    b->cap = 0;
}

static void bb_free(bytebuf_t *b) {
    free(b->data);
    b->data = NULL;
    b->len = 0;
    b->cap = 0;
}

static void bb_append(bytebuf_t *b, const void *src, size_t n) {
    if (n == 0) return;
    if (b->len + n > b->cap) {
        size_t next = (b->cap == 0) ? 4096u : b->cap * 2u;
        while (next < b->len + n) next *= 2u;
        b->data = (uint8_t *)realloc(b->data, next);
        ASSERT_TRUE(b->data != NULL);
        b->cap = next;
    }
    memcpy(b->data + b->len, src, n);
    b->len += n;
}

static void bb_append_zeros(bytebuf_t *b, size_t n) {
    if (n == 0) return;
    if (b->len + n > b->cap) {
        size_t next = (b->cap == 0) ? 4096u : b->cap * 2u;
        while (next < b->len + n) next *= 2u;
        b->data = (uint8_t *)realloc(b->data, next);
        ASSERT_TRUE(b->data != NULL);
        b->cap = next;
    }
    memset(b->data + b->len, 0, n);
    b->len += n;
}

static void tar_finalize_checksum(uint8_t hdr[512]) {
    memset(hdr + 148, ' ', 8);
    unsigned sum = 0;
    for (int i = 0; i < 512; i++) sum += hdr[i];
    snprintf((char *)(hdr + 148), 8, "%06o", sum);
    hdr[154] = '\0';
    hdr[155] = ' ';
}

static void tar_build_header(
    uint8_t hdr[512],
    const char *name,
    char type,
    uint64_t size,
    unsigned mode,
    const char *linkname,
    const char *ustar_prefix
) {
    memset(hdr, 0, 512);
    if (name != NULL) {
        size_t n = strlen(name);
        if (n > 100) n = 100;
        memcpy(hdr, name, n);
    }
    snprintf((char *)(hdr + 100), 8, "%07o", mode & 07777u);
    memcpy(hdr + 108, "0000000", 7);
    memcpy(hdr + 116, "0000000", 7);
    snprintf((char *)(hdr + 124), 12, "%011llo", (unsigned long long)size);
    memcpy(hdr + 136, "00000000000", 11);
    hdr[156] = (uint8_t)type;
    if (linkname != NULL) {
        size_t n = strlen(linkname);
        if (n > 100) n = 100;
        memcpy(hdr + 157, linkname, n);
    }
    memcpy(hdr + 257, "ustar", 6);
    memcpy(hdr + 263, "00", 2);
    if (ustar_prefix != NULL) {
        size_t n = strlen(ustar_prefix);
        if (n > 155) n = 155;
        memcpy(hdr + 345, ustar_prefix, n);
    }
    tar_finalize_checksum(hdr);
}

static void tar_add_raw_entry(
    bytebuf_t *tar,
    const char *name,
    char type,
    const void *data,
    size_t size,
    unsigned mode,
    const char *linkname,
    const char *prefix
) {
    uint8_t hdr[512];
    tar_build_header(hdr, name, type, (uint64_t)size, mode, linkname, prefix);
    bb_append(tar, hdr, 512);
    if (size > 0) {
        bb_append(tar, data, size);
        size_t rem = size % 512u;
        if (rem != 0) bb_append_zeros(tar, 512u - rem);
    }
}

static void tar_add_file(bytebuf_t *tar, const char *name, const void *data, size_t size, unsigned mode) {
    tar_add_raw_entry(tar, name, '0', data, size, mode, NULL, NULL);
}

static void tar_add_file_str(bytebuf_t *tar, const char *name, const char *text, unsigned mode) {
    tar_add_file(tar, name, text, strlen(text), mode);
}

static void tar_add_dir(bytebuf_t *tar, const char *name, unsigned mode) {
    tar_add_raw_entry(tar, name, '5', NULL, 0, mode, NULL, NULL);
}

static void tar_add_symlink(bytebuf_t *tar, const char *name, const char *target) {
    tar_add_raw_entry(tar, name, '2', NULL, 0, 0777, target, NULL);
}

static void tar_add_hardlink(bytebuf_t *tar, const char *name, const char *target, unsigned mode) {
    tar_add_raw_entry(tar, name, '1', NULL, 0, mode, target, NULL);
}

static void tar_add_pax_kv(bytebuf_t *pax_buf, const char *key, const void *val, size_t val_len) {
    size_t klen = strlen(key);
    /* record: "<len> <key>=<val>\n" */
    size_t body = 1u + klen + 1u + val_len + 1u;
    size_t total = body + 1u;
    for (;;) {
        char num[32];
        int d = snprintf(num, sizeof(num), "%zu", total);
        if ((size_t)d + body == total) {
            bb_append(pax_buf, num, (size_t)d);
            bb_append(pax_buf, " ", 1);
            bb_append(pax_buf, key, klen);
            bb_append(pax_buf, "=", 1);
            bb_append(pax_buf, val, val_len);
            bb_append(pax_buf, "\n", 1);
            break;
        }
        total = (size_t)d + body;
    }
}

static void tar_add_eof(bytebuf_t *tar) {
    bb_append_zeros(tar, 1024);
}

/* Appends a valid RFC 8878 Zstandard frame using 128 KiB RAW blocks (Window_Descriptor=0x38 -> 128 KiB). */
static void zstd_append_raw_frame(bytebuf_t *zst, const uint8_t *src, size_t len) {
    static const uint8_t header[6] = { 0x28, 0xB5, 0x2F, 0xFD, 0x00, 0x38 };
    bb_append(zst, header, sizeof(header));
    if (len == 0) {
        uint8_t empty_last[3] = { 0x01, 0x00, 0x00 };
        bb_append(zst, empty_last, 3);
        return;
    }
    size_t off = 0;
    while (off < len) {
        size_t chunk = len - off;
        if (chunk > 131072u) chunk = 131072u;
        uint32_t last = (off + chunk == len) ? 1u : 0u;
        uint32_t bh = ((uint32_t)chunk << 3u) | last;
        uint8_t bh_le[3] = {
            (uint8_t)(bh & 0xFFu),
            (uint8_t)((bh >> 8u) & 0xFFu),
            (uint8_t)((bh >> 16u) & 0xFFu)
        };
        bb_append(zst, bh_le, 3);
        bb_append(zst, src + off, chunk);
        off += chunk;
    }
}

static void write_tar_as_zst(const char *path, const bytebuf_t *tar) {
    bytebuf_t zst;
    bb_init(&zst);
    zstd_append_raw_frame(&zst, tar->data, tar->len);
    write_file_all(path, zst.data, zst.len, 0644);
    bb_free(&zst);
}

/* Test 1: Regular files, empty files, umask-immune fchmod, read-only dirs */

static void test_basic_files_modes_and_readonly_dir(void) {
    char tmp[256], arc[512], root[512], p[1024];
    make_temp_dir(tmp, sizeof(tmp));
    snprintf(arc, sizeof(arc), "%s/basic.tar.zst", tmp);
    snprintf(root, sizeof(root), "%s/root", tmp);
    ASSERT_TRUE(mkdir(root, 0755) == 0);

    uint8_t exact256k[256 * 1024];
    for (size_t i = 0; i < sizeof(exact256k); i++) {
        exact256k[i] = (uint8_t)((i * 37u + 11u) & 0xFFu);
    }

    bytebuf_t tar;
    bb_init(&tar);
    tar_add_dir(&tar, "ro_dir", 0555);
    tar_add_file_str(&tar, "ro_dir/inside.sh", "#!/bin/sh\necho hi\n", 0755);
    tar_add_file(&tar, "empty.txt", "", 0, 0644);
    tar_add_file(&tar, "exact256k.bin", exact256k, sizeof(exact256k), 0640);
    tar_add_eof(&tar);
    write_tar_as_zst(arc, &tar);
    bb_free(&tar);

    mode_t old_umask = umask(0077);
    char err[256];
    feather_extract_stats_t stats;
    int rc = feather_extract_zstd_tar(arc, root, NULL, &stats, err, sizeof(err));
    umask(old_umask);
    if (rc != FEATHER_EXTRACT_OK) fprintf(stderr, "err=%s\n", err);
    ASSERT_EQ_INT(FEATHER_EXTRACT_OK, rc);
    ASSERT_EQ_INT(3, stats.files_written);
    ASSERT_EQ_INT(1, stats.dirs_created);

    struct stat st;
    snprintf(p, sizeof(p), "%s/ro_dir/inside.sh", root);
    ASSERT_TRUE(lstat(p, &st) == 0);
    ASSERT_EQ_INT(0755, st.st_mode & 0777);

    snprintf(p, sizeof(p), "%s/ro_dir", root);
    ASSERT_TRUE(lstat(p, &st) == 0);
    ASSERT_EQ_INT(0555, st.st_mode & 0777);

    snprintf(p, sizeof(p), "%s/empty.txt", root);
    ASSERT_TRUE(lstat(p, &st) == 0);
    ASSERT_EQ_INT(0, st.st_size);
    ASSERT_EQ_INT(0644, st.st_mode & 0777);

    snprintf(p, sizeof(p), "%s/exact256k.bin", root);
    size_t sz = 0;
    char *got = read_file_all(p, &sz);
    ASSERT_TRUE(got != NULL);
    ASSERT_EQ_INT(sizeof(exact256k), sz);
    ASSERT_TRUE(memcmp(got, exact256k, sz) == 0);
    free(got);

    rm_rf_test(tmp);
}

/* Test 2: Tar-Slip ('..' and absolute paths) rejection */

static void test_tarslip_traversal_and_absolute_paths(void) {
    char tmp[256], arc[512], root[512], p[1024], abs_target[512];
    make_temp_dir(tmp, sizeof(tmp));
    snprintf(arc, sizeof(arc), "%s/slip.tar.zst", tmp);
    snprintf(root, sizeof(root), "%s/root", tmp);
    snprintf(abs_target, sizeof(abs_target), "%s/abs_pwn.txt", tmp);
    ASSERT_TRUE(mkdir(root, 0755) == 0);

    bytebuf_t tar;
    bb_init(&tar);
    tar_add_file_str(&tar, "../escape.txt", "bad", 0644);
    tar_add_file_str(&tar, "deep/../../escape2.txt", "bad", 0644);
    tar_add_file_str(&tar, abs_target, "bad-abs", 0644);
    tar_add_file_str(&tar, "/etc/evil_abs", "bad-abs2", 0644);
    tar_add_file_str(&tar, "./safe/ok.txt", "clean", 0644);
    tar_add_eof(&tar);
    write_tar_as_zst(arc, &tar);
    bb_free(&tar);

    char err[256];
    feather_extract_stats_t stats;
    int rc = feather_extract_zstd_tar(arc, root, NULL, &stats, err, sizeof(err));
    ASSERT_EQ_INT(FEATHER_EXTRACT_OK, rc);
    ASSERT_EQ_INT(4, stats.entries_skipped);
    ASSERT_EQ_INT(1, stats.files_written);

    snprintf(p, sizeof(p), "%s/escape.txt", tmp);
    ASSERT_TRUE(!file_exists_lstat(p));
    snprintf(p, sizeof(p), "%s/escape2.txt", tmp);
    ASSERT_TRUE(!file_exists_lstat(p));
    ASSERT_TRUE(!file_exists_lstat(abs_target));

    snprintf(p, sizeof(p), "%s/safe/ok.txt", root);
    char *content = read_file_all(p, NULL);
    ASSERT_TRUE(content != NULL && strcmp(content, "clean") == 0);
    free(content);

    rm_rf_test(tmp);
}

/* Test 3 & 4: Dot-segment overwrite and usr-merge symlink canonicalization */

static void test_dot_segment_and_usr_merge_canonicalization(void) {
    char tmp[256], arc[512], root[512], victim1[512], victim2[512], p[1024];
    make_temp_dir(tmp, sizeof(tmp));
    snprintf(arc, sizeof(arc), "%s/canon.tar.zst", tmp);
    snprintf(root, sizeof(root), "%s/root", tmp);
    snprintf(victim1, sizeof(victim1), "%s/outside-victim.txt", tmp);
    snprintf(victim2, sizeof(victim2), "%s/outside-merge-victim.txt", tmp);
    ASSERT_TRUE(mkdir(root, 0755) == 0);
    write_file_all(victim1, "UNTOUCHED_SECRET", 16, 0644);
    write_file_all(victim2, "UNTOUCHED_MERGE", 15, 0644);

    bytebuf_t tar;
    bb_init(&tar);
    tar_add_dir(&tar, "sub", 0755);
    tar_add_symlink(&tar, "sub/pwn", victim1);
    tar_add_file_str(&tar, "sub/./pwn", "safe-local-replacement", 0644);

    tar_add_dir(&tar, "usr", 0755);
    tar_add_dir(&tar, "usr/bin", 0755);
    tar_add_symlink(&tar, "bin", "usr/bin");
    tar_add_symlink(&tar, "usr/bin/escape", victim2);
    tar_add_file_str(&tar, "bin/escape", "safe-merged-file", 0644);
    tar_add_file_str(&tar, "usr/bin/tool", "v1-original", 0755);
    tar_add_file_str(&tar, "bin/tool", "v2-overwritten", 0755);
    tar_add_file_str(&tar, "bin/./nested-dot.txt", "dot-via-merge", 0644);
    tar_add_eof(&tar);
    write_tar_as_zst(arc, &tar);
    bb_free(&tar);

    char err[256];
    int rc = feather_extract_zstd_tar(arc, root, NULL, NULL, err, sizeof(err));
    if (rc != FEATHER_EXTRACT_OK) fprintf(stderr, "err=%s\n", err);
    ASSERT_EQ_INT(FEATHER_EXTRACT_OK, rc);

    char *v1 = read_file_all(victim1, NULL);
    char *v2 = read_file_all(victim2, NULL);
    ASSERT_TRUE(v1 != NULL && strcmp(v1, "UNTOUCHED_SECRET") == 0);
    ASSERT_TRUE(v2 != NULL && strcmp(v2, "UNTOUCHED_MERGE") == 0);
    free(v1);
    free(v2);

    struct stat st;
    snprintf(p, sizeof(p), "%s/sub/pwn", root);
    ASSERT_TRUE(lstat(p, &st) == 0 && S_ISREG(st.st_mode));
    char *c = read_file_all(p, NULL);
    ASSERT_TRUE(c != NULL && strcmp(c, "safe-local-replacement") == 0);
    free(c);

    snprintf(p, sizeof(p), "%s/usr/bin/escape", root);
    ASSERT_TRUE(lstat(p, &st) == 0 && S_ISREG(st.st_mode));
    c = read_file_all(p, NULL);
    ASSERT_TRUE(c != NULL && strcmp(c, "safe-merged-file") == 0);
    free(c);

    snprintf(p, sizeof(p), "%s/usr/bin/tool", root);
    c = read_file_all(p, NULL);
    ASSERT_TRUE(c != NULL && strcmp(c, "v2-overwritten") == 0);
    free(c);

    snprintf(p, sizeof(p), "%s/usr/bin/nested-dot.txt", root);
    c = read_file_all(p, NULL);
    ASSERT_TRUE(c != NULL && strcmp(c, "dot-via-merge") == 0);
    free(c);

    rm_rf_test(tmp);
}

/* Test 5 & 6: Symlink escape after cache warmup, relative '..' escape, loops */

static void test_symlink_cache_eviction_relative_escape_and_loops(void) {
    char tmp[256], arc[512], root[512], outside[512], p[1024];
    make_temp_dir(tmp, sizeof(tmp));
    snprintf(arc, sizeof(arc), "%s/sym.tar.zst", tmp);
    snprintf(root, sizeof(root), "%s/root", tmp);
    snprintf(outside, sizeof(outside), "%s/outside", tmp);
    ASSERT_TRUE(mkdir(root, 0755) == 0);
    ASSERT_TRUE(mkdir(outside, 0755) == 0);

    bytebuf_t tar;
    bb_init(&tar);
    tar_add_dir(&tar, "safe_dir", 0755);
    tar_add_file_str(&tar, "safe_dir/first.txt", "one", 0644);
    tar_add_dir(&tar, "victim_dir", 0755);
    tar_add_dir(&tar, "victim_dir/nested", 0755);
    tar_add_file_str(&tar, "victim_dir/nested/legit.txt", "two", 0644);
    /* Replace cached directory with symlink outside root -> must evict prefix */
    tar_add_symlink(&tar, "victim_dir", outside);
    tar_add_file_str(&tar, "victim_dir/pwned.txt", "escape1", 0644);
    tar_add_file_str(&tar, "victim_dir/nested/pwned2.txt", "escape2", 0644);
    /* Relative '..' symlink escape */
    tar_add_symlink(&tar, "rel_esc", "../outside");
    tar_add_file_str(&tar, "rel_esc/pwned3.txt", "escape3", 0644);
    /* Tricky nonexistent/../escape symlink chain */
    tar_add_symlink(&tar, "tricky_esc", "nonexistent/../victim_dir");
    tar_add_file_str(&tar, "tricky_esc/pwned4.txt", "escape4", 0644);
    /* Symlink loop */
    tar_add_symlink(&tar, "loop_a", "loop_b");
    tar_add_symlink(&tar, "loop_b", "loop_a");
    tar_add_file_str(&tar, "loop_a/never.txt", "loop", 0644);
    /* Unrelated cached dir still works */
    tar_add_file_str(&tar, "safe_dir/second.txt", "three", 0644);
    tar_add_eof(&tar);
    write_tar_as_zst(arc, &tar);
    bb_free(&tar);

    char err[256];
    int rc = feather_extract_zstd_tar(arc, root, NULL, NULL, err, sizeof(err));
    ASSERT_EQ_INT(FEATHER_EXTRACT_OK, rc);

    snprintf(p, sizeof(p), "%s/pwned.txt", outside);
    ASSERT_TRUE(!file_exists_lstat(p));
    snprintf(p, sizeof(p), "%s/nested/pwned2.txt", outside);
    ASSERT_TRUE(!file_exists_lstat(p));
    snprintf(p, sizeof(p), "%s/pwned3.txt", outside);
    ASSERT_TRUE(!file_exists_lstat(p));
    snprintf(p, sizeof(p), "%s/pwned4.txt", outside);
    ASSERT_TRUE(!file_exists_lstat(p));

    snprintf(p, sizeof(p), "%s/safe_dir/first.txt", root);
    char *c = read_file_all(p, NULL);
    ASSERT_TRUE(c != NULL && strcmp(c, "one") == 0);
    free(c);

    snprintf(p, sizeof(p), "%s/safe_dir/second.txt", root);
    c = read_file_all(p, NULL);
    ASSERT_TRUE(c != NULL && strcmp(c, "three") == 0);
    free(c);

    rm_rf_test(tmp);
}

/* Test 7: Hardlink-via-symlink escape vs legitimate hardlink */

static void test_hardlink_security_and_copy(void) {
    char tmp[256], arc[512], root[512], secret[512], p[1024];
    make_temp_dir(tmp, sizeof(tmp));
    snprintf(arc, sizeof(arc), "%s/hl.tar.zst", tmp);
    snprintf(root, sizeof(root), "%s/root", tmp);
    snprintf(secret, sizeof(secret), "%s/secret.txt", tmp);
    ASSERT_TRUE(mkdir(root, 0755) == 0);
    write_file_all(secret, "TOP_SECRET_OUTSIDE", 18, 0600);

    bytebuf_t tar;
    bb_init(&tar);
    tar_add_symlink(&tar, "escape_link", secret);
    tar_add_hardlink(&tar, "stolen.txt", "escape_link", 0644);
    tar_add_hardlink(&tar, "abs_stolen.txt", secret, 0644);
    tar_add_file_str(&tar, "safe/orig.txt", "legitimate-payload", 0750);
    tar_add_hardlink(&tar, "safe/copy.txt", "safe/orig.txt", 0750);
    /* Hardlink with mode=0 must inherit executable source mode (0750) */
    tar_add_hardlink(&tar, "safe/copy_inherit_mode.txt", "safe/orig.txt", 0);
    tar_add_eof(&tar);
    write_tar_as_zst(arc, &tar);
    bb_free(&tar);

    char err[256];
    feather_extract_stats_t stats;
    int rc = feather_extract_zstd_tar(arc, root, NULL, &stats, err, sizeof(err));
    ASSERT_EQ_INT(FEATHER_EXTRACT_OK, rc);
    ASSERT_EQ_INT(2, stats.hardlinks_copied);

    snprintf(p, sizeof(p), "%s/stolen.txt", root);
    ASSERT_TRUE(!file_exists_lstat(p));
    snprintf(p, sizeof(p), "%s/abs_stolen.txt", root);
    ASSERT_TRUE(!file_exists_lstat(p));

    snprintf(p, sizeof(p), "%s/safe/copy.txt", root);
    char *c = read_file_all(p, NULL);
    ASSERT_TRUE(c != NULL && strcmp(c, "legitimate-payload") == 0);
    free(c);
    struct stat st;
    ASSERT_TRUE(lstat(p, &st) == 0 && (st.st_mode & 0777) == 0750);

    snprintf(p, sizeof(p), "%s/safe/copy_inherit_mode.txt", root);
    c = read_file_all(p, NULL);
    ASSERT_TRUE(c != NULL && strcmp(c, "legitimate-payload") == 0);
    free(c);
    ASSERT_TRUE(lstat(p, &st) == 0 && (st.st_mode & 0777) == 0750);

    rm_rf_test(tmp);
}

/* Test 8: Symlink over deferred dir chmod */

static void test_symlink_over_deferred_dir_chmod(void) {
    char tmp[256], arc[512], root[512], outside_file[512], p[1024];
    make_temp_dir(tmp, sizeof(tmp));
    snprintf(arc, sizeof(arc), "%s/chmod.tar.zst", tmp);
    snprintf(root, sizeof(root), "%s/root", tmp);
    snprintf(outside_file, sizeof(outside_file), "%s/outside-target.txt", tmp);
    ASSERT_TRUE(mkdir(root, 0755) == 0);
    write_file_all(outside_file, "keep-perms", 10, 0600);

    bytebuf_t tar;
    bb_init(&tar);
    tar_add_dir(&tar, "victim", 0777);
    tar_add_symlink(&tar, "victim", outside_file);
    tar_add_eof(&tar);
    write_tar_as_zst(arc, &tar);
    bb_free(&tar);

    char err[256];
    int rc = feather_extract_zstd_tar(arc, root, NULL, NULL, err, sizeof(err));
    ASSERT_EQ_INT(FEATHER_EXTRACT_OK, rc);

    struct stat st;
    snprintf(p, sizeof(p), "%s/victim", root);
    ASSERT_TRUE(lstat(p, &st) == 0 && S_ISLNK(st.st_mode));
    ASSERT_TRUE(lstat(outside_file, &st) == 0 && (st.st_mode & 0777) == 0600);

    rm_rf_test(tmp);
}

/* Test 9 & 10: Oversized/zero/negative ext headers and embedded NUL bytes */

static void test_malformed_ext_headers_and_embedded_nul(void) {
    char tmp[256], arc[512], root[512], p[1024], err[256];
    make_temp_dir(tmp, sizeof(tmp));

    /* 1. Oversized 'L' (> 65536) */
    {
        snprintf(arc, sizeof(arc), "%s/oversize.tar.zst", tmp);
        snprintf(root, sizeof(root), "%s/r1", tmp);
        bytebuf_t tar;
        bb_init(&tar);
        uint8_t hdr[512];
        tar_build_header(hdr, "././@LongLink", 'L', 70000u, 0644, NULL, NULL);
        bb_append(&tar, hdr, 512);
        bb_append_zeros(&tar, 1024);
        write_tar_as_zst(arc, &tar);
        bb_free(&tar);
        ASSERT_EQ_INT(FEATHER_EXTRACT_ERR_TAR, feather_extract_zstd_tar(arc, root, NULL, NULL, err, sizeof(err)));
    }

    /* 2. Zero-length 'L' */
    {
        snprintf(arc, sizeof(arc), "%s/zero.tar.zst", tmp);
        snprintf(root, sizeof(root), "%s/r2", tmp);
        bytebuf_t tar;
        bb_init(&tar);
        uint8_t hdr[512];
        tar_build_header(hdr, "././@LongLink", 'L', 0u, 0644, NULL, NULL);
        bb_append(&tar, hdr, 512);
        bb_append_zeros(&tar, 1024);
        write_tar_as_zst(arc, &tar);
        bb_free(&tar);
        ASSERT_EQ_INT(FEATHER_EXTRACT_ERR_TAR, feather_extract_zstd_tar(arc, root, NULL, NULL, err, sizeof(err)));
    }

    /* 3. Negative GNU base-256 size on 'L' (with valid checksum) */
    {
        snprintf(arc, sizeof(arc), "%s/neg.tar.zst", tmp);
        snprintf(root, sizeof(root), "%s/r3", tmp);
        bytebuf_t tar;
        bb_init(&tar);
        uint8_t hdr[512];
        tar_build_header(hdr, "././@LongLink", 'L', 0u, 0644, NULL, NULL);
        memset(hdr + 124, 0xFF, 12);
        tar_finalize_checksum(hdr);
        bb_append(&tar, hdr, 512);
        bb_append_zeros(&tar, 1024);
        write_tar_as_zst(arc, &tar);
        bb_free(&tar);
        ASSERT_EQ_INT(FEATHER_EXTRACT_ERR_TAR, feather_extract_zstd_tar(arc, root, NULL, NULL, err, sizeof(err)));
    }

    /* 4. Embedded NUL in PAX path and GNU 'L' name must NOT truncate */
    {
        snprintf(arc, sizeof(arc), "%s/nul.tar.zst", tmp);
        snprintf(root, sizeof(root), "%s/r4", tmp);
        bytebuf_t tar, pax;
        bb_init(&tar);
        bb_init(&pax);
        const char evil_pax[] = "evil\0injected.txt";
        tar_add_pax_kv(&pax, "path", evil_pax, sizeof(evil_pax) - 1u);
        tar_add_raw_entry(&tar, "PaxHeader", 'x', pax.data, pax.len, 0644, NULL, NULL);
        tar_add_file_str(&tar, "placeholder.txt", "bad", 0644);
        bb_free(&pax);

        const char evil_gnu[] = "gnu\0evil.txt";
        tar_add_raw_entry(&tar, "././@LongLink", 'L', evil_gnu, sizeof(evil_gnu), 0644, NULL, NULL);
        tar_add_file_str(&tar, "placeholder2.txt", "bad2", 0644);

        tar_add_file_str(&tar, "clean/good.txt", "ok", 0644);
        tar_add_eof(&tar);
        write_tar_as_zst(arc, &tar);
        bb_free(&tar);

        ASSERT_EQ_INT(FEATHER_EXTRACT_OK, feather_extract_zstd_tar(arc, root, NULL, NULL, err, sizeof(err)));
        snprintf(p, sizeof(p), "%s/evil", root);
        ASSERT_TRUE(!file_exists_lstat(p));
        snprintf(p, sizeof(p), "%s/placeholder.txt", root);
        ASSERT_TRUE(!file_exists_lstat(p));
        snprintf(p, sizeof(p), "%s/gnu", root);
        ASSERT_TRUE(!file_exists_lstat(p));
        snprintf(p, sizeof(p), "%s/clean/good.txt", root);
        char *c = read_file_all(p, NULL);
        ASSERT_TRUE(c != NULL && strcmp(c, "ok") == 0);
        free(c);
    }

    rm_rf_test(tmp);
}

/* Test 11: PAX path/linkpath/size, GNU 'L'/'K', USTAR prefix, 'g', base-256 */

static void test_pax_gnu_ustar_base256_and_special_skip(void) {
    char tmp[256], arc[512], root[512], p[1024], err[256];
    make_temp_dir(tmp, sizeof(tmp));
    snprintf(arc, sizeof(arc), "%s/ext.tar.zst", tmp);
    snprintf(root, sizeof(root), "%s/root", tmp);

    char long_file[180];
    snprintf(long_file, sizeof(long_file),
             "deep_gnu_dir_0123456789/segment_abcdefghij/segment_klmnopqrst/"
             "segment_uvwxyz0123/very_long_gnu_filename_abcdefghijklmnopqrstuvwxyz_1234567890.txt");

    char long_pax_file[180];
    snprintf(long_pax_file, sizeof(long_pax_file),
             "deep_pax_dir_0123456789/segment_abcdefghij/segment_klmnopqrst/"
             "segment_uvwxyz0123/very_long_pax_filename_abcdefghijklmnopqrstuvwxyz_9876543210.txt");

    char long_link_target[160];
    snprintf(long_link_target, sizeof(long_link_target),
             "target_dir_0123456789/sub_0123456789/sub_abcdefghij/"
             "sub_klmnopqrst/very_long_symlink_target_name_0123456789.so");

    bytebuf_t tar, pax;
    bb_init(&tar);

    /* Global PAX ('g') ignored safely */
    bb_init(&pax);
    tar_add_pax_kv(&pax, "comment", "global-metadata", 15);
    tar_add_raw_entry(&tar, "pax_global_header", 'g', pax.data, pax.len, 0644, NULL, NULL);
    bb_free(&pax);

    /* GNU LongName ('L') */
    tar_add_raw_entry(&tar, "././@LongLink", 'L', long_file, strlen(long_file) + 1u, 0644, NULL, NULL);
    tar_add_file_str(&tar, "truncated_placeholder", "gnu-long-ok", 0644);

    /* GNU LongLink ('K') */
    tar_add_raw_entry(&tar, "././@LongLink", 'K', long_link_target, strlen(long_link_target) + 1u, 0644, NULL, NULL);
    tar_add_symlink(&tar, "gnu_long_symlink", "short");

    /* PAX path + size */
    const char *pax_payload = "pax-extended-content-12345";
    char size_str[32];
    snprintf(size_str, sizeof(size_str), "%zu", strlen(pax_payload));
    bb_init(&pax);
    tar_add_pax_kv(&pax, "path", long_pax_file, strlen(long_pax_file));
    tar_add_pax_kv(&pax, "size", size_str, strlen(size_str));
    tar_add_raw_entry(&tar, "PaxHeader", 'x', pax.data, pax.len, 0644, NULL, NULL);
    bb_free(&pax);
    {
        /* Deliberately set header size=0 so PAX size MUST take precedence */
        uint8_t hdr[512];
        tar_build_header(hdr, "pax_placeholder", '0', 0, 0644, NULL, NULL);
        bb_append(&tar, hdr, 512);
        bb_append(&tar, pax_payload, strlen(pax_payload));
        bb_append_zeros(&tar, 512u - (strlen(pax_payload) % 512u));
    }

    /* USTAR prefix + name */
    tar_add_raw_entry(&tar, "item.txt", '0', "ustar-ok", 8, 0644, NULL, "ustar_pref/sub");

    /* Positive GNU base-256 size */
    {
        const char *b256_data = "base256-payload!";
        uint8_t hdr[512];
        tar_build_header(hdr, "base256.txt", '0', 0, 0644, NULL, NULL);
        memset(hdr + 124, 0, 12);
        hdr[124] = 0x80u;
        hdr[135] = (uint8_t)strlen(b256_data);
        tar_finalize_checksum(hdr);
        bb_append(&tar, hdr, 512);
        bb_append(&tar, b256_data, strlen(b256_data));
        bb_append_zeros(&tar, 512u - strlen(b256_data));
    }

    /* Char dev ('3'), Block dev ('4'), FIFO ('6') skipped safely */
    tar_add_raw_entry(&tar, "dev/null", '3', NULL, 0, 0666, NULL, NULL);
    tar_add_raw_entry(&tar, "dev/sda", '4', NULL, 0, 0660, NULL, NULL);
    tar_add_raw_entry(&tar, "run/pipe", '6', NULL, 0, 0644, NULL, NULL);

    tar_add_eof(&tar);
    write_tar_as_zst(arc, &tar);
    bb_free(&tar);

    ASSERT_EQ_INT(FEATHER_EXTRACT_OK, feather_extract_zstd_tar(arc, root, NULL, NULL, err, sizeof(err)));

    snprintf(p, sizeof(p), "%s/%s", root, long_file);
    char *c = read_file_all(p, NULL);
    ASSERT_TRUE(c != NULL && strcmp(c, "gnu-long-ok") == 0);
    free(c);

    snprintf(p, sizeof(p), "%s/gnu_long_symlink", root);
    char linkbuf[512];
    ssize_t ln = readlink(p, linkbuf, sizeof(linkbuf) - 1u);
    ASSERT_TRUE(ln > 0);
    linkbuf[ln] = '\0';
    ASSERT_TRUE(strcmp(linkbuf, long_link_target) == 0);

    snprintf(p, sizeof(p), "%s/%s", root, long_pax_file);
    c = read_file_all(p, NULL);
    ASSERT_TRUE(c != NULL && strcmp(c, pax_payload) == 0);
    free(c);

    snprintf(p, sizeof(p), "%s/ustar_pref/sub/item.txt", root);
    c = read_file_all(p, NULL);
    ASSERT_TRUE(c != NULL && strcmp(c, "ustar-ok") == 0);
    free(c);

    snprintf(p, sizeof(p), "%s/base256.txt", root);
    c = read_file_all(p, NULL);
    ASSERT_TRUE(c != NULL && strcmp(c, "base256-payload!") == 0);
    free(c);

    snprintf(p, sizeof(p), "%s/dev/null", root);
    ASSERT_TRUE(!file_exists_lstat(p));
    snprintf(p, sizeof(p), "%s/run/pipe", root);
    ASSERT_TRUE(!file_exists_lstat(p));

    rm_rf_test(tmp);
}

/* Test 12: Large file (> 256 KiB) sparse zero-page holes and ftruncate */

static void test_large_sparse_holes(void) {
    char tmp[256], arc[512], root[512], p[1024], err[256];
    make_temp_dir(tmp, sizeof(tmp));
    snprintf(arc, sizeof(arc), "%s/sparse.tar.zst", tmp);
    snprintf(root, sizeof(root), "%s/root", tmp);

    /* 384 KiB file with non-zero head, huge zero middle, non-zero slice, huge trailing zero hole */
    const size_t sz1 = 384 * 1024;
    uint8_t *buf1 = (uint8_t *)calloc(1, sz1);
    ASSERT_TRUE(buf1 != NULL);
    for (size_t i = 0; i < 4096; i++) buf1[i] = (uint8_t)((i * 7u + 3u) & 0xFFu);
    for (size_t i = 17 * 4096; i < 18 * 4096; i++) buf1[i] = (uint8_t)((i * 13u + 5u) & 0xFFu);
    for (size_t i = 28 * 4096; i < 28 * 4096 + 100; i++) buf1[i] = 0xA5u;
    /* Pages 29..95 remain zero (trailing sparse hole!) */

    /* 300 KiB + 37 bytes non-aligned large file */
    const size_t sz2 = 300 * 1024 + 37;
    uint8_t *buf2 = (uint8_t *)calloc(1, sz2);
    ASSERT_TRUE(buf2 != NULL);
    buf2[0] = 0x11;
    buf2[sz2 - 1] = 0x99;

    /* 300 KiB all-zero file */
    const size_t sz3 = 300 * 1024;
    uint8_t *buf3 = (uint8_t *)calloc(1, sz3);
    ASSERT_TRUE(buf3 != NULL);

    bytebuf_t tar;
    bb_init(&tar);
    tar_add_file(&tar, "sparse_tail.bin", buf1, sz1, 0644);
    tar_add_file(&tar, "sparse_unaligned.bin", buf2, sz2, 0644);
    tar_add_file(&tar, "sparse_allzero.bin", buf3, sz3, 0644);
    tar_add_eof(&tar);
    write_tar_as_zst(arc, &tar);
    bb_free(&tar);

    ASSERT_EQ_INT(FEATHER_EXTRACT_OK, feather_extract_zstd_tar(arc, root, NULL, NULL, err, sizeof(err)));

    struct stat st;
    size_t got_sz = 0;
    snprintf(p, sizeof(p), "%s/sparse_tail.bin", root);
    ASSERT_TRUE(lstat(p, &st) == 0 && (size_t)st.st_size == sz1);
    ASSERT_TRUE((size_t)st.st_blocks * 512u < sz1); /* Real sparse holes! */
    char *g1 = read_file_all(p, &got_sz);
    ASSERT_EQ_INT(sz1, got_sz);
    ASSERT_TRUE(memcmp(g1, buf1, sz1) == 0);
    free(g1);

    snprintf(p, sizeof(p), "%s/sparse_unaligned.bin", root);
    ASSERT_TRUE(lstat(p, &st) == 0 && (size_t)st.st_size == sz2);
    char *g2 = read_file_all(p, &got_sz);
    ASSERT_EQ_INT(sz2, got_sz);
    ASSERT_TRUE(memcmp(g2, buf2, sz2) == 0);
    free(g2);

    snprintf(p, sizeof(p), "%s/sparse_allzero.bin", root);
    ASSERT_TRUE(lstat(p, &st) == 0 && (size_t)st.st_size == sz3);
    ASSERT_EQ_INT(0, st.st_blocks); /* Completely sparse! */
    char *g3 = read_file_all(p, &got_sz);
    ASSERT_EQ_INT(sz3, got_sz);
    ASSERT_TRUE(memcmp(g3, buf3, sz3) == 0);
    free(g3);

    free(buf1);
    free(buf2);
    free(buf3);
    rm_rf_test(tmp);
}

/* Test 13: Safe dir replacement (nested symlink) and overwrite race stress */

static void test_dir_replacement_and_overwrite_stress(void) {
    char tmp[256], arc[512], root[512], outside[512], outside_keep[1024], p[1024], err[256];
    make_temp_dir(tmp, sizeof(tmp));
    snprintf(arc, sizeof(arc), "%s/race.tar.zst", tmp);
    snprintf(root, sizeof(root), "%s/root", tmp);
    snprintf(outside, sizeof(outside), "%s/outside", tmp);
    snprintf(outside_keep, sizeof(outside_keep), "%s/keep.txt", outside);
    ASSERT_TRUE(mkdir(root, 0755) == 0);
    ASSERT_TRUE(mkdir(outside, 0755) == 0);
    write_file_all(outside_keep, "DO_NOT_DELETE", 13, 0644);

    bytebuf_t tar;
    bb_init(&tar);
    /* Create dir containing symlink to outside dir, then overwrite dir with regular file */
    tar_add_dir(&tar, "dir_replace", 0755);
    tar_add_symlink(&tar, "dir_replace/out_sym", outside);
    tar_add_file_str(&tar, "dir_replace", "now-a-file", 0644);

    /* Rapidly overwrite the same small file 64 times across 6-thread pool */
    for (int i = 1; i <= 64; i++) {
        char body[64];
        snprintf(body, sizeof(body), "version-%03d", i);
        tar_add_file_str(&tar, "race/same.txt", body, 0644);
    }
    tar_add_eof(&tar);
    write_tar_as_zst(arc, &tar);
    bb_free(&tar);

    ASSERT_EQ_INT(FEATHER_EXTRACT_OK, feather_extract_zstd_tar(arc, root, NULL, NULL, err, sizeof(err)));

    /* Outside dir and its file MUST be completely untouched */
    char *k = read_file_all(outside_keep, NULL);
    ASSERT_TRUE(k != NULL && strcmp(k, "DO_NOT_DELETE") == 0);
    free(k);

    snprintf(p, sizeof(p), "%s/dir_replace", root);
    char *c = read_file_all(p, NULL);
    ASSERT_TRUE(c != NULL && strcmp(c, "now-a-file") == 0);
    free(c);

    snprintf(p, sizeof(p), "%s/race/same.txt", root);
    c = read_file_all(p, NULL);
    ASSERT_TRUE(c != NULL && strcmp(c, "version-064") == 0);
    free(c);

    rm_rf_test(tmp);
}

/* Test 14: Corrupt/truncated/empty/multi-frame Zstd and truncated tar */

static void test_corrupt_truncated_and_multiframe_zstd(void) {
    char tmp[256], arc[512], root[512], p[1024], err[256];
    make_temp_dir(tmp, sizeof(tmp));

    /* 1. Empty 0-byte archive */
    snprintf(arc, sizeof(arc), "%s/empty.tar.zst", tmp);
    snprintf(root, sizeof(root), "%s/r1", tmp);
    write_file_all(arc, "", 0, 0644);
    ASSERT_EQ_INT(FEATHER_EXTRACT_ERR_ZSTD, feather_extract_zstd_tar(arc, root, NULL, NULL, err, sizeof(err)));

    /* 2. Corrupt garbage bytes */
    snprintf(arc, sizeof(arc), "%s/corrupt.tar.zst", tmp);
    snprintf(root, sizeof(root), "%s/r2", tmp);
    write_file_all(arc, "NOT_A_ZSTD_FRAME_AT_ALL_12345678", 32, 0644);
    ASSERT_EQ_INT(FEATHER_EXTRACT_ERR_ZSTD, feather_extract_zstd_tar(arc, root, NULL, NULL, err, sizeof(err)));

    /* 3. Truncated Zstd frame */
    {
        snprintf(arc, sizeof(arc), "%s/trunc_zst.tar.zst", tmp);
        snprintf(root, sizeof(root), "%s/r3", tmp);
        bytebuf_t tar, zst;
        bb_init(&tar);
        bb_init(&zst);
        tar_add_file_str(&tar, "a.txt", "hello world", 0644);
        tar_add_eof(&tar);
        zstd_append_raw_frame(&zst, tar.data, tar.len);
        write_file_all(arc, zst.data, zst.len - 200u, 0644);
        bb_free(&tar);
        bb_free(&zst);
        ASSERT_EQ_INT(FEATHER_EXTRACT_ERR_ZSTD, feather_extract_zstd_tar(arc, root, NULL, NULL, err, sizeof(err)));
    }

    /* 4. Valid Zstd frame wrapping truncated tar (header declares 4096 bytes, stream stops at 100) */
    {
        snprintf(arc, sizeof(arc), "%s/trunc_tar.tar.zst", tmp);
        snprintf(root, sizeof(root), "%s/r4", tmp);
        bytebuf_t tar;
        bb_init(&tar);
        uint8_t hdr[512];
        tar_build_header(hdr, "short.bin", '0', 4096u, 0644, NULL, NULL);
        bb_append(&tar, hdr, 512);
        bb_append_zeros(&tar, 100);
        write_tar_as_zst(arc, &tar);
        bb_free(&tar);
        ASSERT_EQ_INT(FEATHER_EXTRACT_ERR_TAR, feather_extract_zstd_tar(arc, root, NULL, NULL, err, sizeof(err)));
    }

    /* 5. Valid Zstd frame wrapping non-tar text (bad checksum) */
    {
        snprintf(arc, sizeof(arc), "%s/nontar.tar.zst", tmp);
        snprintf(root, sizeof(root), "%s/r5", tmp);
        uint8_t garbage[1024];
        memset(garbage, 'X', sizeof(garbage));
        bytebuf_t zst;
        bb_init(&zst);
        zstd_append_raw_frame(&zst, garbage, sizeof(garbage));
        write_file_all(arc, zst.data, zst.len, 0644);
        bb_free(&zst);
        ASSERT_EQ_INT(FEATHER_EXTRACT_ERR_TAR, feather_extract_zstd_tar(arc, root, NULL, NULL, err, sizeof(err)));
    }

    /* 6. Concatenated 2-frame Zstd archive */
    {
        snprintf(arc, sizeof(arc), "%s/multi.tar.zst", tmp);
        snprintf(root, sizeof(root), "%s/r6", tmp);
        bytebuf_t tar, zst;
        bb_init(&tar);
        bb_init(&zst);
        tar_add_file_str(&tar, "frame1.txt", "first-frame", 0644);
        tar_add_file_str(&tar, "frame2.txt", "second-frame", 0644);
        tar_add_eof(&tar);
        size_t split = tar.len / 2u;
        zstd_append_raw_frame(&zst, tar.data, split);
        zstd_append_raw_frame(&zst, tar.data + split, tar.len - split);
        write_file_all(arc, zst.data, zst.len, 0644);
        bb_free(&tar);
        bb_free(&zst);

        ASSERT_EQ_INT(FEATHER_EXTRACT_OK, feather_extract_zstd_tar(arc, root, NULL, NULL, err, sizeof(err)));
        snprintf(p, sizeof(p), "%s/frame1.txt", root);
        char *c1 = read_file_all(p, NULL);
        snprintf(p, sizeof(p), "%s/frame2.txt", root);
        char *c2 = read_file_all(p, NULL);
        ASSERT_TRUE(c1 != NULL && strcmp(c1, "first-frame") == 0);
        ASSERT_TRUE(c2 != NULL && strcmp(c2, "second-frame") == 0);
        free(c1);
        free(c2);
    }

    rm_rf_test(tmp);
}

/* Test 15: Mid-stream cancellation and deterministic fuzzing */

typedef struct {
    int calls;
    int cancel_after;
} cancel_state_t;

static int cancel_cb(uint64_t bytes_read, uint64_t total_bytes, uint64_t entries, void *ud) {
    (void)bytes_read;
    (void)total_bytes;
    (void)entries;
    cancel_state_t *st = (cancel_state_t *)ud;
    st->calls++;
    return (st->calls >= st->cancel_after) ? 1 : 0;
}

static void test_cancellation_and_fuzz(void) {
    char tmp[256], arc[512], root[512], err[256];
    make_temp_dir(tmp, sizeof(tmp));
    snprintf(arc, sizeof(arc), "%s/cancel.tar.zst", tmp);
    snprintf(root, sizeof(root), "%s/root_cancel", tmp);

    /* Build ~2 MiB tar with 400 small files */
    bytebuf_t tar;
    bb_init(&tar);
    uint8_t payload[4096];
    memset(payload, 0x5A, sizeof(payload));
    for (int i = 0; i < 400; i++) {
        char name[64];
        snprintf(name, sizeof(name), "batch_%d/file_%04d.dat", i / 50, i);
        tar_add_file(&tar, name, payload, sizeof(payload), 0644);
    }
    tar_add_eof(&tar);
    write_tar_as_zst(arc, &tar);

    cancel_state_t cst = { 0, 2 };
    feather_extract_options_t opts = {
        .worker_threads = 6,
        .progress_interval_bytes = 64 * 1024,
        .progress_cb = cancel_cb,
        .progress_user_data = &cst
    };
    int rc = feather_extract_zstd_tar(arc, root, &opts, NULL, err, sizeof(err));
    ASSERT_EQ_INT(FEATHER_EXTRACT_CANCELLED, rc);
    ASSERT_TRUE(cst.calls >= 2);

    /* Deterministic fuzz: 100 mutated/corrupted archives must never crash or leak */
    bytebuf_t base_zst;
    bb_init(&base_zst);
    bytebuf_t small_tar;
    bb_init(&small_tar);
    tar_add_file_str(&small_tar, "fuzz/a.txt", "hello-fuzz", 0644);
    tar_add_symlink(&small_tar, "fuzz/l", "../escape");
    tar_add_file_str(&small_tar, "fuzz/l/x", "nope", 0644);
    tar_add_eof(&small_tar);
    zstd_append_raw_frame(&base_zst, small_tar.data, small_tar.len);
    bb_free(&small_tar);

    uint64_t rng = 0xCAFEBABE12345678ULL;
    for (int iter = 0; iter < 100; iter++) {
        bytebuf_t mut;
        bb_init(&mut);
        bb_append(&mut, base_zst.data, base_zst.len);
        /* Mutate 1..8 bytes or truncate */
        rng = rng * 6364136223846793005ULL + 1442695040888963407ULL;
        if ((iter % 4) == 0 && mut.len > 16u) {
            mut.len = (size_t)(rng % mut.len);
        } else {
            int flips = 1 + (int)(rng & 7u);
            for (int f = 0; f < flips; f++) {
                rng = rng * 6364136223846793005ULL + 1ULL;
                size_t idx = (size_t)(rng % mut.len);
                mut.data[idx] ^= (uint8_t)(rng >> 56u);
            }
        }
        snprintf(arc, sizeof(arc), "%s/fuzz_%d.tar.zst", tmp, iter);
        snprintf(root, sizeof(root), "%s/fuzz_root_%d", tmp, iter);
        write_file_all(arc, mut.data, mut.len, 0644);
        bb_free(&mut);
        (void)feather_extract_zstd_tar(arc, root, NULL, NULL, err, sizeof(err));
        rm_rf_test(root);
        unlink(arc);
    }

    bb_free(&base_zst);
    bb_free(&tar);
    rm_rf_test(tmp);
}

/* Test 19: Real 20 MB / 5,000-file zstd -19 throughput benchmark */

static double monotonic_sec(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

static void test_benchmark_20mb_5000_files(void) {
    char tmp[256], tar_path[512], zst_path[512], root[512], cmd[1280], p[1024], err[256];
    make_temp_dir(tmp, sizeof(tmp));
    snprintf(tar_path, sizeof(tar_path), "%s/bench.tar", tmp);
    snprintf(zst_path, sizeof(zst_path), "%s/bench.tar.zst", tmp);
    snprintf(root, sizeof(root), "%s/root", tmp);
    ASSERT_TRUE(mkdir(root, 0755) == 0);

    /* Generate 5,000 files (~22 MiB uncompressed: 4,995 realistic JS/JSON small files + 5 ~1.5 MiB blobs) */
    bytebuf_t tar;
    bb_init(&tar);

    uint8_t small_buf[4096];
    uint64_t rng = 0x9E3779B97F4A7C15ULL;

    for (int d = 0; d < 100; d++) {
        char dname[64];
        snprintf(dname, sizeof(dname), "opt/dsh/node_modules/pkg_%03d", d);
        tar_add_dir(&tar, dname, 0755);
    }

    static const char *kTokens[16] = {
        "export async function ", "const result = await ", "return Object.assign(",
        "if (typeof value === ", "import { Buffer } from ", "throw new TypeError(",
        "for (let idx = 0; idx < ", "this.cache.set(key, ", "JSON.stringify(payload",
        "process.env.DSH_HOME || ", "new Uint8Array(buffer", "Promise.all(tasks.map(",
        "try { const stream = ", "} catch (err) { log(", "module.exports.handler",
        "function resolvePath("
    };

    for (int i = 0; i < 4995; i++) {
        char fname[96];
        snprintf(fname, sizeof(fname), "opt/dsh/node_modules/pkg_%03d/mod_%04d.mjs", i % 100, i);
        size_t fsz = 1024u + (size_t)((i * 73) % 3072); /* 1..4 KiB */
        size_t pos = 0;
        while (pos < fsz) {
            rng = rng * 6364136223846793005ULL + 1442695040888963407ULL;
            if ((rng & 3u) == 0) {
                /* Mix pseudo-random high-entropy bytes (~25%) to mimic real minified/binary data */
                size_t chunk = (fsz - pos < 16u) ? (fsz - pos) : 16u;
                for (size_t k = 0; k < chunk; k++) {
                    rng = rng * 6364136223846793005ULL + 1ULL;
                    small_buf[pos++] = (uint8_t)(rng >> 56u);
                }
            } else {
                const char *tok = kTokens[(rng >> 32u) & 15u];
                size_t tlen = strlen(tok);
                if (tlen > fsz - pos) tlen = fsz - pos;
                memcpy(small_buf + pos, tok, tlen);
                pos += tlen;
                if (pos + 8u < fsz) {
                    int w = snprintf((char *)(small_buf + pos), fsz - pos, "v%u_%d;\n", (unsigned)(rng >> 40u) & 0xFFFFu, i);
                    if (w > 0 && (size_t)w < fsz - pos) pos += (size_t)w;
                }
            }
        }
        tar_add_file(&tar, fname, small_buf, fsz, 0644);
    }

    uint8_t *large_blob = (uint8_t *)calloc(1, 1536u * 1024u);
    ASSERT_TRUE(large_blob != NULL);
    for (int b = 0; b < 5; b++) {
        char bname[64];
        snprintf(bname, sizeof(bname), "usr/lib/libblob_%d.so", b);
        for (size_t i = 0; i < 1536u * 1024u; i++) {
            /* Leave 12.5% aligned 4K pages as sparse zero holes like ELF segments, rest mixed entropy */
            if (((i >> 12u) & 7u) == 7u) {
                large_blob[i] = 0;
            } else {
                rng = rng * 6364136223846793005ULL + 1442695040888963407ULL;
                large_blob[i] = (uint8_t)(((i & 1u) ? (rng >> 56u) : ((i * 31u + (size_t)b * 17u) & 0xFFu)));
            }
        }
        tar_add_file(&tar, bname, large_blob, 1536u * 1024u, 0755);
    }
    tar_add_eof(&tar);

    size_t uncompressed_tar_len = tar.len;
    write_file_all(tar_path, tar.data, tar.len, 0644);
    bb_free(&tar);

    /* Compress with real zstd CLI (-19 -T0, 8 MiB window) if available, else raw frame fallback */
    snprintf(cmd, sizeof(cmd), "zstd -19 -T0 -f -q '%s' -o '%s'", tar_path, zst_path);
    int zrc = system(cmd);
    int used_real_zstd = (zrc == 0 && file_exists_lstat(zst_path));
    if (!used_real_zstd) {
        fprintf(stderr, "WARN: zstd CLI unavailable, falling back to raw frame\n");
        size_t tlen = 0;
        char *tdata = read_file_all(tar_path, &tlen);
        bytebuf_t tb = { (uint8_t *)tdata, tlen, tlen };
        write_tar_as_zst(zst_path, &tb);
        free(tdata);
    }

    struct stat zst_st;
    ASSERT_TRUE(lstat(zst_path, &zst_st) == 0);

    feather_extract_options_t opts = {
        .worker_threads = 6,
        .progress_interval_bytes = 1024u * 1024u,
        .progress_cb = NULL,
        .progress_user_data = NULL
    };
    feather_extract_stats_t stats;

    double t0 = monotonic_sec();
    int rc = feather_extract_zstd_tar(zst_path, root, &opts, &stats, err, sizeof(err));
    double elapsed = monotonic_sec() - t0;

    if (rc != FEATHER_EXTRACT_OK) fprintf(stderr, "bench err=%s\n", err);
    ASSERT_EQ_INT(FEATHER_EXTRACT_OK, rc);
    ASSERT_EQ_INT(5000, stats.files_written);
    ASSERT_EQ_INT(100, stats.dirs_created);
    ASSERT_EQ_INT(64, (int)strlen(stats.computed_sha256));
    ASSERT_TRUE(stats.bytes_read == (uint64_t)zst_st.st_size);
    ASSERT_TRUE(stats.uncompressed_bytes == (uint64_t)uncompressed_tar_len);

    /* Spot-check extracted large blob (b == 4 is still in large_blob) & small files */
    snprintf(p, sizeof(p), "%s/usr/lib/libblob_4.so", root);
    size_t bsz = 0;
    char *got_blob = read_file_all(p, &bsz);
    ASSERT_TRUE(got_blob != NULL && bsz == 1536u * 1024u);
    ASSERT_TRUE(memcmp(got_blob, large_blob, bsz) == 0);
    free(got_blob);

    snprintf(p, sizeof(p), "%s/opt/dsh/node_modules/pkg_094/mod_4994.mjs", root);
    ASSERT_TRUE(file_exists_lstat(p));

    double uncomp_mb = (double)uncompressed_tar_len / (1024.0 * 1024.0);
    double comp_mb = (double)zst_st.st_size / (1024.0 * 1024.0);
    double throughput_mbs = (elapsed > 0.0) ? (uncomp_mb / elapsed) : 0.0;
    double files_per_sec = (elapsed > 0.0) ? (5000.0 / elapsed) : 0.0;

    printf("BENCHMARK [%s]: uncompressed=%.2f MiB, compressed=%.2f MiB, files=5000, "
           "elapsed=%.1f ms, throughput=%.1f MiB/s, rate=%.0f files/s\n",
           used_real_zstd ? "zstd -19" : "zstd-raw",
           uncomp_mb, comp_mb, elapsed * 1000.0, throughput_mbs, files_per_sec);

    free(large_blob);
    rm_rf_test(tmp);
}

/* Test 16: Non-fresh root with pre-existing symlinks */

static void test_non_fresh_root_preexisting_symlinks(void) {
    char tmp[256], arc[512], root[512], outside[512], outside_secret[1024], p[1024], err[256];
    make_temp_dir(tmp, sizeof(tmp));
    snprintf(arc, sizeof(arc), "%s/nonfresh.tar.zst", tmp);
    snprintf(root, sizeof(root), "%s/root", tmp);
    snprintf(outside, sizeof(outside), "%s/outside", tmp);
    snprintf(outside_secret, sizeof(outside_secret), "%s/secret.txt", outside);
    ASSERT_TRUE(mkdir(root, 0755) == 0);
    ASSERT_TRUE(mkdir(outside, 0755) == 0);
    write_file_all(outside_secret, "KEEP_ME_SAFE", 12, 0644);

    /* Pre-populate root with a file symlink and a dir symlink pointing outside root */
    snprintf(p, sizeof(p), "%s/pre_file_sym", root);
    ASSERT_TRUE(symlink(outside_secret, p) == 0);
    snprintf(p, sizeof(p), "%s/pre_dir_sym", root);
    ASSERT_TRUE(symlink(outside, p) == 0);

    bytebuf_t tar;
    bb_init(&tar);
    /* Regular file overwriting pre-existing symlink must unlink it, never follow */
    tar_add_file_str(&tar, "pre_file_sym", "local-replaced", 0644);
    /* Writing through pre-existing dir symlink to outside must be rejected */
    tar_add_file_str(&tar, "pre_dir_sym/pwn.txt", "escaped", 0644);
    /* Directory overwriting pre-existing dir symlink must unlink it, not chmod outside */
    tar_add_dir(&tar, "pre_dir_sym", 0755);
    tar_add_file_str(&tar, "pre_dir_sym/now_local.txt", "safe-local", 0644);
    tar_add_eof(&tar);
    write_tar_as_zst(arc, &tar);
    bb_free(&tar);

    ASSERT_EQ_INT(FEATHER_EXTRACT_OK, feather_extract_zstd_tar(arc, root, NULL, NULL, err, sizeof(err)));

    char *s = read_file_all(outside_secret, NULL);
    ASSERT_TRUE(s != NULL && strcmp(s, "KEEP_ME_SAFE") == 0);
    free(s);

    snprintf(p, sizeof(p), "%s/pwn.txt", outside);
    ASSERT_TRUE(!file_exists_lstat(p));

    struct stat st;
    snprintf(p, sizeof(p), "%s/pre_file_sym", root);
    ASSERT_TRUE(lstat(p, &st) == 0 && S_ISREG(st.st_mode));
    s = read_file_all(p, NULL);
    ASSERT_TRUE(s != NULL && strcmp(s, "local-replaced") == 0);
    free(s);

    snprintf(p, sizeof(p), "%s/pre_dir_sym/now_local.txt", root);
    s = read_file_all(p, NULL);
    ASSERT_TRUE(s != NULL && strcmp(s, "safe-local") == 0);
    free(s);

    rm_rf_test(tmp);
}

/* Test 17: PAX size before GNU longname and dir/file conflict */

static void test_pax_size_before_gnu_longname_and_dir_file_conflict(void) {
    char tmp[256], arc[512], root[512], p[1024], err[256];
    make_temp_dir(tmp, sizeof(tmp));

    /* 1. PAX 'x' setting size=70000 (> 65536) followed by GNU 'L' longname + regular file */
    {
        snprintf(arc, sizeof(arc), "%s/pax_plus_l.tar.zst", tmp);
        snprintf(root, sizeof(root), "%s/r_pax_l", tmp);

        char long_name[170];
        snprintf(long_name, sizeof(long_name),
                 "pax_gnu_combo_0123456789/seg_abcdefghij/seg_klmnopqrst/"
                 "seg_uvwxyz0123/long_payload_file_with_pax_size_over_64k_0123456789.bin");

        const size_t payload_sz = 70000u;
        uint8_t *payload = (uint8_t *)malloc(payload_sz);
        ASSERT_TRUE(payload != NULL);
        for (size_t i = 0; i < payload_sz; i++) payload[i] = (uint8_t)((i * 19u + 7u) & 0xFFu);

        bytebuf_t tar, pax;
        bb_init(&tar);
        bb_init(&pax);
        tar_add_pax_kv(&pax, "size", "70000", 5);
        tar_add_raw_entry(&tar, "PaxHeader", 'x', pax.data, pax.len, 0644, NULL, NULL);
        bb_free(&pax);

        /* GNU 'L' follows PAX 'x': MUST read its own hdr_size, NOT pending pax_size=70000! */
        tar_add_raw_entry(&tar, "././@LongLink", 'L', long_name, strlen(long_name) + 1u, 0644, NULL, NULL);

        uint8_t hdr[512];
        tar_build_header(hdr, "placeholder", '0', 0, 0644, NULL, NULL);
        bb_append(&tar, hdr, 512);
        bb_append(&tar, payload, payload_sz);
        size_t rem = payload_sz % 512u;
        if (rem != 0) bb_append_zeros(&tar, 512u - rem);
        tar_add_eof(&tar);
        write_tar_as_zst(arc, &tar);
        bb_free(&tar);

        int rc = feather_extract_zstd_tar(arc, root, NULL, NULL, err, sizeof(err));
        if (rc != FEATHER_EXTRACT_OK) fprintf(stderr, "pax+L err=%s\n", err);
        ASSERT_EQ_INT(FEATHER_EXTRACT_OK, rc);

        snprintf(p, sizeof(p), "%s/%s", root, long_name);
        size_t got_sz = 0;
        char *got = read_file_all(p, &got_sz);
        ASSERT_TRUE(got != NULL && got_sz == payload_sz);
        ASSERT_TRUE(memcmp(got, payload, payload_sz) == 0);
        free(got);
        free(payload);
    }

    /* 2. In-flight small file 'conflict_node' followed immediately by 'conflict_node/child.txt' */
    {
        snprintf(arc, sizeof(arc), "%s/dir_file_conflict.tar.zst", tmp);
        snprintf(root, sizeof(root), "%s/r_conflict", tmp);

        bytebuf_t tar;
        bb_init(&tar);
        tar_add_file_str(&tar, "conflict_node", "i-am-a-regular-file", 0644);
        tar_add_file_str(&tar, "conflict_node/child.txt", "impossible-child", 0644);
        tar_add_eof(&tar);
        write_tar_as_zst(arc, &tar);
        bb_free(&tar);

        int rc = feather_extract_zstd_tar(arc, root, NULL, NULL, err, sizeof(err));
        ASSERT_EQ_INT(FEATHER_EXTRACT_ERR_IO, rc);
    }

    rm_rf_test(tmp);
}

/* Test 18: Read-only 0555 dir replacement, SUID modes, and strict PAX size */

static void test_readonly_0555_dir_replacement_suid_modes_and_strict_pax_size(void) {
    char tmp[256], arc[512], root[512], p[1024], err[256];
    make_temp_dir(tmp, sizeof(tmp));

    /* (a) Replacing pre-existing nested 0555 read-only directories via delete_path_safely() */
    {
        snprintf(arc, sizeof(arc), "%s/ro555.tar.zst", tmp);
        snprintf(root, sizeof(root), "%s/r_ro555", tmp);
        ASSERT_TRUE(mkdir(root, 0755) == 0);

        char ro_dir[768], ro_sub[896], ro_sym_dir[768];
        snprintf(ro_dir, sizeof(ro_dir), "%s/ro_dir", root);
        snprintf(ro_sub, sizeof(ro_sub), "%s/nested", ro_dir);
        snprintf(ro_sym_dir, sizeof(ro_sym_dir), "%s/ro_sym_dir", root);
        ASSERT_TRUE(mkdir(ro_dir, 0755) == 0);
        ASSERT_TRUE(mkdir(ro_sub, 0755) == 0);
        ASSERT_TRUE(mkdir(ro_sym_dir, 0755) == 0);

        snprintf(p, sizeof(p), "%s/top.txt", ro_dir);
        write_file_all(p, "old-top", 7, 0444);
        snprintf(p, sizeof(p), "%s/deep.txt", ro_sub);
        write_file_all(p, "old-deep", 8, 0444);
        snprintf(p, sizeof(p), "%s/inside.txt", ro_sym_dir);
        write_file_all(p, "old-inside", 10, 0444);

        ASSERT_TRUE(chmod(ro_sub, 0555) == 0);
        ASSERT_TRUE(chmod(ro_dir, 0555) == 0);
        ASSERT_TRUE(chmod(ro_sym_dir, 0555) == 0);

        bytebuf_t tar;
        bb_init(&tar);
        tar_add_file_str(&tar, "ro_dir", "replaced-readonly-dir", 0644);
        tar_add_symlink(&tar, "ro_sym_dir", "ro_dir");
        tar_add_eof(&tar);
        write_tar_as_zst(arc, &tar);
        bb_free(&tar);

        int rc = feather_extract_zstd_tar(arc, root, NULL, NULL, err, sizeof(err));
        if (rc != FEATHER_EXTRACT_OK) fprintf(stderr, "ro555 err=%s\n", err);
        ASSERT_EQ_INT(FEATHER_EXTRACT_OK, rc);

        struct stat st;
        ASSERT_TRUE(lstat(ro_dir, &st) == 0 && S_ISREG(st.st_mode));
        char *got = read_file_all(ro_dir, NULL);
        ASSERT_TRUE(got != NULL && strcmp(got, "replaced-readonly-dir") == 0);
        free(got);

        ASSERT_TRUE(lstat(ro_sym_dir, &st) == 0 && S_ISLNK(st.st_mode));
    }

    /* (b) SUID/SGID mode bits (04755/02755) preserve executable permission bits under restrictive umask */
    {
        snprintf(arc, sizeof(arc), "%s/suid.tar.zst", tmp);
        snprintf(root, sizeof(root), "%s/r_suid", tmp);

        const size_t large_sz = 300u * 1024u;
        uint8_t *large_data = (uint8_t *)malloc(large_sz);
        ASSERT_TRUE(large_data != NULL);
        memset(large_data, 0xAB, large_sz);

        bytebuf_t tar;
        bb_init(&tar);
        tar_add_dir(&tar, "usr/bin", 0755);
        tar_add_dir(&tar, "var/sgid_dir", 02755);
        tar_add_file_str(&tar, "usr/bin/passwd", "#!/bin/sh\necho ok\n", 04755);
        tar_add_file(&tar, "usr/bin/large_sgid", large_data, large_sz, 02755);
        tar_add_hardlink(&tar, "usr/bin/passwd_hl", "usr/bin/passwd", 0);
        tar_add_eof(&tar);
        write_tar_as_zst(arc, &tar);
        bb_free(&tar);
        free(large_data);

        mode_t prev_umask = umask(0077);
        int rc = feather_extract_zstd_tar(arc, root, NULL, NULL, err, sizeof(err));
        umask(prev_umask);
        if (rc != FEATHER_EXTRACT_OK) fprintf(stderr, "suid err=%s\n", err);
        ASSERT_EQ_INT(FEATHER_EXTRACT_OK, rc);

        struct stat st;
        snprintf(p, sizeof(p), "%s/usr/bin/passwd", root);
        ASSERT_TRUE(lstat(p, &st) == 0 && S_ISREG(st.st_mode));
        ASSERT_EQ_INT(0755, (int)(st.st_mode & 0777));

        snprintf(p, sizeof(p), "%s/usr/bin/large_sgid", root);
        ASSERT_TRUE(lstat(p, &st) == 0 && S_ISREG(st.st_mode));
        ASSERT_EQ_INT(0755, (int)(st.st_mode & 0777));

        snprintf(p, sizeof(p), "%s/usr/bin/passwd_hl", root);
        ASSERT_TRUE(lstat(p, &st) == 0 && S_ISREG(st.st_mode));
        ASSERT_EQ_INT(0755, (int)(st.st_mode & 0777));

        snprintf(p, sizeof(p), "%s/var/sgid_dir", root);
        ASSERT_TRUE(lstat(p, &st) == 0 && S_ISDIR(st.st_mode));
        ASSERT_EQ_INT(0755, (int)(st.st_mode & 0777));
    }

    /* (c) Strict PAX size= validation rejects malformed, empty, negative, and overflowing values */
    {
        static const char *kBadSizes[] = {
            "notanumber",
            "",
            "-5",
            "123abc",
            "99999999999999999999999999999",
            "9223372036854775807",
        };
        for (size_t i = 0; i < sizeof(kBadSizes) / sizeof(kBadSizes[0]); i++) {
            snprintf(arc, sizeof(arc), "%s/bad_pax_size_%zu.tar.zst", tmp, i);
            snprintf(root, sizeof(root), "%s/r_bad_pax_%zu", tmp, i);

            bytebuf_t tar, pax;
            bb_init(&tar);
            bb_init(&pax);
            tar_add_pax_kv(&pax, "size", kBadSizes[i], strlen(kBadSizes[i]));
            tar_add_raw_entry(&tar, "PaxHeader", 'x', pax.data, pax.len, 0644, NULL, NULL);
            bb_free(&pax);
            tar_add_file_str(&tar, "file.txt", "data", 0644);
            tar_add_eof(&tar);
            write_tar_as_zst(arc, &tar);
            bb_free(&tar);

            err[0] = '\0';
            int rc = feather_extract_zstd_tar(arc, root, NULL, NULL, err, sizeof(err));
            ASSERT_EQ_INT(FEATHER_EXTRACT_ERR_TAR, rc);
            ASSERT_TRUE(err[0] != '\0');
        }
    }

    rm_rf_test(tmp);
}

/* Test 20: FIPS 180-4 SHA-256 known-answer vectors and multi-chunk streaming */

static void compute_sha256_hex_buf(const void *data, size_t len, char out_hex[65]) {
    feather_sha256_ctx_t ctx;
    uint8_t digest[32];
    feather_sha256_init(&ctx);
    feather_sha256_update(&ctx, data, len);
    feather_sha256_final(&ctx, digest);
    feather_sha256_to_hex(digest, out_hex);
}

static void compute_sha256_hex_file(const char *path, char out_hex[65]) {
    size_t sz = 0;
    char *raw = read_file_all(path, &sz);
    ASSERT_TRUE(raw != NULL);
    compute_sha256_hex_buf(raw, sz, out_hex);
    free(raw);
}

static void test_sha256_fips_180_4_vectors(void) {
    char hex[65];

    /* 1. Empty string "" */
    compute_sha256_hex_buf("", 0u, hex);
    ASSERT_TRUE(strcmp(hex, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855") == 0);

    /* 2. NIST "abc" */
    compute_sha256_hex_buf("abc", 3u, hex);
    ASSERT_TRUE(strcmp(hex, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad") == 0);

    /* 3. NIST 448-bit (56-byte) two-block boundary vector */
    static const char kNist56[] = "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq";
    compute_sha256_hex_buf(kNist56, strlen(kNist56), hex);
    ASSERT_TRUE(strcmp(hex, "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1") == 0);

    /* 4. NIST 896-bit (112-byte) multi-block vector */
    static const char kNist112[] =
        "abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmno"
        "ijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu";
    compute_sha256_hex_buf(kNist112, strlen(kNist112), hex);
    ASSERT_TRUE(strcmp(hex, "cf5b16a778af8380036ce59e7b0492370b249b11e8f07a51afac45037afee9d1") == 0);

    /* 5. Exact padding boundary lengths: 55, 56, 63, 64, 65 bytes of 'a' */
    char a65[65];
    memset(a65, 'a', sizeof(a65));
    compute_sha256_hex_buf(a65, 55u, hex);
    ASSERT_TRUE(strcmp(hex, "9f4390f8d30c2dd92ec9f095b65e2b9ae9b0a925a5258e241c9f1e910f734318") == 0);
    compute_sha256_hex_buf(a65, 56u, hex);
    ASSERT_TRUE(strcmp(hex, "b35439a4ac6f0948b6d6f9e3c6af0f5f590ce20f1bde7090ef7970686ec6738a") == 0);
    compute_sha256_hex_buf(a65, 63u, hex);
    ASSERT_TRUE(strcmp(hex, "7d3e74a05d7db15bce4ad9ec0658ea98e3f06eeecf16b4c6fff2da457ddc2f34") == 0);
    compute_sha256_hex_buf(a65, 64u, hex);
    ASSERT_TRUE(strcmp(hex, "ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb") == 0);
    compute_sha256_hex_buf(a65, 65u, hex);
    ASSERT_TRUE(strcmp(hex, "635361c48bb9eab14198e76ea8ab7f1a41685d6ad62aa9146d301d4f17eb0ae0") == 0);

    /* 6. NIST 1,000,000 repetitions of 'a' (single shot + irregular multi-chunk streaming) */
    const size_t one_million = 1000000u;
    uint8_t *million_a = (uint8_t *)malloc(one_million);
    ASSERT_TRUE(million_a != NULL);
    memset(million_a, 'a', one_million);

    compute_sha256_hex_buf(million_a, one_million, hex);
    ASSERT_TRUE(strcmp(hex, "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0") == 0);

    static const size_t kChunkSchedule[] = { 1u, 3u, 7u, 13u, 55u, 56u, 63u, 64u, 65u, 127u, 131u, 4093u };
    feather_sha256_ctx_t stream_ctx;
    feather_sha256_init(&stream_ctx);
    size_t off = 0;
    size_t sched_idx = 0;
    while (off < one_million) {
        size_t take = kChunkSchedule[sched_idx % (sizeof(kChunkSchedule) / sizeof(kChunkSchedule[0]))];
        if (take > one_million - off) {
            take = one_million - off;
        }
        feather_sha256_update(&stream_ctx, million_a + off, take);
        off += take;
        sched_idx++;
    }
    uint8_t stream_digest[32];
    feather_sha256_final(&stream_ctx, stream_digest);
    feather_sha256_to_hex(stream_digest, hex);
    ASSERT_TRUE(strcmp(hex, "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0") == 0);

    free(million_a);
}

/* Test 21: Fused streaming SHA-256 verification, invalid hex, and trailing bytes */

static void test_fused_sha256_verification_and_trailing_bytes(void) {
    char tmp[256], arc[512], root[512], err[384], expected_hex[65], upper_hex[65];
    make_temp_dir(tmp, sizeof(tmp));
    snprintf(arc, sizeof(arc), "%s/verified.tar.zst", tmp);

    /* Build realistic archive with extra trailing tar zero-padding after EOF blocks */
    bytebuf_t tar;
    bb_init(&tar);
    tar_add_dir(&tar, "opt", 0755);
    tar_add_file_str(&tar, "opt/hello.txt", "fused-sha256-payload", 0644);
    tar_add_eof(&tar);
    bb_append_zeros(&tar, 64u * 1024u); /* trailing tar padding after EOF */
    write_tar_as_zst(arc, &tar);
    bb_free(&tar);

    compute_sha256_hex_file(arc, expected_hex);
    for (size_t i = 0; i < 64u; i++) {
        char c = expected_hex[i];
        upper_hex[i] = (c >= 'a' && c <= 'f') ? (char)(c - 'a' + 'A') : c;
    }
    upper_hex[64] = '\0';

    /* 1. Unverified extraction still computes exact lowercase SHA-256 and elapsed_ms */
    {
        snprintf(root, sizeof(root), "%s/r_unverified", tmp);
        feather_extract_stats_t stats;
        int rc = feather_extract_zstd_tar(arc, root, NULL, &stats, err, sizeof(err));
        ASSERT_EQ_INT(FEATHER_EXTRACT_OK, rc);
        ASSERT_TRUE(strcmp(stats.computed_sha256, expected_hex) == 0);
        ASSERT_TRUE(stats.bytes_read > 0);
        ASSERT_TRUE(stats.uncompressed_bytes > 64u * 1024u);
        ASSERT_EQ_INT(2, stats.entries_extracted);
    }

    /* 2. Exact lowercase expected_sha256_hex succeeds */
    {
        snprintf(root, sizeof(root), "%s/r_lower", tmp);
        feather_extract_options_t opts = {
            .worker_threads = 2,
            .progress_interval_bytes = 0,
            .progress_cb = NULL,
            .progress_user_data = NULL,
            .expected_sha256_hex = expected_hex
        };
        feather_extract_stats_t stats;
        int rc = feather_extract_zstd_tar(arc, root, &opts, &stats, err, sizeof(err));
        ASSERT_EQ_INT(FEATHER_EXTRACT_OK, rc);
        ASSERT_TRUE(strcmp(stats.computed_sha256, expected_hex) == 0);
    }

    /* 3. Case-insensitive UPPERCASE expected_sha256_hex succeeds, computed_sha256 stays lowercase */
    {
        snprintf(root, sizeof(root), "%s/r_upper", tmp);
        feather_extract_options_t opts = {
            .worker_threads = 2,
            .progress_interval_bytes = 0,
            .progress_cb = NULL,
            .progress_user_data = NULL,
            .expected_sha256_hex = upper_hex
        };
        feather_extract_stats_t stats;
        int rc = feather_extract_zstd_tar(arc, root, &opts, &stats, err, sizeof(err));
        ASSERT_EQ_INT(FEATHER_EXTRACT_OK, rc);
        ASSERT_TRUE(strcmp(stats.computed_sha256, expected_hex) == 0);
    }

    /* 4. Single-nibble mismatch (both last char and first char) returns FEATHER_EXTRACT_ERR_CHECKSUM */
    {
        char wrong_last[65];
        memcpy(wrong_last, expected_hex, 65);
        wrong_last[63] = (wrong_last[63] == '0') ? '1' : '0';

        snprintf(root, sizeof(root), "%s/r_mismatch_last", tmp);
        feather_extract_options_t opts = {
            .worker_threads = 2,
            .expected_sha256_hex = wrong_last
        };
        feather_extract_stats_t stats;
        int rc = feather_extract_zstd_tar(arc, root, &opts, &stats, err, sizeof(err));
        ASSERT_EQ_INT(FEATHER_EXTRACT_ERR_CHECKSUM, rc);
        ASSERT_TRUE(strstr(err, "SHA-256 mismatch") != NULL);
        ASSERT_TRUE(strstr(err, wrong_last) != NULL);
        ASSERT_TRUE(strstr(err, expected_hex) != NULL);
        ASSERT_TRUE(strcmp(stats.computed_sha256, expected_hex) == 0);

        char wrong_first[65];
        memcpy(wrong_first, expected_hex, 65);
        wrong_first[0] = (wrong_first[0] == 'a') ? 'b' : 'a';
        opts.expected_sha256_hex = wrong_first;
        snprintf(root, sizeof(root), "%s/r_mismatch_first", tmp);
        rc = feather_extract_zstd_tar(arc, root, &opts, &stats, err, sizeof(err));
        ASSERT_EQ_INT(FEATHER_EXTRACT_ERR_CHECKSUM, rc);
        ASSERT_TRUE(strstr(err, "SHA-256 mismatch") != NULL);
    }

    /* 5. Malformed expected_sha256_hex rejected upfront with FEATHER_EXTRACT_ERR_INVALID_ARG */
    {
        static const char *kBadHex[] = {
            "",
            "abc",
            "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcde",     /* 63 chars */
            "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0",   /* 65 chars */
            "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdeg",    /* non-hex 'g' */
            "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcde "     /* trailing space */
        };
        for (size_t i = 0; i < sizeof(kBadHex) / sizeof(kBadHex[0]); i++) {
            snprintf(root, sizeof(root), "%s/r_badhex_%zu", tmp, i);
            feather_extract_options_t opts = { .expected_sha256_hex = kBadHex[i] };
            int rc = feather_extract_zstd_tar(arc, root, &opts, NULL, err, sizeof(err));
            ASSERT_EQ_INT(FEATHER_EXTRACT_ERR_INVALID_ARG, rc);
            ASSERT_TRUE(!file_exists_lstat(root));
        }
    }

    /* 6. Valid Zstd skippable frame appended after tar frame: full-file SHA-256 includes trailing frame */
    {
        char skip_arc[512], skip_hex[65];
        snprintf(skip_arc, sizeof(skip_arc), "%s/with_skippable.tar.zst", tmp);

        size_t base_sz = 0;
        char *base_raw = read_file_all(arc, &base_sz);
        ASSERT_TRUE(base_raw != NULL);

        bytebuf_t combined;
        bb_init(&combined);
        bb_append(&combined, base_raw, base_sz);
        free(base_raw);
        /* RFC 8878 Zstd skippable frame: magic 0x184D2A50 (LE) + size 16 (LE) + 16 payload bytes */
        static const uint8_t kSkipFrame[24] = {
            0x50, 0x2A, 0x4D, 0x18,
            0x10, 0x00, 0x00, 0x00,
            'F', 'E', 'A', 'T', 'H', 'E', 'R', '-', 'T', 'R', 'A', 'I', 'L', 'E', 'R', '!'
        };
        bb_append(&combined, kSkipFrame, sizeof(kSkipFrame));
        write_file_all(skip_arc, combined.data, combined.len, 0644);
        bb_free(&combined);

        compute_sha256_hex_file(skip_arc, skip_hex);
        ASSERT_TRUE(strcmp(skip_hex, expected_hex) != 0);

        /* Passing pre-trailer hash MUST fail with FEATHER_EXTRACT_ERR_CHECKSUM */
        snprintf(root, sizeof(root), "%s/r_skip_fail", tmp);
        feather_extract_options_t opts_old = { .expected_sha256_hex = expected_hex };
        feather_extract_stats_t stats;
        int rc = feather_extract_zstd_tar(skip_arc, root, &opts_old, &stats, err, sizeof(err));
        ASSERT_EQ_INT(FEATHER_EXTRACT_ERR_CHECKSUM, rc);
        ASSERT_TRUE(strcmp(stats.computed_sha256, skip_hex) == 0);

        /* Passing exact full-file hash (including skippable trailer) MUST succeed */
        snprintf(root, sizeof(root), "%s/r_skip_ok", tmp);
        feather_extract_options_t opts_full = { .expected_sha256_hex = skip_hex };
        rc = feather_extract_zstd_tar(skip_arc, root, &opts_full, &stats, err, sizeof(err));
        ASSERT_EQ_INT(FEATHER_EXTRACT_OK, rc);
        ASSERT_TRUE(strcmp(stats.computed_sha256, skip_hex) == 0);
    }

    /* 7. Trailing non-Zstd garbage bytes after valid frame MUST fail cleanly */
    {
        char junk_arc[512];
        snprintf(junk_arc, sizeof(junk_arc), "%s/with_junk.tar.zst", tmp);

        size_t base_sz = 0;
        char *base_raw = read_file_all(arc, &base_sz);
        ASSERT_TRUE(base_raw != NULL);
        bytebuf_t combined;
        bb_init(&combined);
        bb_append(&combined, base_raw, base_sz);
        free(base_raw);
        static const uint8_t kJunk[8] = { 0xDE, 0xAD, 0xBE, 0xEF, 0x01, 0x02, 0x03, 0x04 };
        bb_append(&combined, kJunk, sizeof(kJunk));
        write_file_all(junk_arc, combined.data, combined.len, 0644);
        bb_free(&combined);

        snprintf(root, sizeof(root), "%s/r_junk", tmp);
        feather_extract_options_t opts = { .expected_sha256_hex = expected_hex };
        int rc = feather_extract_zstd_tar(junk_arc, root, &opts, NULL, err, sizeof(err));
        ASSERT_EQ_INT(FEATHER_EXTRACT_ERR_ZSTD, rc);
    }

    rm_rf_test(tmp);
}

/* Test 22: Schema-2 two-layer sequential extraction (base + engine overlay) */

static void test_schema2_two_layer_extraction(void) {
    char tmp[256], base_arc[512], engine_arc[512], root[512], p[1024], err[384];
    char base_sha[65], engine_sha[65];
    make_temp_dir(tmp, sizeof(tmp));
    snprintf(base_arc, sizeof(base_arc), "%s/base-arm64-v8a.tar.zst", tmp);
    snprintf(engine_arc, sizeof(engine_arc), "%s/engine-arm64-v8a.tar.zst", tmp);
    snprintf(root, sizeof(root), "%s/rootfs.staging", tmp);

    /* Layer 1: Base OS + Node + usr-merge symlinks + preexisting files/ro dirs */
    {
        bytebuf_t tar;
        bb_init(&tar);
        tar_add_dir(&tar, "usr", 0755);
        tar_add_dir(&tar, "usr/lib", 0755);
        tar_add_dir(&tar, "usr/bin", 0755);
        tar_add_dir(&tar, "usr/local", 0755);
        tar_add_dir(&tar, "usr/local/bin", 0755);
        tar_add_dir(&tar, "opt", 0755);
        tar_add_dir(&tar, "etc", 0755);
        tar_add_symlink(&tar, "lib", "usr/lib");
        tar_add_symlink(&tar, "bin", "usr/bin");
        tar_add_file_str(&tar, "usr/lib/libc.so.6", "BASE-LIBC", 0755);
        tar_add_file_str(&tar, "usr/bin/node", "#!/bin/sh\necho v24.22.1\n", 0755);
        tar_add_file_str(&tar, "etc/ca-certificates.crt", "BASE-CERTS", 0644);
        /* Preexisting files & 0555 directories that Layer 2 will overlay/replace */
        tar_add_dir(&tar, "opt/dsh", 0755);
        tar_add_file_str(&tar, "opt/dsh/version.txt", "old-r16", 0644);
        tar_add_dir(&tar, "opt/dsh/stale_dir", 0555);
        tar_add_file_str(&tar, "opt/dsh/stale_dir/old.txt", "stale", 0444);
        tar_add_file_str(&tar, "usr/local/bin/dsh", "old-dsh-launcher", 0755);
        tar_add_dir(&tar, "usr/share/ro_plugins", 0555);
        tar_add_file_str(&tar, "usr/share/ro_plugins/base.json", "{\"layer\":1}", 0444);
        tar_add_eof(&tar);
        write_tar_as_zst(base_arc, &tar);
        bb_free(&tar);
    }

    /* Layer 2: Engine overlay (/opt/dsh, /opt/dsh-go, /usr/local/bin/dsh, usr-merge lib/ file, 300 small files + 1 large file) */
    const size_t large_sz = 300u * 1024u;
    uint8_t *large_bin = (uint8_t *)malloc(large_sz);
    ASSERT_TRUE(large_bin != NULL);
    for (size_t i = 0; i < large_sz; i++) {
        large_bin[i] = (((i >> 12u) & 3u) == 3u) ? 0u : (uint8_t)((i * 29u + 7u) & 0xFFu);
    }

    {
        bytebuf_t tar;
        bb_init(&tar);
        tar_add_dir(&tar, "opt", 0755);
        tar_add_dir(&tar, "opt/dsh", 0755);
        tar_add_dir(&tar, "opt/dsh-go", 0755);
        tar_add_dir(&tar, "usr", 0755);
        tar_add_dir(&tar, "usr/local", 0755);
        tar_add_dir(&tar, "usr/local/bin", 0755);
        tar_add_file_str(&tar, "opt/dsh/version.txt", "new-r17", 0644);
        tar_add_file_str(&tar, "opt/dsh/stale_dir", "replaced-with-file", 0644);
        tar_add_file_str(&tar, "opt/dsh/boot-cache.mjs", "export const boot = true;\n", 0644);
        tar_add_file(&tar, "opt/dsh-go/dsh-engine", large_bin, large_sz, 0755);
        tar_add_symlink(&tar, "usr/local/bin/dsh", "../../opt/dsh-go/dsh-engine");
        /* Write through preexisting Layer-1 usr-merge symlink `lib -> usr/lib` */
        tar_add_file_str(&tar, "lib/libengine_addon.so", "ENGINE-ADDON", 0755);
        /* Write inside preexisting 0555 read-only dir from Layer 1 */
        tar_add_file_str(&tar, "usr/share/ro_plugins/engine.json", "{\"layer\":2}", 0644);
        /* 300 parallel small files inside /opt/dsh/node_modules */
        for (int i = 0; i < 300; i++) {
            char name[96], body[64];
            snprintf(name, sizeof(name), "opt/dsh/node_modules/pkg_%02d/mod_%03d.mjs", i % 20, i);
            snprintf(body, sizeof(body), "export const id = %d;\n", i);
            tar_add_file_str(&tar, name, body, 0644);
        }
        tar_add_eof(&tar);
        write_tar_as_zst(engine_arc, &tar);
        bb_free(&tar);
    }

    compute_sha256_hex_file(base_arc, base_sha);
    compute_sha256_hex_file(engine_arc, engine_sha);

    /* Step 1: Extract base layer with fused SHA-256 verification */
    feather_extract_options_t base_opts = {
        .worker_threads = 4,
        .expected_sha256_hex = base_sha
    };
    feather_extract_stats_t base_stats;
    int rc = feather_extract_zstd_tar(base_arc, root, &base_opts, &base_stats, err, sizeof(err));
    if (rc != FEATHER_EXTRACT_OK) fprintf(stderr, "schema2 base err=%s\n", err);
    ASSERT_EQ_INT(FEATHER_EXTRACT_OK, rc);
    ASSERT_TRUE(strcmp(base_stats.computed_sha256, base_sha) == 0);

    /* Step 2: Extract engine layer into the SAME staging root with fused SHA-256 verification */
    feather_extract_options_t engine_opts = {
        .worker_threads = 6,
        .expected_sha256_hex = engine_sha
    };
    feather_extract_stats_t engine_stats;
    rc = feather_extract_zstd_tar(engine_arc, root, &engine_opts, &engine_stats, err, sizeof(err));
    if (rc != FEATHER_EXTRACT_OK) fprintf(stderr, "schema2 engine err=%s\n", err);
    ASSERT_EQ_INT(FEATHER_EXTRACT_OK, rc);
    ASSERT_TRUE(strcmp(engine_stats.computed_sha256, engine_sha) == 0);

    /* Verify Layer 1 files & usr-merge symlinks survived intact */
    struct stat st;
    snprintf(p, sizeof(p), "%s/lib", root);
    ASSERT_TRUE(lstat(p, &st) == 0 && S_ISLNK(st.st_mode));
    snprintf(p, sizeof(p), "%s/bin", root);
    ASSERT_TRUE(lstat(p, &st) == 0 && S_ISLNK(st.st_mode));

    char *s;
    snprintf(p, sizeof(p), "%s/usr/lib/libc.so.6", root);
    s = read_file_all(p, NULL);
    ASSERT_TRUE(s != NULL && strcmp(s, "BASE-LIBC") == 0);
    free(s);

    snprintf(p, sizeof(p), "%s/etc/ca-certificates.crt", root);
    s = read_file_all(p, NULL);
    ASSERT_TRUE(s != NULL && strcmp(s, "BASE-CERTS") == 0);
    free(s);

    /* Verify Layer 2 overwrites, dir->file replacement, symlink replacement, and usr-merge resolution */
    snprintf(p, sizeof(p), "%s/opt/dsh/version.txt", root);
    s = read_file_all(p, NULL);
    ASSERT_TRUE(s != NULL && strcmp(s, "new-r17") == 0);
    free(s);

    snprintf(p, sizeof(p), "%s/opt/dsh/stale_dir", root);
    ASSERT_TRUE(lstat(p, &st) == 0 && S_ISREG(st.st_mode));
    s = read_file_all(p, NULL);
    ASSERT_TRUE(s != NULL && strcmp(s, "replaced-with-file") == 0);
    free(s);

    snprintf(p, sizeof(p), "%s/usr/local/bin/dsh", root);
    ASSERT_TRUE(lstat(p, &st) == 0 && S_ISLNK(st.st_mode));
    char link_target[256];
    ssize_t ln = readlink(p, link_target, sizeof(link_target) - 1u);
    ASSERT_TRUE(ln > 0);
    link_target[ln] = '\0';
    ASSERT_TRUE(strcmp(link_target, "../../opt/dsh-go/dsh-engine") == 0);

    snprintf(p, sizeof(p), "%s/usr/lib/libengine_addon.so", root);
    s = read_file_all(p, NULL);
    ASSERT_TRUE(s != NULL && strcmp(s, "ENGINE-ADDON") == 0);
    free(s);

    snprintf(p, sizeof(p), "%s/opt/dsh-go/dsh-engine", root);
    size_t got_large_sz = 0;
    s = read_file_all(p, &got_large_sz);
    ASSERT_TRUE(s != NULL && got_large_sz == large_sz && memcmp(s, large_bin, large_sz) == 0);
    free(s);

    /* Verify preexisting 0555 dir received Layer 2 file AND kept 0555 permissions */
    snprintf(p, sizeof(p), "%s/usr/share/ro_plugins/base.json", root);
    s = read_file_all(p, NULL);
    ASSERT_TRUE(s != NULL && strcmp(s, "{\"layer\":1}") == 0);
    free(s);
    snprintf(p, sizeof(p), "%s/usr/share/ro_plugins/engine.json", root);
    s = read_file_all(p, NULL);
    ASSERT_TRUE(s != NULL && strcmp(s, "{\"layer\":2}") == 0);
    free(s);
    snprintf(p, sizeof(p), "%s/usr/share/ro_plugins", root);
    ASSERT_TRUE(lstat(p, &st) == 0 && S_ISDIR(st.st_mode));
    ASSERT_EQ_INT(0555, (int)(st.st_mode & 0777));

    /* Verify all 300 parallel small files in Layer 2 */
    for (int i = 0; i < 300; i++) {
        char expected_body[64];
        snprintf(p, sizeof(p), "%s/opt/dsh/node_modules/pkg_%02d/mod_%03d.mjs", root, i % 20, i);
        snprintf(expected_body, sizeof(expected_body), "export const id = %d;\n", i);
        s = read_file_all(p, NULL);
        ASSERT_TRUE(s != NULL && strcmp(s, expected_body) == 0);
        free(s);
    }

    free(large_bin);
    rm_rf_test(tmp);
}

/* Test 23: Scalar reference vs dispatched SHA-256 and multi-MiB streaming */

static uint32_t ref_rotr32(uint32_t x, unsigned n) {
    return (x >> n) | (x << (32u - n));
}

static void ref_sha256_scalar(const uint8_t *data, size_t len, uint8_t out[32]) {
    static const uint32_t K[64] = {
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
    uint32_t st[8] = {
        0x6a09e667u, 0xbb67ae85u, 0x3c6ef372u, 0xa54ff53au,
        0x510e527fu, 0x9b05688cu, 0x1f83d9abu, 0x5be0cd19u
    };

    size_t total_blocks = (len + 9u + 63u) / 64u;
    uint64_t bit_len = (uint64_t)len * 8ULL;

    for (size_t blk = 0; blk < total_blocks; blk++) {
        uint8_t block[64];
        memset(block, 0, sizeof(block));
        size_t off = blk * 64u;
        if (off < len) {
            size_t take = len - off;
            if (take > 64u) take = 64u;
            memcpy(block, data + off, take);
            if (take < 64u) {
                block[take] = 0x80u;
            }
        } else if (off == len) {
            block[0] = 0x80u;
        }
        if (blk + 1u == total_blocks) {
            for (int i = 0; i < 8; i++) {
                block[56 + i] = (uint8_t)((bit_len >> (56 - i * 8)) & 0xFFu);
            }
        }
        uint32_t w[64];
        for (size_t i = 0; i < 16u; i++) {
            w[i] = ((uint32_t)block[i * 4u] << 24u) |
                   ((uint32_t)block[i * 4u + 1u] << 16u) |
                   ((uint32_t)block[i * 4u + 2u] << 8u) |
                   (uint32_t)block[i * 4u + 3u];
        }
        for (size_t i = 16u; i < 64u; i++) {
            uint32_t s0 = ref_rotr32(w[i - 15u], 7u) ^ ref_rotr32(w[i - 15u], 18u) ^ (w[i - 15u] >> 3u);
            uint32_t s1 = ref_rotr32(w[i - 2u], 17u) ^ ref_rotr32(w[i - 2u], 19u) ^ (w[i - 2u] >> 10u);
            w[i] = w[i - 16u] + s0 + w[i - 7u] + s1;
        }
        uint32_t a = st[0], b = st[1], c = st[2], d = st[3];
        uint32_t e = st[4], f = st[5], g = st[6], h = st[7];
        for (size_t i = 0; i < 64u; i++) {
            uint32_t S1 = ref_rotr32(e, 6u) ^ ref_rotr32(e, 11u) ^ ref_rotr32(e, 25u);
            uint32_t ch = (e & f) ^ ((~e) & g);
            uint32_t t1 = h + S1 + ch + K[i] + w[i];
            uint32_t S0 = ref_rotr32(a, 2u) ^ ref_rotr32(a, 13u) ^ ref_rotr32(a, 22u);
            uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
            uint32_t t2 = S0 + maj;
            h = g; g = f; f = e; e = d + t1;
            d = c; c = b; b = a; a = t1 + t2;
        }
        st[0] += a; st[1] += b; st[2] += c; st[3] += d;
        st[4] += e; st[5] += f; st[6] += g; st[7] += h;
    }

    for (size_t i = 0; i < 8u; i++) {
        out[i * 4u]      = (uint8_t)((st[i] >> 24u) & 0xFFu);
        out[i * 4u + 1u] = (uint8_t)((st[i] >> 16u) & 0xFFu);
        out[i * 4u + 2u] = (uint8_t)((st[i] >> 8u) & 0xFFu);
        out[i * 4u + 3u] = (uint8_t)(st[i] & 0xFFu);
    }
}

static void test_sha256_scalar_vs_dispatched_and_multimib_streaming(void) {
    /* 1. Every boundary length 0..260 at unaligned offsets (+0, +1, +3, +7) */
    uint8_t small_buf[272];
    for (size_t i = 0; i < sizeof(small_buf); i++) {
        small_buf[i] = (uint8_t)((i * 73u + 19u) ^ (i >> 2u));
    }
    static const size_t kAlignOffsets[] = { 0u, 1u, 3u, 7u };
    for (size_t a = 0; a < sizeof(kAlignOffsets) / sizeof(kAlignOffsets[0]); a++) {
        size_t off = kAlignOffsets[a];
        for (size_t len = 0; len <= 260u; len++) {
            uint8_t ref_digest[32], got_digest[32];
            ref_sha256_scalar(small_buf + off, len, ref_digest);

            feather_sha256_ctx_t ctx;
            feather_sha256_init(&ctx);
            feather_sha256_update(&ctx, small_buf + off, len);
            feather_sha256_final(&ctx, got_digest);
            ASSERT_TRUE(memcmp(ref_digest, got_digest, 32u) == 0);
        }
    }

    /* 2. Multi-MiB (~4 MiB + 137 B) single-shot + irregular streaming hash vs scalar reference */
    const size_t multi_len = 4u * 1024u * 1024u + 137u;
    uint8_t *big = (uint8_t *)malloc(multi_len + 8u);
    ASSERT_TRUE(big != NULL);
    uint64_t rng = 0x123456789ABCDEF0ULL;
    for (size_t i = 0; i < multi_len + 8u; i++) {
        rng = rng * 6364136223846793005ULL + 1442695040888963407ULL;
        big[i] = (uint8_t)(rng >> 56u);
    }

    const uint8_t *unaligned_big = big + 3u;
    uint8_t ref_big[32], oneshot_big[32], stream_big[32];
    ref_sha256_scalar(unaligned_big, multi_len, ref_big);

    feather_sha256_ctx_t ctx1;
    feather_sha256_init(&ctx1);
    feather_sha256_update(&ctx1, unaligned_big, multi_len);
    feather_sha256_final(&ctx1, oneshot_big);
    ASSERT_TRUE(memcmp(ref_big, oneshot_big, 32u) == 0);

    static const size_t kSteps[] = { 1u, 63u, 64u, 65u, 191u, 512u, 4093u, 65537u, 524288u };
    feather_sha256_ctx_t ctx2;
    feather_sha256_init(&ctx2);
    size_t pos = 0u, idx = 0u;
    while (pos < multi_len) {
        size_t take = kSteps[idx % (sizeof(kSteps) / sizeof(kSteps[0]))];
        if (take > multi_len - pos) take = multi_len - pos;
        feather_sha256_update(&ctx2, unaligned_big + pos, take);
        pos += take;
        idx++;
    }
    feather_sha256_final(&ctx2, stream_big);
    ASSERT_TRUE(memcmp(ref_big, stream_big, 32u) == 0);

    free(big);
}

/* Test 24: DirFD LRU cache stress, zero FD leaks, fresh-subtree layer-2, and fail-fast */

static int count_open_fds(void) {
    DIR *d = opendir("/proc/self/fd");
    if (d == NULL) {
        return -1;
    }
    int count = 0;
    struct dirent *ent;
    while ((ent = readdir(d)) != NULL) {
        if (ent->d_name[0] >= '0' && ent->d_name[0] <= '9') {
            count++;
        }
    }
    closedir(d);
    return count;
}

static void test_dirfd_lru_zero_fd_leak_fresh_subtree_and_early_failfast(void) {
    char tmp[256], arc1[512], arc2[512], root[512], outside[512], p[1024], err[384];
    make_temp_dir(tmp, sizeof(tmp));
    snprintf(arc1, sizeof(arc1), "%s/layer1.tar.zst", tmp);
    snprintf(arc2, sizeof(arc2), "%s/layer2.tar.zst", tmp);
    snprintf(root, sizeof(root), "%s/root", tmp);
    snprintf(outside, sizeof(outside), "%s/outside", tmp);
    ASSERT_TRUE(mkdir(root, 0755) == 0);
    ASSERT_TRUE(mkdir(outside, 0755) == 0);

    char outside_secret[1024];
    snprintf(outside_secret, sizeof(outside_secret), "%s/secret.txt", outside);
    write_file_all(outside_secret, "KEEP_OUTSIDE_INTACT", 19, 0644);

    int fds_before = count_open_fds();

    /* Layer 1: >100 directories (exceeds 64-entry DirFD LRU cap!) + pre-existing files & symlink */
    {
        bytebuf_t tar;
        bb_init(&tar);
        for (int d = 0; d < 110; d++) {
            char dname[64], fname[96];
            snprintf(dname, sizeof(dname), "lru/dir_%03d", d);
            tar_add_dir(&tar, dname, 0755);
            for (int f = 0; f < 4; f++) {
                snprintf(fname, sizeof(fname), "lru/dir_%03d/f_%d.txt", d, f);
                tar_add_file_str(&tar, fname, "l1-data", 0644);
            }
        }
        tar_add_dir(&tar, "shared", 0755);
        tar_add_file_str(&tar, "shared/existing.txt", "old-l1", 0644);
        tar_add_symlink(&tar, "shared/out_link", outside_secret);
        tar_add_eof(&tar);
        write_tar_as_zst(arc1, &tar);
        bb_free(&tar);
    }

    char sha1[65];
    compute_sha256_hex_file(arc1, sha1);
    feather_extract_options_t opts1 = { .worker_threads = 6, .expected_sha256_hex = sha1 };
    int rc = feather_extract_zstd_tar(arc1, root, &opts1, NULL, err, sizeof(err));
    if (rc != FEATHER_EXTRACT_OK) fprintf(stderr, "l1 err=%s\n", err);
    ASSERT_EQ_INT(FEATHER_EXTRACT_OK, rc);

    /* Layer 2 (non-fresh root!): tests fresh-subtree newly_created fast path + pre-existing overwrite + dir->symlink eviction */
    {
        bytebuf_t tar;
        bb_init(&tar);
        /* Existing dir: must still unlink pre-existing file & symlink without following outside */
        tar_add_file_str(&tar, "shared/existing.txt", "new-l2", 0644);
        tar_add_file_str(&tar, "shared/out_link", "replaced-locally", 0644);

        /* Brand-new subtree in Layer 2: parent dirs get DIR_FLAG_NEWLY_CREATED */
        tar_add_dir(&tar, "fresh_l2", 0755);
        for (int d = 0; d < 80; d++) {
            char dname[64], fname[96];
            snprintf(dname, sizeof(dname), "fresh_l2/sub_%03d", d);
            tar_add_dir(&tar, dname, 0755);
            for (int f = 0; f < 3; f++) {
                snprintf(fname, sizeof(fname), "fresh_l2/sub_%03d/item_%d.js", d, f);
                tar_add_file_str(&tar, fname, "fresh-js", 0644);
            }
        }
        /* Re-overwrite inside newly_created dir (added == 0 -> must still replace cleanly) */
        tar_add_file_str(&tar, "fresh_l2/sub_000/item_0.js", "overwritten-fresh-js", 0644);

        /* Replace a cached, newly_created directory with an outside symlink -> must evict dirfd + newly_created! */
        tar_add_symlink(&tar, "fresh_l2/sub_001", outside);
        tar_add_file_str(&tar, "fresh_l2/sub_001/escape_attempt.txt", "must-not-escape", 0644);

        tar_add_eof(&tar);
        write_tar_as_zst(arc2, &tar);
        bb_free(&tar);
    }

    char sha2[65];
    compute_sha256_hex_file(arc2, sha2);

    /* First verify early checksum fail-fast aborts cleanly with wrong SHA-256 and 0 FD leaks */
    {
        char bad_sha[65];
        memcpy(bad_sha, sha2, 65);
        bad_sha[0] = (bad_sha[0] == '0') ? '1' : '0';
        char fail_root[512];
        snprintf(fail_root, sizeof(fail_root), "%s/fail_fast_root", tmp);
        feather_extract_options_t bad_opts = { .worker_threads = 6, .expected_sha256_hex = bad_sha };
        rc = feather_extract_zstd_tar(arc2, fail_root, &bad_opts, NULL, err, sizeof(err));
        ASSERT_EQ_INT(FEATHER_EXTRACT_ERR_CHECKSUM, rc);
        rm_rf_test(fail_root);
    }

    /* Now extract Layer 2 with valid SHA-256 */
    feather_extract_options_t opts2 = { .worker_threads = 6, .expected_sha256_hex = sha2 };
    rc = feather_extract_zstd_tar(arc2, root, &opts2, NULL, err, sizeof(err));
    if (rc != FEATHER_EXTRACT_OK) fprintf(stderr, "l2 err=%s\n", err);
    ASSERT_EQ_INT(FEATHER_EXTRACT_OK, rc);

    /* Security & correctness assertions */
    char *s = read_file_all(outside_secret, NULL);
    ASSERT_TRUE(s != NULL && strcmp(s, "KEEP_OUTSIDE_INTACT") == 0);
    free(s);

    snprintf(p, sizeof(p), "%s/escape_attempt.txt", outside);
    ASSERT_TRUE(!file_exists_lstat(p));

    snprintf(p, sizeof(p), "%s/shared/existing.txt", root);
    s = read_file_all(p, NULL);
    ASSERT_TRUE(s != NULL && strcmp(s, "new-l2") == 0);
    free(s);

    struct stat st;
    snprintf(p, sizeof(p), "%s/shared/out_link", root);
    ASSERT_TRUE(lstat(p, &st) == 0 && S_ISREG(st.st_mode));
    s = read_file_all(p, NULL);
    ASSERT_TRUE(s != NULL && strcmp(s, "replaced-locally") == 0);
    free(s);

    snprintf(p, sizeof(p), "%s/fresh_l2/sub_000/item_0.js", root);
    s = read_file_all(p, NULL);
    ASSERT_TRUE(s != NULL && strcmp(s, "overwritten-fresh-js") == 0);
    free(s);

    snprintf(p, sizeof(p), "%s/fresh_l2/sub_079/item_2.js", root);
    s = read_file_all(p, NULL);
    ASSERT_TRUE(s != NULL && strcmp(s, "fresh-js") == 0);
    free(s);

    snprintf(p, sizeof(p), "%s/lru/dir_109/f_3.txt", root);
    s = read_file_all(p, NULL);
    ASSERT_TRUE(s != NULL && strcmp(s, "l1-data") == 0);
    free(s);

    /* Verify exact zero FD leak! */
    int fds_after = count_open_fds();
    if (fds_before >= 0 && fds_after >= 0) {
        ASSERT_EQ_INT(fds_before, fds_after);
    }

    rm_rf_test(tmp);
}

/* Test 25: RLIMIT_NOFILE EMFILE dirfd cache eviction stress with 0 FD leaks */
static void test_rlimit_nofile_emfile_dirfd_eviction(void) {
    char tmp[256];
    make_temp_dir(tmp, sizeof(tmp));

    char arc_empty[512], arc_mixed[512], root_empty[512], root_mixed[512];
    snprintf(arc_empty, sizeof(arc_empty), "%s/empty_dirs.tar.zst", tmp);
    snprintf(arc_mixed, sizeof(arc_mixed), "%s/mixed_dirs.tar.zst", tmp);
    snprintf(root_empty, sizeof(root_empty), "%s/root_empty", tmp);
    snprintf(root_mixed, sizeof(root_mixed), "%s/root_mixed", tmp);

    /* Archive 1: 80 distinct directories with 0-byte inline files (forces EMFILE inside dirfd_cache_get_or_open). */
    {
        bytebuf_t tar;
        bb_init(&tar);
        for (int d = 0; d < 80; d++) {
            char dname[64], fname[96];
            snprintf(dname, sizeof(dname), "emfile_d/sub_%03d", d);
            tar_add_dir(&tar, dname, 0755);
            snprintf(fname, sizeof(fname), "emfile_d/sub_%03d/empty.txt", d);
            tar_add_file(&tar, fname, NULL, 0, 0644);
        }
        tar_add_eof(&tar);
        write_tar_as_zst(arc_empty, &tar);
        bb_free(&tar);
    }

    /* Archive 2: 80 directories with tiny (<1 KiB) files & symlinks under tight RLIMIT_NOFILE + 4 workers. */
    {
        bytebuf_t tar;
        bb_init(&tar);
        for (int d = 0; d < 80; d++) {
            char dname[64], fname[96], lname[96];
            snprintf(dname, sizeof(dname), "tight_d/pkg_%03d", d);
            tar_add_dir(&tar, dname, 0755);
            snprintf(fname, sizeof(fname), "tight_d/pkg_%03d/index.js", d);
            tar_add_file_str(&tar, fname, "module.exports = 42;\n", 0644);
            snprintf(lname, sizeof(lname), "tight_d/pkg_%03d/link.js", d);
            tar_add_symlink(&tar, lname, "index.js");
        }
        tar_add_eof(&tar);
        write_tar_as_zst(arc_mixed, &tar);
        bb_free(&tar);
    }

    int fds_before = count_open_fds();
    struct rlimit orig_rl;
    ASSERT_EQ_INT(0, getrlimit(RLIMIT_NOFILE, &orig_rl));

    char err[512];
    feather_extract_stats_t stats1;
    int rc1 = FEATHER_EXTRACT_OK;

    /* Phase A: lower soft RLIMIT_NOFILE tightly so dirfd_cache_get_or_open hits EMFILE and halves cache. */
    if (fds_before >= 0) {
        struct rlimit tight = orig_rl;
        rlim_t target_cur = (rlim_t)(fds_before + 7);
        if (target_cur < orig_rl.rlim_cur) {
            tight.rlim_cur = target_cur;
            ASSERT_EQ_INT(0, setrlimit(RLIMIT_NOFILE, &tight));
        }
    }
    {
        feather_extract_options_t opts = { .worker_threads = 1 };
        rc1 = feather_extract_zstd_tar(arc_empty, root_empty, &opts, &stats1, err, sizeof(err));
    }
    ASSERT_EQ_INT(0, setrlimit(RLIMIT_NOFILE, &orig_rl));
    if (rc1 != FEATHER_EXTRACT_OK) fprintf(stderr, "emfile phase A err=%s\n", err);
    ASSERT_EQ_INT(FEATHER_EXTRACT_OK, rc1);
    ASSERT_EQ_INT(80, stats1.files_written);

    /* Phase B: tight soft limit with 4 async workers across 80 dirs (dirfd_cache_init scales cap to DIRFD_CACHE_MIN). */
    int rc2 = FEATHER_EXTRACT_OK;
    feather_extract_stats_t stats2;
    if (fds_before >= 0) {
        struct rlimit tight2 = orig_rl;
        rlim_t target_cur2 = (rlim_t)(fds_before + 22);
        if (target_cur2 < orig_rl.rlim_cur) {
            tight2.rlim_cur = target_cur2;
            ASSERT_EQ_INT(0, setrlimit(RLIMIT_NOFILE, &tight2));
        }
    }
    {
        feather_extract_options_t opts = { .worker_threads = 4 };
        rc2 = feather_extract_zstd_tar(arc_mixed, root_mixed, &opts, &stats2, err, sizeof(err));
    }
    ASSERT_EQ_INT(0, setrlimit(RLIMIT_NOFILE, &orig_rl));
    if (rc2 != FEATHER_EXTRACT_OK) fprintf(stderr, "emfile phase B err=%s\n", err);
    ASSERT_EQ_INT(FEATHER_EXTRACT_OK, rc2);
    ASSERT_EQ_INT(80, stats2.files_written);
    ASSERT_EQ_INT(80, stats2.symlinks_created);

    char p[1024];
    struct stat st;
    snprintf(p, sizeof(p), "%s/emfile_d/sub_079/empty.txt", root_empty);
    ASSERT_TRUE(lstat(p, &st) == 0 && S_ISREG(st.st_mode) && st.st_size == 0);

    snprintf(p, sizeof(p), "%s/tight_d/pkg_079/index.js", root_mixed);
    char *s = read_file_all(p, NULL);
    ASSERT_TRUE(s != NULL && strcmp(s, "module.exports = 42;\n") == 0);
    free(s);

    int fds_after = count_open_fds();
    if (fds_before >= 0 && fds_after >= 0) {
        ASSERT_EQ_INT(fds_before, fds_after);
    }

    rm_rf_test(tmp);
}

/* Test 26: Async worker write error propagation (EACCES) with zero ASan/LSan/FD leaks */
static void test_worker_write_error_propagation_and_zero_leaks(void) {
    if (geteuid() == 0) {
        /* Root bypasses POSIX 0555 directory DAC checks. */
        return;
    }

    char tmp[256];
    make_temp_dir(tmp, sizeof(tmp));

    char arc[512], ro_root[512];
    snprintf(arc, sizeof(arc), "%s/eacces.tar.zst", tmp);
    snprintf(ro_root, sizeof(ro_root), "%s/ro_root", tmp);
    ASSERT_EQ_INT(0, mkdir(ro_root, 0755));

    {
        bytebuf_t tar;
        bb_init(&tar);
        char payload[2048];
        memset(payload, 'X', sizeof(payload));
        /* Top-level non-empty small files hit async writer_pool against read-only root dir -> EACCES. */
        for (int i = 0; i < 64; i++) {
            char name[64];
            snprintf(name, sizeof(name), "top_file_%02d.bin", i);
            tar_add_file(&tar, name, payload, sizeof(payload), 0644);
        }
        tar_add_eof(&tar);
        write_tar_as_zst(arc, &tar);
        bb_free(&tar);
    }

    int fds_before = count_open_fds();
    ASSERT_EQ_INT(0, chmod(ro_root, 0555));

    char err[512];
    feather_extract_options_t opts = { .worker_threads = 4 };
    int rc = feather_extract_zstd_tar(arc, ro_root, &opts, NULL, err, sizeof(err));

    ASSERT_EQ_INT(0, chmod(ro_root, 0755));
    ASSERT_EQ_INT(FEATHER_EXTRACT_ERR_IO, rc);
    ASSERT_TRUE(err[0] != '\0');

    int fds_after = count_open_fds();
    if (fds_before >= 0 && fds_after >= 0) {
        ASSERT_EQ_INT(fds_before, fds_after);
    }

    rm_rf_test(tmp);
}

/* Test 27: Path depth, PAX 'g' + chained 'x', invalid octal mode, symlink security & turbo fast-paths */
static void test_path_depth_pax_g_chained_x_invalid_octal_and_symlink_turbo(void) {
    char tmp[256];
    make_temp_dir(tmp, sizeof(tmp));

    char arc[512], root[512], outside[512];
    snprintf(arc, sizeof(arc), "%s/boundaries.tar.zst", tmp);
    snprintf(root, sizeof(root), "%s/root", tmp);
    snprintf(outside, sizeof(outside), "%s/outside", tmp);
    ASSERT_EQ_INT(0, mkdir(outside, 0755));

    char outside_guard[1024];
    snprintf(outside_guard, sizeof(outside_guard), "%s/guard.txt", outside);
    write_file_all(outside_guard, "UNTOUCHED", 9, 0644);

    /* Build a 280 KiB sparse file (> SMALL_FILE_THRESHOLD) with single non-zero bytes at NEON 64B lane edges. */
    const size_t sparse_len = 280u * 1024u;
    uint8_t *sparse_buf = (uint8_t *)calloc(1u, sparse_len);
    ASSERT_TRUE(sparse_buf != NULL);
    /* Page 0: byte at offset 0; Page 1: zero hole; Page 2: byte at offset 63; Page 3: byte at offset 4095; Page 69: trailing hole */
    sparse_buf[0] = 0xA1;
    sparse_buf[2u * 4096u + 63u] = 0xB2;
    sparse_buf[3u * 4096u + 4095u] = 0xC3;
    sparse_buf[68u * 4096u + 17u] = 0xD4;

    {
        bytebuf_t tar;
        bb_init(&tar);

        /* 1. PAX 'g' global header (must be skipped cleanly without corrupting subsequent entries). */
        {
            bytebuf_t g_pax;
            bb_init(&g_pax);
            tar_add_pax_kv(&g_pax, "comment", "global-header-meta", 18);
            tar_add_raw_entry(&tar, "pax_global_header", 'g', g_pax.data, g_pax.len, 0644, NULL, NULL);
            bb_free(&g_pax);
        }

        /* 2. Chained PAX 'x' headers: second 'x' overrides path while first 'x' provides size; 0 leaks. */
        {
            bytebuf_t x1, x2;
            bb_init(&x1);
            bb_init(&x2);
            tar_add_pax_kv(&x1, "path", "chained/first_name.txt", 22);
            tar_add_pax_kv(&x1, "size", "11", 2);
            tar_add_pax_kv(&x2, "path", "chained/final_name.txt", 22);
            tar_add_raw_entry(&tar, "PaxHeader1", 'x', x1.data, x1.len, 0644, NULL, NULL);
            tar_add_raw_entry(&tar, "PaxHeader2", 'x', x2.data, x2.len, 0644, NULL, NULL);
            tar_add_raw_entry(&tar, "ignored.txt", '0', "hello-chain", 11, 0644, NULL, NULL);
            bb_free(&x1);
            bb_free(&x2);
        }

        /* 3. Path depth boundary: 257 segments (> MAX_PATH_SEGMENTS=256) via PAX path -> safely skipped. */
        {
            char deep[1024];
            size_t dpos = 0;
            for (int i = 0; i < 257; i++) {
                deep[dpos++] = 'a';
                deep[dpos++] = (i < 256) ? '/' : '\0';
            }
            bytebuf_t xp;
            bb_init(&xp);
            tar_add_pax_kv(&xp, "path", deep, strlen(deep));
            tar_add_raw_entry(&tar, "PaxDeep", 'x', xp.data, xp.len, 0644, NULL, NULL);
            tar_add_file_str(&tar, "deep_placeholder", "skip-me", 0644);
            bb_free(&xp);
        }

        /* 4. Invalid octal mode fields on regular file ("8888888") and directory ("xyz") -> safe defaults 0644 / 0755. */
        {
            uint8_t hdr[512];
            tar_build_header(hdr, "badmode_dir", '5', 0, 0, NULL, NULL);
            memcpy(hdr + 100, "xyz\0\0\0\0\0", 8);
            tar_finalize_checksum(hdr);
            bb_append(&tar, hdr, 512);

            const char *txt = "default-mode-ok";
            tar_build_header(hdr, "badmode_dir/file.txt", '0', strlen(txt), 0, NULL, NULL);
            memcpy(hdr + 100, "8888888\0", 8);
            tar_finalize_checksum(hdr);
            bb_append(&tar, hdr, 512);
            bb_append(&tar, txt, strlen(txt));
            bb_append_zeros(&tar, 512u - strlen(txt));
        }

        /* 5. Prefix-closed verified_parents security boundary: skipped FIFO caches ancestor 'ghost/sub',
         * then symlink 'ghost -> outside' MUST evict 'ghost/sub' so 'ghost/sub/pwn.txt' is blocked! */
        tar_add_raw_entry(&tar, "ghost/sub/fifo_node", '6', NULL, 0, 0644, NULL, NULL);
        tar_add_symlink(&tar, "ghost", outside);
        tar_add_file_str(&tar, "ghost/sub/pwn.txt", "MUST_NOT_ESCAPE", 0644);

        /* 6. Relative '..' symlink target escape boundary. */
        tar_add_symlink(&tar, "rel_esc", "../outside");
        tar_add_file_str(&tar, "rel_esc/pwn2.txt", "MUST_NOT_ESCAPE_2", 0644);

        /* 7. Zero-stall fresh symlinks + 0-byte inline files + 1 KiB bucket tiny files + NEON sparse file + hot 0555 dir. */
        tar_add_dir(&tar, "turbo", 0755);
        tar_add_dir(&tar, "turbo/ro_hot", 0555);
        tar_add_file_str(&tar, "turbo/ro_hot/inside.txt", "inside-ro", 0644);
        for (int i = 0; i < 120; i++) {
            char name[96], link[96], empty[96];
            snprintf(name, sizeof(name), "turbo/tiny_%03d.js", i);
            tar_add_file_str(&tar, name, "export const x = 1;\n", 0644);
            snprintf(empty, sizeof(empty), "turbo/empty_%03d.flag", i);
            tar_add_file(&tar, empty, NULL, 0, 0640);
            snprintf(link, sizeof(link), "turbo/sym_%03d.js", i);
            tar_add_symlink(&tar, link, "tiny_000.js");
        }
        tar_add_file(&tar, "turbo/sparse_neon.bin", sparse_buf, sparse_len, 0644);

        tar_add_eof(&tar);
        write_tar_as_zst(arc, &tar);
        bb_free(&tar);
    }

    int fds_before = count_open_fds();
    char err[512];
    feather_extract_stats_t stats;
    feather_extract_options_t opts = { .worker_threads = 4 };
    int rc = feather_extract_zstd_tar(arc, root, &opts, &stats, err, sizeof(err));
    if (rc != FEATHER_EXTRACT_OK) fprintf(stderr, "boundaries err=%s\n", err);
    ASSERT_EQ_INT(FEATHER_EXTRACT_OK, rc);

    char p[1024];
    struct stat st;

    /* Chained PAX 'x' verified. */
    snprintf(p, sizeof(p), "%s/chained/first_name.txt", root);
    ASSERT_TRUE(!file_exists_lstat(p));
    snprintf(p, sizeof(p), "%s/chained/final_name.txt", root);
    char *s = read_file_all(p, NULL);
    ASSERT_TRUE(s != NULL && strcmp(s, "hello-chain") == 0);
    free(s);

    /* Invalid octal modes fell back cleanly. */
    snprintf(p, sizeof(p), "%s/badmode_dir", root);
    ASSERT_TRUE(lstat(p, &st) == 0 && S_ISDIR(st.st_mode) && (st.st_mode & 0777) == 0755);
    snprintf(p, sizeof(p), "%s/badmode_dir/file.txt", root);
    ASSERT_TRUE(lstat(p, &st) == 0 && S_ISREG(st.st_mode) && (st.st_mode & 0777) == 0644);

    /* Security boundaries held: outside directory completely untouched. */
    snprintf(p, sizeof(p), "%s/sub/pwn.txt", outside);
    ASSERT_TRUE(!file_exists_lstat(p));
    snprintf(p, sizeof(p), "%s/pwn2.txt", outside);
    ASSERT_TRUE(!file_exists_lstat(p));
    s = read_file_all(outside_guard, NULL);
    ASSERT_TRUE(s != NULL && strcmp(s, "UNTOUCHED") == 0);
    free(s);

    /* Turbo fast-paths verified: inline 0-byte file, fresh symlink, hot dirfd_cache deferred 0555 mode, NEON sparse file. */
    snprintf(p, sizeof(p), "%s/turbo/empty_119.flag", root);
    ASSERT_TRUE(lstat(p, &st) == 0 && S_ISREG(st.st_mode) && st.st_size == 0 && (st.st_mode & 0777) == 0640);
    snprintf(p, sizeof(p), "%s/turbo/sym_119.js", root);
    ASSERT_TRUE(lstat(p, &st) == 0 && S_ISLNK(st.st_mode));
    snprintf(p, sizeof(p), "%s/turbo/ro_hot", root);
    ASSERT_TRUE(lstat(p, &st) == 0 && S_ISDIR(st.st_mode) && (st.st_mode & 0777) == 0555);
    ASSERT_EQ_INT(0, chmod(p, 0755));

    size_t got_len = 0;
    snprintf(p, sizeof(p), "%s/turbo/sparse_neon.bin", root);
    char *got_sparse = read_file_all(p, &got_len);
    ASSERT_TRUE(got_sparse != NULL);
    ASSERT_EQ_INT((long long)sparse_len, (long long)got_len);
    ASSERT_EQ_INT(0, memcmp(got_sparse, sparse_buf, sparse_len));
    free(got_sparse);
    free(sparse_buf);

    /* Deep path (>256 segments), ghost/sub/fifo_node, ghost/sub/pwn.txt, rel_esc/pwn2.txt were skipped. */
    ASSERT_TRUE(stats.entries_skipped >= 4u);

    int fds_after = count_open_fds();
    if (fds_before >= 0 && fds_after >= 0) {
        ASSERT_EQ_INT(fds_before, fds_after);
    }

    rm_rf_test(tmp);
}

static void run_test(const char *name, void (*fn)(void)) {
    g_tests_run++;
    printf("[RUN ] %s\n", name);
    fflush(stdout);
    fn();
    g_tests_passed++;
    printf("[PASS] %s\n", name);
}

int main(void) {
    run_test("1_basic_files_modes_and_readonly_dir", test_basic_files_modes_and_readonly_dir);
    run_test("2_tarslip_traversal_and_absolute_paths", test_tarslip_traversal_and_absolute_paths);
    run_test("3_4_dot_segment_and_usr_merge_canonicalization", test_dot_segment_and_usr_merge_canonicalization);
    run_test("5_6_symlink_cache_eviction_relative_escape_and_loops", test_symlink_cache_eviction_relative_escape_and_loops);
    run_test("7_hardlink_security_and_copy", test_hardlink_security_and_copy);
    run_test("8_symlink_over_deferred_dir_chmod", test_symlink_over_deferred_dir_chmod);
    run_test("9_10_malformed_ext_headers_and_embedded_nul", test_malformed_ext_headers_and_embedded_nul);
    run_test("11_pax_gnu_ustar_base256_and_special_skip", test_pax_gnu_ustar_base256_and_special_skip);
    run_test("12_large_sparse_holes", test_large_sparse_holes);
    run_test("13_dir_replacement_and_overwrite_stress", test_dir_replacement_and_overwrite_stress);
    run_test("14_corrupt_truncated_and_multiframe_zstd", test_corrupt_truncated_and_multiframe_zstd);
    run_test("15_cancellation_and_fuzz", test_cancellation_and_fuzz);
    run_test("16_non_fresh_root_preexisting_symlinks", test_non_fresh_root_preexisting_symlinks);
    run_test("17_pax_size_before_gnu_longname_and_dir_file_conflict", test_pax_size_before_gnu_longname_and_dir_file_conflict);
    run_test("18_readonly_0555_dir_suid_modes_and_strict_pax_size", test_readonly_0555_dir_replacement_suid_modes_and_strict_pax_size);
    run_test("19_benchmark_20mb_5000_files", test_benchmark_20mb_5000_files);
    run_test("20_sha256_fips_180_4_vectors", test_sha256_fips_180_4_vectors);
    run_test("21_fused_sha256_verification_and_trailing_bytes", test_fused_sha256_verification_and_trailing_bytes);
    run_test("22_schema2_two_layer_extraction", test_schema2_two_layer_extraction);
    run_test("23_sha256_scalar_vs_dispatched_and_multimib_streaming", test_sha256_scalar_vs_dispatched_and_multimib_streaming);
    run_test("24_dirfd_lru_zero_fd_leak_fresh_subtree_and_early_failfast", test_dirfd_lru_zero_fd_leak_fresh_subtree_and_early_failfast);
    run_test("25_rlimit_nofile_emfile_dirfd_eviction", test_rlimit_nofile_emfile_dirfd_eviction);
    run_test("26_worker_write_error_propagation_and_zero_leaks", test_worker_write_error_propagation_and_zero_leaks);
    run_test("27_path_depth_pax_g_chained_x_invalid_octal_and_symlink_turbo", test_path_depth_pax_g_chained_x_invalid_octal_and_symlink_turbo);

    printf("\nALL %d/%d TESTS PASSED!\n", g_tests_passed, g_tests_run);
    return 0;
}
