#!/usr/bin/env python3
"""Verify DSH Feather version and Dart/Kotlin Schema-2 runtime contract sync.

Single source of truth called by both `tooling/build-feather.sh` and
`.github/workflows/feather-ci.yml`.
"""

import argparse
from pathlib import Path
import re
import sys

CONTRACT_PAIRS = (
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
)


def check_feather_contract(root: Path) -> tuple[str, int]:
    pubspec_path = root / "feather/pubspec.yaml"
    pubspec_src = pubspec_path.read_text(encoding="utf-8")
    m_pub = re.search(r"^version:\s*([^+\s]+)", pubspec_src, re.MULTILINE)
    if not m_pub:
        raise ValueError(f"Failed to parse version from {pubspec_path}")
    pub_ver = m_pub.group(1)

    updater_path = root / "feather/lib/state/update_checker.dart"
    updater_src = updater_path.read_text(encoding="utf-8")
    m_app = re.search(r"const\s+String\s+kFeatherAppVersion\s*=\s*'([^']+)'", updater_src)
    if not m_app:
        raise ValueError(f"Failed to parse kFeatherAppVersion from {updater_path}")
    if m_app.group(1) != pub_ver:
        raise ValueError(
            f"Version mismatch: kFeatherAppVersion={m_app.group(1)!r} != feather/pubspec.yaml version={pub_ver!r}"
        )

    dart_path = root / "feather/lib/core/runtime_contract.dart"
    kt_path = (
        root
        / "feather/android/app/src/main/kotlin/io/github/mjyoke1111/dsh_feather/runtime/FeatherRuntimeDownloader.kt"
    )
    dart_src = dart_path.read_text(encoding="utf-8")
    kt_src = kt_path.read_text(encoding="utf-8")

    values: dict[str, str] = {}
    for dart_name, kt_name, kind in CONTRACT_PAIRS:
        if kind == "str":
            md = re.search(rf"static\s+const\s+String\s+{dart_name}\s*=\s*'([^']+)'", dart_src)
            mk = re.search(rf'const\s+val\s+{kt_name}\s*=\s*"([^"]+)"', kt_src)
        else:
            md = re.search(rf"static\s+const\s+int\s+{dart_name}\s*=\s*([0-9_]+)", dart_src)
            mk = re.search(rf"const\s+val\s+{kt_name}\s*=\s*([0-9_]+)L?", kt_src)
        if not md:
            raise ValueError(f"Missing {dart_name} in {dart_path}")
        if not mk:
            raise ValueError(f"Missing {kt_name} in {kt_path}")
        dv = md.group(1).replace("_", "")
        kv = mk.group(1).replace("_", "")
        if dv != kv:
            raise ValueError(f"Runtime contract mismatch for {dart_name}/{kt_name}: Dart={dv!r} != Kotlin={kv!r}")
        values[dart_name] = dv

    if int(values["rootfsSizeBytes"]) != int(values["baseSizeBytes"]) + int(values["engineSizeBytes"]):
        raise ValueError(
            f"Schema-2 size invariant failed: rootfsSizeBytes={values['rootfsSizeBytes']} != "
            f"baseSizeBytes ({values['baseSizeBytes']}) + engineSizeBytes ({values['engineSizeBytes']})"
        )

    return pub_ver, len(CONTRACT_PAIRS)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--root",
        type=Path,
        default=Path(__file__).resolve().parent.parent,
        help="Repository root directory (default: parent of tooling/)",
    )
    args = parser.parse_args()
    try:
        pub_ver, count = check_feather_contract(args.root)
    except (OSError, ValueError) as exc:
        sys.exit(str(exc))
    print(f"CONTRACT_AUDIT=PASS (v{pub_ver}, {count} Schema-2 runtime constants in sync)")


if __name__ == "__main__":
    main()
