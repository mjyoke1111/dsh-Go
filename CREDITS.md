# Credits & Attribution

This repository (`mjyoke1111/dsh-Go`) is an independent, public **AGPL-3.0** development fork of **[ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go)**, maintained as a personal playground for experimenting with side-by-side Android builds (`DSH Go Dev`, package `io.github.ccch1mneyyy.dsh_app.dev`).

## Upstream Project

- **Upstream Repository**: [https://github.com/ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go)
- **Upstream Maintainer**: [ccch1mneyyy](https://github.com/ccch1mneyyy) (DSH-TUI / DSH Go)
- **Underlying Engine**: [DeepSeek Harness (`deepseek-ai/deepseek-harness`)](https://github.com/deepseek-ai/deepseek-harness)
- **License**: GNU Affero General Public License v3.0 — see [LICENSE](LICENSE) (kept verbatim and unmodified).

## Third-Party Components & Brand Assets

- All third-party code, libraries, fonts, and runtime components remain credited in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
- Brand marks, mascot artwork, and showcase imagery remain subject to the non-AGPL rights reserved by `ccch1mneyyy` as documented in [ASSETS.md](ASSETS.md). Per `ASSETS.md`, these assets are retained here solely for building, testing, and running this development repository; any public redistribution as a branded derivative product must replace them with original branding and artwork.
- The licensed companion pack (`whale-girl.zip`) is not included in this repository or its CI builds (`--no-companion`).

## Fork Policy

- **No External PRs Upstream**: Upstream (`ccch1mneyyy/dsh-Go`) does not accept external pull requests (see `CONTRIBUTING.md` and `.github/workflows/pr-gate.yml`). All experiments in this fork stay strictly inside `mjyoke1111/dsh-Go`.
- **Side-by-Side Isolation**: Dev APKs built from this fork use `applicationIdSuffix = ".dev"` (`io.github.ccch1mneyyy.dsh_app.dev`), label `DSH Go Dev`, a distinct teal adaptive launcher background, and disabled upstream update mirrors so they coexist cleanly alongside official DSH Go installs.
- **Change Log**: Fork-specific modifications are tracked in [CHANGELOG.fork.md](CHANGELOG.fork.md).
