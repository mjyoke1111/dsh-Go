import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart';

import '../core/runtime_contract.dart';
import '../state/crash_log.dart';
import 'runtime_bridge.dart';

/// Locates the host `dsh` executable path, returning `null` if not installed.
typedef DesktopBinaryLocator = Future<String?> Function();

/// Starts a host child process without shell interpolation.
typedef DesktopProcessStarter = Future<Process> Function(
  String executable,
  List<String> arguments, {
  String? workingDirectory,
  Map<String, String>? environment,
  bool runInShell,
});

/// Desktop [FeatherRuntimeBridge] that launches and manages a local `dsh web`
/// child process bound to loopback (`127.0.0.1`) on an ephemeral port.
class DesktopProcessRuntimeBridge implements FeatherRuntimeBridge {
  DesktopProcessRuntimeBridge({
    this._binaryLocator,
    DesktopProcessStarter? processStarter,
    this._workingDirectory,
    this._startupTimeout = const Duration(seconds: 30),
    this._stopGraceTimeout = const Duration(seconds: 3),
    this._environment,
    bool? isWindowsOverride,
  }) : _processStarter = processStarter ?? _defaultProcessStarter,
       _isWindows = isWindowsOverride ?? Platform.isWindows;

  static const String launchMethodName = 'desktop-process';
  static const int maxLogLines = 500;
  static const List<String> _dshWebArgs = <String>[
    'web',
    '--host',
    '127.0.0.1',
    '--port',
    '0',
    '--no-open',
  ];

  static final RegExp _ansiEscapePattern = RegExp(
    r'\x1B\[[0-?]*[ -/]*[@-~]|\x1B\][^\x07\x1B]*(?:\x07|\x1B\\)',
  );

  final DesktopBinaryLocator? _binaryLocator;
  final DesktopProcessStarter _processStarter;
  final String? _workingDirectory;
  final Duration _startupTimeout;
  final Duration _stopGraceTimeout;
  final Map<String, String>? _environment;
  final bool _isWindows;

  final StreamController<RuntimeStatus> _statusController = StreamController<RuntimeStatus>.broadcast();
  final ListQueue<String> _logs = ListQueue<String>();

  RuntimeStatus _status = const RuntimeStatus(
    phase: RuntimePhase.notInstalled,
    launchMethod: launchMethodName,
  );
  Process? _process;
  StreamSubscription<String>? _stdoutSub;
  StreamSubscription<String>? _stderrSub;
  String? _cachedBinaryPath;
  int _lifecycleGen = 0;
  bool _stopping = false;
  bool _disposed = false;

  /// Last discovered `dsh` executable path, if any.
  String? get cachedBinaryPath => _cachedBinaryPath;

  /// OS process ID of the active `dsh web` child process, or `null` if stopped.
  int? get activePid => _process?.pid;

  /// Most recently emitted [RuntimeStatus] snapshot.
  RuntimeStatus get currentStatus => _status;

  @override
  Stream<RuntimeStatus> get statusStream => _statusController.stream;

  /// Discovers the host `dsh` binary using `DSH_BINARY`, `PATH`, and standard
  /// user/system install locations.
  static Future<String?> defaultLocateDshBinary({
    Map<String, String>? environment,
    bool? isWindowsOverride,
  }) async {
    final env = environment ?? Platform.environment;
    final isWindows = isWindowsOverride ?? Platform.isWindows;

    final envBinary = env['DSH_BINARY']?.trim();
    if (envBinary != null && envBinary.isNotEmpty && _isValidBinaryFile(envBinary)) {
      return envBinary;
    }

    final pathEnv = env['PATH'] ?? env['Path'] ?? '';
    final separator = isWindows ? ';' : ':';
    final pathNames = isWindows ? const <String>['dsh.exe', 'dsh.cmd', 'dsh'] : const <String>['dsh'];
    if (pathEnv.isNotEmpty) {
      for (final rawDir in pathEnv.split(separator)) {
        final dir = rawDir.trim();
        if (dir.isEmpty) continue;
        for (final name in pathNames) {
          final candidate = _joinPath(dir, name, isWindows: isWindows);
          if (_isValidBinaryFile(candidate)) {
            return candidate;
          }
        }
      }
    }

    final candidates = <String>[];
    if (isWindows) {
      final appData = env['APPDATA']?.trim();
      final localAppData = env['LOCALAPPDATA']?.trim();
      if (appData != null && appData.isNotEmpty) {
        candidates.add(_joinPath(_joinPath(appData, 'npm', isWindows: true), 'dsh.cmd', isWindows: true));
      }
      if (localAppData != null && localAppData.isNotEmpty) {
        candidates.add(
          _joinPath(
            _joinPath(_joinPath(localAppData, 'Programs', isWindows: true), 'dsh', isWindows: true),
            'dsh.exe',
            isWindows: true,
          ),
        );
      }
    } else {
      candidates.add('/usr/local/bin/dsh');
      candidates.add('/opt/homebrew/bin/dsh');
      final home = env['HOME']?.trim();
      if (home != null && home.isNotEmpty) {
        candidates.add('$home/.local/bin/dsh');
        candidates.add('$home/.npm-global/bin/dsh');
        candidates.add('$home/.volta/bin/dsh');
      }
    }

    for (final candidate in candidates) {
      if (_isValidBinaryFile(candidate)) {
        return candidate;
      }
    }
    return null;
  }

