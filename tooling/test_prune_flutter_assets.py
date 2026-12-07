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


if __name__ == "__main__":
    unittest.main()
