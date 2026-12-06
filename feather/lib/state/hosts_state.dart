import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'shared_prefs_provider.dart';

/// Transport mode used to reach a DSH Host.
enum HostKind {
  local,
  directHttp,
  sshTunnel;

  static HostKind parse(Object? raw) {
    final name = raw is String ? raw : '';
    for (final value in values) {
      if (value.name == name) return value;
    }
    return HostKind.directHttp;
  }
}

/// Saved connection profile for either the on-device runtime or a remote host.
class HostProfile {
  const HostProfile({
    required this.id,
    required this.name,
    required this.kind,
    this.url,
    this.token,
    this.sshHost,
    this.sshPort = 22,
    this.sshUsername,
    this.sshPassword,
    this.sshPrivateKey,
    this.remotePort = 3080,
    this.remoteToken,
  });

  static const String localId = 'local';

  static const HostProfile local = HostProfile(
    id: localId,
    name: 'This Phone',
    kind: HostKind.local,
  );

  final String id;
  final String name;
  final HostKind kind;
  final String? url;
  final String? token;
  final String? sshHost;
  final int sshPort;
  final String? sshUsername;
  final String? sshPassword;
  final String? sshPrivateKey;
  final int remotePort;
  final String? remoteToken;

  bool get isLocal => kind == HostKind.local;

  /// Concise, credential-free human-readable address for UI lists and headers.
  String get subtitle {
    switch (kind) {
      case HostKind.local:
        return 'On-device runtime';
      case HostKind.directHttp:
        final raw = url?.trim() ?? '';
        if (raw.isEmpty) return 'Direct HTTP';
        final parsed = Uri.tryParse(raw.contains('://') ? raw : 'http://$raw');
        if (parsed != null && parsed.host.isNotEmpty) {
          final defaultPort = parsed.scheme == 'https' ? 443 : 80;
          final portPart = parsed.hasPort && parsed.port != defaultPort ? ':${parsed.port}' : '';
          final pathPart = parsed.path.isNotEmpty && parsed.path != '/' ? parsed.path : '';
          return '${parsed.host}$portPart$pathPart';
        }
        final qIndex = raw.indexOf('?');
        return qIndex >= 0 ? raw.substring(0, qIndex) : raw;
      case HostKind.sshTunnel:
        final host = sshHost?.trim() ?? '';
        if (host.isEmpty) return 'SSH tunnel';
        final user = sshUsername?.trim() ?? '';
        final userPrefix = user.isNotEmpty ? '$user@' : '';
        final portSuffix = sshPort != 22 ? ':$sshPort' : '';
        return '$userPrefix$host$portSuffix → :$remotePort';
    }
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'kind': kind.name,
    if (url != null) 'url': url,
    if (token != null) 'token': token,
    if (sshHost != null) 'sshHost': sshHost,
    'sshPort': sshPort,
    if (sshUsername != null) 'sshUsername': sshUsername,
    if (sshPassword != null) 'sshPassword': sshPassword,
    if (sshPrivateKey != null) 'sshPrivateKey': sshPrivateKey,
    'remotePort': remotePort,
    if (remoteToken != null) 'remoteToken': remoteToken,
  };

  factory HostProfile.fromJson(Map<String, Object?> json) {
    String? str(String key) {
      final value = json[key];
      return value is String ? value : null;
    }

    int integer(String key, int fallback) {
      final value = json[key];
      return value is num ? value.toInt() : fallback;
    }

    return HostProfile(
      id: str('id') ?? '',
      name: str('name') ?? 'Remote Host',
      kind: HostKind.parse(json['kind']),
      url: str('url'),
      token: str('token'),
      sshHost: str('sshHost'),
      sshPort: integer('sshPort', 22),
      sshUsername: str('sshUsername'),
      sshPassword: str('sshPassword'),
      sshPrivateKey: str('sshPrivateKey'),
      remotePort: integer('remotePort', 3080),
      remoteToken: str('remoteToken'),
    );
  }