  /// Resolves and caches the `dsh` binary path.
  Future<String?> locateBinary({bool forceRefresh = false}) async {
    if (!forceRefresh && _cachedBinaryPath != null && _isValidBinaryFile(_cachedBinaryPath!)) {
      return _cachedBinaryPath;
    }
    final located = _binaryLocator != null
        ? await _binaryLocator()
        : await defaultLocateDshBinary(
            environment: _environment,
            isWindowsOverride: _isWindows,
          );
    final trimmed = located?.trim();
    _cachedBinaryPath = (trimmed != null && trimmed.isNotEmpty) ? trimmed : null;
    return _cachedBinaryPath;
  }

  @override
  Future<RuntimeStatus> getStatus() async {
    if (_process != null && (_status.isRunning || _status.phase == RuntimePhase.starting)) {
      return _status;
    }
    if (_stopping) {
      return _status;
    }
    final binary = await locateBinary();
    if (_disposed) return _status;
    final next = binary != null
        ? RuntimeStatus(
            phase: RuntimePhase.installed,
            launchMethod: launchMethodName,
            workspaceDir: _effectiveWorkspaceDir,
            runtimeVersion: 'desktop-cli',
            detail: binary,
          )
        : const RuntimeStatus(
            phase: RuntimePhase.notInstalled,
            launchMethod: launchMethodName,
            detail: 'Install the dsh CLI on PATH or set DSH_BINARY to use the local engine.',
          );
    _status = next;
    return next;
  }

  @override
  Future<RuntimeStatus> installAndStart() => start();

