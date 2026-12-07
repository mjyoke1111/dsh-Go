#!/usr/bin/env bash
# Reproducible local builder & verifier for DSH Feather (`feather/`).
#
# Usage:
#   bash tooling/build-feather.sh                      # analyze + parallel Flutter/Kotlin tests + signed arm64 APK + audit
#   bash tooling/build-feather.sh --strict --out dist/ # fail if aapt2/apksigner missing; copy APK + SHA256SUMS.txt
#   bash tooling/build-feather.sh --skip-tests         # fast local APK build + strict contract/permission/size audit
#   bash tooling/build-feather.sh --skip-pub-get       # reuse existing .dart_tool/package_config.json without pub get
#   bash tooling/build-feather.sh --max-apk-mb 13.0    # override release APK size budget in MiB (default: 13.0)
#   bash tooling/build-feather.sh --summary-md out.md  # write Markdown APK breakdown table for CI step summaries
#   bash tooling/build-feather.sh --no-split-debug-info # disable --obfuscate and --split-debug-info
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FEATHER="$ROOT/feather"

SKIP_PUB_GET=0
SKIP_ANALYZE=0
SKIP_TESTS=0
STRICT=0
SPLIT_DEBUG=1
MAX_APK_MB="13.0"
OUT_DIR=""
SUMMARY_MD=""

