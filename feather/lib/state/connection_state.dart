import 'dart:async';

import 'package:dartssh2/dartssh2.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/runtime_contract.dart';
import '../runtime/runtime_bridge.dart';
import '../runtime/runtime_controller.dart';
import 'hosts_state.dart';
import 'sessions_state.dart';
import 'shared_prefs_provider.dart';
import 'ssh_tunnel.dart';

/// High-level phase of the active host connection.
enum ConnectionPhase {
  disconnected,
  connecting,
  connected,
  error,
}

/// Snapshot of the active DSH connection for the currently selected [HostProfile].
class FeatherConnectionState {
  const FeatherConnectionState({
    required this.phase,
    required this.host,
    this.client,
    this.errorMessage,
    this.muxState,
    this.lastLatencyMs,
  });

  final ConnectionPhase phase;
  final HostProfile host;
  final DshClient? client;
  final String? errorMessage;
  final DshConnectionState? muxState;
  final int? lastLatencyMs;

  bool get isConnected => phase == ConnectionPhase.connected && client != null;
}

/// Coordinates [DshClient] and optional [FeatherSshTunnel] lifecycles across
/// host switches, local runtime startup/shutdown, app resume, and network changes.
class ConnectionController extends Notifier<FeatherConnectionState> {
  static const MuxOptions _muxOptions = MuxOptions(pingInterval: Duration(seconds: 5));
  static const Duration _muxReadyTimeout = Duration(seconds: 20);
  static const Duration _latencyProbeTimeout = Duration(seconds: 3);
  static const List<Duration> _tunnelReconnectDelays = [
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 4),
    Duration(seconds: 8),
    Duration(seconds: 15),
  ];
  static const Duration _slowReconnectInterval = Duration(seconds: 15);
  static const int _maxSlowReconnectAttempts = 20;

  int _generation = 0;
  int _latencyProbeGen = 0;
  int? _inFlightLatencyConnGen;
  Future<int?>? _inFlightLatencyProbe;
  int _tunnelReconnectAttempt = 0;
  int _slowReconnectAttempt = 0;
  bool _inSlowReconnectMode = false;
  bool _isForeground = true;
  bool _manuallyDisconnected = false;
  DshClient? _client;
  FeatherSshTunnel? _tunnel;
  void Function()? _cancelPendingTunnelOpen;
  StreamSubscription<DshConnectionState>? _muxStateSub;
  StreamSubscription<bool>? _networkSub;
  Timer? _reconnectTimer;

  @override
  FeatherConnectionState build() {
    final initialHosts = ref.read(hostsProvider);
    final initialHost = initialHosts.activeHost;
    final initialRuntime = ref.read(runtimeStatusProvider);

    ref.listen<HostsState>(hostsProvider, (previous, next) {
      final prevHost = previous?.activeHost;
      final nextHost = next.activeHost;
      final becameHydrated = previous != null && !previous.secretsHydrated && next.secretsHydrated;
      final activeHostHydrated =
          becameHydrated &&
          (prevHost == null || prevHost.hasEncryptedSecrets || !prevHost.sameTransportAs(nextHost));

      if (prevHost != null && prevHost.sameTransportAs(nextHost) && !activeHostHydrated) {
        // Display-only edit (e.g. host rename) or unrelated host hydration:
        // refresh host metadata in place without reconnecting.
        if (prevHost != nextHost && state.host.id == nextHost.id) {
          state = FeatherConnectionState(
            phase: state.phase,
            host: nextHost,
            client: state.client,
            errorMessage: state.errorMessage,
            muxState: state.muxState,
            lastLatencyMs: state.lastLatencyMs,
          );
        }
        return;
      }

      _manuallyDisconnected = false;
      _resetReconnectBackoff();
      unawaited(_connectForHost(nextHost));
    });

    ref.listen<RuntimeStatus>(runtimeStatusProvider, (previous, next) {
      final activeHost = ref.read(hostsProvider).activeHost;
      if (!activeHost.isLocal) return;

      final runtimeChanged =
          previous == null ||
          previous.isRunning != next.isRunning ||
          previous.baseUrl != next.baseUrl ||
          previous.token != next.token;
      if (!runtimeChanged) return;

      if (next.isRunning) {
        _manuallyDisconnected = false;
        _resetReconnectBackoff();
        unawaited(_connectForHost(activeHost));
      } else if (previous?.isRunning ?? false) {
        unawaited(_disconnectInternal(manual: false));
      }
    });

    _networkSub = ref.read(networkMonitorProvider).networkChanges.listen(
      _onNetworkChanged,
      onError: (Object _) {},
    );

    ref.onDispose(() {
      _generation++;
      final netSub = _networkSub;
      _networkSub = null;
      if (netSub != null) {
        unawaited(netSub.cancel().catchError((Object _) {}));
      }
      _detachAndCloseActiveResources();
    });

    final shouldAutoConnect = !initialHost.isLocal || initialRuntime.isRunning;
    if (shouldAutoConnect) {
      if (initialHosts.secretsHydrated || !initialHost.hasEncryptedSecrets) {
        Future<void>.microtask(() {
          if (!ref.mounted) return;
          final currentHosts = ref.read(hostsProvider);
          if (!currentHosts.secretsHydrated && currentHosts.activeHost.hasEncryptedSecrets) {
            return;
          }
          unawaited(_connectForHost(currentHosts.activeHost));
        });
      }
      return FeatherConnectionState(phase: ConnectionPhase.connecting, host: initialHost);
    }

    return FeatherConnectionState(phase: ConnectionPhase.disconnected, host: initialHost);
  }

  Future<void> reconnect() {
    _manuallyDisconnected = false;
    _resetReconnectBackoff();
    final host = ref.read(hostsProvider).activeHost;
    return _connectForHost(host);
  }

  Future<void> disconnect() => _disconnectInternal(manual: true);

  Future<void> _disconnectInternal({required bool manual}) async {
    _manuallyDisconnected = manual;
    _generation++;
    _resetReconnectBackoff();
    _detachAndCloseActiveResources();
    if (!ref.mounted) return;
    final host = ref.read(hostsProvider).activeHost;
    state = FeatherConnectionState(phase: ConnectionPhase.disconnected, host: host);
  }

  void clearError() {
    if (state.errorMessage == null && state.phase != ConnectionPhase.error) return;
    state = FeatherConnectionState(
      phase: state.phase == ConnectionPhase.error ? ConnectionPhase.disconnected : state.phase,
      host: state.host,
      client: state.client,
      muxState: state.muxState,
      lastLatencyMs: state.phase == ConnectionPhase.error ? null : state.lastLatencyMs,
    );
  }

  /// Sends a lightweight probe to the active host (3s timeout), updates
  /// [FeatherConnectionState.lastLatencyMs], and returns the measured RTT in
  /// milliseconds (`null` when disconnected, unreachable, or superseded).
  /// Never throws.
  Future<int?> measureLatency() {
    if (!ref.mounted) return Future<int?>.value();
    final client = _client ?? state.client;
    if (client == null || !state.isConnected) return Future<int?>.value();
    final gen = _generation;
    final existing = _inFlightLatencyProbe;
    if (existing != null && _inFlightLatencyConnGen == gen) {
      return existing;
    }

    final probeGen = ++_latencyProbeGen;
    _inFlightLatencyConnGen = gen;
    final future = _runLatencyProbe(client, gen: gen, probeGen: probeGen);
    _inFlightLatencyProbe = future;
    return future.whenComplete(() {
      if (identical(_inFlightLatencyProbe, future)) {
        _inFlightLatencyProbe = null;
        _inFlightLatencyConnGen = null;
      }
    });
  }

  Future<int?> _runLatencyProbe(
    DshClient client, {
    required int gen,
    required int probeGen,
  }) async {
    final stopwatch = Stopwatch()..start();
    try {
      final bool ok;
      if (client.carrier is DshHttpCarrier) {
        final health = await client.connection
            .checkHealth(timeout: _latencyProbeTimeout)
            .timeout(_latencyProbeTimeout);
        ok = health == DshHealth.ok;
      } else {
        await client.listSessions().timeout(_latencyProbeTimeout);
        ok = true;
      }
      stopwatch.stop();
      if (!ok ||
          !ref.mounted ||
          gen != _generation ||
          probeGen != _latencyProbeGen ||
          !state.isConnected) {
        return null;
      }
      final rttMs = stopwatch.elapsedMilliseconds;
      state = FeatherConnectionState(
        phase: state.phase,
        host: state.host,
        client: state.client,
        errorMessage: state.errorMessage,
        muxState: state.muxState,
        lastLatencyMs: rttMs,
      );
      return rttMs;
    } on Object {
      stopwatch.stop();
      return null;
    }
  }

  /// Probes active tunnel/mux health when returning to foreground and
  /// immediately reconnects if the transport died while backgrounded.
  Future<void> onAppResumed() async {
    _isForeground = true;
    if (!ref.mounted || _manuallyDisconnected) return;
    if (state.phase != ConnectionPhase.connecting) {
      _resetReconnectBackoff();
    }
    await _recoverConnectionIfNeeded(forceProbe: true);
  }

  /// Pauses slow background SSH reconnect polling when the app moves to the
  /// background so battery is conserved until [onAppResumed] triggers recovery.
  void onAppPaused() {
    _isForeground = false;
    if (_inSlowReconnectMode) {
      _cancelReconnectTimer();
    }
  }

  void _onNetworkChanged(bool available) {
    if (!ref.mounted || !available || _manuallyDisconnected) return;
    final activeHost = ref.read(hostsProvider).activeHost;
    if (activeHost.isLocal) return;
    if (state.phase != ConnectionPhase.connecting) {
      _resetReconnectBackoff();
    }
    unawaited(_recoverConnectionIfNeeded(forceProbe: true));
  }

  Future<void> _recoverConnectionIfNeeded({required bool forceProbe}) async {
    if (!ref.mounted || _manuallyDisconnected) return;
    final hostsState = ref.read(hostsProvider);
    final host = hostsState.activeHost;
    if (!hostsState.secretsHydrated && host.hasEncryptedSecrets) return;

    if (host.isLocal && !ref.read(runtimeStatusProvider).isRunning) {
      return;
    }

    // If waiting in exponential backoff, reconnect right now instead of waiting,
    // without resetting backoff attempts while connecting.
    if (_reconnectTimer != null) {
      _cancelReconnectTimer();
      await _connectForHost(host, preserveBackoff: true);
      return;
    }

    if (state.phase == ConnectionPhase.connecting) {
      return;
    }

    if (state.phase == ConnectionPhase.error || state.phase == ConnectionPhase.disconnected || _client == null) {
      await _connectForHost(host);
      return;
    }

    final gen = _generation;
    final tunnel = _tunnel;
    final client = _client;

    if (tunnel != null && tunnel.isClosed) {
      await _connectForHost(host);
      return;
    }

    if (client == null) return;
    final muxState = client.mux.state;
    if (muxState == DshConnectionState.closed || muxState == DshConnectionState.unauthorized) {
      await _connectForHost(host);
      return;
    }
    if (muxState != DshConnectionState.connected) {
      if (tunnel != null) {
        final alive = await tunnel.probeAlive();
        if (!ref.mounted || gen != _generation) return;
        if (!alive) {
          await _connectForHost(host);
          return;
        }
      }
      client.mux.reconnect();
      return;
    }

    if (forceProbe && !host.isLocal && client.carrier is DshHttpCarrier) {
      if (tunnel != null) {
        // Run SSH keepalive probe & HTTP health check concurrently (1 RTT
        // instead of 2 serial RTTs) and fail fast if either detects a dead link.
        final probe = await _probeTunnelAndHealthConcurrently(tunnel, client);
        if (!ref.mounted || gen != _generation) return;
        if (!probe.alive ||
            probe.health == DshHealth.unauthorized ||
            probe.health == DshHealth.unreachable) {
          await _connectForHost(host);
        } else if (probe.health == null) {
          client.mux.reconnect();
        }
        return;
      }
      try {
        final health = await client.connection.checkHealth(timeout: const Duration(seconds: 3));
        if (!ref.mounted || gen != _generation) return;
        if (health == DshHealth.unauthorized) {
          await _connectForHost(host);
        } else if (health == DshHealth.unreachable) {
          client.mux.reconnect();
        }
      } on Object {
        if (!ref.mounted || gen != _generation) return;
        client.mux.reconnect();
      }
    } else if (tunnel != null) {
      final alive = await tunnel.probeAlive();
      if (!ref.mounted || gen != _generation) return;
      if (!alive) {
        await _connectForHost(host);
      }
    }
  }

  static Future<({bool alive, DshHealth? health})> _probeTunnelAndHealthConcurrently(
    FeatherSshTunnel tunnel,
    DshClient client,
  ) {
    final outcome = Completer<({bool alive, DshHealth? health})>();
    bool? aliveResult;
    DshHealth? healthResult;
    var healthDone = false;

    void tryComplete() {
      if (outcome.isCompleted) return;
      if (aliveResult == false ||
          (healthDone &&
              (healthResult == DshHealth.unreachable || healthResult == DshHealth.unauthorized))) {
        outcome.complete((alive: aliveResult ?? false, health: healthResult));
        return;
      }
      if (aliveResult != null && healthDone) {
        outcome.complete((alive: aliveResult!, health: healthResult));
      }
    }

    unawaited(
      tunnel.probeAlive(timeout: const Duration(seconds: 3)).then(
        (alive) {
          aliveResult = alive;
          tryComplete();
        },
        onError: (Object _) {
          aliveResult = false;
          tryComplete();
        },
      ),
    );
    unawaited(
      client.connection.checkHealth(timeout: const Duration(seconds: 3)).then(
        (health) {
          healthResult = health;
          healthDone = true;
          tryComplete();
        },
        onError: (Object _) {
          healthResult = null;
          healthDone = true;
          tryComplete();
        },
      ),
    );
    return outcome.future;
  }

  Future<void> _connectForHost(
    HostProfile host, {
    bool preserveBackoff = false,
  }) async {
    final gen = ++_generation;
    if (!preserveBackoff) {
      _resetReconnectBackoff();
    }
    // Detach local references synchronously and close old resources fire-and-forget
    // so a hung SSH socket never stalls the next connection attempt.
    _detachAndCloseActiveResources();
    if (!ref.mounted || gen != _generation) return;

    final hostsState = ref.read(hostsProvider);
    if (!hostsState.secretsHydrated && host.hasEncryptedSecrets) {
      state = FeatherConnectionState(phase: ConnectionPhase.connecting, host: host);
      return;
    }

    if (host.isLocal) {
      final runtime = ref.read(runtimeStatusProvider);
      if (!runtime.isRunning) {
        state = FeatherConnectionState(phase: ConnectionPhase.disconnected, host: host);
        return;
      }
    }

    state = FeatherConnectionState(phase: ConnectionPhase.connecting, host: host);

    FeatherSshTunnel? newTunnel;
    DshClient? newClient;

    try {
      switch (host.kind) {
        case HostKind.local:
          final runtime = ref.read(runtimeStatusProvider);
          final baseUrl = runtime.baseUrl;
          final token = runtime.token;
          if (!runtime.isRunning || baseUrl == null || token == null) {
            if (!ref.mounted || gen != _generation) return;
            state = FeatherConnectionState(phase: ConnectionPhase.disconnected, host: host);
            return;
          }
          newClient = await DshClient.connect(
            baseUri: Uri.parse(baseUrl),
            token: token,
            backgroundSessionLists: true,
            backgroundLists: false,
            muxOptions: _muxOptions,
            startMux: false,
          );

        case HostKind.directHttp:
          final resolved = _resolveDirectHttp(host);
          newClient = await DshClient.connect(
            baseUri: resolved.baseUri,
            token: resolved.token,
            backgroundSessionLists: true,
            backgroundLists: false,
            muxOptions: _muxOptions,
            startMux: false,
          );

        case HostKind.sshTunnel:
          final sshHost = host.sshHost?.trim() ?? '';
          final sshUsername = host.sshUsername?.trim() ?? '';
          final remoteToken = _extractToken(host.remoteToken);
          if (sshHost.isEmpty) {
            throw const FormatException('SSH host is required.');
          }
          if (sshUsername.isEmpty) {
            throw const FormatException('SSH username is required.');
          }
          if (host.sshPort < 1 || host.sshPort > 65535) {
            throw const FormatException('SSH port must be between 1 and 65535.');
          }
          if (host.remotePort < 1 || host.remotePort > 65535) {
            throw const FormatException('Remote DSH port must be between 1 and 65535.');
          }
          if (remoteToken == null || remoteToken.isEmpty) {
            throw const FormatException('Remote dsh web launch token is required.');
          }

          newTunnel = await FeatherSshTunnel.open(
            host: sshHost,
            port: host.sshPort,
            username: sshUsername,
            password: host.sshPassword,
            privateKeyPem: host.sshPrivateKey,
            remotePort: host.remotePort,
            prefs: _readSharedPrefsOrNull(),
            onCancelHook: (cancel) {
              if (!ref.mounted || gen != _generation) {
                cancel();
                return;
              }
              _cancelPendingTunnelOpen = cancel;
            },
          );
          if (gen == _generation) {
            _cancelPendingTunnelOpen = null;
          }
          if (!ref.mounted || gen != _generation) {
            unawaited(_safeCloseTunnel(newTunnel));
            return;
          }

          newClient = await DshClient.connect(
            baseUri: newTunnel.localBaseUri,
            token: remoteToken,
            hostHeader: '127.0.0.1:${host.remotePort}',
            backgroundSessionLists: true,
            backgroundLists: false,
            muxOptions: _muxOptions,
            startMux: false,
          );
      }

      if (!ref.mounted || gen != _generation) {
        unawaited(_safeCloseClient(newClient));
        unawaited(_safeCloseTunnel(newTunnel));
        return;
      }

      // Start mux explicitly and wait for the initial ready generation cleanly,
      // timing the handshake RTT without adding an extra round-trip request.
      final connectStopwatch = Stopwatch()..start();
      final startFuture = newClient.mux.start(timeout: _muxReadyTimeout);
      unawaited(startFuture.then((_) {}, onError: (Object _) {}));
      await newClient.mux.ready(timeout: _muxReadyTimeout);
      connectStopwatch.stop();
      final initialLatencyMs = connectStopwatch.elapsedMilliseconds;

      if (!ref.mounted || gen != _generation) {
        unawaited(_safeCloseClient(newClient));
        unawaited(_safeCloseTunnel(newTunnel));
        return;
      }

      final activeClient = newClient;
      final activeTunnel = newTunnel;
      _client = activeClient;
      _tunnel = activeTunnel;
      _resetReconnectBackoff();

      _muxStateSub = activeClient.mux.states.listen(
        (muxState) {
          if (!ref.mounted || gen != _generation) return;
          final currentHost = _latestHostMetadata(host);
          final nextPhase = switch (muxState) {
            DshConnectionState.connected => ConnectionPhase.connected,
            DshConnectionState.connecting || DshConnectionState.reconnecting => ConnectionPhase.connecting,
            DshConnectionState.unauthorized => ConnectionPhase.error,
            DshConnectionState.idle || DshConnectionState.closed => ConnectionPhase.disconnected,
          };
          final nextError = muxState == DshConnectionState.unauthorized
              ? _formatError(activeClient.mux.lastError ?? 'Session expired. Reconnect with a fresh token.')
              : (nextPhase == ConnectionPhase.connected ? null : state.errorMessage);
          state = FeatherConnectionState(
            phase: nextPhase,
            host: currentHost,
            client: activeClient,
            muxState: muxState,
            errorMessage: nextError,
            lastLatencyMs:
                nextPhase == ConnectionPhase.connected || nextPhase == ConnectionPhase.connecting
                ? state.lastLatencyMs
                : null,
          );
        },
        onError: (Object error, StackTrace _) {
          if (!ref.mounted || gen != _generation) return;
          state = FeatherConnectionState(
            phase: ConnectionPhase.error,
            host: _latestHostMetadata(host),
            client: activeClient,
            muxState: activeClient.mux.state,
            errorMessage: _formatError(error),
          );
        },
      );

      if (activeTunnel != null) {
        unawaited(
          activeTunnel.done.then(
            (_) => _onTunnelDroppedUnexpectedly(host, gen, null),
            onError: (Object error) => _onTunnelDroppedUnexpectedly(host, gen, error),
          ),
        );
      }

      state = FeatherConnectionState(
        phase: ConnectionPhase.connected,
        host: _latestHostMetadata(host),
        client: activeClient,
        muxState: activeClient.mux.state,
        lastLatencyMs: initialLatencyMs,
      );

      // Eagerly hydrate sessionsProvider so the drawer and live session events
      // are warm before the user ever opens the drawer.
      Future<void>.microtask(() {
        if (!ref.mounted || gen != _generation) return;
        try {
          ref.read(sessionsProvider);
        } on Object {
          // Ignore in isolated tests without sessionsProvider dependencies.
        }
      });
    } on Object catch (error) {
      if (gen == _generation) {
        _cancelPendingTunnelOpen = null;
      }
      unawaited(_safeCloseClient(newClient));
      unawaited(_safeCloseTunnel(newTunnel));
      if (!ref.mounted || gen != _generation) return;

      if (preserveBackoff &&
          host.kind == HostKind.sshTunnel &&
          !_isPermanentConnectionError(error) &&
          _scheduleTunnelReconnect(host, error)) {
        return;
      }

      state = FeatherConnectionState(
        phase: ConnectionPhase.error,
        host: _latestHostMetadata(host),
        errorMessage: _formatError(error),
      );
    }
  }

  void _onTunnelDroppedUnexpectedly(HostProfile host, int gen, Object? error) {
    if (!ref.mounted || gen != _generation) return;
    _generation++;
    _detachAndCloseActiveResources();

    if (_scheduleTunnelReconnect(host, error)) {
      return;
    }

    state = FeatherConnectionState(
      phase: ConnectionPhase.error,
      host: _latestHostMetadata(host),
      errorMessage: error != null ? _formatError(error) : 'SSH tunnel closed unexpectedly.',
      muxState: DshConnectionState.closed,
    );
  }

  void _resetReconnectBackoff() {
    _tunnelReconnectAttempt = 0;
    _slowReconnectAttempt = 0;
    _inSlowReconnectMode = false;
  }

  /// Schedules the next exponential-backoff SSH tunnel reconnect attempt
  /// (`1s -> 2s -> 4s -> 8s -> 15s`), then transitions to a capped slow-retry
  /// interval (every 15s while foregrounded and not manually disconnected) so
  /// long server restarts recover automatically without permanently stranding
  /// the user in [ConnectionPhase.error].
  bool _scheduleTunnelReconnect(HostProfile host, Object? error) {
    if (_manuallyDisconnected) return false;
    final currentHost = _latestHostMetadata(host);

    if (_tunnelReconnectAttempt < _tunnelReconnectDelays.length) {
      final attemptIndex = _tunnelReconnectAttempt++;
      final delay = _tunnelReconnectDelays[attemptIndex];
      _inSlowReconnectMode = false;

      state = FeatherConnectionState(
        phase: ConnectionPhase.connecting,
        host: currentHost,
        errorMessage:
            'SSH tunnel dropped — reconnecting (${attemptIndex + 1}/${_tunnelReconnectDelays.length})...',
        muxState: DshConnectionState.reconnecting,
      );

      _armReconnectTimer(host, delay);
      return true;
    }

    if (_slowReconnectAttempt >= _maxSlowReconnectAttempts) {
      _inSlowReconnectMode = false;
      return false;
    }

    _slowReconnectAttempt++;
    _inSlowReconnectMode = true;
    final baseReason = error != null ? _formatError(error) : 'SSH tunnel closed unexpectedly.';
    state = FeatherConnectionState(
      phase: ConnectionPhase.error,
      host: currentHost,
      errorMessage: _isForeground
          ? '$baseReason Retrying in ${_slowReconnectInterval.inSeconds}s...'
          : baseReason,
      muxState: DshConnectionState.reconnecting,
    );

    if (_isForeground) {
      _armReconnectTimer(host, _slowReconnectInterval);
    }
    return true;
  }

  void _armReconnectTimer(HostProfile host, Duration delay) {
    _cancelReconnectTimer();
    _reconnectTimer = Timer(delay, () {
      _reconnectTimer = null;
      if (!ref.mounted || _manuallyDisconnected) return;
      final activeHost = ref.read(hostsProvider).activeHost;
      if (!activeHost.sameTransportAs(host)) return;
      unawaited(_connectForHost(activeHost, preserveBackoff: true));
    });
  }

  void _cancelReconnectTimer() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
  }

  void _detachAndCloseActiveResources() {
    _cancelReconnectTimer();
    _inFlightLatencyProbe = null;
    _inFlightLatencyConnGen = null;
    _latencyProbeGen++;
    final cancelOpen = _cancelPendingTunnelOpen;
    final sub = _muxStateSub;
    final client = _client;
    final tunnel = _tunnel;
    _cancelPendingTunnelOpen = null;
    _muxStateSub = null;
    _client = null;
    _tunnel = null;

    if (cancelOpen != null) {
      try {
        cancelOpen();
      } on Object {
        // Ignore cancel hook errors during teardown.
      }
    }
    if (sub != null) {
      unawaited(sub.cancel().catchError((Object _) {}));
    }
    if (client != null) {
      unawaited(_safeCloseClient(client));
    }
    if (tunnel != null) {
      unawaited(_safeCloseTunnel(tunnel));
    }
  }

  HostProfile _latestHostMetadata(HostProfile fallback) {
    try {
      final active = ref.read(hostsProvider).activeHost;
      return active.id == fallback.id ? active : fallback;
    } on Object {
      return fallback;
    }
  }

  SharedPreferences? _readSharedPrefsOrNull() {
    try {
      return ref.read(sharedPreferencesProvider);
    } on Object {
      return null;
    }
  }

  static bool _isPermanentConnectionError(Object error) {
    if (error is FormatException || error is ArgumentError || error is StateError) {
      return true;
    }
    if (error is SSHAuthError ||
        error is SSHKeyDecryptError ||
        error is SSHKeyDecodeError ||
        error is SSHHostkeyError) {
      return true;
    }
    if (error is DshHttpException && (error.isUnauthorized || error.isForbidden)) {
      return true;
    }
    return false;
  }

  static Future<void> _safeCloseClient(DshClient? client) async {
    if (client == null) return;
    try {
      await client.close();
    } on Object {
      // Ignore close failure during teardown.
    }
  }

  static Future<void> _safeCloseTunnel(FeatherSshTunnel? tunnel) async {
    if (tunnel == null) return;
    try {
      await tunnel.close();
    } on Object {
      // Ignore close failure during teardown.
    }
  }

  static ({Uri baseUri, String token}) _resolveDirectHttp(HostProfile host) {
    final rawUrl = host.url?.trim() ?? '';
    if (rawUrl.isEmpty) {
      throw const FormatException('Server URL is required.');
    }

    final parsedLaunch = DshLaunchUrl.tryParse(rawUrl);
    if (parsedLaunch != null) {
      final explicitToken = _extractToken(host.token);
      return (
        baseUri: parsedLaunch.baseUri,
        token: explicitToken != null && explicitToken.isNotEmpty ? explicitToken : parsedLaunch.token,
      );
    }

    final candidate = rawUrl.contains('://') ? rawUrl : 'http://$rawUrl';
    final uri = Uri.tryParse(candidate);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https') || uri.host.isEmpty) {
      throw const FormatException('Enter a valid http:// or https:// URL.');
    }

    final token = _extractToken(host.token) ?? uri.queryParameters['token'];
    if (token == null || token.isEmpty) {
      throw const FormatException('Launch token is required (copy the full dsh web URL or token).');
    }

    final cleanUri = Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80),
      path: uri.path == '/' ? '' : uri.path,
    );
    return (baseUri: cleanUri, token: token);
  }

  static String? _extractToken(String? raw) {
    final trimmed = raw?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    final launch = DshLaunchUrl.tryParse(trimmed);
    return launch != null ? launch.token : trimmed;
  }

  static String _formatError(Object error) {
    if (error is DshException) return error.message;
    if (error is FormatException) return error.message;
    if (error is StateError) return error.message;
    return error.toString();
  }
}

final connectionProvider = NotifierProvider<ConnectionController, FeatherConnectionState>(ConnectionController.new);
