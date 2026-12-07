#!/usr/bin/env bash
# Deterministic, relocatable Linux x64 release packager for DSH Feather (`feather/`).
#
# Usage:
#   bash tooling/package-linux.sh
#   bash tooling/package-linux.sh --bundle feather/build/linux/x64/release/bundle --out dist-linux
#   bash tooling/package-linux.sh --version 3.1.0 --out dist-linux
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUNDLE_DIR="$ROOT/feather/build/linux/x64/release/bundle"
OUT_DIR="$ROOT/dist-linux"
PUB_VER=""

usage() {
  cat <<'EOF'
Deterministic relocatable Linux x64 release packager for DSH Feather.

Usage:
  bash tooling/package-linux.sh [options]

Options:
  --bundle <dir>    Flutter Linux release bundle dir (default: feather/build/linux/x64/release/bundle)
  --out <dir>       Output directory for tarball + SHA256SUMS.txt (default: dist-linux)
  --version <ver>   Override SemVer version (default: parsed from feather/pubspec.yaml)
  -h, --help        Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --bundle)
      [[ $# -ge 2 && -n "${2:-}" ]] || { echo "Error: --bundle requires a directory argument" >&2; exit 2; }
      BUNDLE_DIR="$2"
      shift 2
      ;;
    --out)
      [[ $# -ge 2 && -n "${2:-}" ]] || { echo "Error: --out requires a directory argument" >&2; exit 2; }
      OUT_DIR="$2"
      shift 2
      ;;
    --version)
      [[ $# -ge 2 && -n "${2:-}" ]] || { echo "Error: --version requires a version argument" >&2; exit 2; }
      PUB_VER="${2#v}"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2
      ;;
  esac
done

if [[ -z "$PUB_VER" ]]; then
  PUB_VER="$(sed -n 's/^version:[[:space:]]*\([^+[:space:]]*\).*/\1/p' "$ROOT/feather/pubspec.yaml" | head -n1)"
fi
if [[ ! "$PUB_VER" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]]; then
  echo "Error: invalid SemVer version '$PUB_VER'" >&2
  exit 1
fi

DESKTOP_FILE="$ROOT/feather/linux/packaging/io.github.mjyoke1111.dsh_feather.desktop"
ICON_FILE="$ROOT/feather/assets/brand/dsh_feather.svg"

[[ -d "$BUNDLE_DIR" ]] || { echo "Error: Linux bundle directory not found: $BUNDLE_DIR" >&2; exit 1; }
[[ -x "$BUNDLE_DIR/dsh_feather" ]] || { echo "Error: executable not found: $BUNDLE_DIR/dsh_feather" >&2; exit 1; }
[[ -f "$DESKTOP_FILE" ]] || { echo "Error: desktop entry missing: $DESKTOP_FILE" >&2; exit 1; }
[[ -f "$ICON_FILE" ]] || { echo "Error: brand icon missing: $ICON_FILE" >&2; exit 1; }

PKG_NAME="dsh-feather-v${PUB_VER}-linux-x64"
ARCHIVE="${PKG_NAME}.tar.gz"

STAGE_ROOT="$(mktemp -d)"
trap 'rm -rf "$STAGE_ROOT"' EXIT
PKG_DIR="$STAGE_ROOT/$PKG_NAME"
mkdir -p "$PKG_DIR"

# 1. Stage relocatable Flutter bundle + desktop entry + original AGPL-3.0 brand SVG.
cp -a "$BUNDLE_DIR/." "$PKG_DIR/"
install -m 0644 "$DESKTOP_FILE" "$PKG_DIR/io.github.mjyoke1111.dsh_feather.desktop"
install -m 0644 "$ICON_FILE" "$PKG_DIR/io.github.mjyoke1111.dsh_feather.svg"
install -m 0644 "$ICON_FILE" "$PKG_DIR/dsh_feather.svg"

# 2. Strip any leaked *sqlite3* binaries or metadata (Feather never bundles SQLite).
leaked_sqlite="$(find "$PKG_DIR" -iname '*sqlite3*' -print)"
if [[ -n "$leaked_sqlite" ]]; then
  echo "Removing leaked sqlite3 files from Linux bundle:"
  printf '%s\n' "$leaked_sqlite"
  find "$PKG_DIR" -iname '*sqlite3*' -prune -exec rm -rf {} +
fi
if find "$PKG_DIR" -iname '*sqlite3*' | grep -q .; then
  echo "Error: failed to remove all *sqlite3* files from staged bundle" >&2
  exit 1
fi

# 3. Verify native shared library linkage (0 missing dependencies).
BIN="$PKG_DIR/dsh_feather"
CRYPTO_SO="$PKG_DIR/lib/libfeather_crypto.so"
[[ -f "$CRYPTO_SO" ]] || { echo "Error: missing native crypto library: $CRYPTO_SO" >&2; exit 1; }

for elf in "$BIN" "$CRYPTO_SO"; do
  ldd_out="$(ldd "$elf")"
  if printf '%s\n' "$ldd_out" | grep -q "not found"; then
    echo "Error: unresolved shared library dependency in $elf:" >&2
    printf '%s\n' "$ldd_out" >&2
    exit 1
  fi
done
echo "LINUX_LDD_AUDIT=PASS (0 missing shared libraries)"

# 4. Verify lib/libfeather_crypto.so exports required native C11/FFI symbols.
symbols="$(nm -D --defined-only "$CRYPTO_SO")"
required_symbols=(
  feather_crypto_caps
  feather_buf_wipe_free_auto
  feather_aes_gcm_key_init
  feather_aes_gcm_encrypt_ctx
  feather_aes_gcm_decrypt_ctx
  feather_aes_gcm_ctx_size_v2
  feather_aes_gcm_key_init_v2
  feather_aes_gcm_encrypt_ctx_v2
  feather_aes_gcm_decrypt_ctx_v2
  feather_chacha20_poly1305_encrypt
  feather_aes_ctr_crypt
  feather_hmac_sha256
  feather_hmac_sha512_ctx_compute
  feather_aes_ctr_hmac_etm_encrypt
  feather_x25519_shared_secret
)
for sym in "${required_symbols[@]}"; do
  if ! printf '%s\n' "$symbols" | grep -Eq "[[:space:]]${sym}\$"; then
    echo "Error: required native crypto symbol '${sym}' not exported by $CRYPTO_SO" >&2
    exit 1
  fi
done
echo "LINUX_CRYPTO_SYMBOLS=PASS (${#required_symbols[@]} symbols exported by lib/libfeather_crypto.so)"

# 5. Create deterministic tarball and SHA256SUMS.txt.
mkdir -p "$OUT_DIR"
MTIME_EPOCH="${SOURCE_DATE_EPOCH:-1767225600}"
tar \
  --sort=name \
  --owner=0 \
  --group=0 \
  --numeric-owner \
  --mtime="@${MTIME_EPOCH}" \
  -C "$STAGE_ROOT" \
  -cf - "$PKG_NAME" \
  | gzip -n -9 > "$OUT_DIR/$ARCHIVE"

# Sanity-check archive structure.
tar_list="$(tar -tzf "$OUT_DIR/$ARCHIVE")"
for expected in \
  "${PKG_NAME}/dsh_feather" \
  "${PKG_NAME}/lib/libfeather_crypto.so" \
  "${PKG_NAME}/io.github.mjyoke1111.dsh_feather.desktop" \
  "${PKG_NAME}/io.github.mjyoke1111.dsh_feather.svg" \
  "${PKG_NAME}/dsh_feather.svg"; do
  if ! printf '%s\n' "$tar_list" | grep -Fxq "$expected"; then
    echo "Error: packaged tarball missing expected entry: $expected" >&2
    exit 1
  fi
done
if printf '%s\n' "$tar_list" | grep -iq 'sqlite3'; then
  echo "Error: packaged tarball still contains sqlite3 entries" >&2
  exit 1
fi

(cd "$OUT_DIR" && sha256sum "$ARCHIVE" > SHA256SUMS.txt)
size_bytes="$(stat -c%s "$OUT_DIR/$ARCHIVE")"
size_mb="$(awk -v b="$size_bytes" 'BEGIN { printf "%.2f", b / 1048576 }')"
sha256="$(awk '{print $1}' "$OUT_DIR/SHA256SUMS.txt")"
echo "LINUX_PACKAGE=PASS ($OUT_DIR/$ARCHIVE, ${size_mb} MB, ${size_bytes} B, SHA-256: ${sha256})"
