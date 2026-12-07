"""Unit tests for tooling/check_repo_health.py."""

from __future__ import annotations

from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import check_feather_contract as cfc
import check_repo_health as crh


def _write(root: Path, rel: str, content: str) -> Path:
    path = root / rel
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8")
    return path


def _build_minimal_healthy_repo(root: Path) -> None:
    _write(root, "feather/pubspec.yaml", "name: dsh_feather\nversion: 3.1.0+1\n")
    _write(
        root,
        "feather/lib/state/update_checker.dart",
        "const String kFeatherAppVersion = '3.1.0';\n",
    )

    dart_lines = ["class RuntimeContract {"]
    kt_lines = ["object FeatherRuntimeDownloader {"]
    for dart_name, kt_name, kind in cfc.CONTRACT_PAIRS:
        if kind == "str":
            dart_lines.append(f"  static const String {dart_name} = 'val_{dart_name}';")
            kt_lines.append(f'  const val {kt_name} = "val_{dart_name}"')
        elif dart_name == "rootfsSizeBytes":
            dart_lines.append(f"  static const int {dart_name} = 300;")
            kt_lines.append(f"  const val {kt_name} = 300L")
        elif dart_name == "baseSizeBytes":
            dart_lines.append(f"  static const int {dart_name} = 100;")
            kt_lines.append(f"  const val {kt_name} = 100L")
        else:
            dart_lines.append(f"  static const int {dart_name} = 200;")
            kt_lines.append(f"  const val {kt_name} = 200L")
    dart_lines.append("}")
    kt_lines.append("}")
    _write(root, "feather/lib/core/runtime_contract.dart", "\n".join(dart_lines) + "\n")
    _write(
        root,
        "feather/android/app/src/main/kotlin/io/github/mjyoke1111/dsh_feather/runtime/FeatherRuntimeDownloader.kt",
        "\n".join(kt_lines) + "\n",
    )

    _write(
        root,
        "feather/android/app/src/main/AndroidManifest.xml",
        """<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    xmlns:tools="http://schemas.android.com/tools">
    <uses-permission android:name="android.permission.INTERNET" />
    <uses-permission android:name="android.permission.ACCESS_NETWORK_STATE" />
    <uses-permission android:name="android.permission.FOREGROUND_SERVICE" />
    <uses-permission android:name="android.permission.FOREGROUND_SERVICE_SPECIAL_USE" />
    <uses-permission android:name="android.permission.POST_NOTIFICATIONS" />
    <uses-permission android:name="android.permission.WAKE_LOCK" />
    <uses-permission android:name="android.permission.READ_EXTERNAL_STORAGE" tools:node="remove" />
    <uses-permission android:name="android.permission.WRITE_EXTERNAL_STORAGE" tools:node="remove" />
    <uses-permission android:name="android.permission.READ_MEDIA_IMAGES" tools:node="remove" />
    <uses-permission android:name="android.permission.READ_MEDIA_VIDEO" tools:node="remove" />
    <uses-permission android:name="android.permission.READ_MEDIA_AUDIO" tools:node="remove" />
    <uses-permission android:name="android.permission.CAMERA" tools:node="remove" />
    <application android:label="DSH Feather" />
</manifest>
""",
    )

    _write(
        root,
        "LICENSE",
        "GNU AFFERO GENERAL PUBLIC LICENSE\nVersion 3, 19 November 2007\n",
    )
    _write(root, ".github/workflows/pages.yml", "name: Pages\non:\n  workflow_dispatch:\njobs: {}\n")
    _write(root, ".github/dependabot.yml", "version: 2\nupdates: []\n")
    _write(root, ".github/ISSUE_TEMPLATE/config.yml", "blank_issues_enabled: true\n")
    _write(root, "site/feather/public/index.html", "<!doctype html><title>DSH Feather</title>\n")
    _write(root, "docs/brand/dsh-feather-banner.png", "png-stub")

    for doc in crh.TOP_LEVEL_DOCS:
        if doc == "README.md":
            content = (
                "# DSH Feather\n\n"
                "![Banner](docs/brand/dsh-feather-banner.png)\n"
                "[English](README.en.md#intro) · [License](LICENSE)\n"
                "<a href=\"SECURITY.md\">Security</a>\n"
                "```md\n[ignored-in-fence](does-not-exist.md)\n```\n"
                "Inline `[ignored](nope.md)` and [ext](https://example.com).\n"
            )
        elif doc == "feather/README.md":
            content = "# Feather\n\nSee [Root README](../README.md).\n"
        else:
            content = f"# {doc}\n\nSee [README](README.md).\n"
        _write(root, doc, content)


