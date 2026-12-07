#!/usr/bin/env python3
"""Whole-repository hygiene & production contract checker for DSH Feather.

Verifies:
  1. DSH Feather version & Dart/Kotlin Schema-2 runtime contract sync
  2. YAML syntax for `.github/workflows/*.yml`, `.github/dependabot.yml`,
     and `.github/ISSUE_TEMPLATE/*.yml`
  3. Relative Markdown/HTML links across top-level repository documentation
  4. AndroidManifest.xml exact 6 core permissions + `tools:node="remove"` guards
  5. Verbatim GNU AGPL-3.0 `LICENSE` presence
  6. GitHub Pages workflow (`.github/workflows/pages.yml`) & website entry
     (`site/feather/public/index.html`) presence
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass, field
from pathlib import Path
import re
import sys
from urllib.parse import unquote
import xml.etree.ElementTree as ET

try:
    import yaml
except ImportError as exc:  # pragma: no cover - Ubuntu runners include PyYAML
    raise SystemExit(f"PyYAML is required to run check_repo_health.py: {exc}") from exc

TOOLING_DIR = Path(__file__).resolve().parent
if str(TOOLING_DIR) not in sys.path:
    sys.path.insert(0, str(TOOLING_DIR))

import check_feather_contract  # noqa: E402

TOP_LEVEL_DOCS: tuple[str, ...] = (
    "README.md",
    "README.en.md",
    "CONTRIBUTING.md",
    "CONTRIBUTING.en.md",
    "SECURITY.md",
    "SECURITY.en.md",
    "CREDITS.md",
    "ASSETS.md",
    "AGENTS.md",
    "CHANGELOG.fork.md",
    "feather/README.md",
)

CORE_ANDROID_PERMISSIONS: frozenset[str] = frozenset(
    {
        "android.permission.INTERNET",
        "android.permission.ACCESS_NETWORK_STATE",
        "android.permission.FOREGROUND_SERVICE",
        "android.permission.FOREGROUND_SERVICE_SPECIAL_USE",
        "android.permission.POST_NOTIFICATIONS",
        "android.permission.WAKE_LOCK",
    }
)

REQUIRED_REMOVED_PERMISSIONS: frozenset[str] = frozenset(
    {
        "android.permission.READ_EXTERNAL_STORAGE",
        "android.permission.WRITE_EXTERNAL_STORAGE",
        "android.permission.READ_MEDIA_IMAGES",
        "android.permission.READ_MEDIA_VIDEO",
        "android.permission.READ_MEDIA_AUDIO",
        "android.permission.CAMERA",
    }
)

ANDROID_NS = "{http://schemas.android.com/apk/res/android}"
TOOLS_NS = "{http://schemas.android.com/tools}"

EXTERNAL_SCHEMES = (
    "http://",
    "https://",
    "mailto:",
    "tel:",
    "data:",
    "javascript:",
    "//",
)

RENDERED_ASSET_EXTENSIONS = frozenset({".png", ".webp", ".jpg", ".jpeg"})

_FENCED_CODE_RE = re.compile(r"(^|\n)(`{3,}|~{3,})[^\n]*\n.*?\n\2[ \t]*(?=\n|$)", re.DOTALL)
_INLINE_CODE_RE = re.compile(r"`[^`\n]+`")
_MD_LINK_RE = re.compile(r"!?\[[^\]]*\]\(([^)\n]+)\)")
_HTML_ATTR_RE = re.compile(
    r"""<(?:a|img)\b[^>]*?\b(?:href|src)\s*=\s*(?:"([^"]+)"|'([^']+)')""",
    re.IGNORECASE,
)


class RepoHealthError(ValueError):
    """Raised when one or more repository health checks fail."""


@dataclass
class RepoHealthReport:
    version: str
    contract_constants: int
    yaml_files_checked: int
    docs_checked: int
    links_checked: int
    skipped_rendered_assets: list[str] = field(default_factory=list)


def _strip_code_segments(markdown_text: str) -> str:
    without_fences = _FENCED_CODE_RE.sub(r"\1", markdown_text)
    return _INLINE_CODE_RE.sub("", without_fences)


def _clean_md_target(raw: str) -> str:
    target = raw.strip()
    if target.startswith("<") and ">" in target:
        return target[1 : target.index(">")].strip()
    # Drop optional Markdown link title after whitespace: (path/to/file "Title")
    parts = target.split(None, 1)
    return parts[0] if parts else ""


def extract_markdown_targets(markdown_text: str) -> list[str]:
    """Return all raw link/image targets from Markdown and inline HTML tags."""
    cleaned = _strip_code_segments(markdown_text)
    targets: list[str] = []
    for match in _MD_LINK_RE.finditer(cleaned):
        target = _clean_md_target(match.group(1))
        if target:
            targets.append(target)
    for match in _HTML_ATTR_RE.finditer(cleaned):
        target = (match.group(1) or match.group(2) or "").strip()
        if target:
            targets.append(target)
    return targets


