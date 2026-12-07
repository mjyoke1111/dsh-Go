#!/usr/bin/env python3
"""Deterministic brand artwork, website raster, and native platform icon generator.

Renders the AGPL-3.0 DSH Feather SVG masters in ``docs/brand/`` into high-DPI
PNGs, Open Graph cards, Apple touch icons, macOS/iOS ``AppIcon.appiconset``
assets, and multi-resolution Windows ``app_icon.ico``.

Primary renderer: Playwright headless Chromium (when installed) for studio-grade
typography and gradient fidelity, with automatic fallback to ``rsvg-convert``,
``cairosvg``, or ImageMagick (``magick`` / ``convert``).

Zero external Python dependencies are required when ``rsvg-convert`` is present.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import zlib
from pathlib import Path
from typing import Callable, Iterable

REPO_ROOT = Path(__file__).resolve().parent.parent
DOCS_BRAND = REPO_ROOT / "docs" / "brand"
SITE_ASSETS = REPO_ROOT / "site" / "feather" / "public" / "assets"
FEATHER_BRAND_SVG = REPO_ROOT / "feather" / "assets" / "brand" / "dsh_feather.svg"
MACOS_ICONSET = (
    REPO_ROOT
    / "feather"
    / "macos"
    / "Runner"
    / "Assets.xcassets"
    / "AppIcon.appiconset"
)
IOS_ICONSET = (
    REPO_ROOT
    / "feather"
    / "ios"
    / "Runner"
    / "Assets.xcassets"
    / "AppIcon.appiconset"
)
WINDOWS_ICO = (
    REPO_ROOT / "feather" / "windows" / "runner" / "resources" / "app_icon.ico"
)

PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"
WINDOWS_ICO_SIZES = (16, 24, 32, 48, 64, 128, 256)

# Full-bleed square iOS icon master (no alpha corners; iOS applies system squircle mask).
IOS_FULLBLEED_SVG = """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512" width="512" height="512">
  <defs>
    <linearGradient id="ios-bg" gradientUnits="userSpaceOnUse" x1="24" y1="0" x2="488" y2="512">
      <stop offset="0%" stop-color="#5877FF"/>
      <stop offset="48%" stop-color="#415FF2"/>
      <stop offset="100%" stop-color="#243DC9"/>
    </linearGradient>
    <radialGradient id="ios-sheen" gradientUnits="userSpaceOnUse" cx="156" cy="96" r="320">
      <stop offset="0%" stop-color="#9CB4FF" stop-opacity="0.38"/>
      <stop offset="60%" stop-color="#4D6BFE" stop-opacity="0.05"/>
      <stop offset="100%" stop-color="#1A2EA8" stop-opacity="0"/>
    </radialGradient>
    <linearGradient id="ios-plume-body" gradientUnits="userSpaceOnUse" x1="112" y1="428" x2="412" y2="96">
      <stop offset="0%" stop-color="#CFE0FF"/>
      <stop offset="45%" stop-color="#EDF4FF"/>
      <stop offset="100%" stop-color="#FFFFFF"/>
    </linearGradient>
    <linearGradient id="ios-plume-fin" gradientUnits="userSpaceOnUse" x1="142" y1="364" x2="404" y2="108">
      <stop offset="0%" stop-color="#EAF2FF"/>
      <stop offset="100%" stop-color="#FFFFFF"/>
    </linearGradient>
    <linearGradient id="ios-plume-belly" gradientUnits="userSpaceOnUse" x1="152" y1="414" x2="394" y2="288">
      <stop offset="0%" stop-color="#B7CEFF"/>
      <stop offset="100%" stop-color="#E7F0FF"/>
    </linearGradient>
    <radialGradient id="ios-spark" gradientUnits="userSpaceOnUse" cx="408" cy="374" r="36">
      <stop offset="0%" stop-color="#FFFFFF"/>
      <stop offset="70%" stop-color="#E2ECFF"/>
      <stop offset="100%" stop-color="#B9D0FF"/>
    </radialGradient>
  </defs>
  <rect x="0" y="0" width="512" height="512" fill="url(#ios-bg)"/>
  <rect x="0" y="0" width="512" height="512" fill="url(#ios-sheen)"/>
  <path d="M24,412 C148,260 288,156 492,84" fill="none" stroke="#FFFFFF" stroke-opacity="0.09" stroke-width="3"/>
  <g transform="translate(18, 18) scale(6.611111) translate(-18, -18)">
    <path d="M76.4,25C79.8,31.4 79.4,40.4 76.2,48C72.6,48.8 67.2,50.8 64.4,53C68.6,53 73,53.9 75,55.2C73,67.2 64.8,77.8 52.4,79.6C43.4,80.9 34.4,79.6 27.6,80.4C26.2,80.5 25.6,79.4 26.4,78.1C28,75.6 29,73.2 28.8,70.6C27.4,62.4 29.8,52.8 36.4,44.8C40.2,44.6 45.4,43.8 48.4,43C44.6,41.2 41.4,39.8 40.2,38.8C48.8,29.8 62.2,24.4 76.4,25Z" fill="url(#ios-plume-body)"/>
    <path d="M74.8,26.8C77.2,32.2 77,39.2 74.6,46.2C67,48.6 57.6,52.6 47.8,58.6C40,63.4 34.4,68.4 30.8,72.4C29.8,64.4 31.8,55 37.8,46.8C41.8,46.4 47,45.2 51.2,43.4C47.2,41 44,39.6 42.8,38.8C50.6,31.4 62.6,26.4 74.8,26.8Z" fill="url(#ios-plume-fin)"/>
    <path d="M72.8,56.6C70.8,66.2 63.4,75.8 52.2,77.7C44.6,78.9 37.6,78 32.6,76.6C37.4,71 44.4,65 53.2,60C60.4,55.8 67.4,54.8 72.8,56.6Z" fill="url(#ios-plume-belly)"/>
    <path d="M74.2,27.8 Q52.4,45.8 31.6,75.4" fill="none" stroke="#2B46D9" stroke-opacity="0.28" stroke-width="1.85" stroke-linecap="round"/>
    <circle cx="77.2" cy="72" r="4.4" fill="url(#ios-spark)"/>
  </g>
