import 'dart:async';

import 'package:dsh_client/dsh_client.dart' hide compareSemver;
import 'package:dsh_feather/app.dart';
import 'package:dsh_feather/core/runtime_contract.dart';
import 'package:dsh_feather/runtime/runtime_bridge.dart';
import 'package:dsh_feather/state/chat_state.dart';
import 'package:dsh_feather/state/shared_prefs_provider.dart';
import 'package:dsh_feather/state/update_checker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeRuntimeBridge implements FeatherRuntimeBridge {
  _FakeRuntimeBridge({this.logs = const []}) : _currentStatus = RuntimeStatus.initial();

  final StreamController<RuntimeStatus> _controller = StreamController<RuntimeStatus>.broadcast();
  RuntimeStatus _currentStatus;
  final List<String> logs;

  int installAndStartCalls = 0;
  int startCalls = 0;

  void emit(RuntimeStatus status) {
    _currentStatus = status;
    if (!_controller.isClosed) {
      _controller.add(status);
    }
  }

  Future<void> dispose() => _controller.close();

  @override
  Stream<RuntimeStatus> get statusStream => _controller.stream;

  @override
  Future<RuntimeStatus> getStatus() async => _currentStatus;

  @override
  Future<RuntimeStatus> installAndStart() async {
    installAndStartCalls++;
    return _currentStatus;
  }

  @override
  Future<RuntimeStatus> start() async {
    startCalls++;
    return _currentStatus;
  }

  @override
  Future<RuntimeStatus> stop() async => _currentStatus;

  @override
  Future<void> setTurnRunning(bool running) async {}

  @override
  Future<List<String>> getLogs() async => logs;

  @override
  Future<RuntimeStatus> uninstall() async {
    _currentStatus = RuntimeStatus.initial();
    return _currentStatus;
  }
}

Future<_FakeRuntimeBridge> _pumpApp(
  WidgetTester tester, {
  List<String> logs = const [],
}) async {
  SharedPreferences.setMockInitialValues(const {});
  final prefs = await SharedPreferences.getInstance();
  final bridge = _FakeRuntimeBridge(logs: logs);
  addTearDown(bridge.dispose);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        runtimeBridgeProvider.overrideWithValue(bridge),
      ],
      child: const FeatherApp(),
    ),
  );
  await tester.pumpAndSettle();
  return bridge;
}

