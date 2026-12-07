#!/usr/bin/env bash
# Ensure the Android NDK and CMake versions required by DSH Feather are installed
# under ANDROID_HOME/ANDROID_SDK_ROOT. Shared across CI jobs.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SDK_ROOT="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
if [[ -z "$SDK_ROOT" ]]; then
  echo "Error: ANDROID_HOME or ANDROID_SDK_ROOT must be set" >&2
  exit 1
fi

SDKMANAGER="${SDK_ROOT}/cmdline-tools/latest/bin/sdkmanager"
if [[ ! -x "$SDKMANAGER" ]]; then
  SDKMANAGER="$(command -v sdkmanager || true)"
fi
if [[ -z "$SDKMANAGER" || ! -x "$SDKMANAGER" ]]; then
  echo "Error: sdkmanager not found under ${SDK_ROOT}/cmdline-tools/latest/bin or PATH" >&2
  exit 1
fi

FLUTTER_NDK=""
if [[ -n "${FLUTTER_ROOT:-}" && -d "$FLUTTER_ROOT/packages/flutter_tools/gradle/src/main" ]]; then
  GRADLE_EXT="$(find "$FLUTTER_ROOT/packages/flutter_tools/gradle/src/main" -name 'FlutterExtension.*' -print -quit || true)"
  if [[ -n "$GRADLE_EXT" ]]; then
    FLUTTER_NDK="$(grep -oE 'ndkVersion[^"]*"[0-9.]+"' "$GRADLE_EXT" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)"
  fi
fi

PINNED_NDK="$(grep -oE 'ndkVersion[[:space:]]*=[[:space:]]*"[0-9.]+"' "$ROOT/feather/android/app/build.gradle.kts" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)"
TARGET_NDK="${PINNED_NDK:-${FLUTTER_NDK:-${ANDROID_NDK_VERSION:-28.2.13676358}}}"
TARGET_CMAKE="${ANDROID_CMAKE_VERSION:-3.22.1}"

echo "Resolved Android NDK version: ${TARGET_NDK} (CMake ${TARGET_CMAKE})"

pkgs=()
if [[ ! -f "${SDK_ROOT}/ndk/${TARGET_NDK}/source.properties" ]]; then
  pkgs+=("ndk;${TARGET_NDK}")
fi
if [[ ! -x "${SDK_ROOT}/cmake/${TARGET_CMAKE}/bin/cmake" ]]; then
  pkgs+=("cmake;${TARGET_CMAKE}")
fi

if [[ "${#pkgs[@]}" -gt 0 ]]; then
  yes | "$SDKMANAGER" --sdk_root="$SDK_ROOT" --licenses >/dev/null || true
  "$SDKMANAGER" --sdk_root="$SDK_ROOT" "${pkgs[@]}"
else
  echo "Android NDK ${TARGET_NDK} and CMake ${TARGET_CMAKE} already present."
fi
