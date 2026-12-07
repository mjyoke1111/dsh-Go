import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart';
import 'package:dsh_feather/core/direct_http_endpoint.dart';
import 'package:dsh_feather/core/feather_platform.dart';
import 'package:dsh_feather/core/runtime_contract.dart';
import 'package:dsh_feather/runtime/desktop_diagnostics_bridge.dart';
import 'package:dsh_feather/runtime/desktop_runtime_bridge.dart';
import 'package:dsh_feather/runtime/desktop_secret_store.dart';
import 'package:dsh_feather/runtime/engine_hibernate.dart';
import 'package:dsh_feather/runtime/runtime_bridge.dart';
import 'package:dsh_feather/runtime/runtime_controller.dart';
import 'package:dsh_feather/state/chat_state.dart';
import 'package:dsh_feather/state/crash_log.dart';
import 'package:dsh_feather/state/diagnostics_state.dart';
import 'package:dsh_feather/state/drafts_state.dart';
import 'package:dsh_feather/state/hosts_state.dart';
import 'package:dsh_feather/state/shared_prefs_provider.dart';
import 'package:dsh_feather/state/update_checker.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestRuntimeBridge implements FeatherRuntimeBridge {
  _TestRuntimeBridge(this._status);

  RuntimeStatus _status;
  final StreamController<RuntimeStatus> _controller = StreamController<RuntimeStatus>.broadcast();
  int stopCalls = 0;

  @override
  Stream<RuntimeStatus> get statusStream => _controller.stream;

  @override
  Future<RuntimeStatus> getStatus() async => _status;

  @override
  Future<RuntimeStatus> installAndStart() async => _status;

  @override
  Future<RuntimeStatus> start() async => _status;

  @override
  Future<RuntimeStatus> stop() async {
    stopCalls++;
    _status = const RuntimeStatus(phase: RuntimePhase.installed);
    _controller.add(_status);
    return _status;
  }

  @override
  Future<void> setTurnRunning(bool running) async {}

  @override
  Future<List<String>> getLogs() async => const <String>[];

  @override
  Future<RuntimeStatus> uninstall() async => RuntimeStatus.initial();

  Future<void> dispose() => _controller.close();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('FeatherPlatform & FeatherRuntimeRelease labels', () {
    test('reports accurate capabilities and labels across all host OS variants', () {
      const android = FeatherPlatform(os: FeatherHostOs.android);
      expect(android.isAndroid, isTrue);
      expect(android.isIOS, isFalse);
      expect(android.isDesktop, isFalse);
      expect(android.isMobile, isTrue);
      expect(android.supportsAndroidLocalRuntime, isTrue);
      expect(android.supportsDesktopLocalEngine, isFalse);
      expect(android.supportsLocalRuntime, isTrue);
      expect(android.usesMetaShortcut, isFalse);
      expect(android.platformName, 'Android');
      expect(android.localHostDisplayName, 'This Phone');
      expect(android.localHostSubtitle, 'On-device runtime');

      const ios = FeatherPlatform(os: FeatherHostOs.ios);
      expect(ios.isAndroid, isFalse);
      expect(ios.isIOS, isTrue);
      expect(ios.isDesktop, isFalse);
      expect(ios.isMobile, isTrue);
      expect(ios.supportsAndroidLocalRuntime, isFalse);
      expect(ios.supportsDesktopLocalEngine, isFalse);
      expect(ios.supportsLocalRuntime, isFalse);
      expect(ios.usesMetaShortcut, isFalse);
      expect(ios.platformName, 'iOS');
      expect(ios.localHostDisplayName, 'This Phone');
      expect(ios.localHostSubtitle, 'On-device runtime');

      const linux = FeatherPlatform(os: FeatherHostOs.linux);
      expect(linux.isDesktop, isTrue);
      expect(linux.isMobile, isFalse);
      expect(linux.supportsAndroidLocalRuntime, isFalse);
      expect(linux.supportsDesktopLocalEngine, isTrue);
      expect(linux.supportsLocalRuntime, isTrue);
      expect(linux.usesMetaShortcut, isFalse);
      expect(linux.platformName, 'Linux');
      expect(linux.localHostDisplayName, 'This Computer');
      expect(linux.localHostSubtitle, 'Local dsh web process');

      const macos = FeatherPlatform(os: FeatherHostOs.macos);
      expect(macos.isDesktop, isTrue);
      expect(macos.supportsDesktopLocalEngine, isTrue);
      expect(macos.usesMetaShortcut, isTrue);
      expect(macos.platformName, 'macOS');
      expect(macos.localHostDisplayName, 'This Computer');
      expect(macos.localHostSubtitle, 'Local dsh web process');

      const windows = FeatherPlatform(os: FeatherHostOs.windows);
      expect(windows.isDesktop, isTrue);
      expect(windows.supportsDesktopLocalEngine, isTrue);
      expect(windows.usesMetaShortcut, isFalse);
      expect(windows.platformName, 'Windows');
      expect(windows.localHostDisplayName, 'This Computer');
      expect(windows.localHostSubtitle, 'Local dsh web process');

      const other = FeatherPlatform(os: FeatherHostOs.other);
      expect(other.isDesktop, isFalse);
      expect(other.isMobile, isFalse);
      expect(other.supportsLocalRuntime, isFalse);
      expect(other.platformName, 'Other');

      expect(FeatherPlatform.fromTargetPlatform(TargetPlatform.macOS), macos);
      expect(FeatherPlatform.fromTargetPlatform(TargetPlatform.windows), windows);
      expect(FeatherPlatform.fromTargetPlatform(TargetPlatform.linux), linux);
      expect(FeatherPlatform.fromTargetPlatform(TargetPlatform.iOS), ios);
      expect(FeatherPlatform.fromTargetPlatform(TargetPlatform.android), android);
      expect(FeatherPlatform.detect().os, isNot(FeatherHostOs.android));

      expect(FeatherRuntimeRelease.formatApproxMb(1024 * 1024 * 10), '~10 MB');
      expect(FeatherRuntimeRelease.approxInstallLabel, '~163 MB');
      expect(FeatherRuntimeRelease.approxEngineDeltaLabel, '~73 MB');
    });

    test('runtimeBridgeProvider, secureStorageProvider, and diagnosticsBridgeProvider dispatch by platform', () {
      final linuxContainer = ProviderContainer(
        overrides: [featherPlatformProvider.overrideWithValue(const FeatherPlatform(os: FeatherHostOs.linux))],
      );
      addTearDown(linuxContainer.dispose);
      expect(linuxContainer.read(runtimeBridgeProvider), isA<DesktopProcessRuntimeBridge>());
      expect(linuxContainer.read(secureStorageProvider), isA<DesktopSecretStore>());
      expect(linuxContainer.read(diagnosticsBridgeProvider), isA<DesktopRuntimeDiagnostics>());

      final iosContainer = ProviderContainer(
        overrides: [featherPlatformProvider.overrideWithValue(const FeatherPlatform(os: FeatherHostOs.ios))],
      );
      addTearDown(iosContainer.dispose);
      expect(iosContainer.read(runtimeBridgeProvider), isA<UnsupportedLocalRuntimeBridge>());
      expect(iosContainer.read(diagnosticsBridgeProvider), isA<NoopRuntimeDiagnostics>());

      final androidContainer = ProviderContainer(
        overrides: [featherPlatformProvider.overrideWithValue(const FeatherPlatform(os: FeatherHostOs.android))],
      );
      addTearDown(androidContainer.dispose);
      expect(androidContainer.read(runtimeBridgeProvider), isA<MethodChannelRuntimeBridge>());
      expect(androidContainer.read(secureStorageProvider), isA<FeatherSecureStorage>());
      expect(androidContainer.read(diagnosticsBridgeProvider), isA<FeatherDiagnosticsBridge>());
    });
  });

  group('DesktopSecretStore (fail-closed AES-256-GCM)', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('feather_secret_store_test_');
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('round-trips secrets with unique IVs, 0600/0700 POSIX perms, and cross-instance persistence', () async {
      final keyPath = '${tempDir.path}/cfg/master.key';
      final store1 = DesktopSecretStore(keyFilePath: keyPath);

      const secret = 'sk-test-token-αβγ-🔑\nline2';
      final enc1 = await store1.encryptSecret(secret);
      final enc2 = await store1.encryptSecret(secret);

      expect(enc1, startsWith(FeatherSecretStore.encryptedPrefix));
      expect(enc2, startsWith(FeatherSecretStore.encryptedPrefix));
      expect(enc1, isNot(equals(enc2)));

      final raw1 = base64.decode(enc1.substring(FeatherSecretStore.encryptedPrefix.length));
      final raw2 = base64.decode(enc2.substring(FeatherSecretStore.encryptedPrefix.length));
      // 12-byte IV + ciphertext + 16-byte GCM tag.
      expect(raw1.length, 12 + utf8.encode(secret).length + 16);
      expect(raw1.sublist(0, 12), isNot(equals(raw2.sublist(0, 12))));

      // Keyfile must be 32 bytes with strict POSIX permissions (0600 file, 0700 dir).
      final keyFile = File(keyPath);
      expect(keyFile.existsSync(), isTrue);
      expect(keyFile.lengthSync(), 32);
      if (!Platform.isWindows) {
        final fileMode = keyFile.statSync().mode & 0x1ff;
        final dirMode = keyFile.parent.statSync().mode & 0x1ff;
        expect(fileMode, 0x180); // 0600
        expect(dirMode, 0x1c0); // 0700
      }

      // Separate DesktopSecretStore instance decrypts seamlessly using persisted key.
      final store2 = DesktopSecretStore(keyFilePath: keyPath);
      expect(await store2.decryptSecret(enc1), secret);
      expect(await store2.decryptSecret(enc2), secret);

      // Literal plaintexts starting with enc:v1: are still encrypted cleanly.
      const literalPrefixed = '${FeatherSecretStore.encryptedPrefix}literal-user-secret';
      final encLiteral = await store2.encryptSecret(literalPrefixed);
      expect(encLiteral, isNot(equals(literalPrefixed)));
      expect(await store2.decryptSecret(encLiteral), literalPrefixed);

      // Empty string and legacy unencrypted passthrough.
      expect(await store2.encryptSecret(''), '');
      expect(await store2.decryptSecret('legacy-plaintext'), 'legacy-plaintext');
      expect(await store2.decryptNullable(null), isNull);
    });

    test('fails closed on tampered ciphertext/tag, corrupt base64, missing key, wrong length, and symlinks', () async {
      final keyPath = '${tempDir.path}/vault/master.key';
      final store = DesktopSecretStore(keyFilePath: keyPath);

      final encrypted = await store.encryptSecret('top-secret-password');
      final payload = base64.decode(encrypted.substring(FeatherSecretStore.encryptedPrefix.length));

      // Flip a bit in the GCM tag -> must return null.
      final badTag = List<int>.of(payload);
      badTag[badTag.length - 1] ^= 0x01;
      expect(
        await store.decryptSecret('${FeatherSecretStore.encryptedPrefix}${base64.encode(badTag)}'),
        isNull,
      );

      // Flip a bit in the ciphertext body -> must return null.
      final badCipher = List<int>.of(payload);
      badCipher[12] ^= 0x80;
      expect(
        await store.decryptSecret('${FeatherSecretStore.encryptedPrefix}${base64.encode(badCipher)}'),
        isNull,
      );

      // Corrupt base64 & truncated blob -> must return null.
      expect(await store.decryptSecret('${FeatherSecretStore.encryptedPrefix}!!!not-base64!!!'), isNull);
      expect(
        await store.decryptSecret('${FeatherSecretStore.encryptedPrefix}${base64.encode(List<int>.filled(20, 1))}'),
        isNull,
      );

      // Missing keyfile -> decryptSecret returns null and does NOT create a keyfile.
      final missingKeyPath = '${tempDir.path}/missing/master.key';
      final missingStore = DesktopSecretStore(keyFilePath: missingKeyPath);
      expect(await missingStore.decryptSecret(encrypted), isNull);
      expect(File(missingKeyPath).existsSync(), isFalse);

      // Wrong key length (16 bytes) -> fail-closed on encrypt (throws) and decrypt (null).
      final badLenPath = '${tempDir.path}/badlen/master.key';
      File(badLenPath)
        ..createSync(recursive: true)
        ..writeAsBytesSync(List<int>.filled(16, 7));
      final badLenStore = DesktopSecretStore(keyFilePath: badLenPath);
      await expectLater(() => badLenStore.encryptSecret('must-fail'), throwsA(isA<FormatException>()));
      expect(await badLenStore.decryptSecret(encrypted), isNull);

      // Symlink keyfile -> refused on both encrypt and decrypt.
      if (!Platform.isWindows) {
        final realTarget = File('${tempDir.path}/real_key.bin')..writeAsBytesSync(List<int>.filled(32, 9));
        final symlinkKeyPath = '${tempDir.path}/symlink_master.key';
        Link(symlinkKeyPath).createSync(realTarget.path);
        final symlinkStore = DesktopSecretStore(keyFilePath: symlinkKeyPath);
        await expectLater(
          () => symlinkStore.encryptSecret('must-not-follow-symlink'),
          throwsA(isA<FileSystemException>()),
        );
        expect(await symlinkStore.decryptSecret(encrypted), isNull);

        // Symlink parent directory -> refused too.
        final realDir = Directory('${tempDir.path}/real_dir')..createSync();
        final linkDirPath = '${tempDir.path}/link_dir';
        Link(linkDirPath).createSync(realDir.path);
        final linkDirStore = DesktopSecretStore(keyFilePath: '$linkDirPath/master.key');
        await expectLater(
          () => linkDirStore.encryptSecret('must-not-follow-dir-symlink'),
          throwsA(isA<FileSystemException>()),
        );
      }
    });

    test('integrates end-to-end with HostsController persistence and reload', () async {
      final keyPath = '${tempDir.path}/hosts_key/master.key';
      final store = DesktopSecretStore(keyFilePath: keyPath);

      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();

      final container1 = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          featherPlatformProvider.overrideWithValue(const FeatherPlatform(os: FeatherHostOs.linux)),
          secureStorageProvider.overrideWithValue(store),
        ],
      );
      addTearDown(container1.dispose);

      const remote = HostProfile(
        id: 'desk-remote-1',
        name: 'Lab Box',
        kind: HostKind.directHttp,
        url: 'https://lab.example.test:3080',
        token: 'super-secret-desktop-tok',
      );
      await container1.read(hostsProvider.notifier).saveHost(remote);

      final rawDisk = prefs.getString('feather.hosts.v1')!;
      expect(rawDisk, isNot(contains('super-secret-desktop-tok')));
      expect(rawDisk, contains(FeatherSecretStore.encryptedPrefix));

      // Fresh container with a new DesktopSecretStore instance decrypts transparently.
      final container2 = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          featherPlatformProvider.overrideWithValue(const FeatherPlatform(os: FeatherHostOs.linux)),
          secureStorageProvider.overrideWithValue(DesktopSecretStore(keyFilePath: keyPath)),
        ],
      );
      addTearDown(container2.dispose);

      container2.read(hostsProvider);
      final deadline = DateTime.now().add(const Duration(seconds: 3));
      while (!container2.read(hostsProvider).secretsHydrated && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final reloaded = container2.read(hostsProvider);
      expect(reloaded.secretsHydrated, isTrue);
      expect(reloaded.hosts.first.name, 'This Computer');
      expect(reloaded.hosts.first.subtitle, 'Local dsh web process');
      expect(reloaded.hosts.firstWhere((h) => h.id == 'desk-remote-1').token, 'super-secret-desktop-tok');
    });
  });

  group('DesktopProcessRuntimeBridge & UnsupportedLocalRuntimeBridge', () {
    test('reports notInstalled cleanly when dsh binary is missing', () async {
      final bridge = DesktopProcessRuntimeBridge(
        binaryLocator: () async => null,
      );
      addTearDown(bridge.dispose);

      final status = await bridge.getStatus();
      expect(status.phase, RuntimePhase.notInstalled);
      expect(status.launchMethod, DesktopProcessRuntimeBridge.launchMethodName);

      final started = await bridge.start();
      expect(started.phase, RuntimePhase.notInstalled);
      expect(bridge.activePid, isNull);
    });

    test('spawns real /bin/sh child, parses ANSI launch URL, redacts logs, probes TCP, and stops on SIGTERM', () async {
      // Real loopback listener that the child script announces as its dsh web URL.
      final listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => listener.close());
      final port = listener.port;

      final bridge = DesktopProcessRuntimeBridge(
        binaryLocator: () async => '/bin/sh',
        processStarter: (executable, arguments, {workingDirectory, environment, runInShell = false}) {
          expect(runInShell, isFalse);
          expect(arguments, const <String>['web', '--host', '127.0.0.1', '--port', '0', '--no-open']);
          return Process.start(
            '/bin/sh',
            <String>[
              '-c',
              'trap "exit 0" TERM INT; '
                  'printf "\\033[32mdsh web: http://127.0.0.1:$port/?token=secretLaunchTok999\\033[0m\\n"; '
                  'printf "Authorization: Bearer sk-verySecretLeak12345\\n" >&2; '
                  'while true; do sleep 1; done',
            ],
            runInShell: false,
          );
        },
        startupTimeout: const Duration(seconds: 10),
        stopGraceTimeout: const Duration(seconds: 3),
      );
      addTearDown(bridge.dispose);

      final emittedPhases = <RuntimePhase>[];
      final sub = bridge.statusStream.listen((s) => emittedPhases.add(s.phase));
      addTearDown(() => sub.cancel());

      final started = await bridge.start();
      expect(started.phase, RuntimePhase.running);
      expect(started.isRunning, isTrue);
      expect(started.baseUrl, 'http://127.0.0.1:$port');
      expect(started.token, 'secretLaunchTok999');
      expect(started.launchMethod, 'desktop-process');
      expect(bridge.activePid, isNotNull);

      // Give stderr line a moment to flush into the redacted ring buffer.
      await Future<void>.delayed(const Duration(milliseconds: 60));
      final logs = await bridge.getLogs();
      expect(logs, isNotEmpty);
      final joinedLogs = logs.join('\n');
      expect(joinedLogs, isNot(contains('\x1B[')));
      expect(joinedLogs, isNot(contains('secretLaunchTok999')));
      expect(joinedLogs, isNot(contains('sk-verySecretLeak12345')));
      expect(joinedLogs, contains('[REDACTED]'));

      final stopped = await bridge.stop();
      expect(stopped.phase, RuntimePhase.installed);
      expect(stopped.isRunning, isFalse);
      expect(bridge.activePid, isNull);
      expect(emittedPhases, containsAllInOrder(<RuntimePhase>[RuntimePhase.starting, RuntimePhase.running]));
    });

    test('defaultLocateDshBinary discovers DSH_BINARY and PATH entries', () async {
      final dir = Directory.systemTemp.createTempSync('feather_dsh_bin_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final fakeBin = File('${dir.path}/dsh')..writeAsStringSync('#!/bin/sh\necho ok\n');

      final viaEnv = await DesktopProcessRuntimeBridge.defaultLocateDshBinary(
        environment: <String, String>{'DSH_BINARY': fakeBin.path},
        isWindowsOverride: false,
      );
      expect(viaEnv, fakeBin.path);

      final viaPath = await DesktopProcessRuntimeBridge.defaultLocateDshBinary(
        environment: <String, String>{'PATH': dir.path},
        isWindowsOverride: false,
      );
      expect(viaPath, fakeBin.path);
    });

    test('UnsupportedLocalRuntimeBridge reports notInstalled with zero MethodChannel calls', () async {
      const bridge = UnsupportedLocalRuntimeBridge();
      expect((await bridge.getStatus()).phase, RuntimePhase.notInstalled);
      expect((await bridge.start()).phase, RuntimePhase.notInstalled);
      expect((await bridge.installAndStart()).phase, RuntimePhase.notInstalled);
      expect((await bridge.stop()).phase, RuntimePhase.notInstalled);
      expect(await bridge.getLogs(), isEmpty);
    });
  });

  group('DirectHttpEndpoint, extractLaunchToken & formatFeatherError', () {
    test('enforces port 1..65535 and trims ?token= consistently across launch and plain URLs', () {
      final fromLaunch = resolveDirectHttpEndpoint(
        const HostProfile(
          id: 'h1',
          name: 'Launch',
          kind: HostKind.directHttp,
          url: 'dsh web: https://box.example.com:8443/api/?token=%20%20trimmed-tok%20%20',
        ),
      );
      expect(fromLaunch.baseUri.toString(), 'https://box.example.com:8443/api/');
      expect(fromLaunch.token, 'trimmed-tok');

      final explicitOverride = resolveDirectHttpEndpoint(
        const HostProfile(
          id: 'h2',
          name: 'Override',
          kind: HostKind.directHttp,
          url: 'http://127.0.0.1:3080/?token=url-tok',
          token: '  explicit-tok  ',
        ),
      );
      expect(explicitOverride.baseUri.toString(), 'http://127.0.0.1:3080');
      expect(explicitOverride.token, 'explicit-tok');

      // Port bounds enforced on both launch URLs and plain host:port strings.
      for (final badUrl in <String>[
        'http://127.0.0.1:0/?token=abc',
        'http://127.0.0.1:65536/?token=abc',
        '127.0.0.1:0',
        '127.0.0.1:70000',
        'ftp://example.com:21',
        '',
      ]) {
        expect(
          () => resolveDirectHttpEndpoint(
            HostProfile(id: 'bad', name: 'Bad', kind: HostKind.directHttp, url: badUrl, token: 'tok'),
          ),
          throwsA(isA<FormatException>()),
          reason: 'Expected FormatException for "$badUrl"',
        );
      }

      // requireToken: true rejects missing token, requireToken: false permits probing.
      const noTokenHost = HostProfile(
        id: 'notok',
        name: 'NoToken',
        kind: HostKind.directHttp,
        url: 'http://127.0.0.1:3080/?token=%20%20',
      );
      expect(() => resolveDirectHttpEndpoint(noTokenHost, requireToken: true), throwsA(isA<FormatException>()));
      final probed = resolveDirectHttpEndpoint(noTokenHost, requireToken: false);
      expect(probed.baseUri.toString(), 'http://127.0.0.1:3080');
      expect(probed.token, isNull);

      expect(extractLaunchToken('  http://127.0.0.1:3080/?token=abc123  '), 'abc123');
      expect(extractLaunchToken('   raw-tok   '), 'raw-tok');
      expect(extractLaunchToken('   '), isNull);

      expect(formatFeatherError(const FormatException('Bad URL')), 'Bad URL');
      expect(formatFeatherError(StateError('Closed')), 'Closed');
      expect(formatFeatherError(const DshRemoteException('gateway/internal', 'RPC failed')), 'RPC failed');
    });
  });

  group('draftKeysProvider rebuild isolation', () {
    test('notifies ONLY on empty<->non-empty transitions with 0 notifications per intra-draft keystroke', () async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(container.dispose);

      var notifications = 0;
      final sub = container.listen<Set<String>>(
        draftKeysProvider,
        (_, _) => notifications++,
      );
      addTearDown(sub.close);

      final drafts = container.read(draftsProvider.notifier);
      expect(container.read(draftKeysProvider), isEmpty);

      // Whitespace-only draft does not register as non-empty.
      drafts.setDraft('s1', '   ', hostId: 'local');
      expect(notifications, 0);
      expect(container.read(draftKeysProvider.notifier).hasDraft('s1', hostId: 'local'), isFalse);

      // First non-whitespace character notifies ONCE.
      drafts.setDraft('s1', 'H', hostId: 'local');
      expect(notifications, 1);
      expect(container.read(draftKeysProvider.notifier).hasDraft('s1', hostId: 'local'), isTrue);

      // Subsequent intra-draft keystrokes emit ZERO notifications.
      for (final text in const <String>['He', 'Hel', 'Hell', 'Hello', 'Hello world!']) {
        drafts.setDraft('s1', text, hostId: 'local');
      }
      expect(notifications, 1);

      // Clearing notifies ONCE.
      drafts.clearDraft('s1', hostId: 'local');
      expect(notifications, 2);
      expect(container.read(draftKeysProvider), isEmpty);
    });
  });

  group('Platform-aware update_checker asset selection', () {
    final multiPlatformReleases = <Object?>[
      <String, Object?>{
        'tag_name': 'v3.0.0',
        'draft': false,
        'prerelease': false,
        'html_url': 'https://github.com/mjyoke1111/dsh-Go/releases/tag/v3.0.0',
        'assets': <Map<String, Object?>>[
          {
            'name': 'dsh-feather-v3.0.0-android-arm64.apk',
            'browser_download_url': 'https://example.com/feather-android-arm64.apk',
            'size': 15100000,
          },
          {
            'name': 'dsh-feather-v3.0.0-linux-x86_64.tar.gz',
            'browser_download_url': 'https://example.com/feather-linux-x86_64.tar.gz',
            'size': 22400000,
          },
          {
            'name': 'dsh-feather-v3.0.0-macos-universal.zip',
            'browser_download_url': 'https://example.com/feather-macos.zip',
            'size': 28000000,
          },
          {
            'name': 'dsh-feather-v3.0.0-macos-universal.dmg',
            'browser_download_url': 'https://example.com/feather-macos.dmg',
            'size': 29100000,
          },
          {
            'name': 'dsh-feather-v3.0.0-windows-x64.zip',
            'browser_download_url': 'https://example.com/feather-windows-x64.zip',
            'size': 24500000,
          },
        ],
      },
    ];

    test('selects the right platform asset and label for Android, Linux, macOS, Windows, and iOS', () {
      final android = parseLatestFeatherRelease(
        multiPlatformReleases,
        currentVersion: '2.7.0',
        platform: const FeatherPlatform(os: FeatherHostOs.android),
      )!;
      expect(android.downloadUrl, 'https://example.com/feather-android-arm64.apk');
      expect(android.downloadSizeBytes, 15100000);
      expect(android.downloadLabel, 'Download Android APK');
      expect(android.apkDownloadUrl, 'https://example.com/feather-android-arm64.apk');

      final linux = parseLatestFeatherRelease(
        multiPlatformReleases,
        currentVersion: '2.7.0',
        platform: const FeatherPlatform(os: FeatherHostOs.linux),
      )!;
      expect(linux.downloadUrl, 'https://example.com/feather-linux-x86_64.tar.gz');
      expect(linux.downloadSizeBytes, 22400000);
      expect(linux.downloadLabel, 'Download Linux Archive');
      expect(linux.apkDownloadUrl, 'https://example.com/feather-android-arm64.apk');

      final macos = parseLatestFeatherRelease(
        multiPlatformReleases,
        currentVersion: '2.7.0',
        platform: const FeatherPlatform(os: FeatherHostOs.macos),
      )!;
      expect(macos.downloadUrl, 'https://example.com/feather-macos.dmg');
      expect(macos.downloadSizeBytes, 29100000);
      expect(macos.downloadLabel, 'Download macOS Installer');

      final windows = parseLatestFeatherRelease(
        multiPlatformReleases,
        currentVersion: '2.7.0',
        platform: const FeatherPlatform(os: FeatherHostOs.windows),
      )!;
      expect(windows.downloadUrl, 'https://example.com/feather-windows-x64.zip');
      expect(windows.downloadSizeBytes, 24500000);
      expect(windows.downloadLabel, 'Download Windows Archive');

      final ios = parseLatestFeatherRelease(
        multiPlatformReleases,
        currentVersion: '2.7.0',
        platform: const FeatherPlatform(os: FeatherHostOs.ios),
      )!;
      expect(ios.downloadUrl, isNull);
      expect(ios.downloadLabel, isNull);
      expect(ios.releaseUrl, 'https://github.com/mjyoke1111/dsh-Go/releases/tag/v3.0.0');

      // JSON round-trip preserves platform download metadata.
      final decoded = FeatherUpdateInfo.fromJson(macos.toJson(), currentVersion: '2.7.0')!;
      expect(decoded.downloadUrl, macos.downloadUrl);
      expect(decoded.downloadSizeBytes, macos.downloadSizeBytes);
      expect(decoded.downloadLabel, macos.downloadLabel);
    });
  });

  group('iOS hosts, desktop hibernate gating, preview snippets, frame metrics & diagnostics', () {
    test('HostsController on iOS prefers saved remote host and activates first saved remote', () async {
      const remoteA = HostProfile(
        id: 'ios-remote-1',
        name: 'Mac Studio',
        kind: HostKind.directHttp,
        url: 'https://studio.example.test',
        token: 'tok-ios-1',
      );
      SharedPreferences.setMockInitialValues(<String, Object>{
        'feather.hosts.v1': jsonEncode(<Map<String, Object?>>[remoteA.toJson()]),
        'feather.active_host_id.v1': HostProfile.localId,
      });
      final prefs = await SharedPreferences.getInstance();

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          featherPlatformProvider.overrideWithValue(const FeatherPlatform(os: FeatherHostOs.ios)),
        ],
      );
      addTearDown(container.dispose);

      final hosts = container.read(hostsProvider);
      expect(hosts.hosts, <HostProfile>[remoteA]);
      expect(hosts.activeHostId, remoteA.id);
      expect(hosts.activeHost, remoteA);
    });

    testWidgets('EngineHibernateController skips auto-hibernation on desktop platforms', (tester) async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final bridge = _TestRuntimeBridge(
        const RuntimeStatus(
          phase: RuntimePhase.running,
          baseUrl: 'http://127.0.0.1:4123',
          token: 'tok-desk',
          launchMethod: 'desktop-process',
        ),
      );
      addTearDown(bridge.dispose);

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          featherPlatformProvider.overrideWithValue(const FeatherPlatform(os: FeatherHostOs.macos)),
          runtimeBridgeProvider.overrideWithValue(bridge),
          initialRuntimeStatusProvider.overrideWithValue(await bridge.getStatus()),
          engineHibernatedProvider.overrideWith(
            () => EngineHibernateController(
              backgroundTimeout: const Duration(milliseconds: 50),
              remoteTimeout: const Duration(milliseconds: 50),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      container.read(engineHibernatedProvider);
      container.read(engineHibernatedProvider.notifier).onAppLifecycleChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(milliseconds: 120));
      expect(container.read(engineHibernatedProvider), isFalse);
      expect(bridge.stopCalls, 0);
    });

    test('loadCachedPreviewSnippets falls back when index is absent and memoizes identical prefs', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'feather.cache.chat_preview.v1.host-fallback': jsonEncode(<String, Object?>{
          'v': 1,
          'sessionId': 's-only-preview',
          'items': <Map<String, Object?>>[
            {'kind': 'user', 'text': 'Fallback snippet check'},
          ],
        }),
      });
      final prefs = await SharedPreferences.getInstance();
      final fallback = loadCachedPreviewSnippets(prefs, 'host-fallback');
      expect(fallback['s-only-preview'], 'Fallback snippet check');

      // Repeated read with unchanged prefs returns exact memoized map instance.
      final memoized = loadCachedPreviewSnippets(prefs, 'host-fallback');
      expect(identical(fallback, memoized), isTrue);

      // When chat_snippets already indexes the active preview session, chat_preview is skipped.
      await prefs.setString(
        'feather.cache.chat_snippets.v1.host-indexed',
        jsonEncode(<String, String>{'s-active': 'Indexed snippet value'}),
      );
      await prefs.setString(
        'feather.cache.chat_preview.v1.host-indexed',
        '{"v":1,"sessionId":"s-active","items":[BROKEN_JSON',
      );
      final indexed = loadCachedPreviewSnippets(prefs, 'host-indexed');
      expect(indexed['s-active'], 'Indexed snippet value');
    });

    test('FeatherFrameMetrics adapts jank threshold to display refresh rate and falls back to 16.67 ms', () {
      FeatherFrameMetrics.reset();
      addTearDown(FeatherFrameMetrics.reset);

      FeatherFrameMetrics.setRefreshRateForTest(120.0);
      expect(FeatherFrameMetrics.activeJankThresholdMs, 8.33);
      FeatherFrameMetrics.recordFrameMs(6.0);
      FeatherFrameMetrics.recordFrameMs(10.0);
      expect(FeatherFrameMetrics.jankFrameCount, 1);

      FeatherFrameMetrics.reset();
      expect(FeatherFrameMetrics.activeJankThresholdMs, 16.67);
    });

    test('DesktopRuntimeDiagnostics & DiagnosticsController report platform, binary, PID, crypto, and compile cache', () async {
      final cacheDir = Directory.systemTemp.createTempSync('feather_compile_cache_');
      addTearDown(() {
        if (cacheDir.existsSync()) {
          cacheDir.deleteSync(recursive: true);
        }
      });
      final cachedFile = File('${cacheDir.path}/chunk.bin')..writeAsBytesSync(List<int>.filled(2048, 42));
      expect(cachedFile.existsSync(), isTrue);

      final diagBridge = DesktopRuntimeDiagnostics(
        platform: const FeatherPlatform(os: FeatherHostOs.linux),
        environment: <String, String>{'NODE_COMPILE_CACHE': cacheDir.path},
        binaryLocator: () async => '/usr/local/bin/dsh',
        versionRunner: (_) async => 'dsh 0.2.2-rc.1',
      );

      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final prefs = await SharedPreferences.getInstance();

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          featherPlatformProvider.overrideWithValue(const FeatherPlatform(os: FeatherHostOs.linux)),
          diagnosticsBridgeProvider.overrideWithValue(diagBridge),
        ],
      );
      addTearDown(container.dispose);

      final controller = container.read(diagnosticsProvider.notifier);
      await controller.refresh();

      final state = container.read(diagnosticsProvider);
      expect(state.platformName, 'Linux');
      expect(state.binaryPath, '/usr/local/bin/dsh');
      expect(state.cryptoAcceleration, isNotEmpty);
      expect(state.native?.launchMethod, 'desktop-process');
      expect(state.native?.runtimeVersion, 'dsh 0.2.2-rc.1');
      expect(state.native?.compileCacheBytes, 2048);
      expect(state.native?.compileCacheFiles, 1);

      final report = controller.formatRedactedReport();
      expect(report, contains('Platform: Linux'));
      expect(report, contains('SSH Crypto:'));
      expect(report, contains('DSH Binary: /usr/local/bin/dsh'));

      await controller.purgeCompileCache();
      expect(container.read(diagnosticsProvider).native?.compileCacheBytes, 0);
      expect(cachedFile.existsSync(), isFalse);
    });
  });

  group('Adversarial hardening regressions', () {
    test('buildSafeDesktopCommand rejects cmd.exe metacharacters on Windows .cmd shims', () {
      expect(
        () => DesktopProcessRuntimeBridge.buildSafeDesktopCommand(
          r'C:\Users\a&calc\dsh.cmd',
          const <String>['--version'],
          isWindows: true,
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(
        () => DesktopProcessRuntimeBridge.buildSafeDesktopCommand(
          r'C:\Users\a|whoami\dsh.cmd',
          const <String>['web'],
          isWindows: true,
        ),
        throwsA(isA<FileSystemException>()),
      );
    });

    test('DesktopSecretStore tightens permissive 0644 master keyfile to 0600 on read', () async {
      if (Platform.isWindows) return;
      final tmpDir = await Directory.systemTemp.createTemp('feather_perm_test_');
      addTearDown(() async {
        if (tmpDir.existsSync()) await tmpDir.delete(recursive: true);
      });
      final keyPath = '${tmpDir.path}/master.key';
      final store = DesktopSecretStore(keyFilePath: keyPath, isWindowsOverride: false);
      addTearDown(store.dispose);

      final enc = await store.encryptSecret('top-secret-token');
      await Process.run('chmod', <String>['644', keyPath]);
      expect(FileStat.statSync(keyPath).mode & 0x077, isNot(0));

      final freshStore = DesktopSecretStore(keyFilePath: keyPath, isWindowsOverride: false);
      addTearDown(freshStore.dispose);
      expect(await freshStore.decryptSecret(enc), 'top-secret-token');
      expect(FileStat.statSync(keyPath).mode & 0x1ff, 0x180);
    });

    test('UpdateChecker excludes iOS unsigned zip when matching Windows or macOS releases', () {
      final releases = <Object?>[
        <String, Object?>{
          'tag_name': 'v3.1.0',
          'draft': false,
          'prerelease': false,
          'html_url': 'https://github.com/mjyoke1111/dsh-Go/releases/tag/v3.1.0',
          'assets': <Object?>[
            <String, Object?>{
              'name': 'dsh-feather-v3.1.0-ios-unsigned.zip',
              'browser_download_url': 'https://example.invalid/dsh-feather-v3.1.0-ios-unsigned.zip',
              'size': 9000000,
            },
          ],
        },
      ];
      final win = parseLatestFeatherRelease(
        releases,
        currentVersion: '3.0.0',
        platform: const FeatherPlatform(os: FeatherHostOs.windows),
      );
      expect(win, isNotNull);
      expect(win!.downloadUrl, isNull);
      final mac = parseLatestFeatherRelease(
        releases,
        currentVersion: '3.0.0',
        platform: const FeatherPlatform(os: FeatherHostOs.macos),
      );
      expect(mac, isNotNull);
      expect(mac!.downloadUrl, isNull);
    });
  });
}
