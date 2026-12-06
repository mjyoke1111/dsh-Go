#!/usr/bin/env bash
# Reproducible local builder & verifier for DSH Feather (`feather/`).
#
# Usage:
#   bash tooling/build-feather.sh                  # analyze + test + signed arm64 release APK + audit
#   bash tooling/build-feather.sh --skip-tests     # fast local APK build + permission audit
#   bash tooling/build-feather.sh --out dist/      # copy APK + SHA256SUMS.txt into dist/
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FEATHER="$ROOT/feather"

SKIP_ANALYZE=0
SKIP_TESTS=0
SPLIT_DEBUG=1
OUT_DIR=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --skip-analyze) SKIP_ANALYZE=1; shift ;;
    --skip-tests) SKIP_TESTS=1; shift ;;
    --no-split-debug-info) SPLIT_DEBUG=0; shift ;;
    --out) OUT_DIR="$2"; shift 2 ;;
    -h|--help)
      sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

PUB_VER="$(sed -n 's/^version:[[:space:]]*\([^+[:space:]]*\).*/\1/p' "$FEATHER/pubspec.yaml" | head -n1)"
if [[ -z "$PUB_VER" ]]; then
  echo "Failed to parse version from feather/pubspec.yaml" >&2
  exit 1
fi

BUILD_NUMBER="$(python3 -c '
from datetime import datetime, timedelta, timezone
t = datetime.now(timezone(timedelta(hours=8)))
print((t.year - 2026) * 100_000_000 + t.month * 1_000_000 + t.day * 10_000 + t.hour * 100 + t.minute)
')"

# Verify the 5 tiny arm64 native helpers (~0.25 MB total) exist before building.
REQUIRED_SO=(
  "$ROOT/runtime/out/arm64-v8a/jniLibs/arm64-v8a/libproot.so"
  "$ROOT/runtime/out/arm64-v8a/jniLibs/arm64-v8a/libproot-loader.so"
  "$ROOT/runtime/out/arm64-v8a/jniLibs/arm64-v8a/libtalloc.so"
  "$ROOT/runtime/out/arm64-v8a/jniLibs/arm64-v8a/libandroid-shmem.so"
  "$ROOT/runtime/out-tawcroot/jniLibs/arm64-v8a/libtawcroot.so"
)
for so in "${REQUIRED_SO[@]}"; do
  if [[ ! -f "$so" ]]; then
    echo "Missing required native helper: $so" >&2
    echo "Run: bash runtime/build-runtime.sh arm64-v8a" >&2
    exit 1
  fi
done

echo "==> [1/5] flutter pub get (DSH Feather v${PUB_VER}, build ${BUILD_NUMBER})"
(cd "$FEATHER" && flutter pub get)

if [[ "$SKIP_ANALYZE" -eq 0 ]]; then
  echo "==> [2/5] flutter analyze"
  (cd "$FEATHER" && flutter analyze)
fi

if [[ "$SKIP_TESTS" -eq 0 ]]; then
  echo "==> [3/5] flutter test + Kotlin JUnit 4 unit tests"
  (cd "$FEATHER" && flutter test)
  if [[ -x "$FEATHER/android/gradlew" ]]; then
    (cd "$FEATHER/android" && ./gradlew :app:testDebugUnitTest --no-daemon)
  elif command -v gradle >/dev/null 2>&1; then
    (cd "$FEATHER/android" && gradle :app:testDebugUnitTest --no-daemon)
  fi
fi

echo "==> [4/5] flutter build apk --release --target-platform android-arm64"
BUILD_ARGS=(
  build apk --release
  --target-platform android-arm64
  --build-number "$BUILD_NUMBER"
)
if [[ "$SPLIT_DEBUG" -eq 1 ]]; then
  SYMBOLS_DIR="$FEATHER/build/symbols/v${PUB_VER}"
  mkdir -p "$SYMBOLS_DIR"
  BUILD_ARGS+=(--split-debug-info="$SYMBOLS_DIR")
fi
(cd "$FEATHER" && flutter "${BUILD_ARGS[@]}")

APK_PATH="$FEATHER/build/app/outputs/flutter-apk/app-release.apk"
if [[ ! -f "$APK_PATH" ]]; then
  echo "Expected APK not found at $APK_PATH" >&2
  exit 1
fi