usage() {
  cat <<'EOF'
Reproducible local builder & verifier for DSH Feather (`feather/`).

Usage:
  bash tooling/build-feather.sh [options]

Options:
  --skip-pub-get          Skip `flutter pub get` (passes `--no-pub` to build)
  --skip-analyze          Skip `flutter analyze`
  --skip-tests            Skip Flutter and Kotlin unit/widget test suites
  --strict                Hard-fail if `aapt2`, `apksigner`, or Gradle is missing
  --max-apk-mb <N>        Maximum allowed APK size in MiB (default: 13.0)
  --no-split-debug-info   Disable `--obfuscate` and `--split-debug-info`
  --out <dir>             Copy release APK + SHA256SUMS.txt into <dir>
  --summary-md <path>     Write Markdown APK size breakdown table to <path>
  -h, --help              Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --skip-pub-get) SKIP_PUB_GET=1; shift ;;
    --skip-analyze) SKIP_ANALYZE=1; shift ;;
    --skip-tests) SKIP_TESTS=1; shift ;;
    --strict) STRICT=1; shift ;;
    --no-split-debug-info) SPLIT_DEBUG=0; shift ;;
    --max-apk-mb)
      if [[ $# -lt 2 || -z "${2:-}" ]]; then
        echo "Error: --max-apk-mb requires a positive numeric argument" >&2
        exit 2
      fi
      if [[ ! "$2" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
        echo "Error: invalid --max-apk-mb value: $2" >&2
        exit 2
      fi
      MAX_APK_MB="$2"
      shift 2
      ;;
    --out)
      if [[ $# -lt 2 || -z "${2:-}" ]]; then
        echo "Error: --out requires a directory argument" >&2
        exit 2
      fi
      OUT_DIR="$2"
      shift 2
      ;;
    --summary-md)
      if [[ $# -lt 2 || -z "${2:-}" ]]; then
        echo "Error: --summary-md requires a file path argument" >&2
        exit 2
      fi
      SUMMARY_MD="$2"
      shift 2
      ;;
    -h|--help)
      usage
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

# Verify Dart/Kotlin version and runtime contract constants stay in sync.
python3 - "$ROOT" "$PUB_VER" <<'PY'
import pathlib, re, sys

root = pathlib.Path(sys.argv[1])
pub_ver = sys.argv[2]

updater_path = root / "feather/lib/state/update_checker.dart"
updater_src = updater_path.read_text(encoding="utf-8")
m_app = re.search(r"const\s+String\s+kFeatherAppVersion\s*=\s*'([^']+)'", updater_src)
if not m_app:
    sys.exit(f"Failed to parse kFeatherAppVersion from {updater_path}")
if m_app.group(1) != pub_ver:
    sys.exit(
        f"Version mismatch: kFeatherAppVersion={m_app.group(1)!r} != feather/pubspec.yaml version={pub_ver!r}"
    )

dart_contract = (root / "feather/lib/core/runtime_contract.dart").read_text(encoding="utf-8")
kt_downloader = (
    root
    / "feather/android/app/src/main/kotlin/io/github/mjyoke1111/dsh_feather/runtime/FeatherRuntimeDownloader.kt"
).read_text(encoding="utf-8")

pairs = [
    ("releaseTag", "RELEASE_TAG", "str"),
    ("runtimeVersion", "RUNTIME_VERSION", "str"),
    ("dshVersion", "DSH_VERSION", "str"),
    ("nodeVersion", "NODE_VERSION", "str"),
    ("manifestUrl", "MANIFEST_URL", "str"),
    ("manifestSha256", "MANIFEST_SHA256", "str"),
    ("rootfsUrl", "ROOTFS_URL", "str"),
    ("rootfsSha256", "ROOTFS_SHA256", "str"),
    ("rootfsSizeBytes", "ROOTFS_SIZE_BYTES", "int"),
    ("baseSizeBytes", "BASE_SIZE_BYTES", "int"),
    ("engineUrl", "ENGINE_URL", "str"),
    ("engineSha256", "ENGINE_SHA256", "str"),
    ("engineSizeBytes", "ENGINE_SIZE_BYTES", "int"),
]
values = {}
for dart_name, kt_name, kind in pairs:
    if kind == "str":
        md = re.search(rf"static\s+const\s+String\s+{dart_name}\s*=\s*'([^']+)'", dart_contract)
        mk = re.search(rf'const\s+val\s+{kt_name}\s*=\s*"([^"]+)"', kt_downloader)
    else:
        md = re.search(rf"static\s+const\s+int\s+{dart_name}\s*=\s*([0-9_]+)", dart_contract)
        mk = re.search(rf"const\s+val\s+{kt_name}\s*=\s*([0-9_]+)L?", kt_downloader)
    if not md:
        sys.exit(f"Missing {dart_name} in feather/lib/core/runtime_contract.dart")
    if not mk:
        sys.exit(f"Missing {kt_name} in FeatherRuntimeDownloader.kt")
    dv = md.group(1).replace("_", "")
    kv = mk.group(1).replace("_", "")
    if dv != kv:
        sys.exit(f"Runtime contract mismatch for {dart_name}/{kt_name}: Dart={dv!r} != Kotlin={kv!r}")
    values[dart_name] = dv

if int(values["rootfsSizeBytes"]) != int(values["baseSizeBytes"]) + int(values["engineSizeBytes"]):
    sys.exit(
        f"Schema-2 size invariant failed: rootfsSizeBytes={values['rootfsSizeBytes']} != "
        f"baseSizeBytes ({values['baseSizeBytes']}) + engineSizeBytes ({values['engineSizeBytes']})"
    )

print(f"CONTRACT_AUDIT=PASS (v{pub_ver}, {len(pairs)} Schema-2 runtime constants in sync)")
PY

# Verify the 5 tiny arm64 native helpers (~0.25 MB compressed) exist before building.
REQUIRED_SO=(
  "$ROOT/runtime/out/arm64-v8a/jniLibs/arm64-v8a/libproot.so"
  "$ROOT/runtime/out/arm64-v8a/jniLibs/arm64-v8a/libproot-loader.so"
  "$ROOT/runtime/out/arm64-v8a/jniLibs/arm64-v8a/libtalloc.so"
  "$ROOT/runtime/out/arm64-v8a/jniLibs/arm64-v8a/libandroid-shmem.so"
  "$ROOT/runtime/out-tawcroot/jniLibs/arm64-v8a/libtawcroot.so"
)
MISSING_SO=()
for so in "${REQUIRED_SO[@]}"; do
  if [[ ! -f "$so" ]]; then
    MISSING_SO+=("$so")
  fi
done
if [[ "${#MISSING_SO[@]}" -gt 0 ]]; then
  for so in "${MISSING_SO[@]}"; do
    echo "Missing required native helper: $so" >&2
  done
  echo "Build the 4 arm64 PRoot helpers:  bash runtime/build-runtime.sh arm64-v8a" >&2
  echo "Build libtawcroot.so:             python3 -I runtime/tawcroot/build.py" >&2
  exit 1
fi

if [[ ! -f "$FEATHER/android/app/src/main/cpp/CMakeLists.txt" ]]; then
  echo "Missing native Zstd+Tar extractor CMake project: $FEATHER/android/app/src/main/cpp/CMakeLists.txt" >&2
  exit 1
fi

if [[ "$SKIP_PUB_GET" -eq 0 ]]; then
  echo "==> [1/5] flutter pub get (DSH Feather v${PUB_VER}, build ${BUILD_NUMBER})"
  (cd "$FEATHER" && flutter pub get)
else
  echo "==> [1/5] skipping flutter pub get (--skip-pub-get)"
fi

if [[ "$SKIP_TESTS" -eq 0 ]]; then
  echo "==> [2-3/5] Running Dart (analyze + flutter test) and Kotlin (JUnit 4) in parallel"
  LOG_DIR="$(mktemp -d)"
  trap 'rm -rf "$LOG_DIR"' EXIT

  (
    cd "$FEATHER"
    if [[ "$SKIP_ANALYZE" -eq 0 ]]; then
      flutter analyze
    fi
    flutter test
  ) > "$LOG_DIR/dart.log" 2>&1 &
  DART_PID=$!

  KOTLIN_PID=""
  if [[ -x "$FEATHER/android/gradlew" ]]; then
    (
      cd "$FEATHER/android"
      ./gradlew :app:testDebugUnitTest -x :app:compileFlutterBuildDebug --no-daemon
    ) > "$LOG_DIR/kotlin.log" 2>&1 &
    KOTLIN_PID=$!
  elif command -v gradle >/dev/null 2>&1; then
    (
      cd "$FEATHER/android"
      gradle :app:testDebugUnitTest -x :app:compileFlutterBuildDebug --no-daemon
    ) > "$LOG_DIR/kotlin.log" 2>&1 &
    KOTLIN_PID=$!
  elif [[ "$STRICT" -eq 1 ]]; then
    echo "Error: neither feather/android/gradlew nor gradle is available (--strict)" >&2
    wait "$DART_PID" || true
    exit 1
  else
    echo "Warning: neither feather/android/gradlew nor gradle found; skipping Kotlin unit tests" > "$LOG_DIR/kotlin.log"
  fi

  DART_RC=0
  wait "$DART_PID" || DART_RC=$?
  KOTLIN_RC=0
  if [[ -n "$KOTLIN_PID" ]]; then
    wait "$KOTLIN_PID" || KOTLIN_RC=$?
  fi

  echo "--- Dart verification (exit ${DART_RC}) ---"
  cat "$LOG_DIR/dart.log"
  echo "--- Kotlin verification (exit ${KOTLIN_RC}) ---"
  cat "$LOG_DIR/kotlin.log"

  if [[ "$DART_RC" -ne 0 || "$KOTLIN_RC" -ne 0 ]]; then
    echo "Verification failed (dart=${DART_RC}, kotlin=${KOTLIN_RC})" >&2
    exit 1
  fi
elif [[ "$SKIP_ANALYZE" -eq 0 ]]; then
  echo "==> [2/5] flutter analyze"
  (cd "$FEATHER" && flutter analyze)
fi

echo "==> [4/5] flutter build apk --release --target-platform android-arm64"
BUILD_ARGS=(
  build apk --release
  --target-platform android-arm64
  --build-number "$BUILD_NUMBER"
)
if [[ "$SKIP_PUB_GET" -eq 1 ]]; then
  BUILD_ARGS+=(--no-pub)
fi
if [[ "$SPLIT_DEBUG" -eq 1 ]]; then
  SYMBOLS_DIR="$FEATHER/build/symbols/v${PUB_VER}"
  mkdir -p "$SYMBOLS_DIR"
  BUILD_ARGS+=(--obfuscate --split-debug-info="$SYMBOLS_DIR")
fi
(cd "$FEATHER" && flutter "${BUILD_ARGS[@]}")

APK_PATH="$FEATHER/build/app/outputs/flutter-apk/app-release.apk"
if [[ ! -f "$APK_PATH" ]]; then
  echo "Expected APK not found at $APK_PATH" >&2
  exit 1
fi

echo "==> [5/5] Auditing APK permissions, signature, native libs, and size budget (<= ${MAX_APK_MB} MB)"
python3 - "$APK_PATH" "$PUB_VER" "$STRICT" "$MAX_APK_MB" "$SUMMARY_MD" <<'PY'
import hashlib, os, pathlib, re, shutil, subprocess, sys, zipfile

apk = pathlib.Path(sys.argv[1])
pub_ver = sys.argv[2]
strict = sys.argv[3] == "1"
max_apk_mb = float(sys.argv[4])
summary_md = sys.argv[5]

minimal_six = {
    "android.permission.INTERNET",
    "android.permission.ACCESS_NETWORK_STATE",
    "android.permission.FOREGROUND_SERVICE",
    "android.permission.FOREGROUND_SERVICE_SPECIAL_USE",
    "android.permission.POST_NOTIFICATIONS",
    "android.permission.WAKE_LOCK",
}
allowed = minimal_six | {
    "io.github.mjyoke1111.dsh_feather.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION",
}
required_helpers = {
    "lib/arm64-v8a/libproot.so",
    "lib/arm64-v8a/libproot-loader.so",
    "lib/arm64-v8a/libtalloc.so",
    "lib/arm64-v8a/libandroid-shmem.so",
    "lib/arm64-v8a/libtawcroot.so",
    "lib/arm64-v8a/libfeather_extract.so",
}
allowed_plugin_so = {
    "lib/arm64-v8a/libdartjni.so",
    "lib/arm64-v8a/libdatastore_shared_counter.so",
}
extractor_entry = "lib/arm64-v8a/libfeather_extract.so"
max_extractor_kb = 150
max_extractor_bytes = max_extractor_kb * 1024

def version_key(path: pathlib.Path):
    return [int(part) if part.isdigit() else part for part in re.split(r"(\d+)", path.name)]

android_home = os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT") or ""
aapt2 = apksigner = None
bt = pathlib.Path(android_home) / "build-tools"
if bt.is_dir():
    dirs = sorted((d for d in bt.iterdir() if d.is_dir()), key=version_key)
    for d in reversed(dirs):
        if aapt2 is None and (d / "aapt2").is_file():
            aapt2 = d / "aapt2"
        if apksigner is None and (d / "apksigner").is_file():
            apksigner = d / "apksigner"
if aapt2 is None and shutil.which("aapt2"):
    aapt2 = pathlib.Path(shutil.which("aapt2"))
if apksigner is None and shutil.which("apksigner"):
    apksigner = pathlib.Path(shutil.which("apksigner"))

if aapt2 and aapt2.is_file():
    badging = subprocess.check_output([str(aapt2), "dump", "badging", str(apk)], text=True)
    perms = set()
    for line in badging.splitlines():
        if line.startswith(("uses-permission:", "uses-permission-sdk-23:")) and "name='" in line:
            perms.add(line.split("name='", 1)[1].split("'", 1)[0])
    extra = perms - allowed
    missing = minimal_six - perms
    assert "name='io.github.mjyoke1111.dsh_feather'" in badging, "Package ID mismatch!"
    assert f"versionName='{pub_ver}'" in badging, f"versionName mismatch (expected {pub_ver})!"
    assert not extra, f"Unexpected permissions leaked into APK: {sorted(extra)}"
    assert not missing, f"Expected minimal permissions missing from APK: {sorted(missing)}"
    print(f"PERMISSION_AUDIT=PASS ({len(perms & minimal_six)}/6 core, {len(perms)} total declarations)")
elif strict:
    sys.exit("STRICT_AUDIT_FAIL: aapt2 not found under ANDROID_HOME/build-tools or PATH")
else:
    print("PERMISSION_AUDIT=SKIPPED (aapt2 not found; pass --strict to enforce)")

if apksigner and apksigner.is_file():
    subprocess.check_call([str(apksigner), "verify", str(apk)])
    print("APKSIGNER_VERIFY=PASS")
elif strict:
    sys.exit("STRICT_AUDIT_FAIL: apksigner not found under ANDROID_HOME/build-tools or PATH")
else:
    print("APKSIGNER_VERIFY=SKIPPED (apksigner not found; pass --strict to enforce)")

h = hashlib.sha256()
with apk.open("rb") as f:
    for chunk in iter(lambda: f.read(1 << 20), b""):
        h.update(chunk)
sha256 = h.hexdigest()
apk_bytes = apk.stat().st_size
apk_mb = apk_bytes / (1024 * 1024)

buckets = {
    "assets/runtime/": [0, 0, 0],
    "lib/arm64-v8a/libapp.so": [0, 0, 0],
    "lib/arm64-v8a/libflutter.so": [0, 0, 0],
    "lib/arm64-v8a/libfeather_extract.so": [0, 0, 0],
    "Other lib/arm64-v8a/*.so": [0, 0, 0],
    "assets/flutter_assets/": [0, 0, 0],
    "classes*.dex": [0, 0, 0],
    "res/": [0, 0, 0],
    "Other": [0, 0, 0],
}
present_entries = set()
arm64_so_entries = set()
non_arm64_so_entries = []
sqlite_leaks = []
extractor_comp_bytes = None
extractor_raw_bytes = None
with zipfile.ZipFile(apk) as z:
    for info in z.infolist():
        if info.is_dir():
            continue
        n = info.filename
        present_entries.add(n)
        so_name = pathlib.PurePosixPath(n).name
        if so_name.startswith("libsqlite3") and so_name.endswith(".so"):
            sqlite_leaks.append(n)
        if n.startswith("lib/") and n.endswith(".so"):
            if n.startswith("lib/arm64-v8a/"):
                arm64_so_entries.add(n)
            else:
                non_arm64_so_entries.append(n)
        if n == extractor_entry:
            extractor_comp_bytes = info.compress_size
            extractor_raw_bytes = info.file_size
        if n.startswith("assets/runtime/"):
            k = "assets/runtime/"
        elif n == "lib/arm64-v8a/libapp.so":
            k = "lib/arm64-v8a/libapp.so"
        elif n == "lib/arm64-v8a/libflutter.so":
            k = "lib/arm64-v8a/libflutter.so"
        elif n == extractor_entry:
            k = extractor_entry
        elif n.startswith("lib/arm64-v8a/") and n.endswith(".so"):
            k = "Other lib/arm64-v8a/*.so"
        elif n.startswith("assets/flutter_assets/"):
            k = "assets/flutter_assets/"
        elif "/" not in n and n.startswith("classes") and n.endswith(".dex"):
            k = "classes*.dex"
        elif n.startswith("res/"):
            k = "res/"
        else:
            k = "Other"
        buckets[k][0] += info.compress_size
        buckets[k][1] += info.file_size
        buckets[k][2] += 1

assert buckets["assets/runtime/"][2] == 0, "Runtime archive must NOT be bundled inside APK!"
assert not sqlite_leaks, f"Unused libsqlite3.so must NOT be bundled inside APK: {sqlite_leaks}"
assert not non_arm64_so_entries, f"Unexpected non-arm64 native libs bundled inside APK: {sorted(non_arm64_so_entries)}"
assert "lib/arm64-v8a/libapp.so" in present_entries, "Missing lib/arm64-v8a/libapp.so inside APK!"
assert "lib/arm64-v8a/libflutter.so" in present_entries, "Missing lib/arm64-v8a/libflutter.so inside APK!"
missing_helpers = sorted(required_helpers - present_entries)
assert not missing_helpers, f"Missing arm64 native helpers inside APK: {missing_helpers}"
assert extractor_comp_bytes is not None, f"Missing {extractor_entry} inside APK!"
assert extractor_comp_bytes <= max_extractor_bytes, (
    f"{extractor_entry} compressed size {extractor_comp_bytes / 1024:.1f} KB "
    f"({extractor_comp_bytes:,} B) exceeds {max_extractor_kb} KB budget!"
)
plugin_so_present = sorted(arm64_so_entries & allowed_plugin_so)
app_so_helpers = sorted(
    arm64_so_entries
    - {"lib/arm64-v8a/libapp.so", "lib/arm64-v8a/libflutter.so"}
    - allowed_plugin_so
)
unexpected_helpers = sorted(set(app_so_helpers) - required_helpers)
assert not unexpected_helpers, f"Unexpected extra arm64 native libs bundled inside APK: {unexpected_helpers}"
assert apk_mb <= max_apk_mb, f"APK size {apk_mb:.2f} MB exceeds --max-apk-mb {max_apk_mb:.2f} MB budget!"
print(
    f"NATIVE_AUDIT=PASS (0 runtime assets, 0 libsqlite3.so, "
    f"{len(app_so_helpers)}/{len(required_helpers)} app helpers + {len(plugin_so_present)} plugin .so + libapp.so + libflutter.so, "
    f"libfeather_extract.so {extractor_comp_bytes / 1024:.1f} <= {max_extractor_kb} KB "
    f"[raw {extractor_raw_bytes / 1024:.1f} KB], {apk_mb:.2f} <= {max_apk_mb:.2f} MB)"
)

print(f"\nDSH Feather v{pub_ver} APK: {apk_mb:.2f} MB ({apk_bytes:,} B)  SHA-256: {sha256}")
for label, (comp, raw, cnt) in buckets.items():
    print(f"  {label:<36} {comp / (1024*1024):6.2f} MB (raw {raw / (1024*1024):6.2f} MB, {cnt} files)")

if summary_md:
    md_path = pathlib.Path(summary_md)
    md_path.parent.mkdir(parents=True, exist_ok=True)
    lines = [
        "### APK Size Breakdown",
        "",
        "| Component | APK (MB) | Uncompressed (MB) | Share | Files |",
        "|---|---:|---:|---:|---:|",
    ]
    zip_comp = zip_raw = zip_files = 0
    for label, (comp, raw, cnt) in buckets.items():
        zip_comp += comp
        zip_raw += raw
        zip_files += cnt
        pct = (comp / apk_bytes * 100.0) if apk_bytes > 0 else 0.0
        lines.append(
            f"| `{label}` | {comp / (1024*1024):.2f} | {raw / (1024*1024):.2f} | {pct:.1f}% | {cnt} |"
        )
    sub_pct = (zip_comp / apk_bytes * 100.0) if apk_bytes > 0 else 0.0
    lines.append(
        f"| **ZIP entries subtotal** | **{zip_comp / (1024*1024):.2f}** | **{zip_raw / (1024*1024):.2f}** | **{sub_pct:.1f}%** | **{zip_files}** |"
    )
    lines.append(f"| **Total APK file** | **{apk_mb:.2f}** | — | **100.0%** | — |")
    md_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
PY

if [[ -n "$OUT_DIR" ]]; then
  mkdir -p "$OUT_DIR"
  FINAL_NAME="dsh-feather-v${PUB_VER}-android-arm64.apk"
  cp "$APK_PATH" "$OUT_DIR/$FINAL_NAME"
  (cd "$OUT_DIR" && sha256sum "$FINAL_NAME" > SHA256SUMS.txt)
  echo "Copied release artifacts to $OUT_DIR/$FINAL_NAME"
fi