  HostProfile copyWith({
    String? id,
    String? name,
    HostKind? kind,
    String? url,
    String? token,
    String? sshHost,
    int? sshPort,
    String? sshUsername,
    String? sshPassword,
    String? sshPrivateKey,
    int? remotePort,
    String? remoteToken,
  }) {
    return HostProfile(
      id: id ?? this.id,
      name: name ?? this.name,
      kind: kind ?? this.kind,
      url: url ?? this.url,
      token: token ?? this.token,
      sshHost: sshHost ?? this.sshHost,
      sshPort: sshPort ?? this.sshPort,
      sshUsername: sshUsername ?? this.sshUsername,
      sshPassword: sshPassword ?? this.sshPassword,
      sshPrivateKey: sshPrivateKey ?? this.sshPrivateKey,
      remotePort: remotePort ?? this.remotePort,
      remoteToken: remoteToken ?? this.remoteToken,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HostProfile &&
          other.id == id &&
          other.name == name &&
          other.kind == kind &&
          other.url == url &&
          other.token == token &&
          other.sshHost == sshHost &&
          other.sshPort == sshPort &&
          other.sshUsername == sshUsername &&
          other.sshPassword == sshPassword &&
          other.sshPrivateKey == sshPrivateKey &&
          other.remotePort == remotePort &&
          other.remoteToken == remoteToken;

  @override
  int get hashCode => Object.hash(
    id,
    name,
    kind,
    url,
    token,
    sshHost,
    sshPort,
    sshUsername,
    sshPassword,
    sshPrivateKey,
    remotePort,
    remoteToken,
  );
}

/// Immutable list of configured hosts and the currently selected host id.
class HostsState {
  const HostsState({
    required this.hosts,
    required this.activeHostId,
  });

  final List<HostProfile> hosts;
  final String activeHostId;

  HostProfile get activeHost => hosts.firstWhere(
    (host) => host.id == activeHostId,
    orElse: () => HostProfile.local,
  );
}

/// Persists saved remote hosts and active host selection via [SharedPreferences].
class HostsController extends Notifier<HostsState> {
  static const _hostsPrefsKey = 'feather.hosts.v1';
  static const _activeHostPrefsKey = 'feather.active_host_id.v1';

  @override
  HostsState build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    final remotes = _decodeHosts(prefs.getString(_hostsPrefsKey));
    final hosts = List<HostProfile>.unmodifiable([HostProfile.local, ...remotes]);
    final savedActiveId = prefs.getString(_activeHostPrefsKey) ?? HostProfile.localId;
    final activeId = hosts.any((h) => h.id == savedActiveId) ? savedActiveId : HostProfile.localId;
    return HostsState(hosts: hosts, activeHostId: activeId);
  }

  Future<void> selectHost(String id) async {
    final targetId = state.hosts.any((h) => h.id == id) ? id : HostProfile.localId;
    if (state.activeHostId == targetId) return;
    state = HostsState(hosts: state.hosts, activeHostId: targetId);
    await ref.read(sharedPreferencesProvider).setString(_activeHostPrefsKey, targetId);
  }

  Future<void> saveHost(HostProfile profile) async {
    if (profile.isLocal || profile.id == HostProfile.localId || profile.id.trim().isEmpty) {
      return;
    }
    final remotes = [
      for (final existing in state.hosts)
        if (!existing.isLocal && existing.id != HostProfile.localId) existing,
    ];
    final index = remotes.indexWhere((h) => h.id == profile.id);
    if (index >= 0) {
      remotes[index] = profile;
    } else {
      remotes.add(profile);
    }
    state = HostsState(
      hosts: List<HostProfile>.unmodifiable([HostProfile.local, ...remotes]),
      activeHostId: state.activeHostId,
    );
    await _persistRemotes(remotes);
  }

  Future<void> removeHost(String id) async {
    if (id == HostProfile.localId) return;
    final remotes = [
      for (final existing in state.hosts)
        if (!existing.isLocal && existing.id != HostProfile.localId && existing.id != id) existing,
    ];
    final previousActive = state.activeHostId;
    final nextActive = previousActive == id ? HostProfile.localId : previousActive;
    state = HostsState(
      hosts: List<HostProfile>.unmodifiable([HostProfile.local, ...remotes]),
      activeHostId: nextActive,
    );
    final prefs = ref.read(sharedPreferencesProvider);
    await _persistRemotes(remotes);
    if (previousActive == id) {
      await prefs.setString(_activeHostPrefsKey, nextActive);
    }
  }

  Future<void> _persistRemotes(List<HostProfile> remotes) async {
    final encoded = jsonEncode([for (final host in remotes) host.toJson()]);
    await ref.read(sharedPreferencesProvider).setString(_hostsPrefsKey, encoded);
  }

  static List<HostProfile> _decodeHosts(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final seen = <String>{HostProfile.localId};
      final result = <HostProfile>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        final map = <String, Object?>{
          for (final entry in item.entries)
            if (entry.key is String) entry.key as String: entry.value,
        };
        final profile = HostProfile.fromJson(map);
        if (profile.isLocal || profile.id.isEmpty || !seen.add(profile.id)) continue;
        result.add(profile);
      }
      return result;
    } on Object {
      return const [];
    }
  }
}

final hostsProvider = NotifierProvider<HostsController, HostsState>(HostsController.new);
