# DSH Feather GitHub Pages Site (`site/feather/`)

Standalone, zero-dependency static release website for **DSH Feather**, designed for subpath-safe GitHub Pages hosting at `/dsh-Go/`.

## Highlights

- **Zero external runtime dependencies**: No external font CDNs, third-party scripts, trackers, or external images. Uses native geometric system typography with `tabular-nums`, monospace reserved exclusively for SHA-256 digests and CLI commands.
- **Strict Content Security Policy**: Zero inline scripts, zero inline styles, and zero inline event handlers (`script-src 'self'; style-src 'self'`).
- **Bilingual & Dual-Theme**: Instant English / Simplified Chinese switcher and Light / Dark theme switcher with WCAG AA contrast (`>= 4.8:1`).
- **Live Release Hydration**: Reads `site/feather/public/site-data.json` immediately and asynchronously hydrates live GitHub Releases metadata when reachable, with graceful offline fallback.

## Local Preview & Verification

```bash
# 1. Regenerate high-DPI brand PNGs, website assets, and macOS/iOS/Windows icons
python3 tooling/generate_brand_assets.py

# 2. Preview locally at http://127.0.0.1:4173/dsh-Go/
node site/feather/scripts/dev-server.mjs

# 3. Run static validator (checks version sync against feather/pubspec.yaml)
node site/feather/scripts/check-site.mjs
# Before feather/pubspec.yaml is bumped to match staged release data:
node site/feather/scripts/check-site.mjs --skip-version-check

# 4. Run automated Node test suite
node --test site/feather/tests/site.test.mjs
```

## Syncing Release Metrics

When publishing a new release (for example `v3.1.0`), update `version`, `releaseTag`, artifact sizes, SHA-256 checksums, and benchmark figures in `site/feather/public/site-data.json`, regenerate brand assets if SVGs changed (`python3 tooling/generate_brand_assets.py`), and run `node site/feather/scripts/check-site.mjs && node --test site/feather/tests/site.test.mjs` before deploying `site/feather/public/` to GitHub Pages.

## Deploying to GitHub Pages

Two deployment paths are supported for `https://mjyoke1111.github.io/dsh-Go/`:

1. **GitHub Actions (`.github/workflows/pages.yml`)**: Automatically validates and deploys `site/feather/public/` on `main` pushes and published releases when GitHub Actions is enabled on the repository.
2. **Direct `gh-pages` branch publish (active when GitHub Actions is disabled)**: GitHub Pages serves the exact tree of `site/feather/public/` from the root of the orphan `gh-pages` branch (`build_type: legacy`). To publish cleanly from any machine without modifying `main`:

```bash
# Run from the repository root after verifying check-site.mjs and site.test.mjs pass
TMP_WT="$(mktemp -d)"
git fetch origin gh-pages || true
if git rev-parse --verify FETCH_HEAD >/dev/null 2>&1; then
  git worktree add --detach "$TMP_WT" FETCH_HEAD
else
  git worktree add --orphan -b gh-pages "$TMP_WT"
fi
find "$TMP_WT" -mindepth 1 -maxdepth 1 ! -name '.git' -exec rm -rf {} +
cp -a site/feather/public/. "$TMP_WT/"
(
  cd "$TMP_WT"
  git add -A
  git commit -m "chore(pages): deploy site/feather/public"
  git push origin HEAD:refs/heads/gh-pages
)
git worktree remove --force "$TMP_WT"
```

After deploying, verify all 16 files under `site/feather/public/` return `HTTP 200` with byte-identical parity and confirm `/dsh-Go/nonexistent/deep/route` returns `404.html` containing `<base href="/dsh-Go/">`.

## Upstream Note

`site/home/` belongs to upstream `ccch1mneyyy/dsh-Go` and is intentionally left untouched. All DSH Feather web assets live under `site/feather/` and `docs/brand/`.
