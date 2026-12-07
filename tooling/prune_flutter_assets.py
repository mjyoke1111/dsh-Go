#!/usr/bin/env python3
"""Prune redundant release Flutter assets while keeping FontManifest.json and AssetManifest.bin in sync."""

from __future__ import annotations

import json
import pathlib
import struct
import sys

STRIPPED_FONT_PREFIX = "packages/val_latex_flutter/fonts/latin-modern/"
# Keep base serif + monospace OTFs so LaTeX \textrm and \texttt retain true metrics;
# drop the 7 bold/italic/sans/caps OTFs (~365 KB compressed saved).
KEPT_LATIN_MODERN_OTFS = frozenset({
    "lmroman10-regular.otf",
    "lmmono10-regular.otf",
})
STRIPPED_SHADERS = frozenset({
    "shaders/ink_sparkle.frag",
    "packages/material_ui/shaders/ink_sparkle.frag",
})


class _StdCodecReader:
    def __init__(self, data: bytes) -> None:
        self.data = data
        self.pos = 0

    def _read_u8(self) -> int:
        v = self.data[self.pos]
        self.pos += 1
        return v

    def _read_size(self) -> int:
        b = self._read_u8()
        if b < 254:
            return b
        if b == 254:
            v = struct.unpack_from("<H", self.data, self.pos)[0]
            self.pos += 2
            return v
        v = struct.unpack_from("<I", self.data, self.pos)[0]
        self.pos += 4
        return v

    def _align(self, mod: int) -> None:
        rem = self.pos % mod
        if rem:
            self.pos += mod - rem

    def read_value(self) -> object:
        tag = self._read_u8()
        if tag == 0:
            return None
        if tag == 1:
            return True
        if tag == 2:
            return False
        if tag == 3:
            v = struct.unpack_from("<i", self.data, self.pos)[0]
            self.pos += 4
            return v
        if tag == 4:
            v = struct.unpack_from("<q", self.data, self.pos)[0]
            self.pos += 8
            return v
        if tag == 6:
            self._align(8)
            v = struct.unpack_from("<d", self.data, self.pos)[0]
            self.pos += 8
            return v
        if tag == 7:
            n = self._read_size()
            s = self.data[self.pos : self.pos + n].decode("utf-8")
            self.pos += n
            return s
        if tag == 8:
            n = self._read_size()
            b = self.data[self.pos : self.pos + n]
            self.pos += n
            return b
        if tag == 12:
            n = self._read_size()
            return [self.read_value() for _ in range(n)]
        if tag == 13:
            n = self._read_size()
            out: dict[object, object] = {}
            for _ in range(n):
                k = self.read_value()
                v = self.read_value()
                out[k] = v
            return out
        raise ValueError(f"Unsupported StandardMessageCodec tag: {tag}")


class _StdCodecWriter:
    def __init__(self) -> None:
        self.buf = bytearray()

    def _write_size(self, n: int) -> None:
        if n < 254:
            self.buf.append(n)
        elif n <= 0xFFFF:
            self.buf.append(254)
            self.buf.extend(struct.pack("<H", n))
        else:
            self.buf.append(255)
            self.buf.extend(struct.pack("<I", n))

    def _align(self, mod: int) -> None:
        rem = len(self.buf) % mod
        if rem:
            self.buf.extend(b"\x00" * (mod - rem))

    def write_value(self, value: object) -> None:
        if value is None:
            self.buf.append(0)
        elif isinstance(value, bool):
            self.buf.append(1 if value else 2)
        elif isinstance(value, int):
            if -2147483648 <= value <= 2147483647:
                self.buf.append(3)
                self.buf.extend(struct.pack("<i", value))
            else:
                self.buf.append(4)
                self.buf.extend(struct.pack("<q", value))
        elif isinstance(value, float):
            self.buf.append(6)
            self._align(8)
            self.buf.extend(struct.pack("<d", value))
        elif isinstance(value, str):
            raw = value.encode("utf-8")
            self.buf.append(7)
            self._write_size(len(raw))
            self.buf.extend(raw)
        elif isinstance(value, (bytes, bytearray)):
            self.buf.append(8)
            self._write_size(len(value))
            self.buf.extend(value)
        elif isinstance(value, list):
            self.buf.append(12)
            self._write_size(len(value))
            for item in value:
                self.write_value(item)
        elif isinstance(value, dict):
            self.buf.append(13)
            self._write_size(len(value))
            for k, v in value.items():
                self.write_value(k)
                self.write_value(v)
        else:
            raise TypeError(f"Unsupported StandardMessageCodec type: {type(value)!r}")


