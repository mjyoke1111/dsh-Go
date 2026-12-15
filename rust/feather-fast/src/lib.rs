#![deny(clippy::all)]

use std::fs::File;
use std::io::{self, Read};
use std::path::{Component, Path, PathBuf};
use std::slice;

use memchr::{memchr, memchr2, memchr_iter, memrchr};
use rayon::prelude::*;
use sha2::{Digest, Sha256};

pub const FEATHER_FAST_ABI_VERSION: u32 = 1;
const HEX_LOWER: &[u8; 16] = b"0123456789abcdef";

#[inline]
fn encode_hex_32(digest: &[u8; 32], out: &mut [u8; 64]) {
    for (i, &b) in digest.iter().enumerate() {
        out[i * 2] = HEX_LOWER[(b >> 4) as usize];
        out[i * 2 + 1] = HEX_LOWER[(b & 0x0f) as usize];
    }
}

/// Skips one ANSI/VT100 escape sequence starting at `src[esc_pos] == 0x1B`.
/// Returns the byte index immediately following the escape sequence.
#[inline]
fn skip_ansi_sequence(src: &[u8], esc_pos: usize) -> usize {
    let len = src.len();
    let next = esc_pos + 1;
    if next >= len {
        return len;
    }
    match src[next] {
        // CSI: ESC '[' [0x30..=0x3F]* [0x20..=0x2F]* [0x40..=0x7E]
        b'[' => {
            let mut i = next + 1;
            while i < len && (0x30..=0x3F).contains(&src[i]) {
                i += 1;
            }
            while i < len && (0x20..=0x2F).contains(&src[i]) {
                i += 1;
            }
            if i < len && (0x40..=0x7E).contains(&src[i]) {
                i + 1
            } else {
                i
            }
        }
        // OSC: ESC ']' ... (BEL 0x07 | ST ESC '\')
        b']' => {
            let i = next + 1;
            if let Some(rel) = memchr2(0x07, 0x1B, &src[i..]) {
                let hit = i + rel;
                if src[hit] == 0x07 {
                    return hit + 1;
                }
                if hit + 1 < len && src[hit + 1] == b'\\' {
                    return hit + 2;
                }
                // Unterminated OSC interrupted by another ESC
                return hit;
            }
            len
        }
        // DCS ('P'), SOS ('X'), PM ('^'), APC ('_'): terminated by ST (ESC '\')
        b'P' | b'X' | b'^' | b'_' => {
            let mut i = next + 1;
            while let Some(rel) = memchr(0x1B, &src[i..]) {
                let hit = i + rel;
                if hit + 1 < len && src[hit + 1] == b'\\' {
                    return hit + 2;
                }
                i = hit + 1;
            }
            len
        }
        // Character set designation: ESC ('(' | ')' | '*' | '+') <final>
        b'(' | b')' | b'*' | b'+' => (next + 2).min(len),
        // Standard 2-byte ESC sequence (e.g. ESC '=', ESC '>', ESC 'M', ESC 'c')
        0x20..=0x7E => next + 1,
        _ => next,
    }
}

/// Strips ANSI/VT100 escape sequences into `out` (appending to `out`).
pub fn strip_ansi_into(src: &[u8], out: &mut Vec<u8>) {
    let mut pos = 0usize;
    while let Some(rel) = memchr(0x1B, &src[pos..]) {
        let esc = pos + rel;
        if esc > pos {
            out.extend_from_slice(&src[pos..esc]);
        }
        pos = skip_ansi_sequence(src, esc);
    }
    if pos < src.len() {
        out.extend_from_slice(&src[pos..]);
    }
}

/// Strips ANSI/VT100 escape sequences directly into a caller-provided buffer.
/// Returns the full stripped byte length.
pub fn strip_ansi_to_slice(src: &[u8], dst: Option<&mut [u8]>) -> usize {
    let Some(first_esc) = memchr(0x1B, src) else {
        if let Some(d) = dst {
            let n = d.len().min(src.len());
            d[..n].copy_from_slice(&src[..n]);
        }
        return src.len();
    };

    let mut written = 0usize;
    let mut dst_buf = dst;
    let mut push_slice = |chunk: &[u8]| {
        if let Some(ref mut d) = dst_buf {
            if written < d.len() {
                let avail = d.len() - written;
                let n = avail.min(chunk.len());
                d[written..written + n].copy_from_slice(&chunk[..n]);
            }
        }
        written += chunk.len();
    };

    if first_esc > 0 {
        push_slice(&src[..first_esc]);
    }
    let mut pos = skip_ansi_sequence(src, first_esc);
    while let Some(rel) = memchr(0x1B, &src[pos..]) {
        let esc = pos + rel;
        if esc > pos {
            push_slice(&src[pos..esc]);
        }
        pos = skip_ansi_sequence(src, esc);
    }
    if pos < src.len() {
        push_slice(&src[pos..]);
    }
    written
}