  @override
  Future<RuntimeStatus> start() async {
    if (_disposed) {
      return const RuntimeStatus(
        phase: RuntimePhase.error,
        launchMethod: launchMethodName,
        errorMessage: 'Desktop runtime bridge has been disposed.',
      );
    }
    if (_process != null && _status.isRunning) {
      return _status;
    }

    final gen = ++_lifecycleGen;
    await _terminateActiveProcess();
    if (_disposed || gen != _lifecycleGen) return _status;

    final binary = await locateBinary(forceRefresh: true);
    if (_disposed || gen != _lifecycleGen) return _status;

    if (binary == null) {
      const missing = RuntimeStatus(
        phase: RuntimePhase.notInstalled,
        launchMethod: launchMethodName,
        detail: 'dsh CLI was not found on PATH. Install dsh or set DSH_BINARY.',
      );
      _emit(missing);
      return missing;
    }

    _emit(
      RuntimeStatus(
        phase: RuntimePhase.starting,
        launchMethod: launchMethodName,
        workspaceDir: _effectiveWorkspaceDir,
        runtimeVersion: 'desktop-cli',
        detail: 'Starting local dsh web...',
      ),
    );

    final launchCompleter = Completer<DshLaunchUrl>();
    final exitCompleter = Completer<int>();
    Process? spawned;

    try {
      final command = _resolveSpawnCommand(binary);
      spawned = await _processStarter(
        command.executable,
        command.arguments,
        workingDirectory: _effectiveWorkspaceDir,
        environment: _environment,
        runInShell: false,
      );
    } on Object catch (error) {
      if (_disposed || gen != _lifecycleGen) return _status;
      final failed = RuntimeStatus(
        phase: RuntimePhase.error,
        launchMethod: launchMethodName,
        workspaceDir: _effectiveWorkspaceDir,
        errorMessage: 'Failed to start dsh web: ${FeatherCrashLog.redact(error.toString())}',
      );
      _emit(failed);
      return failed;
    }

    if (_disposed || gen != _lifecycleGen) {
      await _killAndWait(spawned);
      return _status;
    }

    final proc = spawned;
    _process = proc;

    void handleLine(String rawLine) {
      final stripped = rawLine.replaceAll(_ansiEscapePattern, '');
      if (!launchCompleter.isCompleted) {
        final parsed = _tryParseLoopbackLaunch(stripped);
        if (parsed != null) {
          launchCompleter.complete(parsed);
        }
      }
      _appendRedactedLog(stripped);
    }

    _stdoutSub = proc.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(handleLine, onError: (Object _) {});
    _stderrSub = proc.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(handleLine, onError: (Object _) {});

    unawaited(
      proc.exitCode.then(
        (code) {
          if (!exitCompleter.isCompleted) {
            exitCompleter.complete(code);
          }
          if (!launchCompleter.isCompleted) {
            launchCompleter.completeError(
              StateError('Local dsh web exited before becoming ready (exit code $code).'),
            );
          }
          if (identical(_process, proc)) {
            unawaited(_handleUnexpectedExit(proc, code, gen));
          }
        },
        onError: (Object error) {
          if (!exitCompleter.isCompleted) {
            exitCompleter.complete(-1);
          }
          if (!launchCompleter.isCompleted) {
            launchCompleter.completeError(error);
          }
        },
      ),
    );

    final stopwatch = Stopwatch()..start();
    try {
      final launch = await launchCompleter.future.timeout(_startupTimeout);
      if (_disposed || gen != _lifecycleGen) {
        if (identical(_process, proc)) {
          await _terminateActiveProcess();
        } else {
          await _killAndWait(proc);
        }
        return _status;
      }

      final remaining = _startupTimeout - stopwatch.elapsed;
      if (remaining <= Duration.zero) {
        throw TimeoutException('Timed out waiting for local dsh web TCP readiness.', _startupTimeout);
      }

      await _probeTcpLoopbackReady(
        launch.baseUri,
        timeout: remaining,
        processExited: exitCompleter.future,
      );

      if (_disposed || gen != _lifecycleGen || !identical(_process, proc)) {
        if (identical(_process, proc)) {
          await _terminateActiveProcess();
        } else {
          await _killAndWait(proc);
        }
        return _status;
      }

      final running = RuntimeStatus(
        phase: RuntimePhase.running,
        baseUrl: launch.baseUri.toString(),
        token: launch.token,
        workspaceDir: _effectiveWorkspaceDir,
        launchMethod: launchMethodName,
        runtimeVersion: 'desktop-cli',
        detail: 'PID ${proc.pid}',
      );
      _emit(running);
      return running;
    } on Object catch (error) {
      if (gen == _lifecycleGen && identical(_process, proc)) {
        await _terminateActiveProcess();
      }
      if (_disposed || gen != _lifecycleGen) return _status;
      final message = error is TimeoutException
          ? 'Timed out waiting for local dsh web to listen on loopback.'
          : error is StateError
          ? error.message
          : FeatherCrashLog.redact(error.toString());
      final failed = RuntimeStatus(
        phase: RuntimePhase.error,
        launchMethod: launchMethodName,
        workspaceDir: _effectiveWorkspaceDir,
        errorMessage: message,
      );
      _emit(failed);
      return failed;
    } finally {
      stopwatch.stop();
    }
  }

  @override
  Future<RuntimeStatus> stop() async {
    final gen = ++_lifecycleGen;
    _stopping = true;
    try {
      if (_process != null) {
        _emit(
          RuntimeStatus(
            phase: RuntimePhase.stopping,
            launchMethod: launchMethodName,
            workspaceDir: _effectiveWorkspaceDir,
            detail: 'Stopping local dsh web...',
          ),
        );
      }
      await _terminateActiveProcess();
      if (_disposed || gen != _lifecycleGen) return _status;
      final hasBinary = _cachedBinaryPath != null && _isValidBinaryFile(_cachedBinaryPath!);
      final stopped = hasBinary
          ? RuntimeStatus(
              phase: RuntimePhase.installed,
              launchMethod: launchMethodName,
              workspaceDir: _effectiveWorkspaceDir,
              runtimeVersion: 'desktop-cli',
              detail: _cachedBinaryPath,
            )
          : const RuntimeStatus(
              phase: RuntimePhase.notInstalled,
              launchMethod: launchMethodName,
            );
      _emit(stopped);
      return stopped;
    } finally {
      if (gen == _lifecycleGen) {
        _stopping = false;
      }
    }
  }

  @override
  Future<void> setTurnRunning(bool running) async {}

  @override
  Future<List<String>> getLogs() async => List<String>.unmodifiable(_logs);

  @override
  Future<RuntimeStatus> uninstall() async {
    await stop();
    return getStatus();
  }

