# dsh_client

Pure-Dart client for the DeepSeek Harness `dsh web` API. Verified against DSH `0.2.0-rc.2`, `0.2.1-rc.2`, and `0.2.2-rc.1` (`runtime-arm64-v8a-r17`).

## Layers

| Layer | Role |
|---|---|
| `DshCarrier` | Pluggable transport: unary calls plus links that multiplex logical streams |
| `DshHttpCarrier` (default) | `DshConnection` (launch-token login, cookie, `Host` override, no `Origin`, loopback `Accept-Encoding: identity`), `POST /api/<endpoint>`, `/api/remote.mux` WebSocket |
| `DshRpc` | `call(endpoint, args)` → `{ok, value \| error}` |
| `DshMux` | `$events` ready handshake, generations, reconnect backoff, stream reopen/resync, pending approvals, guarded link teardown |
| `DshDecoderWorker` | Persistent background decode isolate (`wsShared` lane with `Isolate.immediate`, broad inline fallback) preventing UI jank on large frames |
| `DshClient` | App API: `connect`, `listSessions`, `createSession`, `watch`, `prompt`, `cancel`, `history`, `respondApproval`, `answerQuestion`, `listModels`, `setModel`, `setProviderKey`, `archiveSession`, `deleteSession`, `watchWorkspaces`, `hostEvents`, `renameSession`, `setPermissionPreset`, `executeCommand`, `close`, ... |
| `ChatTranscript` | Contiguous `_EventLog` + chunked CoW snapshot reducer with `lastApplyChangedView`, O(log N) binary-search `forkPointAfterReply`, denylist `_log` compaction, and zero-expand failure extraction |

## Carriers

```dart
// Local engine (unchanged):
final local = await DshClient.connect(launchUrl: 'dsh web: http://127.0.0.1:3080/?token=…');

// Any other carrier, e.g. the encrypted remote tunnel from package:dsh_remote:
final client = await DshClient.connectCarrier(myCarrier);   // or DshClient.withCarrier(myCarrier)
```

A carrier implements:

- `call(endpoint, args)`: returns `RpcOk` / `RpcError` for Host outcomes and throws for carrier failures.
- `openLink(options)`: returns a `DshMuxLink`. The link delivers `{type: item|end|error, streamId, ...}` frames for streams opened with `open(streamId, endpoint, {args})`, implements `cancel(streamId)`, and reports its own death once through `onLost`.

`DshMux` does everything above a single link, so a new carrier gets reconnects, generations and `watch()` resync for free.

Carriers can also narrow the surface:

- `supportsUplink`: when false, `MuxStream.send` throws `UnsupportedError`.
- `allowsEndpoint`: refused endpoints resolve to `METHOD_NOT_ALLOWED`, which `DshClient.supportsEndpoint` exposes.
- `DshCarrierRefusedException(code)`: a carrier throws it from `openLink` when only user action can help. The mux stops in `DshConnectionState.unauthorized` (like HTTP 401/403) until `mux.reconnect()`.

`DshClient.connection` is only available on the HTTP carrier; it throws `StateError` otherwise.

## Tests

```bash
dart pub get
dart analyze
dart test -x live                                   # 432 unit/protocol/isolate/transcript tests (incl. v25/v27/v31 suites)
DSH_LIVE_URL='<dsh web launch URL>' dart test test/live_test.dart   # real dsh web, no prompts
dart run bin/probe.dart --url '<launch url>' --list-only
```