fn contains_bytes_exact(hay: &[u8], needle: &[u8]) -> bool {
    if needle.is_empty() {
        return true;
    }
    if needle.len() > hay.len() {
        return false;
    }
    let first = needle[0];
    let mut start = 0usize;
    while let Some(rel) = memchr(first, &hay[start..]) {
        let pos = start + rel;
        if pos + needle.len() > hay.len() {
            return false;
        }
        if &hay[pos..pos + needle.len()] == needle {
            return true;
        }
        start = pos + 1;
    }
    false
}

fn contains_bytes_ascii_ci(hay: &[u8], needle_lower: &[u8]) -> bool {
    if needle_lower.is_empty() {
        return true;
    }
    if needle_lower.len() > hay.len() {
        return false;
    }
    let lo = needle_lower[0];
    let hi = lo.to_ascii_uppercase();
    let mut start = 0usize;
    while let Some(rel) = memchr2(lo, hi, &hay[start..]) {
        let pos = start + rel;
        if pos + needle_lower.len() > hay.len() {
            return false;
        }
        if hay[pos..pos + needle_lower.len()].eq_ignore_ascii_case(needle_lower) {
            return true;
        }
        start = pos + 1;
    }
    false
}

/// Searches ANSI-escaped terminal logs line-by-line with zero per-line heap churn.
pub fn search_ansi_stripped_lines(
    haystack: &[u8],
    needle: &[u8],
    case_insensitive: bool,
    mut out_lines: Option<&mut [u32]>,
) -> usize {
    if haystack.is_empty() || needle.is_empty() {
        return 0;
    }
    let needle_lower: Vec<u8> = if case_insensitive {
        needle.iter().map(u8::to_ascii_lowercase).collect()
    } else {
        Vec::new()
    };

    let mut scratch = Vec::with_capacity(256);
    let mut matches = 0usize;
    let mut line_idx = 0u32;
    let mut pos = 0usize;

    let mut check_line = |raw_line: &[u8], idx: u32| {
        let target: &[u8] = if memchr(0x1B, raw_line).is_none() {
            raw_line
        } else {
            scratch.clear();
            strip_ansi_into(raw_line, &mut scratch);
            &scratch
        };
        let hit = if case_insensitive {
            contains_bytes_ascii_ci(target, &needle_lower)
        } else {
            contains_bytes_exact(target, needle)
        };
        if hit {
            if let Some(ref mut out) = out_lines {
                if matches < out.len() {
                    out[matches] = idx;
                }
            }
            matches += 1;
        }
    };

    for nl in memchr_iter(b'\n', haystack) {
        let end = if nl > pos && haystack[nl - 1] == b'\r' {
            nl - 1
        } else {
            nl
        };
        check_line(&haystack[pos..end], line_idx);
        line_idx = line_idx.saturating_add(1);
        pos = nl + 1;
    }
    if pos < haystack.len() {
        check_line(&haystack[pos..], line_idx);
    }
    matches
}

/// Snaps `start` forward to the next valid UTF-8 character boundary (never splits a multi-byte sequence).
#[inline]
fn snap_utf8_boundary(src: &[u8], mut start: usize) -> usize {
    while start < src.len() && (src[start] & 0b1100_0000) == 0b1000_0000 {
        start += 1;
    }
    start
}