  /// Stops any running child process, cancels stream subscriptions, and closes
  /// the status stream.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _lifecycleGen++;
    await _terminateActiveProcess();
    if (!_statusController.isClosed) {
      await _statusController.close();
    }
  }

  String? get _effectiveWorkspaceDir {
    final configured = _workingDirectory?.trim();
    if (configured != null && configured.isNotEmpty) return configured;
    final env = _environment ?? Platform.environment;
    final home = _isWindows ? env['USERPROFILE']?.trim() : env['HOME']?.trim();
    if (home != null && home.isNotEmpty) return home;
    try {
      return Directory.current.path;
    } on Object {
      return null;
    }
  }

  static final RegExp _unsafeCmdChars = RegExp(r'[&|<>^%!()"\r\n]');

  /// Validates and builds the command invocation for a desktop `dsh` binary,
  /// rejecting cmd.exe metacharacters on Windows `.cmd` shims.
  static ({String executable, List<String> arguments}) buildSafeDesktopCommand(
    String binaryPath,
    List<String> args, {
    required bool isWindows,
  }) {
    if (isWindows && binaryPath.toLowerCase().endsWith('.cmd')) {
      if (_unsafeCmdChars.hasMatch(binaryPath) || !_isValidBinaryFile(binaryPath)) {
        throw FileSystemException('Invalid Windows .cmd executable path', binaryPath);
      }
      return (
        executable: 'cmd.exe',
        arguments: <String>['/d', '/c', binaryPath, ...args],
      );
    }
    return (executable: binaryPath, arguments: args);
  }

  ({String executable, List<String> arguments}) _resolveSpawnCommand(String binaryPath) {
    return buildSafeDesktopCommand(binaryPath, _dshWebArgs, isWindows: _isWindows);
  }

  Future<void> _handleUnexpectedExit(Process proc, int exitCode, int gen) async {
    if (_disposed || _stopping || gen != _lifecycleGen || !identical(_process, proc)) {
      return;
    }
    _process = null;
    await _cancelOutputSubscriptions();
    if (_disposed || _stopping || gen != _lifecycleGen) return;
    if (_status.phase != RuntimePhase.running) return;

    final next = exitCode == 0
        ? RuntimeStatus(
            phase: RuntimePhase.installed,
            launchMethod: launchMethodName,
            workspaceDir: _effectiveWorkspaceDir,
            runtimeVersion: 'desktop-cli',
            detail: _cachedBinaryPath,
          )
        : RuntimeStatus(
            phase: RuntimePhase.error,
            launchMethod: launchMethodName,
            workspaceDir: _effectiveWorkspaceDir,
            errorMessage: 'Local dsh web exited unexpectedly (code $exitCode).',
          );
    _emit(next);
  }

  Future<void> _terminateActiveProcess() async {
    final proc = _process;
    _process = null;
    await _cancelOutputSubscriptions();
    if (proc != null) {
      await _killAndWait(proc);
    }
  }

  Future<void> _killAndWait(Process proc) async {
    try {
      if (_isWindows) {
        // Terminate the entire process tree so cmd.exe shims cannot orphan child node.exe.
        try {
          await Process.run(
            'taskkill',
            <String>['/PID', '${proc.pid}', '/T', '/F'],
            runInShell: false,
          ).timeout(const Duration(seconds: 3));
        } on Object {
          proc.kill();
        }
      } else {
        proc.kill(ProcessSignal.sigterm);
      }
    } on Object {
      // Process may already have exited.
    }

    try {
      await proc.exitCode.timeout(_stopGraceTimeout);
      return;
    } on TimeoutException {
      try {
        proc.kill(ProcessSignal.sigkill);
      } on Object {
        // Ignore escalation failure if process exited concurrently.
      }
      try {
        await proc.exitCode.timeout(const Duration(seconds: 2));
      } on Object {
        // Best-effort reap after SIGKILL.
      }
    } on Object {
      // Ignore exit wait errors during teardown.
    }
  }

  Future<void> _cancelOutputSubscriptions() async {
    final outSub = _stdoutSub;
    final errSub = _stderrSub;
    _stdoutSub = null;
    _stderrSub = null;
    if (outSub != null) {
      try {
        await outSub.cancel();
      } on Object {
        // Ignore stream cancel errors.
      }
    }
    if (errSub != null) {
      try {
        await errSub.cancel();
      } on Object {
        // Ignore stream cancel errors.
      }
    }
  }

  void _appendRedactedLog(String strippedLine) {
    final redacted = FeatherCrashLog.redact(strippedLine);
    _logs.addLast(redacted);
    while (_logs.length > maxLogLines) {
      _logs.removeFirst();
    }
  }

  void _emit(RuntimeStatus next) {
    _status = next;
    if (!_disposed && !_statusController.isClosed) {
      _statusController.add(next);
    }
  }

  static DshLaunchUrl? _tryParseLoopbackLaunch(String line) {
    final parsed = DshLaunchUrl.tryParse(line);
    if (parsed == null) return null;
    final uri = parsed.baseUri;
    final host = uri.host.toLowerCase();
    final isLoopback = host == '127.0.0.1' || host == 'localhost' || host == '::1';
    if (!isLoopback || uri.port < 1 || uri.port > 65535) return null;
    final token = parsed.token.trim();
    if (token.isEmpty) return null;
    return DshLaunchUrl(uri, token);
  }

  static Future<void> _probeTcpLoopbackReady(
    Uri baseUri, {
    required Duration timeout,
    required Future<int> processExited,
  }) async {
    final host = baseUri.host.toLowerCase() == '::1'
        ? InternetAddress.loopbackIPv6
        : InternetAddress.loopbackIPv4;
    final port = baseUri.port;
    final stopwatch = Stopwatch()..start();
    var exited = false;
    int? exitCode;
    unawaited(
      processExited.then(
        (code) {
          exited = true;
          exitCode = code;
        },
        onError: (Object _) {
          exited = true;
        },
      ),
    );

    var delayMs = 5;
    while (true) {
      if (exited) {
        throw StateError('Local dsh web exited before listening on port $port (code ${exitCode ?? -1}).');
      }
      final remaining = timeout - stopwatch.elapsed;
      if (remaining <= Duration.zero) {
        throw TimeoutException('Timed out connecting to 127.0.0.1:$port', timeout);
      }

      try {
        final attemptTimeout = remaining < const Duration(milliseconds: 500)
            ? remaining
            : const Duration(milliseconds: 500);
        final socket = await Socket.connect(host, port, timeout: attemptTimeout);
        socket.destroy();
        return;
      } on Object {
        if (exited) {
          throw StateError('Local dsh web exited before listening on port $port (code ${exitCode ?? -1}).');
        }
        final leftAfterAttempt = timeout - stopwatch.elapsed;
        if (leftAfterAttempt <= Duration.zero) {
          throw TimeoutException('Timed out connecting to 127.0.0.1:$port', timeout);
        }
        final wait = Duration(milliseconds: delayMs);
        await Future<void>.delayed(wait < leftAfterAttempt ? wait : leftAfterAttempt);
        delayMs = delayMs < 80 ? (delayMs * 2).clamp(5, 80) : 80;
      }
    }
  }

  static bool _isValidBinaryFile(String path) {
    if (path.isEmpty) return false;
    try {
      return FileSystemEntity.typeSync(path, followLinks: true) == FileSystemEntityType.file;
    } on Object {
      return false;
    }
  }

  static String _joinPath(String dir, String child, {required bool isWindows}) {
    final sep = isWindows ? r'\' : '/';
    if (dir.endsWith('/') || dir.endsWith(r'\')) {
      return '$dir$child';
    }
    return '$dir$sep$child';
  }

  static Future<Process> _defaultProcessStarter(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    bool runInShell = false,
  }) => Process.start(
    executable,
    arguments,
    workingDirectory: workingDirectory,
    environment: environment,
    runInShell: runInShell,
  );
}