</svg>
"""


def build_og_card_svg(banner_svg_text: str) -> str:
    """Frame the 1280x640 banner cleanly into a full-bleed 1200x630 OG card with zero seams."""
    inner = banner_svg_text.strip()
    if inner.startswith("<?xml"):
        inner = inner.split("?>", 1)[1].strip()
    open_end = inner.find(">")
    if open_end == -1 or not inner.startswith("<svg"):
        raise ValueError("Invalid banner SVG master")
    inner_body = inner[open_end + 1 : inner.rfind("</svg>")]
    # Uniformly crop 2.3% off left/right margins (preserveAspectRatio="xMidYMid slice") so the
    # background gradient, grid, and glow bleed cleanly to all four edges with zero letterbox seams.
    return (
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1200 630" width="1200" height="630">'
        '<svg x="0" y="0" width="1200" height="630" viewBox="0 0 1280 640" preserveAspectRatio="xMidYMid slice">'
        f"{inner_body}"
        "</svg>"
        "</svg>"
    )


def read_png_info(path: Path) -> tuple[int, int, int, int]:
    """Return (width, height, bit_depth, color_type) from a PNG file."""
    data = path.read_bytes()
    if len(data) < 33 or data[:8] != PNG_SIGNATURE or data[12:16] != b"IHDR":
        raise ValueError(f"Not a valid PNG: {path}")
    width, height, bit_depth, color_type = struct.unpack(">IIBB", data[16:26])
    return width, height, bit_depth, color_type


def _paeth(a: int, b: int, c: int) -> int:
    p = a + b - c
    pa = abs(p - a)
    pb = abs(p - b)
    pc = abs(p - c)
    if pa <= pb and pa <= pc:
        return a
    if pb <= pc:
        return b
    return c


def _make_png_chunk(chunk_type: bytes, payload: bytes) -> bytes:
    crc = zlib.crc32(chunk_type)
    crc = zlib.crc32(payload, crc) & 0xFFFFFFFF
    return struct.pack(">I", len(payload)) + chunk_type + payload + struct.pack(">I", crc)


def convert_png_to_opaque_rgb(path: Path, bg_rgb: tuple[int, int, int] = (43, 70, 217)) -> None:
    """Convert an 8-bit RGBA PNG in place to an opaque 8-bit RGB PNG (no alpha channel).

    Apple App Store Connect rejects iOS app icons containing an alpha channel.
    Pure-Python implementation supporting all 5 PNG scanline filters.
    """
    data = path.read_bytes()
    if data[:8] != PNG_SIGNATURE:
        raise ValueError(f"Invalid PNG signature: {path}")

    pos = 8
    width = height = bit_depth = color_type = interlace = 0
    idat_parts: list[bytes] = []
    while pos < len(data):
        length = struct.unpack(">I", data[pos : pos + 4])[0]
        ctype = data[pos + 4 : pos + 8]
        payload = data[pos + 8 : pos + 8 + length]
        pos += 12 + length
        if ctype == b"IHDR":
            width, height, bit_depth, color_type, _, _, interlace = struct.unpack(
                ">IIBBBBB", payload
            )
        elif ctype == b"IDAT":
            idat_parts.append(payload)
        elif ctype == b"IEND":
            break

    if color_type == 2:
        return
    if color_type != 6 or bit_depth != 8 or interlace != 0:
        raise ValueError(
            f"Unsupported PNG format for RGB conversion ({path}): "
            f"color_type={color_type}, bit_depth={bit_depth}, interlace={interlace}"
        )

    raw = zlib.decompress(b"".join(idat_parts))
    bpp = 4
    stride = width * bpp
    prev = bytearray(stride)
    out_rows = bytearray()
    bg_r, bg_g, bg_b = bg_rgb

    offset = 0
    for _ in range(height):
        flt = raw[offset]
        offset += 1
        row = bytearray(raw[offset : offset + stride])
        offset += stride

        if flt == 1:  # Sub
            for i in range(bpp, stride):
                row[i] = (row[i] + row[i - bpp]) & 0xFF
        elif flt == 2:  # Up
            for i in range(stride):
                row[i] = (row[i] + prev[i]) & 0xFF
        elif flt == 3:  # Average
            for i in range(stride):
                left = row[i - bpp] if i >= bpp else 0
                row[i] = (row[i] + ((left + prev[i]) >> 1)) & 0xFF
        elif flt == 4:  # Paeth
            for i in range(stride):
                left = row[i - bpp] if i >= bpp else 0
                up = prev[i]
                up_left = prev[i - bpp] if i >= bpp else 0
                row[i] = (row[i] + _paeth(left, up, up_left)) & 0xFF
        elif flt != 0:
            raise ValueError(f"Unknown PNG filter {flt} in {path}")

        prev = row
        out_rows.append(0)  # Filter type 0 (None)
        for i in range(0, stride, 4):
            r, g, b, a = row[i], row[i + 1], row[i + 2], row[i + 3]
            if a == 255:
                out_rows.extend((r, g, b))
            elif a == 0:
                out_rows.extend((bg_r, bg_g, bg_b))
            else:
                inv = 255 - a
                out_rows.extend(
                    (
                        (r * a + bg_r * inv + 127) // 255,
                        (g * a + bg_g * inv + 127) // 255,
                        (b * a + bg_b * inv + 127) // 255,
                    )
                )

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    compressed = zlib.compress(bytes(out_rows), level=9)
    png_bytes = (
        PNG_SIGNATURE
        + _make_png_chunk(b"IHDR", ihdr)
        + _make_png_chunk(b"IDAT", compressed)
        + _make_png_chunk(b"IEND", b"")
    )
    path.write_bytes(png_bytes)


def pack_pngs_to_ico(png_entries: list[tuple[int, bytes]], out_path: Path) -> None:
    """Pack multi-resolution 32-bit PNG payloads into a deterministic Windows .ico file."""
    count = len(png_entries)
    header = struct.pack("<HHH", 0, 1, count)
    dir_entries = bytearray()
    payloads = bytearray()
    offset = 6 + 16 * count

    for size, png_data in png_entries:
        dim = 0 if size >= 256 else size
        dir_entries.extend(
            struct.pack(
                "<BBBBHHII",
                dim,
                dim,
                0,  # color palette count
                0,  # reserved
                1,  # color planes
                32,  # bits per pixel
                len(png_data),
                offset,
            )
        )
        payloads.extend(png_data)
        offset += len(png_data)

    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_bytes(header + bytes(dir_entries) + bytes(payloads))


class SvgRenderer:
    """Unified SVG->PNG renderer supporting Playwright Chromium, rsvg-convert, cairosvg, and ImageMagick."""

    def __init__(self, backend: str) -> None:
        self.backend = backend
        self._pw = None
        self._browser = None
        self._page = None

    def __enter__(self) -> "SvgRenderer":
        if self.backend == "playwright":
            from playwright.sync_api import sync_playwright  # type: ignore

            self._pw = sync_playwright().start()
            self._browser = self._pw.chromium.launch()
            self._page = self._browser.new_page()
        return self

    def __exit__(self, exc_type, exc, tb) -> None:
        if self._browser is not None:
            self._browser.close()
        if self._pw is not None:
            self._pw.stop()

    def render(self, svg_path: Path, out_png: Path, width: int, height: int) -> None:
        out_png.parent.mkdir(parents=True, exist_ok=True)
        if self.backend == "playwright":
            assert self._page is not None
            svg_text = svg_path.read_text(encoding="utf-8")
            self._page.set_viewport_size({"width": width, "height": height})
            html = (
                "<!doctype html><html><head><meta charset='utf-8'><style>"
                "html,body{margin:0;padding:0;width:100%;height:100%;overflow:hidden;background:transparent;}"
                "svg{display:block;width:100vw;height:100vh;}"
                "</style></head><body>"
                f"{svg_text}"
                "</body></html>"
            )
            self._page.set_content(html, wait_until="load")
            self._page.screenshot(path=str(out_png), omit_background=True)
        elif self.backend == "rsvg":
            subprocess.run(
                [
                    "rsvg-convert",
                    "--width",
                    str(width),
                    "--height",
                    str(height),
                    "--format",
                    "png",
                    "--output",
                    str(out_png),
                    str(svg_path),
                ],
                check=True,
            )
        elif self.backend == "cairosvg":
            import cairosvg  # type: ignore

            cairosvg.svg2png(
                url=str(svg_path),
                write_to=str(out_png),
                output_width=width,
                output_height=height,
            )
        elif self.backend == "magick":
            exe = shutil.which("magick") or shutil.which("convert")
            if not exe:
                raise RuntimeError("ImageMagick executable not found")
            subprocess.run(
                [
                    exe,
                    "-background",
                    "none",
                    "-density",
                    "288",
                    str(svg_path),
                    "-resize",
                    f"{width}x{height}!",
                    str(out_png),
                ],
                check=True,
            )
        else:
            raise ValueError(f"Unknown renderer backend: {self.backend}")

        w, h, _, _ = read_png_info(out_png)
        if (w, h) != (width, height):
            raise RuntimeError(
                f"Dimension mismatch for {out_png}: expected {width}x{height}, got {w}x{h}"
            )


def detect_renderer(requested: str) -> str:
    if requested != "auto":
        return requested

    # Primary preference: Playwright headless Chromium when both package & binary are runnable.
    try:
        from playwright.sync_api import sync_playwright  # type: ignore

        with sync_playwright() as pw:
            browser = pw.chromium.launch()
            browser.close()
        return "playwright"
    except Exception:
        pass

    if shutil.which("rsvg-convert"):
        return "rsvg"

    try:
        import cairosvg  # type: ignore  # noqa: F401

        return "cairosvg"
    except Exception:
        pass

    if shutil.which("magick") or shutil.which("convert"):
        return "magick"

    raise RuntimeError(
        "No SVG renderer found. Install Playwright Chromium, rsvg-convert, cairosvg, or ImageMagick."
    )


def parse_appiconset_entries(contents_json: Path) -> list[tuple[str, int]]:
    """Read unique (filename, pixel_size) pairs from an Xcode AppIcon.appiconset/Contents.json."""
    meta = json.loads(contents_json.read_text(encoding="utf-8"))
    seen: dict[str, int] = {}
    for entry in meta.get("images", []):
        filename = entry.get("filename")
        size_str = entry.get("size", "")
        scale_str = entry.get("scale", "1x")
        if not filename or "x" not in size_str:
            continue
        base_px = float(size_str.split("x", 1)[0])
        scale = float(scale_str.rstrip("x"))
        px = int(round(base_px * scale))
        if filename in seen and seen[filename] != px:
            raise ValueError(
                f"Conflicting sizes for {filename} in {contents_json}: {seen[filename]} vs {px}"
            )
        seen[filename] = px
    return sorted(seen.items(), key=lambda kv: (kv[1], kv[0]))


def generate_all(renderer_name: str, check_only: bool = False) -> list[str]:
    logo_svg = DOCS_BRAND / "dsh-feather-logo.svg"
    banner_svg = DOCS_BRAND / "dsh-feather-banner.svg"
    poster_svg = DOCS_BRAND / "dsh-feather-poster.svg"
    arch_svg = DOCS_BRAND / "dsh-feather-architecture.svg"

    for required in (logo_svg, banner_svg, poster_svg, arch_svg, FEATHER_BRAND_SVG):
        if not required.is_file():
            raise FileNotFoundError(f"Missing required SVG master: {required}")

    backend = detect_renderer(renderer_name)
    report: list[str] = []

    with tempfile.TemporaryDirectory(prefix="dsh_feather_brand_") as tmpdir:
        tmp = Path(tmpdir)
        ios_svg_path = tmp / "ios_fullbleed.svg"
        ios_svg_path.write_text(IOS_FULLBLEED_SVG, encoding="utf-8")

        og_svg_path = tmp / "og_card.svg"
        og_svg_path.write_text(
            build_og_card_svg(banner_svg.read_text(encoding="utf-8")),
            encoding="utf-8",
        )

        if check_only:
            msg = f"Detected renderer: {backend}"
            print(f"[generate_brand_assets] {msg}")
            report.append(msg)
            return report

        with SvgRenderer(backend) as renderer:
            # 1. Docs brand high-DPI PNGs
            docs_targets = [
                (banner_svg, DOCS_BRAND / "dsh-feather-banner.png", 2560, 1280),
                (poster_svg, DOCS_BRAND / "dsh-feather-poster.png", 1920, 1080),
                (logo_svg, DOCS_BRAND / "dsh-feather-logo.png", 1024, 1024),
                (arch_svg, DOCS_BRAND / "dsh-feather-architecture.png", 2560, 1280),
            ]
            for src, dst, w, h in docs_targets:
                renderer.render(src, dst, w, h)
                report.append(f"{dst.relative_to(REPO_ROOT)} ({w}x{h})")

            # 2. Website raster assets & exact brand SVG parity
            SITE_ASSETS.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(DOCS_BRAND / "dsh-feather-banner.png", SITE_ASSETS / "banner.png")
            shutil.copyfile(DOCS_BRAND / "dsh-feather-poster.png", SITE_ASSETS / "poster.png")
            shutil.copyfile(DOCS_BRAND / "dsh-feather-logo.png", SITE_ASSETS / "logo.png")
            shutil.copyfile(
                DOCS_BRAND / "dsh-feather-architecture.png",
                SITE_ASSETS / "architecture.png",
            )
            shutil.copyfile(FEATHER_BRAND_SVG, SITE_ASSETS / "dsh-feather.svg")

            og_png = SITE_ASSETS / "og-card.png"
            renderer.render(og_svg_path, og_png, 1200, 630)
            convert_png_to_opaque_rgb(og_png, bg_rgb=(11, 14, 20))
            report.append(f"{og_png.relative_to(REPO_ROOT)} (1200x630 RGB)")

            apple_touch = SITE_ASSETS / "apple-touch-icon.png"
            renderer.render(ios_svg_path, apple_touch, 180, 180)
            convert_png_to_opaque_rgb(apple_touch)
            report.append(f"{apple_touch.relative_to(REPO_ROOT)} (180x180 RGB)")

            for name in ("banner.png", "poster.png", "logo.png", "architecture.png", "dsh-feather.svg"):
                p = SITE_ASSETS / name
                report.append(f"{p.relative_to(REPO_ROOT)} ({p.stat().st_size} B)")

            # 3. macOS AppIcon.appiconset
            macos_entries = parse_appiconset_entries(MACOS_ICONSET / "Contents.json")
            for filename, px in macos_entries:
                out_path = MACOS_ICONSET / filename
                renderer.render(logo_svg, out_path, px, px)
                report.append(f"{out_path.relative_to(REPO_ROOT)} ({px}x{px} RGBA)")

            # 4. iOS AppIcon.appiconset (strictly opaque RGB — zero alpha channel)
            ios_entries = parse_appiconset_entries(IOS_ICONSET / "Contents.json")
            for filename, px in ios_entries:
                out_path = IOS_ICONSET / filename
                renderer.render(ios_svg_path, out_path, px, px)
                convert_png_to_opaque_rgb(out_path)
                _, _, _, ctype = read_png_info(out_path)
                if ctype != 2:
                    raise RuntimeError(f"Expected opaque RGB iOS icon for {out_path}, got type {ctype}")
                report.append(f"{out_path.relative_to(REPO_ROOT)} ({px}x{px} RGB)")

            # 5. Windows multi-resolution app_icon.ico (16/24/32/48/64/128/256)
            ico_entries: list[tuple[int, bytes]] = []
            for px in WINDOWS_ICO_SIZES:
                tmp_png = tmp / f"win_{px}.png"
                renderer.render(logo_svg, tmp_png, px, px)
                ico_entries.append((px, tmp_png.read_bytes()))
            pack_pngs_to_ico(ico_entries, WINDOWS_ICO)
            report.append(
                f"{WINDOWS_ICO.relative_to(REPO_ROOT)} "
                f"({len(WINDOWS_ICO_SIZES)} sizes: {','.join(str(s) for s in WINDOWS_ICO_SIZES)}, "
                f"{WINDOWS_ICO.stat().st_size} B)"
            )

    print(f"[generate_brand_assets] Renderer: {backend} | Generated {len(report)} outputs")
    for line in report:
        print(f"  - {line}")
    return report


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Render DSH Feather brand PNGs, website assets, and platform app icons."
    )
    parser.add_argument(
        "--renderer",
        choices=("auto", "playwright", "rsvg", "cairosvg", "magick"),
        default="auto",
        help="SVG rasterizer backend (default: auto, preferring Playwright Chromium).",
    )
    parser.add_argument(
        "--check-renderer",
        action="store_true",
        help="Only print the detected renderer and exit.",
    )
    args = parser.parse_args(argv)
    generate_all(args.renderer, check_only=args.check_renderer)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
