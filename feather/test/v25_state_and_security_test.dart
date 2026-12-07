import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart';
import 'package:dsh_feather/core/runtime_contract.dart';
import 'package:dsh_feather/runtime/engine_hibernate.dart';
import 'package:dsh_feather/runtime/runtime_bridge.dart';
import 'package:dsh_feather/runtime/runtime_controller.dart';
import 'package:dsh_feather/state/chat_model_pairing.dart';
import 'package:dsh_feather/state/chat_state.dart';
import 'package:dsh_feather/state/chat_telemetry.dart';
import 'package:dsh_feather/state/connection_state.dart';
import 'package:dsh_feather/state/diagnostics_state.dart';
import 'package:dsh_feather/state/drafts_state.dart';
import 'package:dsh_feather/state/host_tester.dart';
import 'package:dsh_feather/state/hosts_state.dart';
import 'package:dsh_feather/state/sessions_state.dart';
import 'package:dsh_feather/state/shared_prefs_provider.dart';
import 'package:dsh_feather/state/update_checker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/mock_dsh_server.dart';

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 5),
  String? reason,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException(reason ?? 'Condition not satisfied within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

class _GatedSecureStorage extends FeatherSecureStorage {
  _GatedSecureStorage({
    this.decryptGate,
    this.gatedCiphertext,
    this.failDecryptValues = const <String>{},
  });

  static const String _b64Tag = 'b64:';

  static String encodeToken(String plaintext) =>
      '${FeatherSecureStorage.encryptedPrefix}$_b64Tag${base64Url.encode(utf8.encode(plaintext))}';

  final Completer<void>? decryptGate;
  final String? gatedCiphertext;
  final Set<String> failDecryptValues;

  @override
  Future<String> encryptSecret(String plaintext) async {
    if (plaintext.isEmpty) {
      return plaintext;
    }
    return encodeToken(plaintext);
  }

  @override
  Future<String?> decryptSecret(String stored) async {
    if (stored.isEmpty || !FeatherSecureStorage.isEncrypted(stored)) {
      return stored;
    }
    if (gatedCiphertext != null && stored == gatedCiphertext && decryptGate != null) {
      await decryptGate!.future;
    }
    if (failDecryptValues.contains(stored)) {
      return null;
    }
    final payload = stored.substring(FeatherSecureStorage.encryptedPrefix.length);
    if (payload.startsWith(_b64Tag)) {
      return utf8.decode(base64Url.decode(payload.substring(_b64Tag.length)));
    }
    return 'plain:$payload';
  }
}

class _FakeRuntimeBridge implements FeatherRuntimeBridge {
  _FakeRuntimeBridge(
    this._status, {
    this.onGetStatus,
    this.onStart,
    this.onGetLogs,
  });

  final StreamController<RuntimeStatus> _controller = StreamController<RuntimeStatus>.broadcast();
  RuntimeStatus _status;
  final Future<RuntimeStatus> Function()? onGetStatus;
  final Future<RuntimeStatus> Function()? onStart;
  final Future<List<String>> Function()? onGetLogs;

  void emit(RuntimeStatus next) {
    _status = next;
    if (!_controller.isClosed) _controller.add(next);
  }

  Future<void> dispose() => _controller.close();

  @override
  Stream<RuntimeStatus> get statusStream => _controller.stream;

  @override
  Future<RuntimeStatus> getStatus() async {
    if (onGetStatus != null) return onGetStatus!();
    return _status;
  }

  @override
  Future<RuntimeStatus> installAndStart() async => start();

  @override
  Future<RuntimeStatus> start() async {
    if (onStart != null) return onStart!();
    return _status;
  }

  @override
  Future<RuntimeStatus> stop() async => _status;

  @override
  Future<void> setTurnRunning(bool running) async {}

  @override
  Future<List<String>> getLogs() async {
    if (onGetLogs != null) return onGetLogs!();
    return const <String>[];
  }

  @override
  Future<RuntimeStatus> uninstall() async {
    _status = RuntimeStatus.initial();
    return _status;
  }
}

class _GatedDiagnosticsBridge extends FeatherDiagnosticsBridge {
  const _GatedDiagnosticsBridge({
    required this.onFetch,
    required this.onClearCompileCache,
  });

  final Future<Map<String, Object?>?> Function() onFetch;
  final Future<int?> Function() onClearCompileCache;

  @override
  Future<Map<String, Object?>?> fetchDiagnostics() => onFetch();

  @override
  Future<int?> clearCompileCache() => onClearCompileCache();
}

class _LoopbackRedirectHttpClient implements HttpClient {
  _LoopbackRedirectHttpClient(this._delegate, this._targetPort);

  final HttpClient _delegate;
  final int _targetPort;

  @override
  Duration? get connectionTimeout => _delegate.connectionTimeout;

  @override
  set connectionTimeout(Duration? value) => _delegate.connectionTimeout = value;

  @override
  bool get autoUncompress => _delegate.autoUncompress;

  @override
  set autoUncompress(bool value) => _delegate.autoUncompress = value;

  @override
  Future<HttpClientRequest> getUrl(Uri url) {
    final redirected = Uri(
      scheme: 'http',
      host: InternetAddress.loopbackIPv4.address,
      port: _targetPort,
      path: url.path,
      query: url.hasQuery ? url.query : null,
    );
    return _delegate.getUrl(redirected);
  }

  @override
  void close({bool force = false}) => _delegate.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _LoopbackRedirectOverrides extends HttpOverrides {
  _LoopbackRedirectOverrides(this.port);

  final int port;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    return _LoopbackRedirectHttpClient(super.createHttpClient(context), port);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('HostsController & FeatherSecureStorage security hardening', () {
    test('saveHost and removeHost during cold-start hydration never abort decryption or leak enc:v1: blobs', () async {
      final cipherA = '${FeatherSecureStorage.encryptedPrefix}cipherA';
      final cipherC = '${FeatherSecureStorage.encryptedPrefix}cipherC';
      SharedPreferences.setMockInitialValues(<String, Object>{
        'feather.hosts.v1': jsonEncode(<Map<String, Object?>>[
          HostProfile(
            id: 'host-a',
            name: 'Host A',
            kind: HostKind.directHttp,
            url: 'http://127.0.0.1:9101',
            token: cipherA,
          ).toJson(),
          HostProfile(
            id: 'host-c',
            name: 'Host C',
            kind: HostKind.directHttp,
            url: 'http://127.0.0.1:9103',
            token: cipherC,
          ).toJson(),
        ]),
        'feather.active_host_id.v1': 'host-a',
      });
      final prefs = await SharedPreferences.getInstance();
      final decryptGate = Completer<void>();
      final storage = _GatedSecureStorage(
        decryptGate: decryptGate,
        gatedCiphertext: cipherA,
      );
      final bridge = _FakeRuntimeBridge(RuntimeStatus.initial());
      addTearDown(bridge.dispose);

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          secureStorageProvider.overrideWithValue(storage),
          runtimeBridgeProvider.overrideWithValue(bridge),
        ],
      );
      addTearDown(container.dispose);

      // Cold start: host-a and host-c hold enc:v1:... so secretsHydrated starts false.
      expect(container.read(hostsProvider).secretsHydrated, isFalse);

      // ConnectionController must NOT open a client while activeHost still has enc:v1:...
      container.read(connectionProvider);
      expect(container.read(connectionProvider).client, isNull);

      // Mutate unrelated hosts (saveHost + removeHost) BEFORE decryption completes.
      final notifier = container.read(hostsProvider.notifier);
      await notifier.saveHost(
        const HostProfile(
          id: 'host-b',
          name: 'Host B',
          kind: HostKind.directHttp,
          url: 'http://127.0.0.1:9102',
          token: 'plain-token-b',
        ),
      );
      expect(container.read(hostsProvider).secretsHydrated, isFalse);

      await notifier.removeHost('host-c');
      expect(container.read(hostsProvider).secretsHydrated, isFalse);
      expect(container.read(connectionProvider).client, isNull);

      // Release decryption gate -> hydration must finish for untouched host-a.
      decryptGate.complete();
      await _waitUntil(
        () => container.read(hostsProvider).secretsHydrated,
        reason: 'HostsController should finish hydrating untouched encrypted hosts',
      );

      final hydratedHosts = container.read(hostsProvider).hosts;
      final hostA = hydratedHosts.firstWhere((h) => h.id == 'host-a');
      final hostB = hydratedHosts.firstWhere((h) => h.id == 'host-b');
      expect(hostA.token, 'plain:cipherA');
      expect(hostB.token, 'plain-token-b');
      expect(hydratedHosts.any((h) => h.id == 'host-c'), isFalse);

      // Persisted SharedPreferences must hold encrypted blobs, never raw plaintext tokens.
      final persistedRaw = prefs.getString('feather.hosts.v1')!;
      expect(persistedRaw, isNot(contains('plain:cipherA')));
      expect(persistedRaw, isNot(contains('plain-token-b')));
      expect(persistedRaw, contains(FeatherSecureStorage.encryptedPrefix));
    });

    test('FeatherSecureStorage fails closed on PlatformException and MissingPluginException for enc:v1:', () async {
      const channel = MethodChannel(kFeatherRuntimeMethodChannel);
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      const storage = FeatherSecureStorage();

      // 1. MissingPluginException: encrypt falls back to plaintext (unit tests/non-Android),
      //    but decrypt of enc:v1:... MUST return null (never raw ciphertext!).
      messenger.setMockMethodCallHandler(channel, null);
      expect(await storage.encryptSecret('local-test-val'), 'local-test-val');
      expect(
        await storage.decryptSecret('${FeatherSecureStorage.encryptedPrefix}opaque-cipher'),
        isNull,
      );
      expect(await storage.decryptSecret('legacy-plaintext-val'), 'legacy-plaintext-val');

      // 2. PlatformException on encryptSecret MUST propagate (never silently return plaintext)
      //    and HostsController.saveHost must fail without mutating state or SharedPreferences.
      messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
        if (call.method == kFeatherMethodEncryptSecret) {
          throw PlatformException(code: 'keystore_unavailable', message: 'Keystore locked');
        }
        return null;
      });
      await expectLater(
        () => storage.encryptSecret('top-secret-token'),
        throwsA(isA<PlatformException>()),
      );

      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          secureStorageProvider.overrideWithValue(storage),
        ],
      );
      addTearDown(container.dispose);

      await expectLater(
        () => container.read(hostsProvider.notifier).saveHost(
          const HostProfile(
            id: 'fail-closed-host',
            name: 'Fail Closed',
            kind: HostKind.directHttp,
            url: 'https://fail.example.test',
            token: 'must-not-persist',
          ),
        ),
        throwsA(isA<PlatformException>()),
      );
      expect(
        container.read(hostsProvider).hosts.any((h) => h.id == 'fail-closed-host'),
        isFalse,
      );
      expect(prefs.getString('feather.hosts.v1'), isNull);

      // 3. Empty or unencrypted native reply also fails closed with PlatformException.
      messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
        if (call.method == kFeatherMethodEncryptSecret) {
          return '';
        }
        return null;
      });
      await expectLater(
        () => storage.encryptSecret('should-reject-empty'),
        throwsA(isA<PlatformException>()),
      );

      messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
        if (call.method == kFeatherMethodEncryptSecret) {
          return (call.arguments as Map<Object?, Object?>)['plaintext'];
        }
        return null;
      });
      await expectLater(
        () => storage.encryptSecret('echoed-plaintext'),
        throwsA(isA<PlatformException>()),
      );

      // 4. Literal plaintexts starting with 'enc:v1:' MUST invoke native encryptSecret
      //    (never short-circuit) so they are hardware-encrypted like any other secret.
      final literalCalls = <String>[];
      messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
        if (call.method == kFeatherMethodEncryptSecret) {
          final raw = (call.arguments as Map<Object?, Object?>)['plaintext']! as String;
          literalCalls.add(raw);
          return '${FeatherSecureStorage.encryptedPrefix}${base64Url.encode(utf8.encode(raw))}';
        }
        return null;
      });
      const literalPrefixed = '${FeatherSecureStorage.encryptedPrefix}user-literal';
      final encryptedLiteral = await storage.encryptSecret(literalPrefixed);
      expect(literalCalls, <String>[literalPrefixed]);
      expect(encryptedLiteral, isNot(literalPrefixed));
      expect(encryptedLiteral, startsWith(FeatherSecureStorage.encryptedPrefix));
    });

    test('removeHost fails closed on sibling Keystore error without mutating state or disk', () async {
      const channel = MethodChannel(kFeatherRuntimeMethodChannel);
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      var failKeystore = false;
      messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
        if (call.method == kFeatherMethodEncryptSecret) {
          if (failKeystore) {
            throw PlatformException(code: 'keystore_unavailable', message: 'Keystore locked on remove');
          }
          final raw = (call.arguments as Map<Object?, Object?>)['plaintext']! as String;
          return '${FeatherSecureStorage.encryptedPrefix}${base64Url.encode(utf8.encode(raw))}';
        }
        return null;
      });

      const storage = FeatherSecureStorage();
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          secureStorageProvider.overrideWithValue(storage),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(hostsProvider.notifier);
      await notifier.saveHost(
        const HostProfile(
          id: 'sibling-keep',
          name: 'Sibling Keep',
          kind: HostKind.directHttp,
          url: 'https://keep.example.test',
          token: 'sibling-token',
        ),
      );
      await notifier.saveHost(
        const HostProfile(
          id: 'remove-target',
          name: 'Remove Target',
          kind: HostKind.directHttp,
          url: 'https://remove.example.test',
          token: 'target-token',
        ),
      );
      await notifier.selectHost('remove-target');
      final beforeRemoveIds = container.read(hostsProvider).hosts.map((h) => h.id).toList();
      final beforeRemoveRaw = prefs.getString('feather.hosts.v1');

      failKeystore = true;
      await expectLater(
        () => notifier.removeHost('remove-target'),
        throwsA(isA<PlatformException>()),
      );
      expect(container.read(hostsProvider).hosts.map((h) => h.id).toList(), beforeRemoveIds);
      expect(container.read(hostsProvider).activeHostId, 'remove-target');
      expect(prefs.getString('feather.hosts.v1'), beforeRemoveRaw);
    });

    test('_reconcilePreservedOnSave preserves sshPrivateKey when editing sshPassword and vice versa', () async {
      final encPw = '${FeatherSecureStorage.encryptedPrefix}lockedPw';
      final encKey = '${FeatherSecureStorage.encryptedPrefix}lockedKey';
      final encRemoteTok = '${FeatherSecureStorage.encryptedPrefix}lockedRemoteTok';

      SharedPreferences.setMockInitialValues(<String, Object>{
        'feather.hosts.v1': jsonEncode(<Map<String, Object?>>[
          HostProfile(
            id: 'ssh-1',
            name: 'SSH Box',
            kind: HostKind.sshTunnel,
            sshHost: 'box.example.test',
            sshUsername: 'ops',
            sshPassword: encPw,
            sshPrivateKey: encKey,
            remotePort: 3080,
            remoteToken: encRemoteTok,
          ).toJson(),
        ]),
      });
      final prefs = await SharedPreferences.getInstance();
      final storage = _GatedSecureStorage(
        failDecryptValues: <String>{encPw, encKey, encRemoteTok},
      );
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          secureStorageProvider.overrideWithValue(storage),
        ],
      );
      addTearDown(container.dispose);

      await _waitUntil(() => container.read(hostsProvider).secretsHydrated);
      expect(container.read(hostsProvider).failedDecryptHostIds, contains('ssh-1'));

      // Edit ONLY sshPassword -> preserved sshPrivateKey & remoteToken MUST remain on disk!
      final notifier = container.read(hostsProvider.notifier);
      final current = container.read(hostsProvider).hosts.firstWhere((h) => h.id == 'ssh-1');
      await notifier.saveHost(current.copyWith(sshPassword: 'fresh-passphrase'));

      var diskList = (jsonDecode(prefs.getString('feather.hosts.v1')!) as List<Object?>).cast<Map<String, Object?>>();
      expect(diskList.single['sshPassword'], _GatedSecureStorage.encodeToken('fresh-passphrase'));
      expect(diskList.single['sshPrivateKey'], encKey);
      expect(diskList.single['remoteToken'], encRemoteTok);
      expect(container.read(hostsProvider).failedDecryptHostIds, contains('ssh-1'));

      // Now edit ONLY sshPrivateKey (assemble non-secret synthetic PEM label dynamically).
      final syntheticKeyPayload = <String>['MOCK', 'KEY', 'BODY', '0001'].join('-');
      await notifier.saveHost(
        container.read(hostsProvider).hosts.firstWhere((h) => h.id == 'ssh-1').copyWith(
          sshPrivateKey: syntheticKeyPayload,
        ),
      );
      diskList = (jsonDecode(prefs.getString('feather.hosts.v1')!) as List<Object?>).cast<Map<String, Object?>>();
      expect(diskList.single['sshPassword'], _GatedSecureStorage.encodeToken('fresh-passphrase'));
      expect(diskList.single['sshPrivateKey'], _GatedSecureStorage.encodeToken(syntheticKeyPayload));
      expect(diskList.single['remoteToken'], encRemoteTok);

      // Finally update remoteToken -> all preserved failed-decrypt fields are now replaced.
      await notifier.saveHost(
        container.read(hostsProvider).hosts.firstWhere((h) => h.id == 'ssh-1').copyWith(
          remoteToken: 'fresh-remote-tok',
        ),
      );
      expect(container.read(hostsProvider).failedDecryptHostIds, isEmpty);
    });

    test('saveHost scrubs ?token= from directHttp host.url and promotes it when token is empty', () async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final storage = _GatedSecureStorage();
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          secureStorageProvider.overrideWithValue(storage),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(hostsProvider.notifier);

      // Case 1: only ?token= present and token is null -> strips query without trailing '?' and promotes token.
      await notifier.saveHost(
        const HostProfile(
          id: 'scrub-1',
          name: 'Scrubbed 1',
          kind: HostKind.directHttp,
          url: 'https://dsh.example.test:8443/app?token=promoted-launch-tok',
        ),
      );
      final h1 = container.read(hostsProvider).hosts.firstWhere((h) => h.id == 'scrub-1');
      expect(h1.url, 'https://dsh.example.test:8443/app');
      expect(h1.token, 'promoted-launch-tok');

      // Case 2: mixed query params + explicit token -> preserves other params, drops token=, keeps explicit token.
      await notifier.saveHost(
        const HostProfile(
          id: 'scrub-2',
          name: 'Scrubbed 2',
          kind: HostKind.directHttp,
          url: 'https://dsh.example.test/api?mode=fast&token=ignored-url-tok&v=2',
          token: 'explicit-tok',
        ),
      );
      final h2 = container.read(hostsProvider).hosts.firstWhere((h) => h.id == 'scrub-2');
      expect(h2.url, 'https://dsh.example.test/api?mode=fast&v=2');
      expect(h2.token, 'explicit-tok');

      final rawDisk = prefs.getString('feather.hosts.v1')!;
      expect(rawDisk, isNot(contains('promoted-launch-tok')));
      expect(rawDisk, isNot(contains('ignored-url-tok')));
      expect(rawDisk, isNot(contains('?token=')));
    });
  });

  group('DeepThink model pairing matrix', () {
    ModelCatalog buildCatalog(List<ModelInfo> models) => ModelCatalog(
      defaultSelection: models.isEmpty ? null : ModelSelection(provider: models.first.provider, model: models.first.id),
      routableProviders: models.isEmpty ? const <String>[] : <String>[models.first.provider],
      groups: models.isEmpty
          ? const <ProviderGroup>[]
          : <ProviderGroup>[ProviderGroup(models.first.provider, 'Provider', models)],
      failures: const [],
    );

    test('canToggleDeepThinkFor strictly matches computeDeepThinkToggleTarget != null across all model types', () {
      const lowMediumHigh = <ReasoningEffort>[
        ReasoningEffort('low', 'Low', null),
        ReasoningEffort('medium', 'Medium', null),
        ReasoningEffort('high', 'High', null),
      ];
      const offLowMediumHigh = <ReasoningEffort>[
        ReasoningEffort('off', 'Off', null),
        ...lowMediumHigh,
      ];

      final cases = <({
        String label,
        ModelCatalog? catalog,
        String? provider,
        String? model,
        String? effort,
        bool expectedToggleable,
        String? expectedTargetModel,
        String? expectedTargetEffort,
      })>[
        (
          label: 'Reasoning-only o3 without off effort and without sibling -> NO dead pill',
          catalog: buildCatalog(const <ModelInfo>[
            ModelInfo(
              provider: 'openai',
              id: 'o3',
              name: 'o3',
              efforts: lowMediumHigh,
              defaultEffort: 'medium',
            ),
          ]),
          provider: 'openai',
          model: 'o3',
          effort: 'medium',
          expectedToggleable: false,
          expectedTargetModel: null,
          expectedTargetEffort: null,
        ),
        (
          label: 'Reasoning-only o3 with disableable non-reasoner sibling -> toggles off to sibling',
          catalog: buildCatalog(const <ModelInfo>[
            ModelInfo(
              provider: 'openai',
              id: 'o3',
              name: 'o3',
              efforts: lowMediumHigh,
              defaultEffort: 'medium',
            ),
            ModelInfo(provider: 'openai', id: 'gpt-4o', name: 'GPT-4o'),
          ]),
          provider: 'openai',
          model: 'o3',
          effort: 'medium',
          expectedToggleable: true,
          expectedTargetModel: 'gpt-4o',
          expectedTargetEffort: null,
        ),
        (
          label: 'Reasoning-only o3 with only another reasoning-only sibling -> NO dead pill',
          catalog: buildCatalog(const <ModelInfo>[
            ModelInfo(
              provider: 'openai',
              id: 'o3',
              name: 'o3',
              efforts: lowMediumHigh,
              defaultEffort: 'medium',
            ),
            ModelInfo(
              provider: 'openai',
              id: 'o4-mini',
              name: 'o4-mini',
              efforts: lowMediumHigh,
              defaultEffort: 'low',
            ),
          ]),
          provider: 'openai',
          model: 'o3',
          effort: 'high',
          expectedToggleable: false,
          expectedTargetModel: null,
          expectedTargetEffort: null,
        ),
        (
          label: 'deepseek-chat -> toggles on to deepseek-reasoner',
          catalog: buildCatalog(const <ModelInfo>[
            ModelInfo(provider: 'deepseek', id: 'deepseek-chat', name: 'DeepSeek Chat'),
            ModelInfo(provider: 'deepseek', id: 'deepseek-reasoner', name: 'DeepSeek Reasoner'),
          ]),
          provider: 'deepseek',
          model: 'deepseek-chat',
          effort: null,
          expectedToggleable: true,
          expectedTargetModel: 'deepseek-reasoner',
          expectedTargetEffort: null,
        ),
        (
          label: 'deepseek-reasoner -> toggles off to deepseek-chat',
          catalog: buildCatalog(const <ModelInfo>[
            ModelInfo(provider: 'deepseek', id: 'deepseek-chat', name: 'DeepSeek Chat'),
            ModelInfo(provider: 'deepseek', id: 'deepseek-reasoner', name: 'DeepSeek Reasoner'),
          ]),
          provider: 'deepseek',
          model: 'deepseek-reasoner',
          effort: null,
          expectedToggleable: true,
          expectedTargetModel: 'deepseek-chat',
          expectedTargetEffort: null,
        ),
        (
          label: 'Effort-toggleable model off -> toggles on to medium',
          catalog: buildCatalog(const <ModelInfo>[
            ModelInfo(
              provider: 'anthropic',
              id: 'claude-sonnet',
              name: 'Claude Sonnet',
              efforts: offLowMediumHigh,
              defaultEffort: 'off',
            ),
          ]),
          provider: 'anthropic',
          model: 'claude-sonnet',
          effort: 'off',
          expectedToggleable: true,
          expectedTargetModel: 'claude-sonnet',
          expectedTargetEffort: 'medium',
        ),
        (
          label: 'Effort-toggleable model high -> toggles off to off',
          catalog: buildCatalog(const <ModelInfo>[
            ModelInfo(
              provider: 'anthropic',
              id: 'claude-sonnet',
              name: 'Claude Sonnet',
              efforts: offLowMediumHigh,
              defaultEffort: 'off',
            ),
          ]),
          provider: 'anthropic',
          model: 'claude-sonnet',
          effort: 'high',
          expectedToggleable: true,
          expectedTargetModel: 'claude-sonnet',
          expectedTargetEffort: 'off',
        ),
        (
          label: 'Model with empty effort id and no sibling -> not toggleable',
          catalog: buildCatalog(const <ModelInfo>[
            ModelInfo(
              provider: 'custom',
              id: 'plain-model',
              name: 'Plain',
              efforts: <ReasoningEffort>[ReasoningEffort('', '', null)],
            ),
          ]),
          provider: 'custom',
          model: 'plain-model',
          effort: null,
          expectedToggleable: false,
          expectedTargetModel: null,
          expectedTargetEffort: null,
        ),
        (
          label: 'Single non-reasoner without efforts or sibling -> not toggleable',
          catalog: buildCatalog(const <ModelInfo>[
            ModelInfo(provider: 'custom', id: 'llama-3', name: 'Llama 3'),
          ]),
          provider: 'custom',
          model: 'llama-3',
          effort: null,
          expectedToggleable: false,
          expectedTargetModel: null,
          expectedTargetEffort: null,
        ),
        (
          label: 'Null catalog -> not toggleable',
          catalog: null,
          provider: null,
          model: null,
          effort: null,
          expectedToggleable: false,
          expectedTargetModel: null,
          expectedTargetEffort: null,
        ),
      ];

      for (final c in cases) {
        final target = computeDeepThinkToggleTarget(
          catalog: c.catalog,
          currentProvider: c.provider,
          currentModel: c.model,
          currentReasoningEffort: c.effort,
        );
        final canToggle = canToggleDeepThinkFor(
          catalog: c.catalog,
          currentProvider: c.provider,
          currentModel: c.model,
          currentReasoningEffort: c.effort,
        );
        expect(canToggle, target != null, reason: c.label);
        expect(canToggle, c.expectedToggleable, reason: c.label);
        expect(target?.model, c.expectedTargetModel, reason: c.label);
        expect(target?.reasoningEffort, c.expectedTargetEffort, reason: c.label);
      }
    });
  });

  group('RuntimeController & EngineHibernateScheduler races', () {
    test('RuntimeController: concurrent refresh() never cancels start(), error phase is protected, fetchLogsStrict rethrows', () async {
      final startGate = Completer<RuntimeStatus>();
      final refreshGate = Completer<RuntimeStatus>();
      var getStatusCalls = 0;

      final bridge = _FakeRuntimeBridge(
        const RuntimeStatus(phase: RuntimePhase.installed, runtimeVersion: 'r16-test'),
        onGetStatus: () {
          getStatusCalls++;
          if (getStatusCalls == 1) return refreshGate.future;
          return Future<RuntimeStatus>.value(
            const RuntimeStatus(phase: RuntimePhase.installed, runtimeVersion: 'r16-test'),
          );
        },
        onStart: () => startGate.future,
        onGetLogs: () => Future<List<String>>.error(
          PlatformException(code: 'logs_io_error', message: 'Logcat read failed'),
        ),
      );
      addTearDown(bridge.dispose);

      final container = ProviderContainer(
        overrides: [
          runtimeBridgeProvider.overrideWithValue(bridge),
          initialRuntimeStatusProvider.overrideWithValue(
            const RuntimeStatus(phase: RuntimePhase.installed, runtimeVersion: 'r16-test'),
          ),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(runtimeStatusProvider.notifier);

      // Start a slow refresh() BEFORE start() and also call refresh() DURING start().
      final earlyRefresh = notifier.refresh();
      final startFuture = notifier.start();
      await notifier.refresh(); // Must NOT cancel startFuture!

      const runningStatus = RuntimeStatus(
        phase: RuntimePhase.running,
        baseUrl: 'http://127.0.0.1:3080',
        token: 'tok',
        runtimeVersion: 'r16-test',
      );
      startGate.complete(runningStatus);
      expect(await startFuture, isTrue);
      expect(container.read(runtimeStatusProvider).phase, RuntimePhase.running);

      // Late completion of earlyRefresh must NOT overwrite runningStatus.
      refreshGate.complete(const RuntimeStatus(phase: RuntimePhase.installed, runtimeVersion: 'r16-test'));
      await earlyRefresh;
      expect(container.read(runtimeStatusProvider).phase, RuntimePhase.running);

      // fetchLogsStrict rethrows PlatformException; fetchLogs swallows and returns empty list.
      expect(await notifier.fetchLogs(), isEmpty);
      await expectLater(notifier.fetchLogsStrict, throwsA(isA<PlatformException>()));

      // _isStaleIntermediate protects RuntimePhase.error emitted on statusStream during in-flight action.
      final secondStartGate = Completer<RuntimeStatus>();
      final bridge2 = _FakeRuntimeBridge(
        const RuntimeStatus(phase: RuntimePhase.installed, runtimeVersion: 'r16-test'),
        onStart: () => secondStartGate.future,
      );
      addTearDown(bridge2.dispose);
      final container2 = ProviderContainer(
        overrides: [
          runtimeBridgeProvider.overrideWithValue(bridge2),
          initialRuntimeStatusProvider.overrideWithValue(
            const RuntimeStatus(phase: RuntimePhase.installed, runtimeVersion: 'r16-test'),
          ),
        ],
      );
      addTearDown(container2.dispose);
      final notifier2 = container2.read(runtimeStatusProvider.notifier);
      final actionFuture = notifier2.start();
      bridge2.emit(const RuntimeStatus(phase: RuntimePhase.error, errorMessage: 'Crash during boot'));
      await Future<void>.delayed(Duration.zero);
      secondStartGate.complete(const RuntimeStatus(phase: RuntimePhase.starting, runtimeVersion: 'r16-test'));
      await actionFuture;
      expect(container2.read(runtimeStatusProvider).phase, RuntimePhase.error);
      expect(container2.read(runtimeStatusProvider).errorMessage, 'Crash during boot');
    });

    test('MethodChannelRuntimeBridge.getLogs propagates PlatformException and falls back on MissingPluginException', () async {
      const channel = MethodChannel(kFeatherRuntimeMethodChannel);
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final bridge = MethodChannelRuntimeBridge();
      messenger.setMockMethodCallHandler(channel, null);
      expect(await bridge.getLogs(), isEmpty);

      messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
        if (call.method == 'logs') {
          throw PlatformException(code: 'log_read_failed', message: 'Permission denied');
        }
        return null;
      });
      await expectLater(bridge.getLogs, throwsA(isA<PlatformException>()));
    });

    test('EngineHibernateScheduler clears _hibernated when statusStream emits running during _waking', () async {
      var engineRunning = true;
      Completer<void>? wakeGate;
      final transitions = <bool>[];

      final scheduler = EngineHibernateScheduler(
        stopEngine: () async {
          engineRunning = false;
        },
        startEngine: () async {
          await wakeGate!.future;
        },
        isEngineRunning: () => engineRunning,
        backgroundTimeout: const Duration(minutes: 3),
        remoteTimeout: const Duration(milliseconds: 40),
        onHibernatedChanged: transitions.add,
      );
      addTearDown(scheduler.dispose);

      // Switch to remote host -> auto-hibernate after 40ms.
      scheduler.onActiveHostChanged(false);
      await _waitUntil(() => scheduler.isHibernated);
      expect(engineRunning, isFalse);

      // Switch back to local host -> starts wakeIfHibernated() with _waking = true.
      wakeGate = Completer<void>();
      scheduler.onActiveHostChanged(true);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      // While _waking == true, statusStream emits running!
      engineRunning = true;
      scheduler.onEngineRunningChanged(true);
      expect(scheduler.isHibernated, isFalse);

      // Even if the in-flight startEngine RPC subsequently throws, _hibernated stays false.
      wakeGate.completeError(StateError('Duplicate start raced'));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(scheduler.isHibernated, isFalse);
      expect(transitions, <bool>[true, false]);
    });
  });

  group('ChatTelemetryController & prior-turn usage isolation', () {
    test('joining mid-stream emits ttftMs == null while preserving throughput and duration', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final telemetry = container.read(chatTelemetryProvider.notifier);

      // Explicit onJoinedMidStream() -> ttftMs must be null.
      telemetry.onJoinedMidStream();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      telemetry.onChunkDelta(40);
      expect(container.read(chatTelemetryProvider).active, isTrue);
      expect(container.read(chatTelemetryProvider).ttftMs, isNull);
      expect(container.read(chatTelemetryProvider).outputChars, 40);

      await Future<void>.delayed(const Duration(milliseconds: 65));
      telemetry.onTurnEnded(usage: const TokenUsage(inputTokens: 50, outputTokens: 20));
      final joinedFinal = container.read(chatTelemetryProvider);
      expect(joinedFinal.active, isFalse);
      expect(joinedFinal.ttftMs, isNull);
      expect(joinedFinal.tokensPerSec, greaterThan(0));
      expect(joinedFinal.durationMs, greaterThan(0));
      expect(joinedFinal.formattedSummary, isNotNull);
      expect(joinedFinal.formattedSummary, isNot(contains('TTFT')));

      // Direct onChunkDelta without onTurnStarted() also reports ttftMs == null.
      telemetry.reset();
      telemetry.onChunkDelta(24);
      expect(container.read(chatTelemetryProvider).ttftMs, isNull);

      // Normal onTurnStarted() -> ttftMs IS populated.
      telemetry.onTurnStarted();
      await Future<void>.delayed(const Duration(milliseconds: 15));
      telemetry.onChunkDelta(24);
      expect(container.read(chatTelemetryProvider).ttftMs, isNotNull);
      expect(container.read(chatTelemetryProvider).formattedSummary, contains('TTFT'));
    });

    test('Turn 2 error/cancel never borrows Turn 1 TokenUsage in ChatController', () async {
      await runWithRealLoopbackHttp(() async {
        final server = await MockDshServer.start(launchToken: 'tok-usage-iso');
        addTearDown(server.close);

        final sid = server.seedSession(
          sessionId: 'sess-usage-iso',
          title: 'Usage Isolation',
          turns: const [
            (
              userText: 'Big first turn',
              assistantText: 'Big first answer',
              reasoning: null,
              usage: TokenUsage(inputTokens: 500, outputTokens: 50000),
            ),
          ],
        );

        SharedPreferences.setMockInitialValues(const <String, Object>{});
        final prefs = await SharedPreferences.getInstance();
        final bridge = _FakeRuntimeBridge(RuntimeStatus.initial());
        addTearDown(bridge.dispose);

        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            runtimeBridgeProvider.overrideWithValue(bridge),
          ],
        );
        addTearDown(container.dispose);

        final host = HostProfile(
          id: 'usage-host',
          name: 'Usage Host',
          kind: HostKind.directHttp,
          url: server.baseUri.toString(),
          token: server.launchToken,
        );
        await container.read(hostsProvider.notifier).saveHost(host);
        await container.read(hostsProvider.notifier).selectHost(host.id);
        container.read(connectionProvider);
        await _waitUntil(() => container.read(connectionProvider).isConnected);

        container.read(activeSessionIdProvider.notifier).select(sid, hostId: host.id);
        container.read(chatProvider);
        await _waitUntil(() => container.read(chatProvider).items.length == 2);

        // Stream a tiny Turn 2 (4 chars = ~1 token) then fail Turn 2 with NO usage.
        await server.pushAssistantDeltas(
          sid,
          textDeltas: const <String>['tiny'],
          finishTurn: false,
        );
        await _waitUntil(() => container.read(chatProvider).liveStreamingItem?.text == 'tiny');
        await Future<void>.delayed(const Duration(milliseconds: 80));
        server.pushTurnErrorEnd(sid, message: 'Simulated provider error');

        await _waitUntil(() => !container.read(chatProvider).running);
        final telemetryState = container.read(chatTelemetryProvider);
        expect(telemetryState.active, isFalse);
        // Turn 1 had 50,000 outputTokens (~500,000 tok/s if wrongly borrowed!).
        // Turn 2 only emitted 4 chars (~1 token over >=80ms => <= 50 tok/s).
        if (telemetryState.tokensPerSec != null) {
          expect(telemetryState.tokensPerSec!, lessThan(500));
        }

        // Also verify ChatController.dismissError clears state.error cleanly.
        server.pushSessionError(sid, 'Transient live session error');
        await _waitUntil(() => container.read(chatProvider).error != null);
        container.read(chatProvider.notifier).dismissError();
        expect(container.read(chatProvider).error, isNull);
      });
    });
  });

  group('UpdateCheckerController v2.6.0 & rate-limit handling', () {
    test('exposes kFeatherAppVersion 2.6.0 and per_page=30, ignores non-ratelimit 403, clamps past reset', () async {
      expect(kFeatherAppVersion, '2.6.0');
      expect(kFeatherReleasesApiUrl, contains('per_page=30'));

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      var mode = 'forbidden-no-limit';
      var requestsSeen = 0;
      String? lastQuery;

      final sub = server.listen((HttpRequest request) async {
        requestsSeen++;
        lastQuery = request.uri.query;
        if (mode == 'forbidden-no-limit') {
          request.response
            ..statusCode = HttpStatus.forbidden
            ..headers.set('x-ratelimit-remaining', '42')
            ..write('Forbidden by corporate proxy');
          await request.response.close();
          return;
        }
        if (mode == 'forbidden-ratelimited-past') {
          request.response
            ..statusCode = HttpStatus.forbidden
            ..headers.set('x-ratelimit-remaining', '0')
            ..headers.set('x-ratelimit-reset', '1000')
            ..write('API rate limit exceeded');
          await request.response.close();
          return;
        }
        request.response
          ..statusCode = HttpStatus.tooManyRequests
          ..headers.set('x-ratelimit-reset', '1000')
          ..write('Too many requests');
        await request.response.close();
      });
      addTearDown(sub.cancel);

      await HttpOverrides.runWithHttpOverrides(() async {
        SharedPreferences.setMockInitialValues(const <String, Object>{});
        final prefs = await SharedPreferences.getInstance();
        final container = ProviderContainer(
          overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        );
        addTearDown(container.dispose);

        final notifier = container.read(updateCheckerProvider.notifier);

        // 1. Non-rate-limit 403 (remaining != 0) MUST NOT persist a rateLimitResetMs cooldown.
        await notifier.check(force: true);
        expect(lastQuery, contains('per_page=30'));
        expect(container.read(updateCheckerProvider).error, contains('403'));
        expect(prefs.getString(UpdateCheckerController.cachePrefsKey), isNull);

        // 2. Actual rate-limit 403 (remaining == '0') with past x-ratelimit-reset clamps forward (>= now + ~1 min).
        mode = 'forbidden-ratelimited-past';
        final beforeCheck = DateTime.now();
        await notifier.check();
        expect(requestsSeen, 2);
        expect(container.read(updateCheckerProvider).error, contains('rate limit'));

        final rawCache = prefs.getString(UpdateCheckerController.cachePrefsKey);
        expect(rawCache, isNotNull);
        final decoded = jsonDecode(rawCache!) as Map<String, Object?>;
        final resetMs = (decoded['rateLimitResetMs']! as num).toInt();
        expect(resetMs, greaterThan(beforeCheck.add(const Duration(seconds: 45)).millisecondsSinceEpoch));

        // 3. Subsequent non-forced check respects clamped future cooldown without hitting network.
        await notifier.check();
        expect(requestsSeen, 2);

        // 4. HTTP 429 also triggers clamped cooldown.
        await prefs.remove(UpdateCheckerController.cachePrefsKey);
        mode = 'too-many-requests';
        final before429 = DateTime.now();
        await notifier.check(force: true);
        expect(requestsSeen, 3);
        final decoded429 = jsonDecode(prefs.getString(UpdateCheckerController.cachePrefsKey)!) as Map<String, Object?>;
        final reset429Ms = (decoded429['rateLimitResetMs']! as num).toInt();
        expect(reset429Ms, greaterThan(before429.add(const Duration(seconds: 45)).millisecondsSinceEpoch));
      }, _LoopbackRedirectOverrides(server.port));
    });
  });

  group('Export, Drafts, Diagnostics, Sessions & SSH timeout cleanup', () {
    test('formatTranscriptMarkdown escapes </details>, prefixes multi-line NoticeChatItem, and collapses title newlines', () {
      final markdown = formatTranscriptMarkdown(
        title: 'Sprint\r\nNotes\n\nSummary',
        items: const <ChatItem>[
          AssistantChatItem(
            id: 'a1',
            reasoning: 'Check </details> and </DETAILS> and </ details > tags.',
            text: 'Visible answer.',
          ),
          NoticeChatItem(
            seq: 2,
            kind: 'error',
            text: 'Line one\nLine two\r\nLine three',
          ),
        ],
      );

      expect(markdown.startsWith('# Sprint Notes Summary\n\n'), isTrue);
      // Exactly one real closing </details> tag (the outer one generated by the exporter).
      expect(RegExp(r'</\s*details\s*>', caseSensitive: false).allMatches(markdown).length, 1);
      expect(markdown, contains('&lt;/details>'));
      expect(markdown, contains('&lt;/DETAILS>'));
      expect(markdown, contains('&lt;/ details >'));
      expect(
        markdown,
        contains('> Note (error): Line one\n> Line two\n> Line three'),
      );
    });

    test('DraftsController supports host-scoped drafts and enforces 16 KB cap on encoded UTF-8 JSON bytes', () async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(container.dispose);

      final drafts = container.read(draftsProvider.notifier);

      // Host isolation for both blank chat (sessionId: null) and identical sessionId.
      drafts.setDraft(null, 'Local blank draft', hostId: 'local');
      drafts.setDraft(null, 'Remote blank draft', hostId: 'remote-1');
      drafts.setDraft('sess-1', 'Local session draft', hostId: 'local');
      drafts.setDraft('sess-1', 'Remote session draft', hostId: 'remote-1');
      drafts.setDraft('sess-1', 'Unscoped default draft');

      expect(drafts.draftFor(null, hostId: 'local'), 'Local blank draft');
      expect(drafts.draftFor(null, hostId: 'remote-1'), 'Remote blank draft');
      expect(drafts.draftFor('sess-1', hostId: 'local'), 'Local session draft');
      expect(drafts.draftFor('sess-1', hostId: 'remote-1'), 'Remote session draft');
      expect(drafts.draftFor('sess-1'), 'Unscoped default draft');

      // Heavily JSON-escaped payloads: '"' expands 2x in JSON, '\u0001' expands 6x (\u0001).
      for (final payload in <String>[
        '"' * 12000,
        '\u0001' * 5000,
        '🚀' * 5000,
      ]) {
        drafts.setDraft('heavy-session', payload, hostId: 'local');
        await drafts.flushNow();
        final persistedJson = prefs.getString(DraftsController.prefsKey)!;
        expect(utf8.encode(persistedJson).length, lessThanOrEqualTo(DraftsController.maxTotalBytes));

        // Ensure no unpaired UTF-16 trailing high surrogate was produced by truncation.
        final stored = drafts.draftFor('heavy-session', hostId: 'local');
        if (stored.isNotEmpty) {
          final lastUnit = stored.codeUnitAt(stored.length - 1);
          expect(lastUnit >= 0xD800 && lastUnit <= 0xDBFF, isFalse);
        }
      }
    });

    test('DiagnosticsController sets loading during purgeCompileCache, does not cancel refresh(), and does not eagerly init chatProvider', () async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final fetchStarted = Completer<void>();
      final fetchGate = Completer<Map<String, Object?>?>();
      final clearGate = Completer<int?>();

      final diagBridge = _GatedDiagnosticsBridge(
        onFetch: () {
          if (!fetchStarted.isCompleted) fetchStarted.complete();
          return fetchGate.future;
        },
        onClearCompileCache: () => clearGate.future,
      );
      final runtimeBridge = _FakeRuntimeBridge(RuntimeStatus.initial());
      addTearDown(runtimeBridge.dispose);

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          diagnosticsBridgeProvider.overrideWithValue(diagBridge),
          runtimeBridgeProvider.overrideWithValue(runtimeBridge),
        ],
      );
      addTearDown(container.dispose);

      // Reading diagnosticsProvider synchronously must NOT eagerly instantiate chatProvider.
      container.read(diagnosticsProvider);
      expect(container.read(chatProvider.exists), isFalse);

      // Wait for build()'s microtask refresh() to enter fetchDiagnostics().
      await fetchStarted.future.timeout(const Duration(seconds: 2));

      final notifier = container.read(diagnosticsProvider.notifier);
      final purgeFuture = notifier.purgeCompileCache();
      expect(container.read(diagnosticsProvider).loading, isTrue);

      // Finish purgeCompileCache FIRST, then resolve the older concurrent refresh() with stale bytes.
      clearGate.complete(4096);
      await purgeFuture;
      expect(container.read(diagnosticsProvider).lastActionMessage, contains('4.0 KB'));
      // refresh() is still in flight so loading stays true.
      expect(container.read(diagnosticsProvider).loading, isTrue);

      fetchGate.complete(<String, Object?>{
        'nativeExtractorAvailable': true,
        'runtimeVersion': 'r16-test',
        'rootfsBytes': 1024 * 1024,
        'compileCacheBytes': 4096,
        'compileCacheFiles': 9,
      });
      await _waitUntil(() => !container.read(diagnosticsProvider).loading);

      final finalState = container.read(diagnosticsProvider);
      // refresh() was NOT cancelled (rootfsBytes applied), stale compileCacheBytes did NOT resurrect,
      // and clearActionMessage works.
      expect(finalState.native?.rootfsBytes, 1024 * 1024);
      expect(finalState.native?.compileCacheBytes, 0);
      expect(finalState.native?.compileCacheFiles, 0);
      notifier.clearActionMessage();
      expect(container.read(diagnosticsProvider).lastActionMessage, isNull);
    });

    test('SessionsState.groupedSessions uses calendar midnight boundaries and SessionsController handles remote archive/unarchive', () async {
      final now = DateTime.now();
      final todayStart = DateTime(now.year, now.month, now.day);
      final yesterdayStart = DateTime(now.year, now.month, now.day - 1);
      final weekStart = DateTime(now.year, now.month, now.day - 7);

      SessionSummary makeSummary(String id, DateTime updatedAt) => SessionSummary(
        sessionId: id,
        updatedAt: updatedAt,
        running: false,
        blank: false,
        agentAvailable: true,
        projections: SessionProjections.empty,
      );

      final grouped = SessionsState(
        sessions: <SessionSummary>[
          makeSummary('today-1', todayStart.add(const Duration(minutes: 1))),
          makeSummary('yesterday-late', todayStart.subtract(const Duration(minutes: 1))),
          makeSummary('yesterday-early', yesterdayStart.add(const Duration(minutes: 1))),
          makeSummary('week-edge', weekStart.add(const Duration(minutes: 1))),
          makeSummary('older-1', weekStart.subtract(const Duration(minutes: 1))),
        ],
      ).groupedSessions;

      expect(grouped['Today']?.map((s) => s.sessionId), <String>['today-1']);
      expect(grouped['Yesterday']?.map((s) => s.sessionId), <String>['yesterday-late', 'yesterday-early']);
      expect(grouped['Previous 7 days']?.map((s) => s.sessionId), <String>['week-edge']);
      expect(grouped['Older']?.map((s) => s.sessionId), <String>['older-1']);

      // Remote archive/unarchive over live loopback MockDshServer.
      await runWithRealLoopbackHttp(() async {
        final server = await MockDshServer.start(launchToken: 'tok-archive-test');
        addTearDown(server.close);
        final sid = server.seedSession(
          sessionId: 'sess-archive-1',
          title: 'Archive Target',
          turns: const [
            (userText: 'Hello archive', assistantText: 'Saved snippet', reasoning: null, usage: null),
          ],
        );

        SharedPreferences.setMockInitialValues(const <String, Object>{});
        final prefs = await SharedPreferences.getInstance();
        final bridge = _FakeRuntimeBridge(RuntimeStatus.initial());
        addTearDown(bridge.dispose);

        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            runtimeBridgeProvider.overrideWithValue(bridge),
          ],
        );
        addTearDown(container.dispose);

        final host = HostProfile(
          id: 'archive-host',
          name: 'Archive Host',
          kind: HostKind.directHttp,
          url: server.baseUri.toString(),
          token: server.launchToken,
        );
        await container.read(hostsProvider.notifier).saveHost(host);
        await container.read(hostsProvider.notifier).selectHost(host.id);
        container.read(connectionProvider);
        await _waitUntil(() => container.read(connectionProvider).isConnected);

        container.read(sessionsProvider);
        await _waitUntil(() => container.read(sessionsProvider).sessions.any((s) => s.sessionId == sid));

        container.read(activeSessionIdProvider.notifier).select(sid, hostId: host.id);
        container.read(chatProvider);
        await _waitUntil(() => container.read(chatProvider).items.length == 2);
        await container.read(chatProvider.notifier).flushCacheNow();
        expect(prefs.getString('feather.cache.chat_preview.v1.${host.id}'), contains(sid));
        expect(loadCachedPreviewSnippets(prefs, host.id).containsKey(sid), isTrue);

        // Ensure workspace/follow subscription is active before pushing remote archive frame.
        await _waitUntil(
          () => server.activeWorkspaceWatcherCount >= 1,
          reason: 'SessionsController should subscribe to workspace/follow before remote archive push',
        );

        // Remote archive -> deselects active session, hides from list, cleans preview & snippet caches.
        server.pushWorkspaceArchived(<String>[sid]);
        await _waitUntil(
          () =>
              container.read(activeSessionIdProvider) == null &&
              !container.read(sessionsProvider).sessions.any((s) => s.sessionId == sid) &&
              prefs.getString('feather.cache.chat_preview.v1.${host.id}') == null &&
              !loadCachedPreviewSnippets(prefs, host.id).containsKey(sid),
          reason: 'Remote archive should deselect active session and purge preview caches',
        );

        // Remote unarchive -> triggers refresh() and restores session in list.
        server.pushWorkspaceArchived(const <String>[]);
        await _waitUntil(
          () => container.read(sessionsProvider).sessions.any((s) => s.sessionId == sid),
          reason: 'Remote unarchive should refresh and restore session',
        );
      });
    });

    test('testHostProfile SSH timeout deterministically closes hung SSH socket via onCancelHook', () async {
      await runWithRealLoopbackHttp(() async {
        final hungSshServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final clientAccepted = Completer<void>();
        final clientClosed = Completer<void>();
        final acceptedSockets = <Socket>[];
        final serverSub = hungSshServer.listen((Socket client) {
          acceptedSockets.add(client);
          if (!clientAccepted.isCompleted) clientAccepted.complete();
          // Intentionally never send an SSH banner so FeatherSshTunnel.open hangs until timeout.
          client.listen(
            (_) {},
            onDone: () {
              if (!clientClosed.isCompleted) clientClosed.complete();
            },
            onError: (Object _) {
              if (!clientClosed.isCompleted) clientClosed.complete();
            },
          );
        });
        addTearDown(() async {
          for (final s in acceptedSockets) {
            s.destroy();
          }
          await serverSub.cancel();
          await hungSshServer.close();
        });

        final sshHost = HostProfile(
          id: 'hung-ssh',
          name: 'Hung SSH',
          kind: HostKind.sshTunnel,
          sshHost: InternetAddress.loopbackIPv4.address,
          sshPort: hungSshServer.port,
          sshUsername: 'tester',
          sshPassword: 'pw',
          remotePort: 3080,
        );

        final result = await testHostProfile(
          sshHost,
          timeout: const Duration(milliseconds: 220),
        );
        expect(result.ok, isFalse);
        expect(result.summary.toLowerCase(), contains('timed out'));

        await clientAccepted.future.timeout(const Duration(seconds: 2));
        // If HostTestCancelToken / onCancelHook leaked the socket, clientClosed would time out!
        await clientClosed.future.timeout(
          const Duration(seconds: 2),
          onTimeout: () => throw TimeoutException('Hung SSH socket was NOT closed on timeout'),
        );
      });
    });
  });
}