void main() {
  group('update_checker', () {
    test('compareSemver orders SemVer 2.0.0 major/minor/patch and prerelease precedence', () {
      expect(compareSemver('2.1.0', '2.1.0'), 0);
      expect(compareSemver('v2.1.0', '2.1.0'), 0);
      expect(compareSemver('2.2.0', '2.1.0'), greaterThan(0));
      expect(compareSemver('2.1.1', '2.1.0'), greaterThan(0));
      expect(compareSemver('3.0.0', '2.9.9'), greaterThan(0));
      expect(compareSemver('2.10.0', '2.2.0'), greaterThan(0));
      expect(compareSemver('2.0.0', '2.1.0'), lessThan(0));
      expect(compareSemver('2.1.0', '2.1.0-rc.1'), greaterThan(0));
      expect(compareSemver('2.1.0-rc.1', '2.1.0-beta.2'), greaterThan(0));
      expect(compareSemver('2.1.0-beta.2', '2.1.0-beta.1'), greaterThan(0));
      expect(compareSemver('2.1.0', '2.1.0-feather.42db52f'), greaterThan(0));
    });

    test('parseLatestFeatherRelease prefers clean SemVer v2+ stable releases and respects prereleases', () {
      expect(kFeatherAppVersion, '2.5.0');
      expect(kFeatherReleasesWebUrl, contains('mjyoke1111/dsh-Go'));

      final releases = <Object?>[
        {
          'tag_name': 'v9.9.9',
          'draft': true,
          'prerelease': false,
          'html_url': 'https://github.com/mjyoke1111/dsh-Go/releases/tag/v9.9.9',
          'assets': [
            {
              'name': 'dsh-feather-v9.9.9-android-arm64.apk',
              'browser_download_url': 'https://example.com/draft.apk',
              'size': 15000000,
            },
          ],
        },
        {
          'tag_name': 'runtime-arm64-v8a-r15',
          'draft': false,
          'prerelease': false,
          'html_url': 'https://github.com/mjyoke1111/dsh-Go/releases/tag/runtime-arm64-v8a-r15',
          'assets': [
            {
              'name': 'rootfs-arm64-v8a.tar.xz',
              'browser_download_url': 'https://example.com/rootfs.tar.xz',
              'size': 155648540,
            },
          ],
        },
        {
          'tag_name': 'v1.7.0',
          'draft': false,
          'prerelease': false,
          'html_url': 'https://github.com/mjyoke1111/dsh-Go/releases/tag/v1.7.0',
          'assets': const <Object?>[],
        },
        {
          'tag_name': 'v2.3.0-rc.1',
          'draft': false,
          'prerelease': true,
          'html_url': 'https://github.com/mjyoke1111/dsh-Go/releases/tag/v2.3.0-rc.1',
          'assets': [
            {
              'name': 'dsh-feather-v2.3.0-rc.1-android-arm64.apk',
              'browser_download_url': 'https://example.com/2.3.0-rc.1-arm64.apk',
              'size': 15200000,
            },
          ],
        },
        {
          'tag_name': 'v2.0.0-feather.42db52f',
          'draft': false,
          'prerelease': true,
          'html_url': 'https://github.com/mjyoke1111/dsh-Go/releases/tag/v2.0.0-feather.42db52f',
          'assets': [
            {
              'name': 'dsh-feather-2.0.0-42db52f-arm64.apk',
              'browser_download_url': 'https://example.com/2.0.0-arm64.apk',
              'size': 15025000,
            },
          ],
        },
        {
          'tag_name': 'v2.2.0',
          'draft': false,
          'prerelease': false,
          'html_url': 'https://github.com/mjyoke1111/dsh-Go/releases/tag/v2.2.0',
          'assets': [
            {
              'name': 'SHA256SUMS.txt',
              'browser_download_url': 'https://example.com/SHA256SUMS.txt',
              'size': 256,
            },
            {
              'name': 'dsh-feather-v2.2.0-android-x86_64.apk',
              'browser_download_url': 'https://example.com/2.2.0-x86_64.apk',
              'size': 16000000,
            },
            {
              'name': 'dsh-feather-v2.2.0-android-arm64.apk',
              'browser_download_url': 'https://example.com/2.2.0-arm64.apk',
              'size': 15123456,
            },
          ],
        },
      ];

      final stable = parseLatestFeatherRelease(releases, currentVersion: '2.1.0');
      expect(stable, isNotNull);
      expect(stable!.currentVersion, '2.1.0');
      expect(stable.latestTag, 'v2.2.0');
      expect(stable.latestVersion, '2.2.0');
      expect(stable.updateAvailable, isTrue);
      expect(stable.releaseUrl, 'https://github.com/mjyoke1111/dsh-Go/releases/tag/v2.2.0');
      expect(stable.apkDownloadUrl, 'https://example.com/2.2.0-arm64.apk');
      expect(stable.apkSizeBytes, 15123456);

      final withRc = parseLatestFeatherRelease(releases, currentVersion: '2.2.0-rc.1');
      expect(withRc, isNotNull);
      expect(withRc!.latestTag, 'v2.3.0-rc.1');
      expect(withRc.updateAvailable, isTrue);

      final upToDate = parseLatestFeatherRelease(releases, currentVersion: '2.2.0');
      expect(upToDate, isNotNull);
      expect(upToDate!.latestTag, 'v2.2.0');
      expect(upToDate.updateAvailable, isFalse);

      final none = parseLatestFeatherRelease(
        [
          {'tag_name': 'runtime-arm64-v8a-r15', 'draft': false, 'assets': const <Object?>[]},
          {'tag_name': 'v1.7.0', 'draft': false, 'assets': const <Object?>[]},
          {'tag_name': 'v2.5.0', 'draft': true, 'assets': const <Object?>[]},
        ],
        currentVersion: '2.1.0',
      );
      expect(none, isNull);
    });
  });

  group('formatTranscriptMarkdown', () {
    test('formats title, user, assistant with thinking details, tool call, and notice', () {
      final items = <ChatItem>[
        UserChatItem(
          seq: 1,
          time: DateTime.utc(2026, 4, 10, 8, 30),
          text: 'Run the test suite and summarize.',
          images: const [],
          files: const [],
        ),
        const AssistantChatItem(
          id: 'a2',
          seq: 2,
          reasoning: 'First run flutter test in feather/ and inspect failures.',
          text: 'All unit and widget tests passed.',
        ),
        const ToolChatItem(
          callId: 'call_1',
          name: 'bash',
          arguments: '{"command":"flutter test"}',
          status: ToolStatus.succeeded,
          resultParts: [TextPart('00:03 +24: All tests passed!')],
        ),
        const NoticeChatItem(
          seq: 3,
          kind: 'retry',
          text: 'Retried request after transient timeout',
        ),
      ];

      final md = formatTranscriptMarkdown(title: 'Daily Build Check', items: items);

      expect(md, contains('# Daily Build Check'));
      expect(md, contains('Run the test suite and summarize.'));
      expect(md, contains('<details>'));
      expect(md, contains('</details>'));
      expect(md, contains('First run flutter test in feather/ and inspect failures.'));
      expect(md, contains('All unit and widget tests passed.'));
      expect(md, contains('bash'));
      expect(md, contains('Retried request after transient timeout'));

      final untitled = formatTranscriptMarkdown(items: [items.first]);
      expect(untitled, contains('Run the test suite and summarize.'));
    });
  });

  group('EmptyChatCanvas installed-error recovery', () {
    testWidgets('shows Start Local Engine and View Logs (not Install card) when installed runtime errors', (
      tester,
    ) async {
      final bridge = await _pumpApp(
        tester,
        logs: const ['[boot] starting dsh web', '[err] address already in use'],
      );

      bridge.emit(
        const RuntimeStatus(
          phase: RuntimePhase.error,
          runtimeVersion: 'r15-dsh0.2.2-rc.1-node24.22.1-ubuntu24.04.5-6c3ae176638c',
          errorMessage: 'Engine crashed',
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.text('Start Local Engine'), findsOneWidget);
      expect(find.text('Engine crashed'), findsOneWidget);
      expect(find.text('View Logs'), findsOneWidget);
      expect(find.text('Install Local Engine (~165 MB)'), findsNothing);

      await tester.tap(find.text('Start Local Engine'));
      await tester.pump();
      expect(bridge.startCalls, 1);
      expect(bridge.installAndStartCalls, 0);

      await tester.tap(find.text('View Logs'));
      await tester.pumpAndSettle();
      expect(find.text('Local Engine Logs'), findsOneWidget);
      expect(find.textContaining('address already in use'), findsOneWidget);
    });

    testWidgets('shows Install card with error message when runtime is not installed and errors', (
      tester,
    ) async {
      final bridge = await _pumpApp(tester);

      bridge.emit(
        const RuntimeStatus(
          phase: RuntimePhase.error,
          errorMessage: 'SHA-256 verification failed',
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.text('Install Local Engine (~165 MB)'), findsOneWidget);
      expect(find.text('SHA-256 verification failed'), findsOneWidget);
      expect(find.text('Start Local Engine'), findsNothing);
    });
  });
}
