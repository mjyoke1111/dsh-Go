#!/usr/bin/env python3
"""Zopfli-recompress DEFLATED entries inside an Android APK while keeping all
ZIP_STORED entries (including resources.arsc and baseline.prof*) uncompressed,
then zipalign (-p 4) and re-sign with apksigner (v2 + v3).
"""

import argparse
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile

V1_SIG_EXTENSIONS = (".SF", ".RSA", ".DSA", ".EC")


def is_v1_signature_entry(name: str) -> bool:
    if not name.startswith("META-INF/"):
        return False
    tail = name[len("META-INF/"):]
    if "/" in tail:
        return False
    upper = tail.upper()
    return upper == "MANIFEST.MF" or upper.endswith(V1_SIG_EXTENSIONS)


def must_remain_stored(name: str, orig_compress_type: int) -> bool:
    if orig_compress_type == zipfile.ZIP_STORED:
        return True
    if name == "resources.arsc":
        return True
    if name.startswith("assets/dexopt/baseline.prof"):
        return True
    return False


def _unescape_properties_value(raw: str) -> str:
    out: list[str] = []
    i = 0
    while i < len(raw):
        ch = raw[i]
        if ch == "\\" and i + 1 < len(raw):
            nxt = raw[i + 1]
            if nxt == "n":
                out.append("\n")
            elif nxt == "r":
                out.append("\r")
            elif nxt == "t":
                out.append("\t")
            else:
                out.append(nxt)
            i += 2
        else:
            out.append(ch)
            i += 1
    return "".join(out)


def parse_key_properties(path: Path) -> dict[str, str]:
    props: dict[str, str] = {}
    for raw_line in path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#") or line.startswith("!"):
            continue
        m = re.match(r"^([^=:\s]+)\s*[=:]\s*(.*)$", line)
        if not m:
            continue
        key, val = m.group(1), _unescape_properties_value(m.group(2))
        props[key] = val

    required = ("storeFile", "storePassword", "keyAlias", "keyPassword")
    missing = [k for k in required if not props.get(k)]
    if missing:
        raise ValueError(f"key.properties is missing required entries: {', '.join(missing)}")

    store_file = Path(props["storeFile"].strip())
    if not store_file.is_absolute():
        store_file = (path.parent / store_file).resolve()
    if not store_file.is_file():
        raise FileNotFoundError(f"Keystore file does not exist: {store_file}")
    props["storeFileResolved"] = str(store_file)
    return props


def _version_key(path: Path) -> list[int | str]:
    return [int(part) if part.isdigit() else part for part in re.split(r"(\d+)", path.name)]


def find_android_build_tool(name: str) -> Path | None:
    android_home = os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT") or ""
    if android_home:
        bt = Path(android_home) / "build-tools"
        if bt.is_dir():
            dirs = sorted((d for d in bt.iterdir() if d.is_dir()), key=_version_key)
            for d in reversed(dirs):
                cand = d / name
                if cand.is_file() and os.access(cand, os.X_OK):
                    return cand
    found = shutil.which(name)
    return Path(found) if found else None


def _clone_zipinfo(src: zipfile.ZipInfo, compress_type: int) -> zipfile.ZipInfo:
    dst = zipfile.ZipInfo(filename=src.filename, date_time=src.date_time)
    dst.compress_type = compress_type
    dst.external_attr = src.external_attr
    dst.create_system = src.create_system
    dst.flag_bits = src.flag_bits & ~0x08  # Clear data-descriptor flag when writing known lengths
    return dst


