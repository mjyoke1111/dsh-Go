#!/usr/bin/env python3
"""Reproducible BEFORE (Python baseline) vs AFTER (Rust C-ABI libfeather_fast.so) benchmark."""
import ctypes
import hashlib
import json
import os
import pathlib
import re
import statistics
import tempfile
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
SO_PATH = ROOT / "target" / "release" / "libfeather_fast.so"
if not SO_PATH.exists():
    raise SystemExit(f"Build libfeather_fast.so first: cargo build --release (missing {SO_PATH})")

lib = ctypes.CDLL(str(SO_PATH))
lib.feather_fast_strip_ansi.argtypes = [ctypes.c_char_p, ctypes.c_size_t, ctypes.c_char_p, ctypes.c_size_t]
lib.feather_fast_strip_ansi.restype = ctypes.c_size_t
lib.feather_fast_search_ansi_stripped.argtypes = [
    ctypes.c_char_p, ctypes.c_size_t, ctypes.c_char_p, ctypes.c_size_t,
    ctypes.c_uint8, ctypes.POINTER(ctypes.c_uint32), ctypes.c_size_t,
]
lib.feather_fast_search_ansi_stripped.restype = ctypes.c_size_t
lib.feather_fast_utf8_ring_compact.argtypes = [
    ctypes.c_char_p, ctypes.c_size_t, ctypes.c_size_t, ctypes.c_size_t, ctypes.c_char_p, ctypes.c_size_t,
]
lib.feather_fast_utf8_ring_compact.restype = ctypes.c_size_t
lib.feather_fast_verify_manifest.argtypes = [
    ctypes.c_char_p, ctypes.c_size_t, ctypes.c_char_p, ctypes.c_size_t, ctypes.c_uint32,
]
lib.feather_fast_verify_manifest.restype = ctypes.c_int32

ANSI_RE = re.compile(rb"\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)")


def median_ms(fn, iters=7):
    fn()
    samples = []
    for _ in range(iters):
        t0 = time.perf_counter()
        fn()
        samples.append((time.perf_counter() - t0) * 1000.0)
    return statistics.median(samples)


# Workload 1: 50,000 colored ANSI/VT100 terminal log lines (~4.8 MB) — strip + search
log_lines = []
for i in range(50_000):
    if i % 250 == 0:
        log_lines.append(f"\x1b[31m[ERR]\x1b[0m \x1b]0;dsh\x07worker-{i}: \x1b[1mTIMEOUT\x1b[0m waiting on pipe\n".encode())
    else:
        log_lines.append(f"\x1b[32m[INFO]\x1b[0m step={i:05d} latency=\x1b[36m12.4ms\x1b[0m status=ok\n".encode())
ansi_blob = b"".join(log_lines)
strip_dst = ctypes.create_string_buffer(len(ansi_blob))
out_hits = (ctypes.c_uint32 * 512)()

def py_strip_and_search():
    stripped = ANSI_RE.sub(b"", ansi_blob)
    needle = b"timeout"
    hits = [idx for idx, ln in enumerate(stripped.splitlines()) if needle in ln.lower()]
    return len(stripped), len(hits)

def rs_strip_and_search():
    n = lib.feather_fast_strip_ansi(ansi_blob, len(ansi_blob), strip_dst, len(ansi_blob))
    h = lib.feather_fast_search_ansi_stripped(ansi_blob, len(ansi_blob), b"timeout", 7, 1, out_hits, 512)
    return n, h

assert py_strip_and_search() == rs_strip_and_search(), "ANSI strip+search parity mismatch!"
ansi_py_ms = median_ms(py_strip_and_search)
ansi_rs_ms = median_ms(rs_strip_and_search)

# Workload 2: Streaming UTF-8 ring-buffer compaction (500 iterations on 256 KB multilingual log -> 32 KB / 300 lines)
ring_blob = ("2026-12-15 INFO 🚀 处理请求 handler=chat_stream latency=4.2ms\n" * 4000).encode("utf-8")
ring_dst = ctypes.create_string_buffer(32768)

def py_ring_compact():
    for _ in range(500):
        tail = ring_blob[-32768:].decode("utf-8", errors="ignore")
        nl = tail.find("\n")
        if nl >= 0 and nl + 1 < len(tail):
            tail = tail[nl + 1:]
        lines = tail.splitlines(keepends=True)
        res = "".join(lines[-300:]).encode("utf-8")
    return len(res)

def rs_ring_compact():
    n = 0
    for _ in range(500):
        n = lib.feather_fast_utf8_ring_compact(ring_blob, len(ring_blob), 32768, 300, ring_dst, 32768)
    return n

ring_py_len = py_ring_compact()
ring_rs_len = rs_ring_compact()
assert ring_py_len == ring_rs_len, f"ring len mismatch {ring_py_len} != {ring_rs_len}"
ring_py_ms = median_ms(py_ring_compact, iters=5)
ring_rs_ms = median_ms(rs_ring_compact, iters=5)

# Workload 3: Parallel SHA-256 archive manifest verification (64 files x 1 MiB = 64 MiB)
with tempfile.TemporaryDirectory(prefix="feather-fast-bench-") as td:
    td_path = pathlib.Path(td)
    manifest_lines = []
    chunk = os.urandom(1024 * 1024)
    for i in range(64):
        payload = bytes([i & 0xFF]) + chunk[1:]
        fname = f"layer_{i:02d}.tar.zst"
        (td_path / fname).write_bytes(payload)
        manifest_lines.append(f"{hashlib.sha256(payload).hexdigest()}  {fname}")
    manifest_bytes = ("\n".join(manifest_lines) + "\n").encode("utf-8")
    td_bytes = str(td_path).encode("utf-8")

    def py_verify_manifest():
        mismatches = 0
        for line in manifest_bytes.decode("utf-8").splitlines():
            h, rel = line.split("  ", 1)
            digest = hashlib.sha256((td_path / rel).read_bytes()).hexdigest()
            if digest != h:
                mismatches += 1
        return mismatches

    def rs_verify_manifest():
        return lib.feather_fast_verify_manifest(manifest_bytes, len(manifest_bytes), td_bytes, len(td_bytes), 0)

    assert py_verify_manifest() == 0 and rs_verify_manifest() == 0
    sha_py_ms = median_ms(py_verify_manifest, iters=5)
    sha_rs_ms = median_ms(rs_verify_manifest, iters=5)

row = lambda name, before, after: {
    "workload": name,
    "beforeMs": round(before, 2),
    "afterMs": round(after, 2),
    "speedup": f"{before / after:.2f}x",
}

print(json.dumps({
    "abiVersion": lib.feather_fast_abi_version(),
    "libBytes": SO_PATH.stat().st_size,
    "results": [
        row("ANSI/VT100 strip + case-insensitive log search (50k lines / 3.3 MB)", ansi_py_ms, ansi_rs_ms),
        row("Streaming UTF-8 ring-buffer compaction (500x 256 KB -> 32 KB / 300 lines)", ring_py_ms, ring_rs_ms),
        row("Parallel SHA-256 archive manifest verification (64 x 1 MiB = 64 MiB)", sha_py_ms, sha_rs_ms),
    ],
}, indent=2))
