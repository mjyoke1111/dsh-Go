import json
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import prune_flutter_assets as pfa


class PruneFlutterAssetsTest(unittest.TestCase):
    def test_standard_codec_round_trip_and_asset_manifest_pruning(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            lm = root / "packages/val_latex_flutter/fonts/latin-modern"
            lm.mkdir(parents=True)
            (lm / "lmroman10-regular.otf").write_bytes(b"roman-regular")
            (lm / "lmmono10-regular.otf").write_bytes(b"mono-regular")
            (lm / "lmroman10-bold.otf").write_bytes(b"roman-bold")
            (lm / "lmsans10-regular.otf").write_bytes(b"sans-regular")

            sh1 = root / "shaders/ink_sparkle.frag"
            sh1.parent.mkdir(parents=True)
            sh1.write_bytes(b"sparkle")
            sh2 = root / "packages/material_ui/shaders/ink_sparkle.frag"
            sh2.parent.mkdir(parents=True)
            sh2.write_bytes(b"sparkle2")

            (root / "FontManifest.json").write_text(
                json.dumps([
                    {
                        "family": "packages/val_latex_flutter/LatinModernRoman",
                        "fonts": [
                            {"asset": "packages/val_latex_flutter/fonts/latin-modern/lmroman10-regular.otf"},
                            {"asset": "packages/val_latex_flutter/fonts/latin-modern/lmroman10-bold.otf", "weight": 700},
                        ],
                    },
                    {
                        "family": "packages/val_latex_flutter/LatinModernSans",
                        "fonts": [
                            {"asset": "packages/val_latex_flutter/fonts/latin-modern/lmsans10-regular.otf"},
                        ],
                    },
                    {
                        "family": "packages/val_latex_flutter/LatinModernMono",
                        "fonts": [
                            {"asset": "packages/val_latex_flutter/fonts/latin-modern/lmmono10-regular.otf"},
                        ],
                    },
                ]),
                encoding="utf-8",
            )

            original_manifest = {
                "packages/val_latex_flutter/fonts/latin-modern/lmroman10-regular.otf": [
                    {"asset": "packages/val_latex_flutter/fonts/latin-modern/lmroman10-regular.otf"}
                ],
                "packages/val_latex_flutter/fonts/latin-modern/lmmono10-regular.otf": [
                    {"asset": "packages/val_latex_flutter/fonts/latin-modern/lmmono10-regular.otf"}
                ],
                "packages/val_latex_flutter/fonts/latin-modern/lmroman10-bold.otf": [
                    {"asset": "packages/val_latex_flutter/fonts/latin-modern/lmroman10-bold.otf"}
                ],
                "packages/val_latex_flutter/fonts/latin-modern/lmsans10-regular.otf": [
                    {"asset": "packages/val_latex_flutter/fonts/latin-modern/lmsans10-regular.otf"}
                ],
                "shaders/ink_sparkle.frag": [{"asset": "shaders/ink_sparkle.frag"}],
                "packages/material_ui/shaders/ink_sparkle.frag": [
                    {"asset": "packages/material_ui/shaders/ink_sparkle.frag"}
                ],
                "assets/brand/dsh_feather.svg": [
                    {"asset": "assets/brand/dsh_feather.svg", "dpr": 2.0}
                ],
            }
            encoded = pfa.encode_standard_message(original_manifest)
            self.assertEqual(pfa.decode_standard_message(encoded), original_manifest)
            (root / "AssetManifest.bin").write_bytes(encoded)

            removed = pfa.prune_assets_dir(root)
            self.assertEqual(removed, 4)

            self.assertTrue((lm / "lmroman10-regular.otf").is_file())
            self.assertTrue((lm / "lmmono10-regular.otf").is_file())
            self.assertFalse((lm / "lmroman10-bold.otf").exists())
            self.assertFalse((lm / "lmsans10-regular.otf").exists())
            self.assertFalse(sh1.exists())
            self.assertFalse(sh2.exists())

            fm = json.loads((root / "FontManifest.json").read_text(encoding="utf-8"))
            families = [f["family"] for f in fm]
            self.assertEqual(
                families,
                [
                    "packages/val_latex_flutter/LatinModernRoman",
                    "packages/val_latex_flutter/LatinModernMono",
                ],
            )
            self.assertEqual(len(fm[0]["fonts"]), 1)

            decoded = pfa.decode_standard_message((root / "AssetManifest.bin").read_bytes())
            self.assertEqual(
                set(decoded.keys()),
                {
                    "packages/val_latex_flutter/fonts/latin-modern/lmroman10-regular.otf",
                    "packages/val_latex_flutter/fonts/latin-modern/lmmono10-regular.otf",
                    "assets/brand/dsh_feather.svg",
                },
            )
            self.assertEqual(decoded["assets/brand/dsh_feather.svg"][0]["dpr"], 2.0)

            # Idempotent re-run must remove 0 files and preserve manifests byte-for-byte.
            font_before = (root / "FontManifest.json").read_bytes()
            asset_before = (root / "AssetManifest.bin").read_bytes()
            removed_again = pfa.prune_assets_dir(root)
            self.assertEqual(removed_again, 0)
            self.assertEqual((root / "FontManifest.json").read_bytes(), font_before)
            self.assertEqual((root / "AssetManifest.bin").read_bytes(), asset_before)

    def test_standard_codec_all_tags_sizes_and_float_alignment(self) -> None:
        # Exercise every supported StandardMessageCodec tag:
        # 0 (None), 1 (True), 2 (False), 3 (int32), 4 (int64), 6 (float64),
        # 7 (UTF-8 str across <254, 254..65535, >65535 lengths), 8 (bytes), 12 (list), 13 (dict).
        str_u16 = "a" * 300
        str_u32 = "b" * 70_000
        payload = {
            "null": None,
            "bool_t": True,
            "bool_f": False,
            "i32_min": -2147483648,
            "i32_max": 2147483647,
            "i64_pos": 2147483648,
            "i64_neg": -2147483649,
            "f64": 3.141592653589793,
            "utf8": "中文🚀feather",
            "str_u16": str_u16,
            "str_u32": str_u32,
            "bytes": b"\x00\x01\xfe\xff",
            "nested_list": [None, True, False, 0, 1 << 40, -0.5, b"ok"],
        }
        encoded = pfa.encode_standard_message(payload)
        self.assertEqual(pfa.decode_standard_message(encoded), payload)

        # Verify 8-byte float64 alignment at every starting byte offset mod 8.
        for pad_len in range(8):
            aligned_case = [b"x" * pad_len, 1.5, "s" * pad_len, -42.25]
            raw = pfa.encode_standard_message(aligned_case)
            self.assertEqual(pfa.decode_standard_message(raw), aligned_case)

    def test_standard_codec_rejects_trailing_bytes_unknown_tag_and_bad_type(self) -> None:
        valid = pfa.encode_standard_message({"ok": True})
        with self.assertRaisesRegex(ValueError, "Trailing bytes"):
            pfa.decode_standard_message(valid + b"\x00")

        with self.assertRaisesRegex(ValueError, "Unsupported StandardMessageCodec tag"):
            pfa.decode_standard_message(bytes([99]))

        with self.assertRaises(TypeError):
            pfa.encode_standard_message({1, 2, 3})


if __name__ == "__main__":
    unittest.main()