def _is_rendered_brand_asset(rel_posix: str) -> bool:
    p = Path(rel_posix)
    if p.suffix.lower() not in RENDERED_ASSET_EXTENSIONS:
        return False
    return rel_posix.startswith(("docs/brand/", "site/feather/"))


def check_github_yaml(root: Path) -> int:
    """Validate YAML syntax for workflows, dependabot, and issue templates."""
    yaml_files: list[Path] = []
    workflows_dir = root / ".github/workflows"
    if not workflows_dir.is_dir():
        raise RepoHealthError(f"Missing workflows directory: {workflows_dir}")
    workflows = sorted(
        p for p in workflows_dir.iterdir() if p.is_file() and p.suffix in {".yml", ".yaml"}
    )
    if not workflows:
        raise RepoHealthError(f"No workflow YAML files found in {workflows_dir}")
    yaml_files.extend(workflows)

    dependabot = root / ".github/dependabot.yml"
    if not dependabot.is_file():
        raise RepoHealthError(f"Missing Dependabot configuration: {dependabot}")
    yaml_files.append(dependabot)

    templates_dir = root / ".github/ISSUE_TEMPLATE"
    if not templates_dir.is_dir():
        raise RepoHealthError(f"Missing ISSUE_TEMPLATE directory: {templates_dir}")
    templates = sorted(
        p for p in templates_dir.iterdir() if p.is_file() and p.suffix in {".yml", ".yaml"}
    )
    if not templates:
        raise RepoHealthError(f"No issue template YAML files found in {templates_dir}")
    yaml_files.extend(templates)

    errors: list[str] = []
    for path in yaml_files:
        rel = path.relative_to(root).as_posix()
        try:
            parsed = yaml.safe_load(path.read_text(encoding="utf-8"))
        except (OSError, yaml.YAMLError) as exc:
            errors.append(f"{rel}: invalid YAML ({exc})")
            continue
        if not isinstance(parsed, dict) or not parsed:
            errors.append(f"{rel}: YAML root must be a non-empty mapping")

    if errors:
        raise RepoHealthError("GitHub YAML validation failed:\n  - " + "\n  - ".join(errors))
    return len(yaml_files)


def check_markdown_links(
    root: Path,
    docs: tuple[str, ...] = TOP_LEVEL_DOCS,
    *,
    allow_missing_rendered_assets: bool = False,
) -> tuple[int, int, list[str]]:
    """Validate relative links across top-level Markdown documents."""
    root_resolved = root.resolve()
    errors: list[str] = []
    skipped_rendered: list[str] = []
    links_checked = 0

    for doc_rel in docs:
        doc_path = root / doc_rel
        if not doc_path.is_file():
            errors.append(f"Missing required documentation file: {doc_rel}")
            continue
        text = doc_path.read_text(encoding="utf-8")
        for raw_target in extract_markdown_targets(text):
            lower = raw_target.lower()
            if raw_target.startswith("#") or lower.startswith(EXTERNAL_SCHEMES):
                continue
            path_part = raw_target.split("#", 1)[0].split("?", 1)[0]
            path_part = unquote(path_part).strip()
            if not path_part:
                continue

            links_checked += 1
            if path_part.startswith("/"):
                candidate = (root_resolved / path_part.lstrip("/")).resolve()
            else:
                candidate = (doc_path.parent / path_part).resolve()

            try:
                rel_to_root = candidate.relative_to(root_resolved).as_posix()
            except ValueError:
                errors.append(f"{doc_rel}: relative link escapes repository root -> {raw_target}")
                continue

            if not candidate.exists():
                if allow_missing_rendered_assets and _is_rendered_brand_asset(rel_to_root):
                    skipped_rendered.append(f"{doc_rel} -> {rel_to_root}")
                    continue
                errors.append(f"{doc_rel}: broken relative link -> {raw_target} (resolved: {rel_to_root})")

    if errors:
        raise RepoHealthError("Markdown link audit failed:\n  - " + "\n  - ".join(errors))
    return len(docs), links_checked, skipped_rendered


