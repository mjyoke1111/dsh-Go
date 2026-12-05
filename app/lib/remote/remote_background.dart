import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../state/android_features.dart';
import '../state/connection_state.dart';
import '../state/hosts_state.dart';

const _channel = MethodChannel('io.github.ccch1mneyyy.dsh_app/remote_background');

typedef RemoteBackgroundOptions = ({bool audio, bool location});

final remoteBackgroundOptionsProvider = AsyncNotifierProvider<RemoteBackgroundPreferences, RemoteBackgroundOptions>(
  RemoteBackgroundPreferences.new,
);

class RemoteBackgroundPreferences extends AsyncNotifier<RemoteBackgroundOptions> {
  static const _audioKey = 'remote_background_audio';
  static const _locationKey = 'remote_background_location';

  static RemoteBackgroundOptions _read(SharedPreferences prefs) =>
      (audio: prefs.getBool(_audioKey) ?? false, location: prefs.getBool(_locationKey) ?? false);

  @override
  Future<RemoteBackgroundOptions> build() async => _read(await SharedPreferences.getInstance());

  Future<void> setAudio(bool enabled) => _set(_audioKey, enabled);
  Future<void> setLocation(bool enabled) => _set(_locationKey, enabled);

  Future<void> _set(String key, bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setBool(key, enabled)) throw StateError('remote_background_preference_write_failed');
    if (ref.mounted) state = AsyncData(_read(prefs));
  }
}

Future<bool> requestRemoteBackgroundLocation() async =>
    await _channel.invokeMethod<bool>('requestRemoteLocation') ?? false;

final _remotePhaseProvider = Provider.autoDispose((ref) {
  final host = ref.watch(activeHostProvider);
  final phase = host.isLocal
      ? null
      : ref.watch(hostLinkStatusProvider(host).select((s) => s.isLoading || s.hasError ? null : s.value?.phase));
  return (host, phase);
});

/// Reports the active link independently of the UI route and the local engine.
final remoteBackgroundProvider = Provider.autoDispose<void>((ref) {
  final os = ref.watch(operatingSystemProvider);
  if (os != 'android' && os != 'ohos') return;

  Future<void> report(String method, bool enabled) async {
    try {
      await _channel.invokeMethod<void>(method, enabled);
    } on MissingPluginException {
      // An older native host without this method.
    } on PlatformException catch (error) {
      debugPrint('Remote background protection: ${error.code}');
    }
  }

  ref.listen(remoteBackgroundOptionsProvider.select((s) => s.value?.audio ?? false), (previous, enabled) {
    if (previous != null || enabled) unawaited(report('setRemoteAudio', enabled));
  }, fireImmediately: true);
  if (os == 'android') {
    ref.listen(remoteBackgroundOptionsProvider.select((s) => s.value?.location ?? false), (previous, enabled) {
      if (previous != null || enabled) unawaited(report('setRemoteLocation', enabled));
    }, fireImmediately: true);
  }

  var reportedTurn = false;
  void publishTurn(bool next) {
    if (reportedTurn == next) return;
    reportedTurn = next;
    unawaited(report('setRemoteTurnRunning', next));
  }

  HostRef? turnHost;
  ProviderSubscription<DshClient?>? clientSubscription;
  DshClient? trackedClient;
  MuxGeneration? generation;
  final running = <String>{};
  Set<String>? touched;
  StreamSubscription<DshConnectionState>? muxStates;
  StreamSubscription<MuxEventReceipt>? muxEvents;

  void detachClient() {
    trackedClient = null;
    generation = null;
    running.clear();
    touched = null;
    final states = muxStates;
    muxStates = null;
    if (states != null) unawaited(states.cancel());
    final events = muxEvents;
    muxEvents = null;
    if (events != null) unawaited(events.cancel());
    publishTurn(false);
  }

  void attachClient(DshClient? client) {
    if (identical(client, trackedClient)) return;
    detachClient();
    if (client == null) return;
    trackedClient = client;
    final mux = client.mux;

    void publish() => publishTurn(running.isNotEmpty);

    Future<void> snapshot(MuxGeneration expected, Set<String> changes) async {
      try {
        final sessions = await client.listSessions();
        if (!ref.mounted || !identical(trackedClient, client) || !identical(mux.generation, expected)) return;
        running.addAll(sessions.where((s) => s.running && !changes.contains(s.sessionId)).map((s) => s.sessionId));
        publish();
      } on Exception {
        // Keep only live edges if the initial snapshot could not be read.
      } finally {
        if (identical(touched, changes)) touched = null;
      }
    }

    void syncGeneration() {
      if (!identical(trackedClient, client)) return;
      final current = mux.generation;
      if (identical(current, generation)) return;
      generation = current;
      running.clear();
      touched = null;
      publish();
      if (current != null) {
        final changes = <String>{};
        touched = changes;
        unawaited(snapshot(current, changes));
      }
    }

    muxStates = mux.states.listen((_) => syncGeneration());
    muxEvents = mux.hostEventReceipts.listen((receipt) {
      if (!receipt.provenance.current) return;
      syncGeneration();
      final (id, isRunning) = switch (receipt.event) {
        SessionStatusEvent(:final sessionId, :final running) => (sessionId, running),
        SessionRemovedEvent(:final sessionId) => (sessionId, false),
        _ => (null, false),
      };
      if (id == null) return;
      touched?.add(id);
      if (isRunning) {
        running.add(id);
      } else {
        running.remove(id);
      }
      publish();
    });
    syncGeneration();
  }

  void syncTurnHost(HostRef? host) {
    if (os != 'android') return;
    if (turnHost == host) return;
    turnHost = host;
    clientSubscription?.close();
    clientSubscription = null;
    detachClient();
    if (host == null || host.isLocal) return;
    clientSubscription = ref.listen(
      remoteConnectionProvider(host).select((s) => s.isLoading || s.hasError ? null : s.value?.client),
      (_, client) => attachClient(client),
      fireImmediately: true,
    );
  }

  var active = false;
  ref.listen(_remotePhaseProvider, (previous, next) {
    final (host, phase) = next;
    // Keep protection through recovery on the same host, not through an initial dial.
    final armed =
        phase == HostLinkPhase.connected || phase == HostLinkPhase.reconnecting && active && previous?.$1 == host;
    if (active != armed) {
      active = armed;
      unawaited(report('setRemoteActive', active));
    }
    syncTurnHost(active ? host : null);
  }, fireImmediately: true);
  ref.onDispose(() {
    clientSubscription?.close();
    clientSubscription = null;
    detachClient();
    if (active) unawaited(report('setRemoteActive', false));
  });
});
