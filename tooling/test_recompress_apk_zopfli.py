"""Unit tests for tooling/recompress_apk_zopfli.py (no Android SDK or advzip binary required)."""

import hashlib
import os
from pathlib import Path
import sys
import tempfile
import unittest
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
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


if __name__ == "__main__":
    unittest.main()
