# Security Policy

[中文](SECURITY.md) · [Website](https://mjyoke1111.github.io/dsh-Go/) · [Project Home](README.en.md)

Never post exploit details, API keys, launch tokens, SSH private keys, real user data, or unredacted logs in public issues, comments, or pull requests.

## Supported Versions

| Version | Security Support |
| --- | --- |
| `v3.1.x` (Latest) | ✅ Supported |
| `v3.0.x` | ⚠️ Please upgrade to `v3.1.x` (in-place via persistent keystore) |
| `v2.0.x` – `v2.7.x` | ⚠️ Please upgrade to `v3.1.x` (in-place via persistent keystore) |
| Legacy `v1.x` / `app/` | ❌ Unsupported |

## Reporting a Vulnerability Privately

GitHub **Private Vulnerability Reporting** is enabled on this repository:

1. Open [**Security Advisories**](https://github.com/mjyoke1111/dsh-Go/security/advisories/new) and use **Report a vulnerability** to submit details privately.
2. If you cannot access that form, open a public issue asking *only* for a private contact route — never include vulnerability details, reproduction data, or affected hosts publicly.

## What to Include

- DSH Feather version (**Settings › About**) and affected component or commit (`feather/`, `packages/dsh_client/`, `packages/dartssh2/`, `feather_crypto.{h,c}`, `libfeather_extract.so` / `libfeather_crypto.{so,dll}`, `site/feather/`, or `runtime/`).
- Platform and OS version (Android `arm64-v8a`, Linux, macOS, Windows, or iOS) and connection mode (`Local Engine`, `SSH Tunnel`, or `Direct HTTP`).
- Security impact, preconditions, and minimal reproduction steps using synthetic/fictional fixtures and redacted logs.
- If your own real API keys, tokens, or SSH private keys were exposed, revoke and rotate them immediately with the relevant provider.

## DSH Feather Security Architecture

- **6 Minimal Permissions**: Enforced via `tools:node="remove"`, `tooling/check_repo_health.py`, and automated `aapt2` release audits — zero accessibility, screen overlay, MediaProjection, camera, microphone, location, or external storage permissions.
- **Cross-Platform Credential Protection**: Host tokens and SSH secrets are encrypted fail-closed with zero silent plaintext fallback — off-main-thread Android Keystore **AES-256-GCM** on Android, **Apple CryptoKit + Keychain** on iOS, and **AES-256-GCM keyfiles (POSIX `0600` + parent symlink guards)** on Linux/macOS/Windows. Encrypted PEM passphrases are strictly isolated to local key decoding and never forwarded to remote password auth callbacks.
- **Native C11 Crypto & Transport Integrity**: Our zero-dependency C11 crypto core (`feather_crypto.{h,c}`, 43 symbols: AES-GCM v1/v2, ChaCha20-Poly1305, AES-CTR, SHA-256/512, HMAC-SHA256/512, Fused ETM, constant-time X25519) enforces constant-time tag verification before decryption and volatile key wiping (`feather_buf_wipe_free` / `feather_buf_wipe_free_auto`), verified under ASan + UBSan + LSan in both embedded and standalone modes. SSH tunnels enforce **TOFU host-key pinning & MITM rejection**. On-demand Schema-2 runtime downloads enforce HTTPS (blocking downgrades), verify integrity via **fused single-pass FIPS 180-4 SHA-256**, and extract with `O_NOFOLLOW` Tar-Slip / symlink-escape protection.
- **Static Website & Supply-Chain Hygiene**: The official website (`site/feather/`) enforces a strict zero-inline CSP with zero external runtime CDNs/fonts/trackers, validated by `site/feather/scripts/check-site.mjs` and `site.test.mjs` and published via commit-SHA-pinned `.github/workflows/pages.yml` or an exact `gh-pages` branch mirror (completely isolated from untouched upstream `site/home/`). `.github/dependabot.yml` tracks weekly GitHub Actions and Pub security updates.
- **Testing Boundaries**: Reproduce issues only on your own devices, accounts, and authorized environments. Note that running the local agent engine still sends model requests to the LLM API provider you configure.

## Disclosure Process

We will investigate, validate fixes, and coordinate public disclosure timing through the private advisory thread. As a community-maintained open-source project, no fixed SLA or bug bounty is guaranteed.