/// Remote-only [FeatherRuntimeBridge] used on platforms without local engine
/// execution (such as iOS), avoiding any native `MethodChannel` calls.
class UnsupportedLocalRuntimeBridge implements FeatherRuntimeBridge {
  const UnsupportedLocalRuntimeBridge({
    this.reason = 'Local engine is unavailable on this platform. Connect a remote or SSH host.',
  });

  final String reason;

  RuntimeStatus get _unsupportedStatus => RuntimeStatus(
    phase: RuntimePhase.notInstalled,
    detail: reason,
  );

  @override
  Stream<RuntimeStatus> get statusStream => const Stream<RuntimeStatus>.empty();

  @override
  Future<RuntimeStatus> getStatus() => Future<RuntimeStatus>.value(_unsupportedStatus);

  @override
  Future<RuntimeStatus> installAndStart() => Future<RuntimeStatus>.value(_unsupportedStatus);

  @override
  Future<RuntimeStatus> start() => Future<RuntimeStatus>.value(_unsupportedStatus);

  @override
  Future<RuntimeStatus> stop() => Future<RuntimeStatus>.value(_unsupportedStatus);

  @override
  Future<void> setTurnRunning(bool running) => Future<void>.value();

  @override
  Future<List<String>> getLogs() => Future<List<String>>.value(const <String>[]);

  @override
  Future<RuntimeStatus> uninstall() => Future<RuntimeStatus>.value(_unsupportedStatus);
}