def recompress_apk(
    apk_path: Path,
    key_properties_path: Path,
    advzip: Path,
    zipalign: Path,
    apksigner: Path,
    iterations: int | None = None,
) -> tuple[int, int, bool]:
    if not apk_path.is_file():
        raise FileNotFoundError(f"APK not found: {apk_path}")
    if iterations is not None and iterations < 1:
        raise ValueError(f"iterations must be >= 1, got {iterations}")

    props = parse_key_properties(key_properties_path)
    orig_size = apk_path.stat().st_size

    expected_hashes: dict[str, str] = {}
    stored_names: set[str] = set()
    deflated_items: list[tuple[zipfile.ZipInfo, bytes]] = []
    stored_items: list[tuple[zipfile.ZipInfo, bytes]] = []

    with zipfile.ZipFile(apk_path, "r") as zin:
        for info in zin.infolist():
            if info.is_dir() or is_v1_signature_entry(info.filename):
                continue
            payload = zin.read(info.filename)
            expected_hashes[info.filename] = hashlib.sha256(payload).hexdigest()
            if must_remain_stored(info.filename, info.compress_type):
                stored_names.add(info.filename)
                stored_items.append((info, payload))
            else:
                deflated_items.append((info, payload))

    with tempfile.TemporaryDirectory(prefix=".feather-zopfli-", dir=apk_path.parent) as tmp_dir_str:
        tmp_dir = Path(tmp_dir_str)
        work_zip = tmp_dir / "repacked.apk"
        aligned_apk = tmp_dir / "aligned.apk"
        signed_apk = tmp_dir / "signed.apk"

        with zipfile.ZipFile(work_zip, "w", compression=zipfile.ZIP_DEFLATED) as zout:
            for info, payload in deflated_items:
                zout.writestr(_clone_zipinfo(info, zipfile.ZIP_DEFLATED), payload, compress_type=zipfile.ZIP_DEFLATED)

        if deflated_items:
            advzip_cmd = [str(advzip), "-z", "-4"]
            if iterations is not None:
                advzip_cmd.extend(["-i", str(iterations)])
            advzip_cmd.append(str(work_zip))
            subprocess.check_call(advzip_cmd)

        # Append STORED entries without touching or re-deflating the Zopfli-compressed entries.
        if stored_items:
            with zipfile.ZipFile(work_zip, "a") as zapp:
                for info, payload in stored_items:
                    zapp.writestr(_clone_zipinfo(info, zipfile.ZIP_STORED), payload, compress_type=zipfile.ZIP_STORED)

        subprocess.check_call([str(zipalign), "-f", "-p", "4", str(work_zip), str(aligned_apk)])

        sign_env = dict(os.environ)
        sign_env["FEATHER_KS_PASS"] = props["storePassword"]
        sign_env["FEATHER_KEY_PASS"] = props["keyPassword"]
        sign_cmd = [
            str(apksigner),
            "sign",
            "--ks",
            props["storeFileResolved"],
            "--ks-key-alias",
            props["keyAlias"],
            "--ks-pass",
            "env:FEATHER_KS_PASS",
            "--key-pass",
            "env:FEATHER_KEY_PASS",
            "--v1-signing-enabled",
            "false",
            "--v2-signing-enabled",
            "true",
            "--v3-signing-enabled",
            "true",
            "--out",
            str(signed_apk),
            str(aligned_apk),
        ]
        subprocess.check_call(sign_cmd, env=sign_env)

        subprocess.check_call([str(zipalign), "-c", "-p", "4", str(signed_apk)])
        subprocess.check_call([str(apksigner), "verify", str(signed_apk)])

        # Verify every original non-signature entry is preserved byte-for-byte and STORED entries stay STORED.
        actual_hashes: dict[str, str] = {}
        with zipfile.ZipFile(signed_apk, "r") as zcheck:
            for info in zcheck.infolist():
                if info.is_dir() or is_v1_signature_entry(info.filename):
                    continue
                if info.filename in stored_names and info.compress_type != zipfile.ZIP_STORED:
                    raise RuntimeError(
                        f"STORED invariant violated for {info.filename}: compress_type={info.compress_type}"
                    )
                actual_hashes[info.filename] = hashlib.sha256(zcheck.read(info.filename)).hexdigest()

        if actual_hashes != expected_hashes:
            missing = sorted(set(expected_hashes) - set(actual_hashes))
            extra = sorted(set(actual_hashes) - set(expected_hashes))
            changed = sorted(
                k for k in (set(expected_hashes) & set(actual_hashes)) if expected_hashes[k] != actual_hashes[k]
            )
            raise RuntimeError(
                f"APK content mismatch after Zopfli recompression: missing={missing}, extra={extra}, changed={changed}"
            )

        new_size = signed_apk.stat().st_size
        if new_size <= orig_size:
            os.replace(signed_apk, apk_path)
            return orig_size, new_size, True
        return orig_size, new_size, False


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apk", type=Path, help="APK file to recompress in place")
    parser.add_argument("--key-properties", type=Path, required=True, help="Path to Android key.properties")
    parser.add_argument("--advzip", type=Path, default=None, help="Path to advzip executable")
    parser.add_argument("--zipalign", type=Path, default=None, help="Path to zipalign executable")
    parser.add_argument("--apksigner", type=Path, default=None, help="Path to apksigner executable")
    parser.add_argument("--iterations", type=int, default=None, help="Optional Zopfli iteration count (-i)")
    parser.add_argument(
        "--if-available",
        action="store_true",
        help="Skip cleanly (exit 0) if advzip, zipalign, apksigner, or key.properties/keystore is unavailable",
    )
    args = parser.parse_args()

    advzip = args.advzip or (Path(shutil.which("advzip")) if shutil.which("advzip") else None)
    zipalign = args.zipalign or find_android_build_tool("zipalign")
    apksigner = args.apksigner or find_android_build_tool("apksigner")

    missing_reasons: list[str] = []
    if advzip is None or not advzip.is_file():
        missing_reasons.append("advzip not found")
    if zipalign is None or not zipalign.is_file():
        missing_reasons.append("zipalign not found")
    if apksigner is None or not apksigner.is_file():
        missing_reasons.append("apksigner not found")
    if not args.key_properties.is_file():
        missing_reasons.append(f"{args.key_properties.name} not present")
    else:
        try:
            parse_key_properties(args.key_properties)
        except (OSError, ValueError) as exc:
            missing_reasons.append(str(exc))

    if missing_reasons:
        if args.if_available:
            print(f"ZOPFLI_RECOMPRESS=SKIPPED ({'; '.join(missing_reasons)})")
            return
        sys.exit(f"ZOPFLI_RECOMPRESS=FAIL ({'; '.join(missing_reasons)})")

    assert advzip is not None and zipalign is not None and apksigner is not None
    orig_size, new_size, replaced = recompress_apk(
        apk_path=args.apk,
        key_properties_path=args.key_properties,
        advzip=advzip,
        zipalign=zipalign,
        apksigner=apksigner,
        iterations=args.iterations,
    )
    delta_kb = (orig_size - new_size) / 1024.0
    if replaced:
        print(
            f"ZOPFLI_RECOMPRESS=PASS ({orig_size:,} B -> {new_size:,} B, saved {delta_kb:.1f} KB, "
            "STORED entries preserved, zipalign + apksigner verified)"
        )
    else:
        print(
            f"ZOPFLI_RECOMPRESS=KEPT_ORIGINAL (recompressed {new_size:,} B >= original {orig_size:,} B)"
        )


if __name__ == "__main__":
    main()
