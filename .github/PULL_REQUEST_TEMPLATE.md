## Summary

<!-- Concise description of the problem, why this change is needed, and the resulting behavior. Link related issues if applicable. -->

## Key Changes

<!-- Brief list or diagram of affected modules (feather/, packages/dsh_client/, packages/dartssh2/, runtime/, tooling/). Note any compatibility or contract impacts. -->

## Verification

<!-- Record only commands actually executed and their real results. Do not mark skipped or unrun checks as passed. -->

| Check | Result | Notes / Scope |
| --- | --- | --- |
| `cd feather && flutter analyze && flutter test` | | |
| `feather/android/app/src/main/cpp` (C ASan+UBSan+LSan) | | |
| `cd feather/android && ./gradlew :app:testDebugUnitTest -x :app:compileFlutterBuildDebug -Dfeather.requireHostJni=true` | | |
| `cd packages/dsh_client && dart analyze && dart test` | | |
| `cd packages/dartssh2 && dart analyze && dart test` | | |
| `bash tooling/build-feather.sh --strict --out dist/` | | |

## Checklist

- [ ] No secrets, keystores (`key.properties`, `*.jks`), real tokens, or build caches included in the diff
- [ ] `feather/android/app/src/main/AndroidManifest.xml` stays strictly within the 6 minimal permissions
- [ ] Dart (`runtime_contract.dart`) and Kotlin (`FeatherRuntimeDownloader.kt`) runtime constants stay in sync if touched
- [ ] Bilingual documentation (`README.md` / `README.en.md`, `SECURITY`, `CONTRIBUTING`) updated if user-facing behavior changed
- [ ] Third-party attribution updated in `THIRD_PARTY_NOTICES.md` if any external code/assets were added