class RepoHealthTest(unittest.TestCase):
    def test_minimal_healthy_repo_passes(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _build_minimal_healthy_repo(root)
            report = crh.check_repo_health(root)
            self.assertEqual(report.version, "3.1.0")
            self.assertEqual(report.contract_constants, len(cfc.CONTRACT_PAIRS))
            self.assertEqual(report.yaml_files_checked, 3)
            self.assertEqual(report.docs_checked, len(crh.TOP_LEVEL_DOCS))
            self.assertGreaterEqual(report.links_checked, 10)
            self.assertEqual(crh.main(["--root", str(root)]), 0)

    def test_invalid_yaml_fails(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _build_minimal_healthy_repo(root)
            _write(root, ".github/workflows/broken.yml", "name: [unterminated\n")
            with self.assertRaisesRegex(crh.RepoHealthError, "broken.yml"):
                crh.check_repo_health(root)

    def test_broken_markdown_link_fails(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _build_minimal_healthy_repo(root)
            _write(root, "CREDITS.md", "# Credits\n\nBroken [link](missing_doc.md#sec).\n")
            with self.assertRaisesRegex(crh.RepoHealthError, "missing_doc.md"):
                crh.check_repo_health(root)

    def test_allow_missing_rendered_assets_flag(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _build_minimal_healthy_repo(root)
            (root / "docs/brand/dsh-feather-banner.png").unlink()

            with self.assertRaisesRegex(crh.RepoHealthError, "dsh-feather-banner.png"):
                crh.check_repo_health(root, allow_missing_rendered_assets=False)

            report = crh.check_repo_health(root, allow_missing_rendered_assets=True)
            self.assertEqual(len(report.skipped_rendered_assets), 1)

    def test_extra_android_permission_fails(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _build_minimal_healthy_repo(root)
            manifest = root / "feather/android/app/src/main/AndroidManifest.xml"
            manifest.write_text(
                manifest.read_text(encoding="utf-8").replace(
                    "<application",
                    '    <uses-permission android:name="android.permission.RECORD_AUDIO" />\n    <application',
                ),
                encoding="utf-8",
            )
            with self.assertRaisesRegex(crh.RepoHealthError, "RECORD_AUDIO"):
                crh.check_repo_health(root)

    def test_extra_android_permission_sdk23_fails(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _build_minimal_healthy_repo(root)
            manifest = root / "feather/android/app/src/main/AndroidManifest.xml"
            manifest.write_text(
                manifest.read_text(encoding="utf-8").replace(
                    "<application",
                    '    <uses-permission-sdk-23 android:name="android.permission.ACCESS_FINE_LOCATION" />\n    <application',
                ),
                encoding="utf-8",
            )
            with self.assertRaisesRegex(crh.RepoHealthError, "ACCESS_FINE_LOCATION"):
                crh.check_repo_health(root)

    def test_missing_tools_remove_guard_fails(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _build_minimal_healthy_repo(root)
            manifest = root / "feather/android/app/src/main/AndroidManifest.xml"
            manifest.write_text(
                manifest.read_text(encoding="utf-8").replace(
                    '    <uses-permission android:name="android.permission.CAMERA" tools:node="remove" />\n',
                    "",
                ),
                encoding="utf-8",
            )
            with self.assertRaisesRegex(crh.RepoHealthError, "CAMERA"):
                crh.check_repo_health(root)

    def test_tampered_license_fails(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _build_minimal_healthy_repo(root)
            _write(root, "LICENSE", "MIT License\n")
            with self.assertRaisesRegex(crh.RepoHealthError, "GNU AFFERO GENERAL PUBLIC LICENSE"):
                crh.check_repo_health(root)

    def test_missing_pages_or_site_index_fails(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _build_minimal_healthy_repo(root)
            (root / "site/feather/public/index.html").unlink()
            with self.assertRaisesRegex(crh.RepoHealthError, "site/feather/public/index.html"):
                crh.check_repo_health(root)

    def test_contract_version_mismatch_fails(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _build_minimal_healthy_repo(root)
            _write(root, "feather/lib/state/update_checker.dart", "const String kFeatherAppVersion = '9.9.9';\n")
            with self.assertRaisesRegex(crh.RepoHealthError, "Version mismatch"):
                crh.check_repo_health(root)


if __name__ == "__main__":
    unittest.main()
