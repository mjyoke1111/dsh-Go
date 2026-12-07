## Summary

<!-- Concise description of the problem, why this change is needed, and the resulting behavior. Link related issues if applicable. -->

## Key Changes

<!-- Brief list or diagram of affected modules (feather/, packages/dsh_client/, packages/dartssh2/, runtime/, tooling/, site/feather/, docs/brand/, .github/). Note any compatibility or contract impacts. -->

## Verification

<!-- Record only commands actually executed and their real results. Do not mark skipped or unrun checks as passed. -->

| Check | Result | Notes / Scope |
| --- | --- | --- |
| `python3 tooling/check_repo_health.py` | | |
| `cd feather && flutter analyze && flutter test` | | |
| `feather/android/app/src/main/cpp` (C ASan+UBSan+LSan, embedded + standalone) | | |
| `cd feather/android && ./gradlew :app:testDebugUnitTest -x :app:compileFlutterBuildDebug -Dfeather.requireHostJni=true` | | |
| `cd packages/dsh_client && dart analyze && dart test` | | |
| `cd packages/dartssh2 && dart analyze && dart test` (with `FEATHER_CRYPTO_LIB`) | | |
| `node site/feather/scripts/check-site.mjs && node --test site/feather/tests/site.test.mjs` | | |
| `bash tooling/build-feather.sh --strict --out dist/` / `bash tooling/package-linux.sh` | | |

## Checklist

- [ ] No secrets, keystores (`key.properties`, `*.jks`), real tokens, or build caches included in the diff
- [ ] `feather/android/app/src/main/AndroidManifest.xml` stays strictly within the 6 minimal permissions
- [ ] Dart (`runtime_contract.dart`) and Kotlin (`FeatherRuntimeDownloader.kt`) runtime constants stay in sync if touched
- [ ] Upstream legacy `site/home/` and verbatim `LICENSE` remain untouched
- [ ] Bilingual documentation (`README.md` / `README.en.md`, `SECURITY`, `CONTRIBUTING`) and `site/feather/` updated if user-facing behavior changed
- [ ] Third-party attribution & artwork provenance updated in `THIRD_PARTY_NOTICES.md` / `ASSETS.md` if any external code/assets were added