/// Computes the compacted tail slice of a streaming UTF-8 ring buffer, bounded by
/// both `max_bytes` and `max_lines`, strictly preserving UTF-8 and line boundaries.
pub fn utf8_ring_compact_slice(src: &[u8], max_bytes: usize, max_lines: usize) -> &[u8] {
    if src.is_empty() || max_bytes == 0 || max_lines == 0 {
        return &[];
    }
    let mut start = if src.len() > max_bytes {
        let raw_start = src.len() - max_bytes;
        let utf8_start = snap_utf8_boundary(src, raw_start);
        // Prefer starting cleanly on a line boundary if a newline exists inside the window
        // and does not drop the entire tail.
        if utf8_start > 0 && src[utf8_start - 1] != b'\n' {
            if let Some(rel) = memchr(b'\n', &src[utf8_start..]) {
                let after_nl = utf8_start + rel + 1;
                if after_nl < src.len() {
                    after_nl
                } else {
                    utf8_start
                }
            } else {
                utf8_start
            }
        } else {
            utf8_start
        }
    } else {
        0
    };

    // Enforce max_lines using reverse SIMD memrchr on '\n'
    let window = &src[start..];
    let effective_end = if window.last() == Some(&b'\n') {
        window.len() - 1
    } else {
        window.len()
    };

    let mut lines_seen = 0usize;
    let mut cursor = effective_end;
    while cursor > 0 {
        if let Some(nl) = memrchr(b'\n', &window[..cursor]) {
            lines_seen += 1;
            if lines_seen >= max_lines {
                start += nl + 1;
                break;
            }
            cursor = nl;
        } else {
            break;
        }
    }

    &src[start..]
}