def check_android_manifest(root: Path) -> None:
    """Verify AndroidManifest.xml keeps the exact 6 core permissions + remove guards."""
    manifest_path = root / "feather/android/app/src/main/AndroidManifest.xml"
    if not manifest_path.is_file():
        raise RepoHealthError(f"Missing AndroidManifest.xml: {manifest_path}")

    try:
        tree = ET.parse(manifest_path)
    except ET.ParseError as exc:
        raise RepoHealthError(f"Invalid XML in {manifest_path}: {exc}") from exc

    declared: set[str] = set()
    removed: set[str] = set()
    for tag in ("uses-permission", "uses-permission-sdk-23"):
        for elem in tree.getroot().findall(tag):
            name = elem.attrib.get(f"{ANDROID_NS}name", "").strip()
            node_action = elem.attrib.get(f"{TOOLS_NS}node", "").strip()
            if not name:
                raise RepoHealthError(f"AndroidManifest.xml contains <{tag}> without android:name")
            if node_action == "remove":
                removed.add(name)
            else:
                declared.add(name)

    missing_core = sorted(CORE_ANDROID_PERMISSIONS - declared)
    extra_core = sorted(declared - CORE_ANDROID_PERMISSIONS)
    missing_guards = sorted(REQUIRED_REMOVED_PERMISSIONS - removed)

    problems: list[str] = []
    if missing_core:
        problems.append(f"missing core permissions: {missing_core}")
    if extra_core:
        problems.append(f"unexpected extra permissions: {extra_core}")
    if missing_guards:
        problems.append(f'missing tools:node="remove" guards: {missing_guards}')
    if problems:
        raise RepoHealthError("AndroidManifest.xml permission contract failed: " + "; ".join(problems))


def check_license(root: Path) -> None:
    """Verify root AGPL-3.0 LICENSE exists and contains GNU AFFERO GENERAL PUBLIC LICENSE."""
    license_path = root / "LICENSE"
    if not license_path.is_file():
        raise RepoHealthError(f"Missing root LICENSE file: {license_path}")
    text = license_path.read_text(encoding="utf-8")
    if "GNU AFFERO GENERAL PUBLIC LICENSE" not in text:
        raise RepoHealthError("LICENSE does not contain 'GNU AFFERO GENERAL PUBLIC LICENSE'")


def check_pages_and_site(root: Path) -> None:
    """Verify GitHub Pages workflow and DSH Feather static site entry exist."""
    required = (
        ".github/workflows/pages.yml",
        "site/feather/public/index.html",
    )
    missing = [rel for rel in required if not (root / rel).is_file()]
    if missing:
        raise RepoHealthError("Missing required Pages/website files: " + ", ".join(missing))


def check_repo_health(
    root: Path,
    *,
    allow_missing_rendered_assets: bool = False,
) -> RepoHealthReport:
    """Run all repository health checks and return a summary report."""
    errors: list[str] = []
    version = ""
    contract_constants = 0
    yaml_count = 0
    docs_count = 0
    links_count = 0
    skipped_rendered: list[str] = []

    try:
        version, contract_constants = check_feather_contract.check_feather_contract(root)
    except (OSError, ValueError) as exc:
        errors.append(f"[contract] {exc}")

    try:
        yaml_count = check_github_yaml(root)
    except RepoHealthError as exc:
        errors.append(f"[yaml] {exc}")

    try:
        docs_count, links_count, skipped_rendered = check_markdown_links(
            root,
            allow_missing_rendered_assets=allow_missing_rendered_assets,
        )
    except RepoHealthError as exc:
        errors.append(f"[links] {exc}")

    try:
        check_android_manifest(root)
    except RepoHealthError as exc:
        errors.append(f"[manifest] {exc}")

    try:
        check_license(root)
    except RepoHealthError as exc:
        errors.append(f"[license] {exc}")

    try:
        check_pages_and_site(root)
    except RepoHealthError as exc:
        errors.append(f"[pages/site] {exc}")

    if errors:
        raise RepoHealthError("\n".join(errors))

    return RepoHealthReport(
        version=version,
        contract_constants=contract_constants,
        yaml_files_checked=yaml_count,
        docs_checked=docs_count,
        links_checked=links_count,
        skipped_rendered_assets=skipped_rendered,
    )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--root",
        type=Path,
        default=Path(__file__).resolve().parent.parent,
        help="Repository root directory (default: parent of tooling/)",
    )
    parser.add_argument(
        "--allow-missing-rendered-assets",
        action="store_true",
        help="Allow missing rendered PNG/WebP/JPG assets under docs/brand/ or site/feather/ in Markdown links",
    )
    args = parser.parse_args(argv)
    try:
        report = check_repo_health(
            args.root,
            allow_missing_rendered_assets=args.allow_missing_rendered_assets,
        )
    except (OSError, ValueError) as exc:
        print(f"REPO_HEALTH=FAIL\n{exc}", file=sys.stderr)
        return 1

    extra = ""
    if report.skipped_rendered_assets:
        extra = f", {len(report.skipped_rendered_assets)} rendered assets deferred"
    print(
        f"REPO_HEALTH=PASS (v{report.version}, {report.contract_constants} contract constants, "
        f"{report.yaml_files_checked} GitHub YAML files, {report.docs_checked} docs / "
        f"{report.links_checked} relative links, 6+6 Android permissions, AGPL-3.0 LICENSE, "
        f"Pages + site/feather{extra})"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