def decode_standard_message(data: bytes) -> object:
    reader = _StdCodecReader(data)
    value = reader.read_value()
    if reader.pos != len(data):
        raise ValueError(f"Trailing bytes in StandardMessageCodec payload: {len(data) - reader.pos}")
    return value


def encode_standard_message(value: object) -> bytes:
    writer = _StdCodecWriter()
    writer.write_value(value)
    return bytes(writer.buf)


def should_strip_asset(rel_path: str) -> bool:
    if rel_path in STRIPPED_SHADERS:
        return True
    if rel_path.startswith(STRIPPED_FONT_PREFIX) and rel_path.lower().endswith(".otf"):
        name = rel_path[len(STRIPPED_FONT_PREFIX) :].lower()
        return name not in KEPT_LATIN_MODERN_OTFS
    return False


def prune_assets_dir(assets_dir: pathlib.Path) -> int:
    removed = 0
    latin_dir = assets_dir / "packages/val_latex_flutter/fonts/latin-modern"
    if latin_dir.is_dir():
        for entry in sorted(latin_dir.iterdir()):
            if entry.is_file() and entry.suffix.lower() == ".otf":
                if entry.name.lower() not in KEPT_LATIN_MODERN_OTFS:
                    entry.unlink()
                    removed += 1

    for rel in STRIPPED_SHADERS:
        target = assets_dir / rel
        if target.is_file():
            target.unlink()
            removed += 1

    font_manifest = assets_dir / "FontManifest.json"
    if font_manifest.is_file():
        parsed = json.loads(font_manifest.read_text(encoding="utf-8"))
        if isinstance(parsed, list):
            changed = False
            kept_families = []
            for entry in parsed:
                if isinstance(entry, dict) and isinstance(entry.get("fonts"), list):
                    fonts = entry["fonts"]
                    kept_fonts = []
                    for font_obj in fonts:
                        asset = font_obj.get("asset") if isinstance(font_obj, dict) else None
                        if isinstance(asset, str) and should_strip_asset(asset):
                            changed = True
                        else:
                            kept_fonts.append(font_obj)
                    if not kept_fonts and fonts:
                        changed = True
                        continue
                    updated = dict(entry)
                    updated["fonts"] = kept_fonts
                    kept_families.append(updated)
                else:
                    kept_families.append(entry)
            if changed:
                font_manifest.write_text(
                    json.dumps(kept_families, ensure_ascii=False, separators=(",", ":")),
                    encoding="utf-8",
                )

    asset_manifest_bin = assets_dir / "AssetManifest.bin"
    if asset_manifest_bin.is_file():
        manifest = decode_standard_message(asset_manifest_bin.read_bytes())
        if isinstance(manifest, dict):
            changed = False
            pruned: dict[object, object] = {}
            for key, variants in manifest.items():
                if isinstance(key, str) and should_strip_asset(key):
                    changed = True
                    continue
                if isinstance(variants, list):
                    kept_variants = []
                    for variant in variants:
                        asset_path = variant.get("asset") if isinstance(variant, dict) else None
                        if isinstance(asset_path, str) and should_strip_asset(asset_path):
                            changed = True
                        else:
                            kept_variants.append(variant)
                    if not kept_variants and variants:
                        changed = True
                        continue
                    pruned[key] = kept_variants
                else:
                    pruned[key] = variants
            if changed:
                asset_manifest_bin.write_bytes(encode_standard_message(pruned))

    return removed


def main(argv: list[str]) -> int:
    total = 0
    for arg in argv[1:]:
        p = pathlib.Path(arg)
        if p.is_dir():
            total += prune_assets_dir(p)
    return 0 if total >= 0 else 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
