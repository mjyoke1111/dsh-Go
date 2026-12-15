#include "feather_fast.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

int main(void) {
    assert(feather_fast_abi_version() == FEATHER_FAST_ABI_VERSION);

    /* 1. ANSI stripping */
    const char *colored = "\x1b[36m[dsh]\x1b[0m \x1b]0;title\x07listening on \x1b[1m127.0.0.1:8080\x1b[0m";
    uint8_t out[128];
    size_t n = feather_fast_strip_ansi((const uint8_t *)colored, strlen(colored), out, sizeof(out));
    assert(n == strlen("[dsh] listening on 127.0.0.1:8080"));
    assert(memcmp(out, "[dsh] listening on 127.0.0.1:8080", n) == 0);

    /* 2. ANSI-stripped line search */
    const char *logs = "\x1b[32mOK\x1b[0m boot\n\x1b[31mFA\x1b[1mTAL\x1b[0m crash\nok again\n";
    uint32_t lines[4] = {0};
    size_t hits = feather_fast_search_ansi_stripped(
        (const uint8_t *)logs, strlen(logs),
        (const uint8_t *)"fatal", 5, 1, lines, 4
    );
    assert(hits == 1 && lines[0] == 1);

    /* 3. Streaming UTF-8 ring-buffer compaction */
    const char *utf8_log = "l1\nl2 中文\nl3 ok\n";
    uint8_t ring[64];
    size_t rn = feather_fast_utf8_ring_compact((const uint8_t *)utf8_log, strlen(utf8_log), 64, 1, ring, sizeof(ring));
    assert(rn == strlen("l3 ok\n"));
    assert(memcmp(ring, "l3 ok\n", rn) == 0);

    /* 4. SHA-256 FIPS 180-4 KAT */
    uint8_t hex64[64];
    assert(feather_fast_sha256_hex((const uint8_t *)"abc", 3, hex64) == 0);
    assert(memcmp(hex64, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", 64) == 0);

    /* 5. Null-safety */
    assert(feather_fast_strip_ansi(NULL, 0, NULL, 0) == 0);
    assert(feather_fast_verify_manifest(NULL, 0, NULL, 0, 0) == -1);

    printf("FEATHER_FAST_C_ABI_SMOKE=PASS\n");
    return 0;
}
