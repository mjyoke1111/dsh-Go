# Credits & Attribution

**DSH Feather** (`mjyoke1111/dsh-Go`) — *Inspired by DeepSeek Harness* — is an independent, public **AGPL-3.0** derivative of **[ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go)** focused on lightweight mobile efficiency, a calm UI, and clean side-by-side Android installs (`DSH Feather` / `io.github.mjyoke1111.dsh_feather` and `DSH Feather Dev` / `io.github.mjyoke1111.dsh_feather.dev`).

## Upstream Projects

- **Upstream Mobile Client**: [https://github.com/ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go)
- **Original Upstream Author**: [ccch1mneyyy](https://github.com/ccch1mneyyy) (DSH-TUI / DSH Go)
- **Underlying Agent Engine**: [DeepSeek Harness (`deepseek-ai/deepseek-harness`)](https://github.com/deepseek-ai/deepseek-harness)
- **Remote Connection Protocol**: [DSHarness Remote (`liguobao/ds-harness-remote`)](https://github.com/liguobao/ds-harness-remote) (MIT)
- **License**: GNU Affero General Public License v3.0 — see [LICENSE](LICENSE) (kept verbatim and unmodified).

## Artwork & Third-Party Components

- **Original AGPL-3.0 Branding & Artwork**: All non-AGPL upstream brand marks, mascot packs (Deepy, Pink Fish, Whale Girl), star stickers, whale glyphs, and `docs/assets/` showcase artwork from `ccch1mneyyy/dsh-Go` have been removed and replaced with original AGPL-3.0 **DSH Feather** artwork as documented in [ASSETS.md](ASSETS.md).
- **Third-Party Code, Fonts & Models**: All third-party libraries, fonts, runtime binaries, and on-device speech models retain their original licenses and attributions in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and [ASSETS.md](ASSETS.md).
- **Proprietary Companion Pack Excluded**: The licensed Live2D companion pack (`whale-girl.zip`) is not included in this repository or its CI builds (`--no-companion`).

## Fork Policy

- **Independent Repository**: Upstream (`ccch1mneyyy/dsh-Go`) does not accept external pull requests (see `CONTRIBUTING.md` and `.github/workflows/pr-gate.yml`). All DSH Feather development stays strictly inside `mjyoke1111/dsh-Go`.
- **Package Isolation**: Release builds use `io.github.mjyoke1111.dsh_feather` (`DSH Feather`) and `--dev` builds use `io.github.mjyoke1111.dsh_feather.dev` (`DSH Feather Dev`, teal launcher background) with upstream update mirrors disabled, so they coexist cleanly alongside official `io.github.ccch1mneyyy.dsh_app` installs.
- **Change Log**: Fork-specific changes relative to upstream are recorded in [CHANGELOG.fork.md](CHANGELOG.fork.md).
