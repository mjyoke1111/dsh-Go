import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../runtime/runtime_bridge.dart';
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

  /// Whether any secret credential field still holds an encrypted keystore blob.
  bool get hasEncryptedSecrets =>
      FeatherSecureStorage.isEncrypted(token) ||
      FeatherSecureStorage.isEncrypted(remoteToken) ||
      FeatherSecureStorage.isEncrypted(sshPassword) ||
      FeatherSecureStorage.isEncrypted(sshPrivateKey);

  /// Whether any secret credential field holds non-empty plaintext.
  bool get hasPlaintextSecrets {
    bool isPlaintext(String? value) =>
        value != null && value.isNotEmpty && !FeatherSecureStorage.isEncrypted(value);
    return isPlaintext(token) ||
        isPlaintext(remoteToken) ||
        isPlaintext(sshPassword) ||
        isPlaintext(sshPrivateKey);
  }

  /// Compares ONLY transport/connection fields so display-only edits such as
  /// renaming a host never trigger a disconnect/reconnect cycle.
  bool sameTransportAs(HostProfile other) =>
      identical(this, other) ||
      (other.id == id &&
          other.kind == kind &&
          other.url == url &&
          other.token == token &&
          other.sshHost == sshHost &&
          other.sshPort == sshPort &&
          other.sshUsername == sshUsername &&
          other.sshPassword == sshPassword &&
          other.sshPrivateKey == sshPrivateKey &&
          other.remotePort == remotePort &&
          other.remoteToken == remoteToken);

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
    this.secretsHydrated = true,
    this.failedDecryptHostIds = const <String>{},
  });

  final List<HostProfile> hosts;
  final String activeHostId;

  /// `false` briefly on cold start only while Keystore-encrypted host secrets
  /// are being decrypted asynchronously.
  final bool secretsHydrated;

  /// Host IDs whose persisted Keystore-encrypted secrets could not be decrypted
  /// during hydration. Their ciphertexts remain preserved on disk untouched.
  final Set<String> failedDecryptHostIds;

  bool get hasDecryptFailures => failedDecryptHostIds.isNotEmpty;

  bool hasDecryptFailure(String hostId) => failedDecryptHostIds.contains(hostId);

  HostProfile get activeHost => hosts.firstWhere(
    (host) => host.id == activeHostId,
    orElse: () => HostProfile.local,
  );
}

class _PreservedEncryptedSecrets {
  const _PreservedEncryptedSecrets({
    this.token,
    this.remoteToken,
    this.sshPassword,
    this.sshPrivateKey,
  });

  final String? token;
  final String? remoteToken;
  final String? sshPassword;
  final String? sshPrivateKey;

  bool get isEmpty =>
      token == null && remoteToken == null && sshPassword == null && sshPrivateKey == null;
}

/// Persists saved remote hosts and active host selection via [SharedPreferences],
/// encrypting secret credential fields transparently via [FeatherSecureStorage].
class HostsController extends Notifier<HostsState> {
  static const _hostsPrefsKey = 'feather.hosts.v1';
  static const _activeHostPrefsKey = 'feather.active_host_id.v1';

  int _generation = 0;
  int _persistGen = 0;

  /// Raw `enc:v1:...` ciphertexts retained on disk for hosts whose Keystore
  /// decryption failed, so saving unrelated hosts or migrating plaintext never
  /// clobbers or wipes their persisted encrypted credentials.
  final Map<String, _PreservedEncryptedSecrets> _preservedEncryptedSecrets = {};

  @override
  HostsState build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    final gen = ++_generation;
    _preservedEncryptedSecrets.clear();
    final remotes = _decodeHosts(prefs.getString(_hostsPrefsKey));
    final hosts = List<HostProfile>.unmodifiable([HostProfile.local, ...remotes]);
    final savedActiveId = prefs.getString(_activeHostPrefsKey) ?? HostProfile.localId;
    final activeId = hosts.any((h) => h.id == savedActiveId) ? savedActiveId : HostProfile.localId;

    final hasEncrypted = remotes.any((h) => h.hasEncryptedSecrets);
    final hasPlaintext = remotes.any((h) => h.hasPlaintextSecrets);

