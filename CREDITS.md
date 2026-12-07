# Credits & Attribution

**DSH Feather** (`mjyoke1111/dsh-Go`, website [https://mjyoke1111.github.io/dsh-Go/](https://mjyoke1111.github.io/dsh-Go/)) — *Inspired by DeepSeek Harness* — is an independent, public **AGPL-3.0** multi-platform derivative of **[ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go)** focused on ultra-lightweight native efficiency across **Android, Linux x64, macOS, Windows, and iOS**, zero-dependency C11/FFI hardware-accelerated SSH crypto (`feather_crypto.{h,c}`), strictly 6 minimal Android permissions, a calm desktop-inspired UI, and clean side-by-side Android installs (`DSH Feather` / `io.github.mjyoke1111.dsh_feather`).

## Upstream & Core Open-Source Projects

- **Upstream Mobile Client**: [ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go) — original author [ccch1mneyyy](https://github.com/ccch1mneyyy) (GNU AGPL-3.0).
- **Underlying Agent Engine**: [DeepSeek Harness (`deepseek-ai/deepseek-harness`)](https://github.com/deepseek-ai/deepseek-harness) (MIT).
- **Remote Connection Protocol**: [DSHarness Remote (`liguobao/ds-harness-remote`)](https://github.com/liguobao/ds-harness-remote) (MIT).
- **Native Zstandard Decoder**: [Zstandard (`facebook/zstd` v1.5.7)](https://github.com/facebook/zstd) (BSD-3-Clause, decoder-only `zstddeclib.c` compiled into Android's `libfeather_extract.so` alongside original AGPL-3.0 `feather_extract.{h,c}` and `feather_crypto.{h,c}`).
- **Code Typography**: [JetBrains Mono](https://github.com/JetBrains/JetBrainsMono) (SIL OFL 1.1; `feather/assets/fonts/OFL.txt` registered into Flutter `LicenseRegistry`).
- **License**: GNU Affero General Public License v3.0 — see [LICENSE](LICENSE) (kept verbatim and unmodified).

## Artwork, Website & Third-Party Components

- **Original AGPL-3.0 Branding, Visual Suite & Website**: All non-AGPL upstream brand marks, mascot packs (Deepy, Pink Fish, Whale Girl), star stickers, whale glyphs, and `docs/assets/` showcase artwork from `ccch1mneyyy/dsh-Go` have been removed and replaced with original AGPL-3.0 **DSH Feather** assets in `feather/assets/brand/dsh_feather.svg`, `docs/brand/`, and the standalone official website in `site/feather/` ([https://mjyoke1111.github.io/dsh-Go/](https://mjyoke1111.github.io/dsh-Go/)). Upstream's non-AGPL `site/home/` directory is kept untouched solely for git history and is never built or deployed by DSH Feather. See [ASSETS.md](ASSETS.md).
- **Third-Party Code, Fonts & Runtime Components**: All third-party libraries, fonts, and runtime binaries retain their original licenses and attributions in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and [ASSETS.md](ASSETS.md). Legacy upstream ONNX speech models and proprietary Live2D companion packs (`whale-girl.zip`) are completely excluded from DSH Feather.

## Fork Policy

- **Independent Repository**: All DSH Feather development, issues, website publishing, and multi-platform releases stay strictly inside `mjyoke1111/dsh-Go`; we do not open external pull requests back to `ccch1mneyyy/dsh-Go`.
- **Package Isolation**: Release builds use `io.github.mjyoke1111.dsh_feather` (`DSH Feather`) signed with a persistent RSA-2048 release keystore, installing cleanly side-by-side alongside official `io.github.ccch1mneyyy.dsh_app` installs with full data isolation.
- **Change Log**: Full version history and fork-specific changes are recorded in [CHANGELOG.fork.md](CHANGELOG.fork.md).