echo "==> [5/5] Verifying APK permissions, signature, and size breakdown"
python3 - "$APK_PATH" "$PUB_VER" <<'PY'
import hashlib, os, pathlib, subprocess, sys, zipfile

apk = pathlib.Path(sys.argv[1])
pub_ver = sys.argv[2]
allowed = {
    "android.permission.INTERNET",
    "android.permission.ACCESS_NETWORK_STATE",
    "android.permission.FOREGROUND_SERVICE",
    "android.permission.FOREGROUND_SERVICE_SPECIAL_USE",
    "android.permission.POST_NOTIFICATIONS",
    "android.permission.WAKE_LOCK",
    "io.github.mjyoke1111.dsh_feather.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION",
}

android_home = os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT") or ""
aapt2 = apksigner = None
bt = pathlib.Path(android_home) / "build-tools"
if bt.is_dir():
    dirs = sorted(bt.iterdir())
    if dirs:
        aapt2 = dirs[-1] / "aapt2"
        apksigner = dirs[-1] / "apksigner"

if aapt2 and aapt2.is_file():
    badging = subprocess.check_output([str(aapt2), "dump", "badging", str(apk)], text=True)
    perms = set()
    for line in badging.splitlines():
        if line.startswith("uses-permission:") and "name='" in line:
            perms.add(line.split("name='", 1)[1].split("'", 1)[0])
    extra = perms - allowed
    assert "name='io.github.mjyoke1111.dsh_feather'" in badging, "Package ID mismatch!"
    assert not extra, f"Unexpected permissions leaked into APK: {sorted(extra)}"
    print(f"PERMISSION_AUDIT=PASS ({len(perms)} declarations)")

if apksigner and apksigner.is_file():
    subprocess.check_call([str(apksigner), "verify", str(apk)])
    print("APKSIGNER_VERIFY=PASS")

h = hashlib.sha256()
with apk.open("rb") as f:
    for chunk in iter(lambda: f.read(1 << 20), b""):
        h.update(chunk)
sha256 = h.hexdigest()
apk_bytes = apk.stat().st_size

buckets = {
    "assets/runtime/": [0, 0, 0],
    "lib/arm64-v8a/libapp.so": [0, 0, 0],
    "lib/arm64-v8a/libflutter.so": [0, 0, 0],
    "Other lib/arm64-v8a/*.so": [0, 0, 0],
    "assets/flutter_assets/": [0, 0, 0],
    "classes*.dex": [0, 0, 0],
    "res/": [0, 0, 0],
    "Other": [0, 0, 0],
}
with zipfile.ZipFile(apk) as z:
    for info in z.infolist():
        if info.is_dir():
            continue
        n = info.filename
        if n.startswith("assets/runtime/"):
            k = "assets/runtime/"
        elif n == "lib/arm64-v8a/libapp.so":
            k = "lib/arm64-v8a/libapp.so"
        elif n == "lib/arm64-v8a/libflutter.so":
            k = "lib/arm64-v8a/libflutter.so"
        elif n.startswith("lib/arm64-v8a/") and n.endswith(".so"):
            k = "Other lib/arm64-v8a/*.so"
        elif n.startswith("assets/flutter_assets/"):
            k = "assets/flutter_assets/"
        elif n.startswith("classes") and n.endswith(".dex"):
            k = "classes*.dex"
        elif n.startswith("res/"):
            k = "res/"
        else:
            k = "Other"
        buckets[k][0] += info.compress_size
        buckets[k][1] += info.file_size
        buckets[k][2] += 1

assert buckets["assets/runtime/"][2] == 0, "Runtime archive must NOT be bundled inside APK!"
print(f"\nDSH Feather v{pub_ver} APK: {apk_bytes / (1024 * 1024):.2f} MB  SHA-256: {sha256}")
for label, (comp, raw, cnt) in buckets.items():
    print(f"  {label:<30} {comp / (1024*1024):6.2f} MB (raw {raw / (1024*1024):6.2f} MB, {cnt} files)")
PY

if [[ -n "$OUT_DIR" ]]; then
  mkdir -p "$OUT_DIR"
  FINAL_NAME="dsh-feather-v${PUB_VER}-android-arm64.apk"
  cp "$APK_PATH" "$OUT_DIR/$FINAL_NAME"
  (cd "$OUT_DIR" && sha256sum "$FINAL_NAME" > SHA256SUMS.txt)
  echo "Copied release artifacts to $OUT_DIR/$FINAL_NAME"
fi