fn sha256_file_hex(path: &Path) -> io::Result<[u8; 64]> {
    let mut file = File::open(path)?;
    let mut hasher = Sha256::new();
    let mut buf = [0u8; 131_072];
    loop {
        let n = file.read(&mut buf)?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    let digest: [u8; 32] = hasher.finalize().into();
    let mut hex = [0u8; 64];
    encode_hex_32(&digest, &mut hex);
    Ok(hex)
}

fn is_safe_relative_path(rel: &str) -> bool {
    if rel.is_empty() || rel.starts_with('/') || rel.starts_with('\\') || rel.contains('\0') {
        return false;
    }
    let p = Path::new(rel);
    if p.is_absolute() {
        return false;
    }
    for comp in p.components() {
        match comp {
            Component::Normal(_) | Component::CurDir => {}
            Component::ParentDir | Component::RootDir | Component::Prefix(_) => return false,
        }
    }
    true
}

fn parse_manifest_entries(manifest: &str) -> Result<Vec<([u8; 64], String)>, ()> {
    let mut entries = Vec::new();
    for raw_line in manifest.lines() {
        let line = raw_line.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let mut split = line.splitn(2, [' ', '\t']);
        let Some(hex_str) = split.next() else {
            return Err(());
        };
        let Some(rest) = split.next() else {
            return Err(());
        };
        let path_part = rest.trim_start_matches([' ', '\t', '*']);
        if hex_str.len() != 64 || !hex_str.bytes().all(|b| b.is_ascii_hexdigit()) || path_part.is_empty() {
            return Err(());
        }
        let mut expected = [0u8; 64];
        for (dst, b) in expected.iter_mut().zip(hex_str.bytes()) {
            *dst = b.to_ascii_lowercase();
        }
        entries.push((expected, path_part.to_string()));
    }
    if entries.is_empty() {
        return Err(());
    }
    Ok(entries)
}

pub fn verify_manifest_parallel(manifest: &str, base_dir: &Path, threads: u32) -> i32 {
    let Ok(entries) = parse_manifest_entries(manifest) else {
        return -2;
    };

    let check_entry = |(expected, rel): &([u8; 64], String)| -> i32 {
        if !is_safe_relative_path(rel) {
            return 1;
        }
        let full: PathBuf = base_dir.join(rel);
        match sha256_file_hex(&full) {
            Ok(actual) if actual == *expected => 0,
            _ => 1,
        }
    };

    if threads == 1 || entries.len() <= 1 {
        entries.iter().map(check_entry).sum()
    } else if threads > 1 {
        match rayon::ThreadPoolBuilder::new().num_threads(threads as usize).build() {
            Ok(pool) => pool.install(|| entries.par_iter().map(check_entry).sum()),
            Err(_) => entries.par_iter().map(check_entry).sum(),
        }
    } else {
        entries.par_iter().map(check_entry).sum()
    }
}

// ============================================================================
// C-ABI Exports (`#[no_mangle] pub extern "C"`)
// ============================================================================

#[no_mangle]
pub extern "C" fn feather_fast_abi_version() -> u32 {
    FEATHER_FAST_ABI_VERSION
}

/// # Safety
/// `src` must be valid for `src_len` readable bytes (or null when `src_len == 0`).
/// `dst` must be valid for `dst_cap` writable bytes (or null to query required length).
#[no_mangle]
pub unsafe extern "C" fn feather_fast_strip_ansi(
    src: *const u8,
    src_len: usize,
    dst: *mut u8,
    dst_cap: usize,
) -> usize {
    let input = if src.is_null() || src_len == 0 {
        &[]
    } else {
        // SAFETY: caller guarantees `src` is valid for `src_len` bytes.
        unsafe { slice::from_raw_parts(src, src_len) }
    };
    let out = if dst.is_null() || dst_cap == 0 {
        None
    } else {
        // SAFETY: caller guarantees `dst` is valid for `dst_cap` writable bytes.
        Some(unsafe { slice::from_raw_parts_mut(dst, dst_cap) })
    };
    strip_ansi_to_slice(input, out)
}

/// # Safety
/// `haystack`, `needle`, and `out_lines` must satisfy standard C pointer/length validity.
#[no_mangle]
pub unsafe extern "C" fn feather_fast_search_ansi_stripped(
    haystack: *const u8,
    hay_len: usize,
    needle: *const u8,
    needle_len: usize,
    case_insensitive: u8,
    out_lines: *mut u32,
    out_cap: usize,
) -> usize {
    if haystack.is_null() || hay_len == 0 || needle.is_null() || needle_len == 0 {
        return 0;
    }
    // SAFETY: caller guarantees pointers are valid for their respective lengths.
    let hay = unsafe { slice::from_raw_parts(haystack, hay_len) };
    let ndl = unsafe { slice::from_raw_parts(needle, needle_len) };
    let out = if out_lines.is_null() || out_cap == 0 {
        None
    } else {
        Some(unsafe { slice::from_raw_parts_mut(out_lines, out_cap) })
    };
    search_ansi_stripped_lines(hay, ndl, case_insensitive != 0, out)
}

/// # Safety
/// `src` must be valid for `src_len` readable bytes; `dst` valid for `dst_cap` writable bytes (or null).
#[no_mangle]
pub unsafe extern "C" fn feather_fast_utf8_ring_compact(
    src: *const u8,
    src_len: usize,
    max_bytes: usize,
    max_lines: usize,
    dst: *mut u8,
    dst_cap: usize,
) -> usize {
    if src.is_null() || src_len == 0 || max_bytes == 0 || max_lines == 0 {
        return 0;
    }
    // SAFETY: caller guarantees `src` is valid for `src_len` bytes.
    let input = unsafe { slice::from_raw_parts(src, src_len) };
    let compacted = utf8_ring_compact_slice(input, max_bytes, max_lines);
    if !dst.is_null() && dst_cap > 0 {
        // SAFETY: caller guarantees `dst` is valid for `dst_cap` writable bytes.
        let out = unsafe { slice::from_raw_parts_mut(dst, dst_cap) };
        let n = out.len().min(compacted.len());
        out[..n].copy_from_slice(&compacted[..n]);
    }
    compacted.len()
}

/// # Safety
/// `data` must be valid for `len` bytes (or null when `len == 0`); `out_hex64` must point to 64 writable bytes.
#[no_mangle]
pub unsafe extern "C" fn feather_fast_sha256_hex(
    data: *const u8,
    len: usize,
    out_hex64: *mut u8,
) -> i32 {
    if out_hex64.is_null() || (data.is_null() && len > 0) {
        return -1;
    }
    let input = if len == 0 {
        &[]
    } else {
        // SAFETY: caller guarantees `data` is valid for `len` bytes.
        unsafe { slice::from_raw_parts(data, len) }
    };
    let digest: [u8; 32] = Sha256::digest(input).into();
    // SAFETY: caller guarantees `out_hex64` has at least 64 writable bytes.
    let out = unsafe { &mut *(out_hex64 as *mut [u8; 64]) };
    encode_hex_32(&digest, out);
    0
}

/// # Safety
/// `manifest_utf8` and `base_dir_utf8` must be valid for their respective byte lengths.
#[no_mangle]
pub unsafe extern "C" fn feather_fast_verify_manifest(
    manifest_utf8: *const u8,
    manifest_len: usize,
    base_dir_utf8: *const u8,
    base_dir_len: usize,
    threads: u32,
) -> i32 {
    if manifest_utf8.is_null() || manifest_len == 0 || base_dir_utf8.is_null() || base_dir_len == 0 {
        return -1;
    }
    // SAFETY: caller guarantees valid slices for the call duration.
    let m_bytes = unsafe { slice::from_raw_parts(manifest_utf8, manifest_len) };
    let d_bytes = unsafe { slice::from_raw_parts(base_dir_utf8, base_dir_len) };
    let (Ok(manifest_str), Ok(dir_str)) = (std::str::from_utf8(m_bytes), std::str::from_utf8(d_bytes)) else {
        return -1;
    };
    verify_manifest_parallel(manifest_str, Path::new(dir_str), threads)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::time::{SystemTime, UNIX_EPOCH};

    #[test]
    fn test_strip_ansi_csi_osc_dcs_and_fastpath() {
        let plain = b"plain terminal text without escapes";
        let mut buf = vec![0u8; 64];
        let n = strip_ansi_to_slice(plain, Some(&mut buf));
        assert_eq!(&buf[..n], plain);

        let colored = b"\x1b[32mINFO\x1b[0m \x1b]0;window title\x07ready \x1b[1;38;5;208mOK\x1b[m\x1bPignored\x1b\\!\x1b(B";
        let mut out = Vec::new();
        strip_ansi_into(colored, &mut out);
        assert_eq!(String::from_utf8(out).unwrap(), "INFO ready OK!");
    }

    #[test]
    fn test_search_ansi_stripped_lines() {
        let log = concat!(
            "\x1b[32m[boot]\x1b[0m starting engine\n",
            "\x1b[31mER\x1b[1mROR\x1b[0m: socket timeout on 127.0.0.1\n",
            "ordinary info line\n",
            "\x1b[33mWarning\x1b[0m: transient \x1b[4merror\x1b[0m recovered\n"
        );
        let mut hits = [0u32; 8];
        let count_ci = search_ansi_stripped_lines(log.as_bytes(), b"error", true, Some(&mut hits));
        assert_eq!(count_ci, 2);
        assert_eq!(&hits[..2], &[1, 3]);

        let count_cs = search_ansi_stripped_lines(log.as_bytes(), b"ERROR", false, Some(&mut hits));
        assert_eq!(count_cs, 1);
        assert_eq!(hits[0], 1);
    }

    #[test]
    fn test_utf8_ring_compact_preserves_multibyte_and_lines() {
        // Contains 3-byte CJK & 4-byte emoji characters across lines
        let text = "line1 🚀 alpha\nline2 中文 beta\nline3 🚀 gamma\nline4 中文 delta\n";
        let bytes = text.as_bytes();
        // Compact by max_lines = 2
        let by_lines = utf8_ring_compact_slice(bytes, 1024, 2);
        assert_eq!(std::str::from_utf8(by_lines).unwrap(), "line3 🚀 gamma\nline4 中文 delta\n");

        // Compact by tight max_bytes cutting right through a multi-byte UTF-8 sequence
        for cap in 1..bytes.len() {
            let sliced = utf8_ring_compact_slice(bytes, cap, 100);
            assert!(sliced.len() <= cap);
            assert!(std::str::from_utf8(sliced).is_ok(), "invalid UTF-8 for cap={cap}");
        }
    }

    #[test]
    fn test_sha256_and_parallel_manifest_verification() {
        // FIPS 180-4 vector for "abc"
        let mut hex = [0u8; 64];
        let rc = unsafe { feather_fast_sha256_hex(b"abc".as_ptr(), 3, hex.as_mut_ptr()) };
        assert_eq!(rc, 0);
        assert_eq!(
            std::str::from_utf8(&hex).unwrap(),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );

        let nonce = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos();
        let tmp = std::env::temp_dir().join(format!("feather-fast-test-{nonce}"));
        fs::create_dir_all(tmp.join("sub")).unwrap();
        fs::write(tmp.join("a.bin"), b"abc").unwrap();
        fs::write(tmp.join("sub/b.bin"), b"feather-fast").unwrap();

        let hex_b = sha256_file_hex(&tmp.join("sub/b.bin")).unwrap();
        let manifest_ok = format!(
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad  a.bin\n{}  sub/b.bin\n",
            std::str::from_utf8(&hex_b).unwrap()
        );
        assert_eq!(verify_manifest_parallel(&manifest_ok, &tmp, 4), 0);

        // Tampered digest fails with 1 mismatch
        let manifest_bad = manifest_ok.replacen("ba78", "0000", 1);
        assert_eq!(verify_manifest_parallel(&manifest_bad, &tmp, 4), 1);

        // Path traversal is rejected
        let manifest_escape = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad  ../etc/passwd\n";
        assert_eq!(verify_manifest_parallel(manifest_escape, &tmp, 2), 1);

        let _ = fs::remove_dir_all(&tmp);
    }
}
