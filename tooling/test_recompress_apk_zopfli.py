"""Unit tests for tooling/recompress_apk_zopfli.py (no Android SDK or advzip binary required)."""

import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import recompress_apk_zopfli as raz  # noqa: E402
from recompress_apk_zopfli import (  # noqa: E402
    is_v1_signature_entry,
    must_remain_stored,
    parse_key_properties,
    recompress_apk,
)


class RecompressApkZopfliTest(unittest.TestCase):
    def _write_exec(self, path: Path, body: str) -> Path:
        path.write_text(f"#!{sys.executable}\n{body}", encoding="utf-8")
        path.chmod(0o755)
        return path

    def test_v1_signature_and_stored_predicates(self):
        self.assertTrue(is_v1_signature_entry("META-INF/MANIFEST.MF"))
        self.assertTrue(is_v1_signature_entry("META-INF/CERT.SF"))
        self.assertTrue(is_v1_signature_entry("META-INF/CERT.RSA"))
        self.assertFalse(is_v1_signature_entry("META-INF/services/com.example.Provider"))
        self.assertTrue(must_remain_stored("resources.arsc", zipfile.ZIP_DEFLATED))
        self.assertTrue(must_remain_stored("assets/dexopt/baseline.prof", zipfile.ZIP_DEFLATED))
        self.assertTrue(must_remain_stored("assets/dexopt/baseline.profm", zipfile.ZIP_DEFLATED))
        self.assertTrue(must_remain_stored("res/raw/keep.bin", zipfile.ZIP_STORED))
        self.assertFalse(must_remain_stored("classes.dex", zipfile.ZIP_DEFLATED))

    def test_recompress_preserves_stored_entries_and_passes_passwords_via_env(self):
        with tempfile.TemporaryDirectory(prefix="feather-zopfli-test-") as td:
            root = Path(td)
            keystore = root / "release.jks"
            keystore.write_bytes(b"fake-keystore")
            key_props = root / "key.properties"
            key_props.write_text(
                "storeFile=release.jks\n"
                "storePassword=super-secret-store-pass\n"
                "keyAlias=feather-key\n"
                "keyPassword=super-secret-key-pass\n",
                encoding="utf-8",
            )
            parsed = parse_key_properties(key_props)
            self.assertEqual(parsed["storeFileResolved"], str(keystore.resolve()))

            apk = root / "app-release.apk"
            resources_bytes = b"ARSC" * 512
            prof_bytes = b"PROF" * 256
            dex_bytes = (b"dex\n039\x00" + b"A" * 4096 + b"B" * 4096)
            so_bytes = (b"\x7fELF" + b"\x00\x11\x22\x33" * 2048)

            # Write initial APK with level-1 deflate so level-9 fake advzip shrinks it.
            with zipfile.ZipFile(apk, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=1) as zf:
                zf.writestr("resources.arsc", resources_bytes, compress_type=zipfile.ZIP_STORED)
                zf.writestr("assets/dexopt/baseline.prof", prof_bytes, compress_type=zipfile.ZIP_STORED)
                zf.writestr("classes.dex", dex_bytes, compress_type=zipfile.ZIP_DEFLATED)
                zf.writestr("lib/arm64-v8a/libfeather_extract.so", so_bytes, compress_type=zipfile.ZIP_DEFLATED)
                zf.writestr("META-INF/MANIFEST.MF", b"Manifest-Version: 1.0\n", compress_type=zipfile.ZIP_DEFLATED)
                zf.writestr("META-INF/CERT.RSA", b"old-sig", compress_type=zipfile.ZIP_DEFLATED)

            advzip_seen = root / "advzip_seen.txt"
            sign_log = root / "apksigner.txt"

            fake_advzip = self._write_exec(
                root / "advzip",
                f"""import pathlib, sys, zipfile
target = pathlib.Path(sys.argv[-1])
items = []
with zipfile.ZipFile(target, 'r') as zin:
    names = zin.namelist()
    pathlib.Path({str(advzip_seen)!r}).write_text('\\n'.join(names), encoding='utf-8')
    assert 'resources.arsc' not in names, 'advzip must never touch resources.arsc'
    assert 'assets/dexopt/baseline.prof' not in names, 'advzip must never touch baseline.prof'
    for info in zin.infolist():
        items.append((info.filename, zin.read(info.filename)))
with zipfile.ZipFile(target, 'w', compression=zipfile.ZIP_DEFLATED, compresslevel=9) as zout:
    for name, data in items:
        zout.writestr(name, data, compress_type=zipfile.ZIP_DEFLATED)
""",
            )
            fake_zipalign = self._write_exec(
                root / "zipalign",
                """import shutil, sys
if '-c' in sys.argv:
    assert '-p' in sys.argv and '4' in sys.argv
    sys.exit(0)
assert '-f' in sys.argv and '-p' in sys.argv and '4' in sys.argv
shutil.copy2(sys.argv[-2], sys.argv[-1])
""",
            )
            fake_apksigner = self._write_exec(
                root / "apksigner",
                f"""import os, pathlib, shutil, sys
cmd = sys.argv[1]
if cmd == 'verify':
    sys.exit(0)
assert cmd == 'sign'
joined = ' '.join(sys.argv)
assert 'super-secret-store-pass' not in joined
assert 'super-secret-key-pass' not in joined
assert os.environ.get('FEATHER_KS_PASS') == 'super-secret-store-pass'
assert os.environ.get('FEATHER_KEY_PASS') == 'super-secret-key-pass'
assert '--v2-signing-enabled true' in joined
assert '--v3-signing-enabled true' in joined
out = sys.argv[sys.argv.index('--out') + 1]
shutil.copy2(sys.argv[-1], out)
pathlib.Path({str(sign_log)!r}).write_text(joined, encoding='utf-8')
""",
            )

            orig_size, new_size, replaced = recompress_apk(
                apk_path=apk,
                key_properties_path=key_props,
                advzip=fake_advzip,
                zipalign=fake_zipalign,
                apksigner=fake_apksigner,
            )
            self.assertTrue(replaced)
            self.assertLessEqual(new_size, orig_size)
            self.assertEqual(
                set(advzip_seen.read_text(encoding="utf-8").splitlines()),
                {"classes.dex", "lib/arm64-v8a/libfeather_extract.so"},
            )
            self.assertTrue(sign_log.is_file())

            with zipfile.ZipFile(apk, "r") as zfinal:
                infos = {i.filename: i for i in zfinal.infolist()}
                self.assertEqual(infos["resources.arsc"].compress_type, zipfile.ZIP_STORED)
                self.assertEqual(infos["assets/dexopt/baseline.prof"].compress_type, zipfile.ZIP_STORED)
                self.assertEqual(infos["classes.dex"].compress_type, zipfile.ZIP_DEFLATED)
                self.assertNotIn("META-INF/CERT.RSA", infos)
                self.assertNotIn("META-INF/MANIFEST.MF", infos)
                self.assertEqual(hashlib.sha256(zfinal.read("resources.arsc")).digest(), hashlib.sha256(resources_bytes).digest())
                self.assertEqual(hashlib.sha256(zfinal.read("classes.dex")).digest(), hashlib.sha256(dex_bytes).digest())
                self.assertEqual(
                    hashlib.sha256(zfinal.read("lib/arm64-v8a/libfeather_extract.so")).digest(),
                    hashlib.sha256(so_bytes).digest(),
                )

    def _setup_fixture(self, root: Path, *, compresslevel: int = 1):
        keystore = root / "release.jks"
        keystore.write_bytes(b"fake-keystore")
        key_props = root / "key.properties"
        key_props.write_text(
            "storeFile=release.jks\n"
            "storePassword=store-pw\n"
            "keyAlias=feather\n"
            "keyPassword=key-pw\n",
            encoding="utf-8",
        )
        apk = root / "app-release.apk"
        with zipfile.ZipFile(apk, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=compresslevel) as zf:
            zf.writestr("resources.arsc", b"ARSC" * 256, compress_type=zipfile.ZIP_STORED)
            zf.writestr("classes.dex", b"dex\n039\x00" + b"A" * 4096, compress_type=zipfile.ZIP_DEFLATED)
        fake_zipalign = self._write_exec(
            root / "zipalign",
            """import shutil, sys
if '-c' in sys.argv:
    sys.exit(0)
shutil.copy2(sys.argv[-2], sys.argv[-1])
""",
        )
        fake_apksigner = self._write_exec(
            root / "apksigner",
            """import shutil, sys
if sys.argv[1] == 'verify':
    sys.exit(0)
out = sys.argv[sys.argv.index('--out') + 1]
shutil.copy2(sys.argv[-1], out)
""",
        )
        return apk, key_props, fake_zipalign, fake_apksigner

    def test_iterations_forwarding_via_api_and_cli_and_temp_cleanup(self):
        with tempfile.TemporaryDirectory(prefix="feather-zopfli-iter-") as td:
            root = Path(td)
            apk, key_props, fake_zipalign, fake_apksigner = self._setup_fixture(root)
            args_log = root / "advzip_args.txt"
            fake_advzip = self._write_exec(
                root / "advzip",
                f"""import pathlib, sys, zipfile
pathlib.Path({str(args_log)!r}).write_text('\\n'.join(sys.argv[1:]), encoding='utf-8')
target = pathlib.Path(sys.argv[-1])
items = []
with zipfile.ZipFile(target, 'r') as zin:
    for info in zin.infolist():
        items.append((info.filename, zin.read(info.filename)))
with zipfile.ZipFile(target, 'w', compression=zipfile.ZIP_DEFLATED, compresslevel=9) as zout:
    for name, data in items:
        zout.writestr(name, data, compress_type=zipfile.ZIP_DEFLATED)
""",
            )

            # Invalid iterations < 1 must raise ValueError cleanly.
            with self.assertRaises(ValueError):
                recompress_apk(
                    apk_path=apk,
                    key_properties_path=key_props,
                    advzip=fake_advzip,
                    zipalign=fake_zipalign,
                    apksigner=fake_apksigner,
                    iterations=0,
                )

            # CLI forwarding with --iterations 40.
            proc = subprocess.run(
                [
                    sys.executable,
                    str(Path(raz.__file__).resolve()),
                    str(apk),
                    "--key-properties",
                    str(key_props),
                    "--advzip",
                    str(fake_advzip),
                    "--zipalign",
                    str(fake_zipalign),
                    "--apksigner",
                    str(fake_apksigner),
                    "--iterations",
                    "40",
                ],
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertIn("ZOPFLI_RECOMPRESS=PASS", proc.stdout)
            seen_args = args_log.read_text(encoding="utf-8").splitlines()
            self.assertEqual(seen_args[:4], ["-z", "-4", "-i", "40"])
            # Temporary .feather-zopfli-* work directory must be cleaned up.
            leftovers = list(root.glob(".feather-zopfli-*"))
            self.assertEqual(leftovers, [])

    def test_rollback_when_recompressed_apk_is_larger(self):
        with tempfile.TemporaryDirectory(prefix="feather-zopfli-larger-") as td:
            root = Path(td)
            apk, key_props, fake_zipalign, fake_apksigner = self._setup_fixture(root, compresslevel=9)
            orig_bytes = apk.read_bytes()
            # Fake advzip inflates size by re-writing DEFLATED entry with compresslevel=0 (stored-in-deflate) + comment.
            fake_advzip = self._write_exec(
                root / "advzip",
                """import pathlib, sys, zipfile
target = pathlib.Path(sys.argv[-1])
items = []
with zipfile.ZipFile(target, 'r') as zin:
    for info in zin.infolist():
        items.append((info.filename, zin.read(info.filename)))
with zipfile.ZipFile(target, 'w', compression=zipfile.ZIP_DEFLATED, compresslevel=0) as zout:
    zout.comment = b'P' * 8192
    for name, data in items:
        zout.writestr(name, data, compress_type=zipfile.ZIP_DEFLATED)
""",
            )

            orig_size, new_size, replaced = recompress_apk(
                apk_path=apk,
                key_properties_path=key_props,
                advzip=fake_advzip,
                zipalign=fake_zipalign,
                apksigner=fake_apksigner,
                iterations=40,
            )
            self.assertFalse(replaced)
            self.assertGreater(new_size, orig_size)
            self.assertEqual(apk.read_bytes(), orig_bytes)
            self.assertEqual(list(root.glob(".feather-zopfli-*")), [])

    def test_sha_mismatch_aborts_and_cleans_temp_dir_leaving_original_intact(self):
        with tempfile.TemporaryDirectory(prefix="feather-zopfli-mismatch-") as td:
            root = Path(td)
            apk, key_props, fake_zipalign, fake_apksigner = self._setup_fixture(root)
            orig_bytes = apk.read_bytes()
            # Fake advzip silently corrupts classes.dex payload.
            fake_advzip = self._write_exec(
                root / "advzip",
                """import pathlib, sys, zipfile
target = pathlib.Path(sys.argv[-1])
items = []
with zipfile.ZipFile(target, 'r') as zin:
    for info in zin.infolist():
        data = zin.read(info.filename)
        if info.filename == 'classes.dex':
            data = b'CORRUPTED' + data[9:]
        items.append((info.filename, data))
with zipfile.ZipFile(target, 'w', compression=zipfile.ZIP_DEFLATED, compresslevel=9) as zout:
    for name, data in items:
        zout.writestr(name, data, compress_type=zipfile.ZIP_DEFLATED)
""",
            )

            with self.assertRaisesRegex(RuntimeError, "APK content mismatch"):
                recompress_apk(
                    apk_path=apk,
                    key_properties_path=key_props,
                    advzip=fake_advzip,
                    zipalign=fake_zipalign,
                    apksigner=fake_apksigner,
                    iterations=40,
                )
            self.assertEqual(apk.read_bytes(), orig_bytes)
            self.assertEqual(list(root.glob(".feather-zopfli-*")), [])


if __name__ == "__main__":
    unittest.main()