    ref.onDispose(() {
      _generation++;
      _persistGen++;
    });

    if (hasEncrypted) {
      unawaited(_hydrateAndMigrateSecrets(remotes, gen));
      return HostsState(hosts: hosts, activeHostId: activeId, secretsHydrated: false);
    }

    if (hasPlaintext) {
      unawaited(_migratePlaintextSecretsIfSupported(remotes, gen));
    }

    return HostsState(hosts: hosts, activeHostId: activeId, secretsHydrated: true);
  }

  Future<void> selectHost(String id) async {
    final targetId = state.hosts.any((h) => h.id == id) ? id : HostProfile.localId;
    if (state.activeHostId == targetId) return;
    state = HostsState(
      hosts: state.hosts,
      activeHostId: targetId,
      secretsHydrated: state.secretsHydrated,
      failedDecryptHostIds: state.failedDecryptHostIds,
    );
    await ref.read(sharedPreferencesProvider).setString(_activeHostPrefsKey, targetId);
  }

  Future<void> saveHost(HostProfile profile) async {
    if (profile.isLocal || profile.id == HostProfile.localId || profile.id.trim().isEmpty) {
      return;
    }
    _generation++;
    final existingPreserved = _preservedEncryptedSecrets[profile.id];
    if (existingPreserved != null) {
      final reconciled = _reconcilePreservedOnSave(profile, existingPreserved);
      if (reconciled.isEmpty) {
        _preservedEncryptedSecrets.remove(profile.id);
      } else {
        _preservedEncryptedSecrets[profile.id] = reconciled;
      }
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
      secretsHydrated: true,
      failedDecryptHostIds: Set<String>.unmodifiable(_preservedEncryptedSecrets.keys),
    );
    await _persistRemotes(remotes, ++_persistGen);
  }

  Future<void> removeHost(String id) async {
    if (id == HostProfile.localId) return;
    _generation++;
    _preservedEncryptedSecrets.remove(id);
    final remotes = [
      for (final existing in state.hosts)
        if (!existing.isLocal && existing.id != HostProfile.localId && existing.id != id) existing,
    ];
    final previousActive = state.activeHostId;
    final nextActive = previousActive == id ? HostProfile.localId : previousActive;
    state = HostsState(
      hosts: List<HostProfile>.unmodifiable([HostProfile.local, ...remotes]),
      activeHostId: nextActive,
      secretsHydrated: true,
      failedDecryptHostIds: Set<String>.unmodifiable(_preservedEncryptedSecrets.keys),
    );
    final prefs = ref.read(sharedPreferencesProvider);
    await _persistRemotes(remotes, ++_persistGen);
    if (previousActive == id) {
      await prefs.setString(_activeHostPrefsKey, nextActive);
    }
  }

  Future<void> _hydrateAndMigrateSecrets(List<HostProfile> storedRemotes, int gen) async {
    final storage = ref.read(secureStorageProvider);
    var needsMigration = false;
    final decryptedRemotes = <HostProfile>[];
    final preservedByHost = <String, _PreservedEncryptedSecrets>{};

    try {
      for (final host in storedRemotes) {
        if (host.hasPlaintextSecrets) {
          needsMigration = true;
        }
        if (!host.hasEncryptedSecrets) {
          decryptedRemotes.add(host);
          continue;
        }
        final storedToken = host.token;
        final storedRemoteToken = host.remoteToken;
        final storedSshPassword = host.sshPassword;
        final storedSshPrivateKey = host.sshPrivateKey;

        final (decToken, decRemoteToken, decSshPassword, decSshPrivateKey) = await (
          storage.decryptNullable(storedToken),
          storage.decryptNullable(storedRemoteToken),
          storage.decryptNullable(storedSshPassword),
          storage.decryptNullable(storedSshPrivateKey),
        ).wait;
        if (!ref.mounted || gen != _generation) return;

        final failedToken = FeatherSecureStorage.isEncrypted(storedToken) && decToken == null;
        final failedRemoteToken =
            FeatherSecureStorage.isEncrypted(storedRemoteToken) && decRemoteToken == null;
        final failedSshPassword =
            FeatherSecureStorage.isEncrypted(storedSshPassword) && decSshPassword == null;
        final failedSshPrivateKey =
            FeatherSecureStorage.isEncrypted(storedSshPrivateKey) && decSshPrivateKey == null;

        final preserved = _PreservedEncryptedSecrets(
          token: failedToken ? storedToken : null,
          remoteToken: failedRemoteToken ? storedRemoteToken : null,
          sshPassword: failedSshPassword ? storedSshPassword : null,
          sshPrivateKey: failedSshPrivateKey ? storedSshPrivateKey : null,
        );
        if (!preserved.isEmpty) {
          preservedByHost[host.id] = preserved;
        }

        // Leave failed-decrypt secrets empty (null) in memory only; their
        // original enc:v1:... ciphertexts stay intact in _preservedEncryptedSecrets
        // and on disk.
        decryptedRemotes.add(
          HostProfile(
            id: host.id,
            name: host.name,
            kind: host.kind,
            url: host.url,
            token: failedToken ? null : decToken,
            sshHost: host.sshHost,
            sshPort: host.sshPort,
            sshUsername: host.sshUsername,
            sshPassword: failedSshPassword ? null : decSshPassword,
            sshPrivateKey: failedSshPrivateKey ? null : decSshPrivateKey,
            remotePort: host.remotePort,
            remoteToken: failedRemoteToken ? null : decRemoteToken,
          ),
        );
      }

      if (!ref.mounted || gen != _generation) return;
      _preservedEncryptedSecrets
        ..clear()
        ..addAll(preservedByHost);
      state = HostsState(
        hosts: List<HostProfile>.unmodifiable([HostProfile.local, ...decryptedRemotes]),
        activeHostId: state.activeHostId,
        secretsHydrated: true,
        failedDecryptHostIds: Set<String>.unmodifiable(_preservedEncryptedSecrets.keys),
      );

      if (needsMigration) {
        await _persistRemotes(decryptedRemotes, ++_persistGen);
      }
    } on Object {
      if (ref.mounted && gen == _generation && !state.secretsHydrated) {
        final fallbackRemotes = <HostProfile>[];
        final fallbackPreserved = <String, _PreservedEncryptedSecrets>{};
        for (final host in storedRemotes) {
          if (!host.hasEncryptedSecrets) {
            fallbackRemotes.add(host);
            continue;
          }
          final encToken = FeatherSecureStorage.isEncrypted(host.token);
          final encRemoteToken = FeatherSecureStorage.isEncrypted(host.remoteToken);
          final encSshPassword = FeatherSecureStorage.isEncrypted(host.sshPassword);
          final encSshPrivateKey = FeatherSecureStorage.isEncrypted(host.sshPrivateKey);
          fallbackPreserved[host.id] = _PreservedEncryptedSecrets(
            token: encToken ? host.token : null,
            remoteToken: encRemoteToken ? host.remoteToken : null,
            sshPassword: encSshPassword ? host.sshPassword : null,
            sshPrivateKey: encSshPrivateKey ? host.sshPrivateKey : null,
          );
          fallbackRemotes.add(
            HostProfile(
              id: host.id,
              name: host.name,
              kind: host.kind,
              url: host.url,
              token: encToken ? null : host.token,
              sshHost: host.sshHost,
              sshPort: host.sshPort,
              sshUsername: host.sshUsername,
              sshPassword: encSshPassword ? null : host.sshPassword,
              sshPrivateKey: encSshPrivateKey ? null : host.sshPrivateKey,
              remotePort: host.remotePort,
              remoteToken: encRemoteToken ? null : host.remoteToken,
            ),
          );
        }
        _preservedEncryptedSecrets
          ..clear()
          ..addAll(fallbackPreserved);
        state = HostsState(
          hosts: List<HostProfile>.unmodifiable([HostProfile.local, ...fallbackRemotes]),
          activeHostId: state.activeHostId,
          secretsHydrated: true,
          failedDecryptHostIds: Set<String>.unmodifiable(_preservedEncryptedSecrets.keys),
        );
      }
    }
  }

  Future<void> _migratePlaintextSecretsIfSupported(List<HostProfile> remotes, int gen) async {
    final storage = ref.read(secureStorageProvider);
    var anyEncrypted = false;
    final encryptedRemotes = <HostProfile>[];

    try {
      for (final host in remotes) {
        if (!host.hasPlaintextSecrets) {
          encryptedRemotes.add(host);
          continue;
        }
        final encryptedHost = await _encryptHostProfile(host, storage);
        if (!ref.mounted || gen != _generation) return;
        if (encryptedHost.hasEncryptedSecrets) {
          anyEncrypted = true;
        }
        encryptedRemotes.add(encryptedHost);
      }

      if (!anyEncrypted || !ref.mounted || gen != _generation) return;
      final encoded = jsonEncode([for (final host in encryptedRemotes) host.toJson()]);
      await ref.read(sharedPreferencesProvider).setString(_hostsPrefsKey, encoded);
    } on Object {
      // Plaintext migration is best-effort; never disrupt startup.
    }
  }

  Future<void> _persistRemotes(List<HostProfile> remotes, int persistGen) async {
    final storage = ref.read(secureStorageProvider);
    final encryptedRemotes = <HostProfile>[];
    for (final host in remotes) {
      final preserved = _preservedEncryptedSecrets[host.id];
      final hostToPersist = preserved == null ? host : _restorePreservedSecrets(host, preserved);
      encryptedRemotes.add(await _encryptHostProfile(hostToPersist, storage));
      if (!ref.mounted || persistGen != _persistGen) return;
    }
    final encoded = jsonEncode([for (final host in encryptedRemotes) host.toJson()]);
    await ref.read(sharedPreferencesProvider).setString(_hostsPrefsKey, encoded);
  }

  static HostProfile _restorePreservedSecrets(
    HostProfile host,
    _PreservedEncryptedSecrets preserved,
  ) {
    String? pick(String? current, String? fallback) =>
        (current == null || current.isEmpty) ? fallback : current;
    return HostProfile(
      id: host.id,
      name: host.name,
      kind: host.kind,
      url: host.url,
      token: pick(host.token, preserved.token),
      sshHost: host.sshHost,
      sshPort: host.sshPort,
      sshUsername: host.sshUsername,
      sshPassword: pick(host.sshPassword, preserved.sshPassword),
      sshPrivateKey: pick(host.sshPrivateKey, preserved.sshPrivateKey),
      remotePort: host.remotePort,
      remoteToken: pick(host.remoteToken, preserved.remoteToken),
    );
  }

  static _PreservedEncryptedSecrets _reconcilePreservedOnSave(
    HostProfile profile,
    _PreservedEncryptedSecrets existing,
  ) {
    if (profile.kind == HostKind.directHttp) {
      final hasNewToken = profile.token != null && profile.token!.isNotEmpty;
      return _PreservedEncryptedSecrets(
        token: hasNewToken ? null : existing.token,
      );
    }
    if (profile.kind == HostKind.sshTunnel) {
      final hasNewRemoteToken = profile.remoteToken != null && profile.remoteToken!.isNotEmpty;
      final hasNewPassword = profile.sshPassword != null && profile.sshPassword!.isNotEmpty;
      final hasNewKey = profile.sshPrivateKey != null && profile.sshPrivateKey!.isNotEmpty;
      final replacedSshAuth = hasNewPassword || hasNewKey;
      return _PreservedEncryptedSecrets(
        remoteToken: hasNewRemoteToken ? null : existing.remoteToken,
        sshPassword: replacedSshAuth ? null : existing.sshPassword,
        sshPrivateKey: replacedSshAuth ? null : existing.sshPrivateKey,
      );
    }
    return const _PreservedEncryptedSecrets();
  }

  static Future<HostProfile> _encryptHostProfile(
    HostProfile host,
    FeatherSecureStorage storage,
  ) async {
    final (token, remoteToken, sshPassword, sshPrivateKey) = await (
      storage.encryptNullable(host.token),
      storage.encryptNullable(host.remoteToken),
      storage.encryptNullable(host.sshPassword),
      storage.encryptNullable(host.sshPrivateKey),
    ).wait;
    return host.copyWith(
      token: token,
      remoteToken: remoteToken,
      sshPassword: sshPassword,
      sshPrivateKey: sshPrivateKey,
    );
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
