import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/feather_platform.dart';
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

  /// Returns a local host profile labeled for [platform] (`This Computer` on
  /// desktop, `This Phone` on mobile).
  static HostProfile localForPlatform(FeatherPlatform platform) {
    if (!platform.isDesktop) return local;
    return HostProfile(
      id: localId,
      name: platform.localHostDisplayName,
      kind: HostKind.local,
    );
  }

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
      FeatherSecretStore.isEncrypted(token) ||
      FeatherSecretStore.isEncrypted(remoteToken) ||
      FeatherSecretStore.isEncrypted(sshPassword) ||
      FeatherSecretStore.isEncrypted(sshPrivateKey);

  /// Whether any secret credential field holds non-empty plaintext.
  bool get hasPlaintextSecrets {
    bool isPlaintext(String? value) =>
        value != null && value.isNotEmpty && !FeatherSecretStore.isEncrypted(value);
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

  /// Platform-aware display name for this host profile.
  String displayNameFor(FeatherPlatform platform) =>
      isLocal ? platform.localHostDisplayName : name;

  /// Platform-aware subtitle for this host profile.
  String subtitleFor(FeatherPlatform platform) =>
      isLocal ? platform.localHostSubtitle : subtitle;

  /// Concise, credential-free human-readable address for UI lists and headers.
  String get subtitle {
    switch (kind) {
      case HostKind.local:
        return name == 'This Computer' ? 'Local dsh web process' : 'On-device runtime';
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
    this.unhydratedHostIds = const <String>{},
    this.failedDecryptHostIds = const <String>{},
  });

  final List<HostProfile> hosts;
  final String activeHostId;

  /// `false` briefly on cold start only while Keystore-encrypted host secrets
  /// are being decrypted asynchronously.
  final bool secretsHydrated;

  /// Host IDs whose persisted Keystore-encrypted secrets are still awaiting
  /// cold-start hydration. Empty once [secretsHydrated] is `true`.
  final Set<String> unhydratedHostIds;

  /// Host IDs whose persisted Keystore-encrypted secrets could not be decrypted
  /// during hydration. Their ciphertexts remain preserved on disk untouched.
  final Set<String> failedDecryptHostIds;

  bool get hasDecryptFailures => failedDecryptHostIds.isNotEmpty;

  bool hasDecryptFailure(String hostId) => failedDecryptHostIds.contains(hostId);

  /// Whether [activeHost]'s encrypted secrets have finished hydrating, allowing
  /// `ConnectionController` to connect immediately in Phase 1 while inactive
  /// hosts finish hydrating in the background.
  bool get activeHostHydrated =>
      secretsHydrated ||
      (unhydratedHostIds.isNotEmpty && !unhydratedHostIds.contains(activeHostId)) ||
      !activeHost.hasEncryptedSecrets;

  HostProfile get activeHost => hosts.firstWhere(
    (host) => host.id == activeHostId,
    orElse: () => hosts.isNotEmpty ? hosts.first : HostProfile.local,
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

class _HydratedHostResult {
  const _HydratedHostResult({
    required this.profile,
    required this.needsMigration,
    this.preserved,
    this.cachedCiphertexts = const {},
  });

  final HostProfile profile;
  final bool needsMigration;
  final _PreservedEncryptedSecrets? preserved;
  final Map<(String, String), ({String plaintext, String ciphertext})> cachedCiphertexts;
}

typedef _CiphertextCache = Map<(String, String), ({String plaintext, String ciphertext})>;

/// Persists saved remote hosts and active host selection via [SharedPreferences],
/// encrypting secret credential fields transparently via [FeatherSecureStorage].
class HostsController extends Notifier<HostsState> {
  static const _hostsPrefsKey = 'feather.hosts.v1';
  static const _activeHostPrefsKey = 'feather.active_host_id.v1';
  static const _fieldToken = 'token';
  static const _fieldRemoteToken = 'remoteToken';
  static const _fieldSshPassword = 'sshPassword';
  static const _fieldSshPrivateKey = 'sshPrivateKey';

  int _generation = 0;
  int _persistGen = 0;

  /// Raw `enc:v1:...` ciphertexts retained on disk for hosts whose Keystore
  /// decryption failed, so saving unrelated hosts or migrating plaintext never
  /// clobbers or wipes their persisted encrypted credentials.
  final Map<String, _PreservedEncryptedSecrets> _preservedEncryptedSecrets = {};

  /// Secret field names still holding raw disk ciphertexts awaiting cold-start
  /// hydration, keyed by host ID. Distinguishes unhydrated disk ciphertexts
  /// from hydrated or newly entered user plaintexts that happen to start with
  /// [FeatherSecureStorage.encryptedPrefix].
  final Map<String, Set<String>> _unhydratedSecretFields = {};

  /// In-memory ciphertext cache keyed by `(hostId, fieldName)` storing the
  /// exact `(plaintext, ciphertext)` pair already encrypted by Keystore.
  ///
  /// Only genuine `enc:v1:...` ciphertexts are cached (never plaintext fallback
  /// strings when native Keystore is unavailable), allowing `saveHost()` and
  /// `removeHost()` to skip redundant Keystore IPCs for unmodified sibling hosts.
  final _CiphertextCache _ciphertextCache = {};

  @override
  HostsState build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    final platform = ref.watch(featherPlatformProvider);
    final gen = ++_generation;
    _preservedEncryptedSecrets.clear();
    _unhydratedSecretFields.clear();
    _ciphertextCache.clear();
    final remotes = _decodeHosts(prefs.getString(_hostsPrefsKey));
    for (final host in remotes) {
      final encryptedFields = _encryptedFieldNames(host);
      if (encryptedFields.isNotEmpty) {
        _unhydratedSecretFields[host.id] = encryptedFields;
      }
    }
    final hosts = _buildHostList(remotes, platform);
    final savedActiveId = prefs.getString(_activeHostPrefsKey);
    final activeId = _resolveActiveHostId(savedActiveId, hosts, platform);

    final hasEncrypted = _unhydratedSecretFields.isNotEmpty;
    final hasPlaintext = remotes.any((h) => h.hasPlaintextSecrets);

    ref.onDispose(() {
      _generation++;
      _persistGen++;
      _ciphertextCache.clear();
    });

    if (hasEncrypted) {
      unawaited(_hydrateAndMigrateSecrets(remotes, gen, preferredHostId: activeId));
      return HostsState(
        hosts: hosts,
        activeHostId: activeId,
        secretsHydrated: false,
        unhydratedHostIds: Set<String>.unmodifiable(_unhydratedSecretFields.keys),
      );
    }

    if (hasPlaintext) {
      unawaited(_migratePlaintextSecretsIfSupported(remotes, gen));
    }

    return HostsState(hosts: hosts, activeHostId: activeId, secretsHydrated: true);
  }

  Future<void> selectHost(String id) async {
    final platform = ref.read(featherPlatformProvider);
    final targetId = _resolveActiveHostId(id, state.hosts, platform);
    if (state.activeHostId == targetId) return;
    state = HostsState(
      hosts: state.hosts,
      activeHostId: targetId,
      secretsHydrated: state.secretsHydrated,
      unhydratedHostIds: state.unhydratedHostIds,
      failedDecryptHostIds: state.failedDecryptHostIds,
    );
    await ref.read(sharedPreferencesProvider).setString(_activeHostPrefsKey, targetId);
  }

  Future<void> saveHost(HostProfile profile) async {
    if (profile.isLocal || profile.id == HostProfile.localId || profile.id.trim().isEmpty) {
      return;
    }
    final sanitized = _scrubTokenFromProfile(profile);
    final storage = ref.read(secureStorageProvider);

    late List<HostProfile> remotes;
    late List<HostProfile> encryptedRemotes;
    late Map<String, _PreservedEncryptedSecrets> nextPreservedById;
    late Map<String, Set<String>> nextUnhydratedById;
    late _CiphertextCache nextCiphertextCache;

    while (true) {
      final startGen = _generation;
      final startHosts = state.hosts;

      remotes = [
        for (final existing in startHosts)
          if (!existing.isLocal && existing.id != HostProfile.localId) existing,
      ];
      final index = remotes.indexWhere((h) => h.id == sanitized.id);
      final existingHost = index >= 0 ? remotes[index] : null;
      if (index >= 0) {
        remotes[index] = sanitized;
      } else {
        remotes.add(sanitized);
      }

      nextPreservedById = Map<String, _PreservedEncryptedSecrets>.of(_preservedEncryptedSecrets);
      final existingPreserved = nextPreservedById[sanitized.id];
      if (existingPreserved != null) {
        final reconciled = _reconcilePreservedOnSave(sanitized, existingPreserved);
        if (reconciled.isEmpty) {
          nextPreservedById.remove(sanitized.id);
        } else {
          nextPreservedById[sanitized.id] = reconciled;
        }
      }

      nextUnhydratedById = <String, Set<String>>{
        for (final entry in _unhydratedSecretFields.entries)
          entry.key: Set<String>.of(entry.value),
      };
      final existingUnhydrated = nextUnhydratedById[sanitized.id];
      if (existingUnhydrated != null) {
        final reconciledUnhydrated = _reconcileUnhydratedOnSave(
          sanitized,
          existingHost,
          existingUnhydrated,
        );
        if (reconciledUnhydrated.isEmpty) {
          nextUnhydratedById.remove(sanitized.id);
        } else {
          nextUnhydratedById[sanitized.id] = reconciledUnhydrated;
        }
      }

      // Pre-encrypt changed/new host secrets (reusing cached ciphertexts for
      // unmodified sibling secrets) BEFORE mutating state or SharedPreferences
      // so a Keystore PlatformException fails closed without clobbering state
      // or persisting plaintext credentials.
      final cacheSnapshot = _CiphertextCache.of(_ciphertextCache);
      final updatedCache = _CiphertextCache();
      try {
        encryptedRemotes = await _encryptRemotes(
          remotes,
          storage,
          preservedById: nextPreservedById,
          unhydratedById: nextUnhydratedById,
          ciphertextCache: cacheSnapshot,
          outCiphertextCache: updatedCache,
        );
      } on Object {
        _invalidateCiphertextCacheForHost(sanitized.id);
        rethrow;
      }
      if (!ref.mounted) return;
      if (startGen == _generation && identical(state.hosts, startHosts)) {
        nextCiphertextCache = updatedCache;
        break;
      }
    }

    final encoded = jsonEncode([for (final host in encryptedRemotes) host.toJson()]);
    final gen = ++_generation;
    ++_persistGen;
    _preservedEncryptedSecrets
      ..clear()
      ..addAll(nextPreservedById);
    _unhydratedSecretFields
      ..clear()
      ..addAll(nextUnhydratedById);
    _ciphertextCache
      ..clear()
      ..addAll(nextCiphertextCache);
    final stillNeedsHydration = _unhydratedSecretFields.isNotEmpty;
    final platform = ref.read(featherPlatformProvider);
    final nextHosts = _buildHostList(remotes, platform);
    final previousActive = state.activeHostId;
    final nextActive = !platform.supportsLocalRuntime && previousActive == HostProfile.localId
        ? sanitized.id
        : previousActive;
    state = HostsState(
      hosts: nextHosts,
      activeHostId: nextActive,
      secretsHydrated: !stillNeedsHydration,
      unhydratedHostIds: Set<String>.unmodifiable(_unhydratedSecretFields.keys),
      failedDecryptHostIds: Set<String>.unmodifiable(_preservedEncryptedSecrets.keys),
    );
    final prefs = ref.read(sharedPreferencesProvider);
    await prefs.setString(_hostsPrefsKey, encoded);
    if (nextActive != previousActive) {
      await prefs.setString(_activeHostPrefsKey, nextActive);
    }
    if (stillNeedsHydration && ref.mounted && gen == _generation) {
      unawaited(_hydrateAndMigrateSecrets(remotes, gen, preferredHostId: nextActive));
    }
  }

  Future<void> removeHost(String id) async {
    if (id == HostProfile.localId) return;
    final storage = ref.read(secureStorageProvider);

    late List<HostProfile> remotes;
    late List<HostProfile> encryptedRemotes;
    late Map<String, _PreservedEncryptedSecrets> nextPreservedById;
    late Map<String, Set<String>> nextUnhydratedById;
    late _CiphertextCache nextCiphertextCache;

    while (true) {
      final startGen = _generation;
      final startHosts = state.hosts;

      remotes = [
        for (final existing in startHosts)
          if (!existing.isLocal && existing.id != HostProfile.localId && existing.id != id) existing,
      ];
      nextPreservedById = Map<String, _PreservedEncryptedSecrets>.of(_preservedEncryptedSecrets)
        ..remove(id);
      nextUnhydratedById = <String, Set<String>>{
        for (final entry in _unhydratedSecretFields.entries)
          if (entry.key != id) entry.key: Set<String>.of(entry.value),
      };

      // Pre-encrypt any remaining uncached host secrets BEFORE mutating state
      // or SharedPreferences so a Keystore PlatformException fails closed.
      final cacheSnapshot = _CiphertextCache.of(_ciphertextCache)
        ..removeWhere((key, _) => key.$1 == id);
      final updatedCache = _CiphertextCache();
      try {
        encryptedRemotes = await _encryptRemotes(
          remotes,
          storage,
          preservedById: nextPreservedById,
          unhydratedById: nextUnhydratedById,
          ciphertextCache: cacheSnapshot,
          outCiphertextCache: updatedCache,
        );
      } on Object {
        _ciphertextCache.clear();
        rethrow;
      }
      if (!ref.mounted) return;
      if (startGen == _generation && identical(state.hosts, startHosts)) {
        nextCiphertextCache = updatedCache;
        break;
      }
    }

    final encoded = jsonEncode([for (final host in encryptedRemotes) host.toJson()]);
    final gen = ++_generation;
    ++_persistGen;
    _preservedEncryptedSecrets
      ..clear()
      ..addAll(nextPreservedById);
    _unhydratedSecretFields
      ..clear()
      ..addAll(nextUnhydratedById);
    _ciphertextCache
      ..clear()
      ..addAll(nextCiphertextCache);
    final platform = ref.read(featherPlatformProvider);
    final nextHosts = _buildHostList(remotes, platform);
    final previousActive = state.activeHostId;
    final nextActive = previousActive == id
        ? _resolveActiveHostId(null, nextHosts, platform)
        : previousActive;
    final stillNeedsHydration = _unhydratedSecretFields.isNotEmpty;
    state = HostsState(
      hosts: nextHosts,
      activeHostId: nextActive,
      secretsHydrated: !stillNeedsHydration,
      unhydratedHostIds: Set<String>.unmodifiable(_unhydratedSecretFields.keys),
      failedDecryptHostIds: Set<String>.unmodifiable(_preservedEncryptedSecrets.keys),
    );
    final prefs = ref.read(sharedPreferencesProvider);
    await prefs.setString(_hostsPrefsKey, encoded);
    if (nextActive != previousActive) {
      await prefs.setString(_activeHostPrefsKey, nextActive);
    }
    if (stillNeedsHydration && ref.mounted && gen == _generation) {
      unawaited(_hydrateAndMigrateSecrets(remotes, gen, preferredHostId: nextActive));
    }
  }

  void _invalidateCiphertextCacheForHost(String hostId) {
    _ciphertextCache.removeWhere((key, _) => key.$1 == hostId);
  }

  Future<void> _hydrateAndMigrateSecrets(
    List<HostProfile> storedRemotes,
    int gen, {
    String? preferredHostId,
  }) async {
    final storage = ref.read(secureStorageProvider);
    final unhydratedSnapshot = <String, Set<String>>{
      for (final entry in _unhydratedSecretFields.entries)
        entry.key: Set<String>.of(entry.value),
    };
    final activeHostId = preferredHostId ?? (ref.mounted ? state.activeHostId : HostProfile.localId);

    // Two-phase active-host-first hydration: dispatch active host first and
    // remaining inactive hosts concurrently so N hosts still decrypt in ~1
    // Keystore RTT, while emitting Phase 1 as soon as the active host finishes
    // so ConnectionController connects immediately without waiting on inactive hosts.
    final activeIndex = storedRemotes.indexWhere((h) => h.id == activeHostId);
    final orderedIndices = <int>[
      if (activeIndex >= 0) activeIndex,
      for (var i = 0; i < storedRemotes.length; i++)
        if (i != activeIndex) i,
    ];

    final hydratedByIndex = List<_HydratedHostResult?>.filled(storedRemotes.length, null);
    try {
      final futures = <Future<void>>[
        for (final index in orderedIndices)
          _hydrateSingleHost(
            storedRemotes[index],
            storage,
            unhydrated: unhydratedSnapshot[storedRemotes[index].id] ?? const <String>{},
            existingPreserved: _preservedEncryptedSecrets[storedRemotes[index].id],
          ).then((result) {
            hydratedByIndex[index] = result;
          }),
      ];
      final allDone = Future.wait<void>(futures);
      unawaited(allDone.then((_) {}, onError: (Object _) {}));

      // Phase 1: emit active host immediately once its secret decryption lands
      // if inactive hosts are still decrypting in the background.
      if (activeIndex >= 0 && futures.length > 1) {
        await futures.first;
        if (!ref.mounted || gen != _generation) return;
        if (hydratedByIndex.any((result) => result == null)) {
          final phase1Remotes = <HostProfile>[];
          for (var i = 0; i < storedRemotes.length; i++) {
            final ready = hydratedByIndex[i];
            if (ready != null) {
              phase1Remotes.add(ready.profile);
              _unhydratedSecretFields.remove(ready.profile.id);
              final preserved = ready.preserved;
              if (preserved != null && !preserved.isEmpty) {
                _preservedEncryptedSecrets[ready.profile.id] = preserved;
              } else {
                _preservedEncryptedSecrets.remove(ready.profile.id);
              }
              _ciphertextCache.addAll(ready.cachedCiphertexts);
            } else {
              phase1Remotes.add(storedRemotes[i]);
            }
          }
          final platform = ref.read(featherPlatformProvider);
          state = HostsState(
            hosts: _buildHostList(phase1Remotes, platform),
            activeHostId: state.activeHostId,
            secretsHydrated: _unhydratedSecretFields.isEmpty,
            unhydratedHostIds: Set<String>.unmodifiable(_unhydratedSecretFields.keys),
            failedDecryptHostIds: Set<String>.unmodifiable(_preservedEncryptedSecrets.keys),
          );
        }
      }

      // Phase 2: await all remaining inactive hosts in the background.
      await allDone;
      if (!ref.mounted || gen != _generation) return;

      var needsMigration = false;
      final decryptedRemotes = <HostProfile>[];
      final preservedByHost = <String, _PreservedEncryptedSecrets>{};
      final hydratedCiphertexts = _CiphertextCache();

      for (var i = 0; i < storedRemotes.length; i++) {
        final result = hydratedByIndex[i]!;
        decryptedRemotes.add(result.profile);
        if (result.needsMigration) {
          needsMigration = true;
        }
        final preserved = result.preserved;
        if (preserved != null && !preserved.isEmpty) {
          preservedByHost[result.profile.id] = preserved;
        }
        hydratedCiphertexts.addAll(result.cachedCiphertexts);
      }

      _unhydratedSecretFields.clear();
      _preservedEncryptedSecrets
        ..clear()
        ..addAll(preservedByHost);
      _ciphertextCache.addAll(hydratedCiphertexts);
      final platform = ref.read(featherPlatformProvider);
      state = HostsState(
        hosts: _buildHostList(decryptedRemotes, platform),
        activeHostId: state.activeHostId,
        secretsHydrated: true,
        failedDecryptHostIds: Set<String>.unmodifiable(_preservedEncryptedSecrets.keys),
      );

      if (needsMigration) {
        final persistGen = ++_persistGen;
        try {
          final updatedCache = _CiphertextCache();
          final encryptedRemotes = await _encryptRemotes(
            decryptedRemotes,
            storage,
            preservedById: _preservedEncryptedSecrets,
            unhydratedById: _unhydratedSecretFields,
            ciphertextCache: _CiphertextCache.of(_ciphertextCache),
            outCiphertextCache: updatedCache,
          );
          if (!ref.mounted || persistGen != _persistGen) return;
          _ciphertextCache
            ..clear()
            ..addAll(updatedCache);
          final encoded = jsonEncode([for (final host in encryptedRemotes) host.toJson()]);
          await ref.read(sharedPreferencesProvider).setString(_hostsPrefsKey, encoded);
        } on Object {
          // Migration persistence is best-effort; hydrated state stays valid.
        }
      }
    } on Object {
      if (ref.mounted && gen == _generation && !state.secretsHydrated) {
        final fallbackRemotes = <HostProfile>[];
        final fallbackPreserved = <String, _PreservedEncryptedSecrets>{};
        for (var i = 0; i < storedRemotes.length; i++) {
          final host = storedRemotes[i];
          final alreadyHydrated = hydratedByIndex[i];
          if (alreadyHydrated != null) {
            fallbackRemotes.add(alreadyHydrated.profile);
            final preserved = alreadyHydrated.preserved;
            if (preserved != null && !preserved.isEmpty) {
              fallbackPreserved[host.id] = preserved;
            }
            continue;
          }
          final unhydrated = unhydratedSnapshot[host.id] ?? const <String>{};
          final existingPreserved = _preservedEncryptedSecrets[host.id];
          if (unhydrated.isEmpty) {
            if (existingPreserved != null && !existingPreserved.isEmpty) {
              fallbackPreserved[host.id] = existingPreserved;
            }
            fallbackRemotes.add(host);
            continue;
          }
          final encToken = unhydrated.contains(_fieldToken) && FeatherSecretStore.isEncrypted(host.token);
          final encRemoteToken =
              unhydrated.contains(_fieldRemoteToken) && FeatherSecretStore.isEncrypted(host.remoteToken);
          final encSshPassword =
              unhydrated.contains(_fieldSshPassword) && FeatherSecretStore.isEncrypted(host.sshPassword);
          final encSshPrivateKey =
              unhydrated.contains(_fieldSshPrivateKey) && FeatherSecretStore.isEncrypted(host.sshPrivateKey);
          final preserved = _PreservedEncryptedSecrets(
            token: encToken ? host.token : existingPreserved?.token,
            remoteToken: encRemoteToken ? host.remoteToken : existingPreserved?.remoteToken,
            sshPassword: encSshPassword ? host.sshPassword : existingPreserved?.sshPassword,
            sshPrivateKey: encSshPrivateKey ? host.sshPrivateKey : existingPreserved?.sshPrivateKey,
          );
          if (!preserved.isEmpty) {
            fallbackPreserved[host.id] = preserved;
          }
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
        _unhydratedSecretFields.clear();
        _preservedEncryptedSecrets
          ..clear()
          ..addAll(fallbackPreserved);
        final platform = ref.read(featherPlatformProvider);
        state = HostsState(
          hosts: _buildHostList(fallbackRemotes, platform),
          activeHostId: state.activeHostId,
          secretsHydrated: true,
          failedDecryptHostIds: Set<String>.unmodifiable(_preservedEncryptedSecrets.keys),
        );
      }
    }
  }

  static Future<_HydratedHostResult> _hydrateSingleHost(
    HostProfile host,
    FeatherSecretStore storage, {
    required Set<String> unhydrated,
    _PreservedEncryptedSecrets? existingPreserved,
  }) async {
    bool isPlaintextField(String field, String? value) =>
        value != null && value.isNotEmpty && !unhydrated.contains(field);
    final needsMigration =
        isPlaintextField(_fieldToken, host.token) ||
        isPlaintextField(_fieldRemoteToken, host.remoteToken) ||
        isPlaintextField(_fieldSshPassword, host.sshPassword) ||
        isPlaintextField(_fieldSshPrivateKey, host.sshPrivateKey);

    if (unhydrated.isEmpty) {
      return _HydratedHostResult(
        profile: host,
        needsMigration: needsMigration,
        preserved: existingPreserved,
      );
    }

    final storedToken = host.token;
    final storedRemoteToken = host.remoteToken;
    final storedSshPassword = host.sshPassword;
    final storedSshPrivateKey = host.sshPrivateKey;

    final encToken = unhydrated.contains(_fieldToken) && FeatherSecretStore.isEncrypted(storedToken);
    final encSshPassword =
        unhydrated.contains(_fieldSshPassword) && FeatherSecretStore.isEncrypted(storedSshPassword);
    final encSshPrivateKey =
        unhydrated.contains(_fieldSshPrivateKey) && FeatherSecretStore.isEncrypted(storedSshPrivateKey);
    final encRemoteToken =
        unhydrated.contains(_fieldRemoteToken) && FeatherSecretStore.isEncrypted(storedRemoteToken);

    final results = await Future.wait<String?>(<Future<String?>>[
      encToken ? storage.decryptNullable(storedToken) : Future<String?>.value(storedToken),
      encSshPassword ? storage.decryptNullable(storedSshPassword) : Future<String?>.value(storedSshPassword),
      encSshPrivateKey ? storage.decryptNullable(storedSshPrivateKey) : Future<String?>.value(storedSshPrivateKey),
      encRemoteToken ? storage.decryptNullable(storedRemoteToken) : Future<String?>.value(storedRemoteToken),
    ]);

    final decToken = results[0];
    final decSshPassword = results[1];
    final decSshPrivateKey = results[2];
    final decRemoteToken = results[3];

    final failedToken = encToken && decToken == null;
    final failedSshPassword = encSshPassword && decSshPassword == null;
    final failedSshPrivateKey = encSshPrivateKey && decSshPrivateKey == null;
    final failedRemoteToken = encRemoteToken && decRemoteToken == null;

    final cached = _CiphertextCache();
    void cacheDecrypted(String field, bool wasEncrypted, String? decrypted, String? stored) {
      if (wasEncrypted &&
          decrypted != null &&
          decrypted.isNotEmpty &&
          stored != null &&
          FeatherSecretStore.isEncrypted(stored)) {
        cached[(host.id, field)] = (plaintext: decrypted, ciphertext: stored);
      }
    }

    cacheDecrypted(_fieldToken, encToken, decToken, storedToken);
    cacheDecrypted(_fieldSshPassword, encSshPassword, decSshPassword, storedSshPassword);
    cacheDecrypted(_fieldSshPrivateKey, encSshPrivateKey, decSshPrivateKey, storedSshPrivateKey);
    cacheDecrypted(_fieldRemoteToken, encRemoteToken, decRemoteToken, storedRemoteToken);

    final preserved = _PreservedEncryptedSecrets(
      token: failedToken ? storedToken : existingPreserved?.token,
      remoteToken: failedRemoteToken ? storedRemoteToken : existingPreserved?.remoteToken,
      sshPassword: failedSshPassword ? storedSshPassword : existingPreserved?.sshPassword,
      sshPrivateKey: failedSshPrivateKey ? storedSshPrivateKey : existingPreserved?.sshPrivateKey,
    );

    // Leave failed-decrypt secrets empty (null) in memory only; their
    // original enc:v1:... ciphertexts stay intact in _preservedEncryptedSecrets
    // and on disk.
    return _HydratedHostResult(
      profile: HostProfile(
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
      needsMigration: needsMigration,
      preserved: preserved.isEmpty ? null : preserved,
      cachedCiphertexts: cached,
    );
  }

  Future<void> _migratePlaintextSecretsIfSupported(List<HostProfile> remotes, int gen) async {
    final storage = ref.read(secureStorageProvider);
    final updatedCache = _CiphertextCache();

    try {
      final encryptedRemotes = await Future.wait<HostProfile>(<Future<HostProfile>>[
        for (final host in remotes)
          host.hasPlaintextSecrets
              ? _encryptHostProfile(
                  host,
                  storage,
                  ciphertextCache: _CiphertextCache.of(_ciphertextCache),
                  outCiphertextCache: updatedCache,
                )
              : Future<HostProfile>.value(host),
      ]);
      if (!ref.mounted || gen != _generation) return;

      final anyEncrypted = encryptedRemotes.any((host) => host.hasEncryptedSecrets);
      if (!anyEncrypted) return;

      _ciphertextCache.addAll(updatedCache);
      final encoded = jsonEncode([for (final host in encryptedRemotes) host.toJson()]);
      await ref.read(sharedPreferencesProvider).setString(_hostsPrefsKey, encoded);
    } on Object {
      // Plaintext migration is best-effort; never disrupt startup.
    }
  }

  static Future<List<HostProfile>> _encryptRemotes(
    List<HostProfile> remotes,
    FeatherSecretStore storage, {
    required Map<String, _PreservedEncryptedSecrets> preservedById,
    required Map<String, Set<String>> unhydratedById,
    _CiphertextCache ciphertextCache = const {},
    _CiphertextCache? outCiphertextCache,
  }) async {
    return Future.wait<HostProfile>(<Future<HostProfile>>[
      for (final host in remotes)
        _encryptHostProfile(
          host,
          storage,
          preserved: preservedById[host.id],
          unhydratedFields: unhydratedById[host.id] ?? const <String>{},
          ciphertextCache: ciphertextCache,
          outCiphertextCache: outCiphertextCache,
        ),
    ]);
  }

  static Set<String> _encryptedFieldNames(HostProfile host) {
    final fields = <String>{};
    if (FeatherSecretStore.isEncrypted(host.token)) fields.add(_fieldToken);
    if (FeatherSecretStore.isEncrypted(host.remoteToken)) fields.add(_fieldRemoteToken);
    if (FeatherSecretStore.isEncrypted(host.sshPassword)) fields.add(_fieldSshPassword);
    if (FeatherSecretStore.isEncrypted(host.sshPrivateKey)) fields.add(_fieldSshPrivateKey);
    return fields;
  }

  static Set<String> _reconcileUnhydratedOnSave(
    HostProfile next,
    HostProfile? previous,
    Set<String> existingUnhydrated,
  ) {
    if (previous == null || existingUnhydrated.isEmpty) return const <String>{};
    final kept = <String>{};
    if (existingUnhydrated.contains(_fieldToken) &&
        next.token == previous.token &&
        FeatherSecretStore.isEncrypted(next.token)) {
      kept.add(_fieldToken);
    }
    if (existingUnhydrated.contains(_fieldRemoteToken) &&
        next.remoteToken == previous.remoteToken &&
        FeatherSecretStore.isEncrypted(next.remoteToken)) {
      kept.add(_fieldRemoteToken);
    }
    if (existingUnhydrated.contains(_fieldSshPassword) &&
        next.sshPassword == previous.sshPassword &&
        FeatherSecretStore.isEncrypted(next.sshPassword)) {
      kept.add(_fieldSshPassword);
    }
    if (existingUnhydrated.contains(_fieldSshPrivateKey) &&
        next.sshPrivateKey == previous.sshPrivateKey &&
        FeatherSecretStore.isEncrypted(next.sshPrivateKey)) {
      kept.add(_fieldSshPrivateKey);
    }
    return kept;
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
      return _PreservedEncryptedSecrets(
        remoteToken: hasNewRemoteToken ? null : existing.remoteToken,
        sshPassword: hasNewPassword ? null : existing.sshPassword,
        sshPrivateKey: hasNewKey ? null : existing.sshPrivateKey,
      );
    }
    return const _PreservedEncryptedSecrets();
  }

  /// Strips any `?token=...` query parameter from `directHttp` URLs on save so
  /// launch tokens are never persisted in plaintext inside `host.url`. If
  /// [profile.token] is empty, the extracted query token is promoted into
  /// [profile.token] so it is encrypted via [FeatherSecureStorage].
  static final RegExp _httpUrlPattern = RegExp(r'https?://\S+');

  static HostProfile _scrubTokenFromProfile(HostProfile profile) {
    if (profile.kind != HostKind.directHttp) return profile;
    final rawUrl = profile.url?.trim();
    if (rawUrl == null || rawUrl.isEmpty) return profile;

    final urlMatch = _httpUrlPattern.firstMatch(rawUrl);
    final extractedUrl = urlMatch?.group(0) ?? rawUrl;
    final addedScheme = !extractedUrl.contains('://');
    final uri = Uri.tryParse(addedScheme ? 'http://$extractedUrl' : extractedUrl);
    if (uri == null || uri.host.isEmpty || uri.queryParametersAll.isEmpty) {
      return profile;
    }

    String? queryToken;
    var hadTokenParam = false;
    final remainingParams = <String, List<String>>{};
    for (final entry in uri.queryParametersAll.entries) {
      if (entry.key.toLowerCase() == 'token') {
        hadTokenParam = true;
        if (queryToken == null) {
          for (final value in entry.value) {
            final trimmedValue = value.trim();
            if (trimmedValue.isNotEmpty) {
              queryToken = trimmedValue;
              break;
            }
          }
        }
      } else {
        remainingParams[entry.key] = entry.value;
      }
    }
    if (!hadTokenParam) return profile;

    final cleanedUri = remainingParams.isEmpty
        ? Uri(
            scheme: uri.scheme,
            userInfo: uri.userInfo,
            host: uri.host,
            port: uri.hasPort ? uri.port : null,
            path: uri.path,
            fragment: uri.hasFragment ? uri.fragment : null,
          )
        : uri.replace(queryParameters: remainingParams);

    var cleanedUrl = cleanedUri.toString();
    if (addedScheme && cleanedUrl.startsWith('http://')) {
      cleanedUrl = cleanedUrl.substring('http://'.length);
    }

    final existingToken = profile.token?.trim();
    final promotedToken = (existingToken != null && existingToken.isNotEmpty)
        ? profile.token
        : queryToken;

    return profile.copyWith(
      url: cleanedUrl,
      token: promotedToken,
    );
  }

  static Future<HostProfile> _encryptHostProfile(
    HostProfile host,
    FeatherSecretStore storage, {
    _PreservedEncryptedSecrets? preserved,
    Set<String> unhydratedFields = const <String>{},
    _CiphertextCache ciphertextCache = const {},
    _CiphertextCache? outCiphertextCache,
  }) async {
    Future<String?> encryptField(String field, String? value, String? preservedValue) async {
      if (unhydratedFields.contains(field) && FeatherSecretStore.isEncrypted(value)) {
        return value;
      }
      if (value == null || value.isEmpty) {
        return preservedValue ?? value;
      }
      final cacheKey = (host.id, field);
      final cached = ciphertextCache[cacheKey];
      if (cached != null &&
          cached.plaintext == value &&
          FeatherSecretStore.isEncrypted(cached.ciphertext)) {
        outCiphertextCache?[cacheKey] = cached;
        return cached.ciphertext;
      }
      final encrypted = await storage.encryptSecret(value);
      if (FeatherSecretStore.isEncrypted(encrypted)) {
        outCiphertextCache?[cacheKey] = (plaintext: value, ciphertext: encrypted);
      }
      return encrypted;
    }

    final results = await Future.wait<String?>(<Future<String?>>[
      encryptField(_fieldToken, host.token, preserved?.token),
      encryptField(_fieldSshPassword, host.sshPassword, preserved?.sshPassword),
      encryptField(_fieldSshPrivateKey, host.sshPrivateKey, preserved?.sshPrivateKey),
      encryptField(_fieldRemoteToken, host.remoteToken, preserved?.remoteToken),
    ]);
    return HostProfile(
      id: host.id,
      name: host.name,
      kind: host.kind,
      url: host.url,
      token: results[0],
      sshHost: host.sshHost,
      sshPort: host.sshPort,
      sshUsername: host.sshUsername,
      sshPassword: results[1],
      sshPrivateKey: results[2],
      remotePort: host.remotePort,
      remoteToken: results[3],
    );
  }

  static List<HostProfile> _buildHostList(
    List<HostProfile> remotes,
    FeatherPlatform platform,
  ) {
    if (!platform.supportsLocalRuntime) {
      return List<HostProfile>.unmodifiable(remotes);
    }
    return List<HostProfile>.unmodifiable(<HostProfile>[
      HostProfile.localForPlatform(platform),
      ...remotes,
    ]);
  }

  static String _resolveActiveHostId(
    String? preferredId,
    List<HostProfile> hosts,
    FeatherPlatform platform,
  ) {
    if (preferredId != null && hosts.any((h) => h.id == preferredId)) {
      return preferredId;
    }
    if (platform.supportsLocalRuntime) {
      return HostProfile.localId;
    }
    return hosts.isNotEmpty ? hosts.first.id : HostProfile.localId;
  }

  static List<HostProfile> _decodeHosts(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List<Object?>) return const [];
      final seen = <String>{HostProfile.localId};
      final result = <HostProfile>[];
      for (final item in decoded) {
        if (item is! Map<Object?, Object?>) continue;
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
