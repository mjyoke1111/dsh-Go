# Security Policy

[中文](SECURITY.md) · [Project Home](README.en.md)

Never post exploit details, API keys, launch tokens, SSH private keys, real user data, or unredacted logs in public issues, comments, or pull requests.

## Supported Versions

| Version | Security Support |
| --- | --- |
| `v2.6.x` (Latest) | ✅ Supported |
| `v2.0.x` – `v2.5.x` | ⚠️ Please upgrade to `v2.6.x` (in-place via persistent keystore) |
| Legacy `v1.x` / `app/` | ❌ Unsupported |

## Reporting a Vulnerability Privately

GitHub **Private Vulnerability Reporting** is enabled on this repository:

1. Open [**Security Advisories**](https://github.com/mjyoke1111/dsh-Go/security/advisories/new) and use **Report a vulnerability** to submit details privately.
2. If you cannot access that form, open a public issue asking *only* for a private contact route — never include vulnerability details, reproduction data, or affected hosts publicly.

## What to Include

- DSH Feather version (**Settings › About**) and affected component or commit (`feather/`, `packages/dsh_client/`, `packages/dartssh2/`, `libfeather_extract.so`, or `runtime/`).
- Android version, ABI (`arm64-v8a`), and connection mode (`Local Engine`, `SSH Tunnel`, or `Direct HTTP`).
- Security impact, preconditions, and minimal reproduction steps using synthetic/fictional fixtures and redacted logs.
- If your own real API keys, tokens, or SSH private keys were exposed, revoke and rotate them immediately with the relevant provider.

## DSH Feather Security Architecture

- **6 Minimal Permissions**: Enforced via `tools:node="remove"` and automated `aapt2` release audits — zero accessibility, screen overlay, MediaProjection, camera, microphone, location, or external storage permissions.
- **Credential Protection**: Host tokens and SSH secrets are encrypted off the UI thread using Android Keystore **AES-256-GCM** (fail-closed, zero silent plaintext fallback). Encrypted PEM passphrases are strictly isolated to local key decoding and never forwarded to remote password auth callbacks.
- **Transport & Archive Integrity**: SSH tunnels enforce **TOFU host-key pinning & MITM rejection**. On-demand Schema-2 runtime downloads enforce HTTPS (blocking downgrades), verify integrity via **fused single-pass FIPS 180-4 SHA-256**, and extract with `O_NOFOLLOW` Tar-Slip / symlink-escape protection.
- **Testing Boundaries**: Reproduce issues only on your own devices, accounts, and authorized environments. Note that running the local agent engine still sends model requests to the LLM API provider you configure.

## Disclosure Process

We will investigate, validate fixes, and coordinate public disclosure timing through the private advisory thread. As a community-maintained open-source project, no fixed SLA or bug bounty is guaranteed.
