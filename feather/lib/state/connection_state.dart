import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/runtime_contract.dart';
import '../runtime/runtime_controller.dart';
import 'hosts_state.dart';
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
  });

  final ConnectionPhase phase;
  final HostProfile host;
  final DshClient? client;
  final String? errorMessage;
  final DshConnectionState? muxState;

  bool get isConnected => phase == ConnectionPhase.connected && client != null;
}

/// Coordinates [DshClient] and optional [FeatherSshTunnel] lifecycles across
/// host switches and local runtime startup/shutdown events.
class ConnectionController extends Notifier<FeatherConnectionState> {
  int _generation = 0;
  DshClient? _client;
  FeatherSshTunnel? _tunnel;
  StreamSubscription<DshConnectionState>? _muxStateSub;

  @override
  FeatherConnectionState build() {
    final initialHost = ref.read(hostsProvider).activeHost;
    final initialRuntime = ref.read(runtimeStatusProvider);

    ref.listen<HostsState>(hostsProvider, (previous, next) {
      if (previous?.activeHost == next.activeHost) return;
      unawaited(_connectForHost(next.activeHost));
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
        unawaited(_connectForHost(activeHost));
      } else if (previous?.isRunning ?? false) {
        unawaited(disconnect());
      }
    });

    ref.onDispose(() {
      _generation++;
      unawaited(_closeActiveResources());
    });

    final shouldAutoConnect = !initialHost.isLocal || initialRuntime.isRunning;
    if (shouldAutoConnect) {
      Future<void>.microtask(() {
        if (!ref.mounted) return;
        unawaited(_connectForHost(ref.read(hostsProvider).activeHost));
      });
      return FeatherConnectionState(phase: ConnectionPhase.connecting, host: initialHost);
    }

    return FeatherConnectionState(phase: ConnectionPhase.disconnected, host: initialHost);
  }

  Future<void> reconnect() {
    final host = ref.read(hostsProvider).activeHost;
    return _connectForHost(host);
  }

  Future<void> disconnect() async {
    _generation++;
    await _closeActiveResources();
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
    );
  }

  Future<void> _connectForHost(HostProfile host) async {
    final gen = ++_generation;
    await _closeActiveResources();
    if (!ref.mounted || gen != _generation) return;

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
            backgroundLists: true,
          );

        case HostKind.directHttp:
          final resolved = _resolveDirectHttp(host);
          newClient = await DshClient.connect(
            baseUri: resolved.baseUri,
            token: resolved.token,
            backgroundSessionLists: true,
            backgroundLists: true,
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
          );
          if (!ref.mounted || gen != _generation) {
            await _safeCloseTunnel(newTunnel);
            return;
          }

          newClient = await DshClient.connect(
            baseUri: newTunnel.localBaseUri,
            token: remoteToken,
            hostHeader: '127.0.0.1:${host.remotePort}',
            backgroundSessionLists: true,
            backgroundLists: true,
          );
      }

      if (!ref.mounted || gen != _generation) {
        await _safeCloseClient(newClient);
        await _safeCloseTunnel(newTunnel);
        return;
      }

      final activeClient = newClient;
      final activeTunnel = newTunnel;
      _client = activeClient;
      _tunnel = activeTunnel;

      _muxStateSub = activeClient.mux.states.listen((muxState) {
        if (!ref.mounted || gen != _generation) return;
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
          host: host,
          client: activeClient,
          muxState: muxState,
          errorMessage: nextError,
        );
      });

      if (activeTunnel != null) {
        unawaited(
          activeTunnel.done.then(
            (_) {
              if (!ref.mounted || gen != _generation) return;
              _generation++;
              unawaited(_closeActiveResources());
              state = FeatherConnectionState(
                phase: ConnectionPhase.error,
                host: host,
                errorMessage: 'SSH tunnel closed unexpectedly.',
                muxState: DshConnectionState.closed,
              );
            },
            onError: (Object error) {
              if (!ref.mounted || gen != _generation) return;
              _generation++;
              unawaited(_closeActiveResources());
              state = FeatherConnectionState(
                phase: ConnectionPhase.error,
                host: host,
                errorMessage: _formatError(error),
                muxState: DshConnectionState.closed,
              );
            },
          ),
        );
      }

      state = FeatherConnectionState(
        phase: ConnectionPhase.connected,
        host: host,
        client: activeClient,
        muxState: activeClient.mux.state,
      );
    } on Object catch (error) {
      await _safeCloseClient(newClient);
      await _safeCloseTunnel(newTunnel);
      if (!ref.mounted || gen != _generation) return;
      state = FeatherConnectionState(
        phase: ConnectionPhase.error,
        host: host,
        errorMessage: _formatError(error),
      );
    }
  }

  Future<void> _closeActiveResources() async {
    final sub = _muxStateSub;
    final client = _client;
    final tunnel = _tunnel;
    _muxStateSub = null;
    _client = null;
    _tunnel = null;

    if (sub != null) {
      try {
        await sub.cancel();
      } on Object {
        // Ignore cancel failure during teardown.
      }
    }
    await _safeCloseClient(client);
    await _safeCloseTunnel(tunnel);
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
    return error.toString();
  }
}

final connectionProvider = NotifierProvider<ConnectionController, FeatherConnectionState>(ConnectionController.new);
