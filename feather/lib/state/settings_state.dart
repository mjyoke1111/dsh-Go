import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'chat_state.dart';
import 'connection_state.dart';
import 'shared_prefs_provider.dart';

/// Immutable app settings and active host provider/credential state.
class FeatherSettingsState {
  const FeatherSettingsState({
    this.themeMode = ThemeMode.system,
    this.autoHibernate = true,
    this.hapticsEnabled = true,
    this.deepseekKeyConfigured = false,
    this.deepseekKeyPreview,
    this.customProviders = const [],
    this.loadingProviders = false,
    this.providerError,
  });

  final ThemeMode themeMode;
  final bool autoHibernate;
  final bool hapticsEnabled;
  final bool deepseekKeyConfigured;
  final String? deepseekKeyPreview;
  final List<ProviderProfile> customProviders;
  final bool loadingProviders;
  final String? providerError;

  FeatherSettingsState copyWith({
    ThemeMode? themeMode,
    bool? autoHibernate,
    bool? hapticsEnabled,
    bool? deepseekKeyConfigured,
    String? deepseekKeyPreview,
    bool clearDeepseekKeyPreview = false,
    List<ProviderProfile>? customProviders,
    bool? loadingProviders,
    String? providerError,
    bool clearProviderError = false,
  }) {
    return FeatherSettingsState(
      themeMode: themeMode ?? this.themeMode,
      autoHibernate: autoHibernate ?? this.autoHibernate,
      hapticsEnabled: hapticsEnabled ?? this.hapticsEnabled,
      deepseekKeyConfigured: deepseekKeyConfigured ?? this.deepseekKeyConfigured,
      deepseekKeyPreview: clearDeepseekKeyPreview
          ? null
          : (deepseekKeyPreview ?? this.deepseekKeyPreview),
      customProviders: customProviders ?? this.customProviders,
      loadingProviders: loadingProviders ?? this.loadingProviders,
      providerError: clearProviderError ? null : (providerError ?? this.providerError),
    );
  }
}

/// Manages local preferences (`themeMode`, `autoHibernate`, `hapticsEnabled`) and
/// synchronizes DeepSeek API credentials and custom `llm-pi-ai` providers with
/// the connected host.
class SettingsController extends Notifier<FeatherSettingsState> {
  static const _themeModeKey = 'feather.theme_mode.v1';
  static const _autoHibernateKey = 'feather.auto_hibernate.v1';
  static const _hapticsKey = 'feather.haptics.v1';
  static const _deepseekKeyRef = 'DEEPSEEK_API_KEY';

  int _connGen = 0;
  int _readGen = 0;
  int _mutationGen = 0;
  int _deepseekMutationGen = 0;
  int _providersMutationGen = 0;
  int _inFlightReads = 0;
  int _inFlightMutations = 0;
  bool _providersLoaded = false;

  bool get _isBusy => _inFlightReads > 0 || _inFlightMutations > 0;

  @override
  FeatherSettingsState build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    final themeMode = _parseThemeMode(prefs.getString(_themeModeKey));
    final autoHibernate = prefs.getBool(_autoHibernateKey) ?? true;
    final hapticsEnabled = prefs.getBool(_hapticsKey) ?? true;
    _providersLoaded = false;

    ref.listen<({String hostId, DshClient? client, bool isUnauthorized})>(
      connectionProvider.select(
        (c) => (
          hostId: c.host.id,
          client: c.client,
          isUnauthorized: c.muxState == DshConnectionState.unauthorized,
        ),
      ),
      (previous, next) {
        final prevClient = (previous == null || previous.isUnauthorized) ? null : previous.client;
        final nextClient = next.isUnauthorized ? null : next.client;
        final hostChanged = previous != null && previous.hostId != next.hostId;
        if (!hostChanged && identical(prevClient, nextClient)) return;

        _connGen++;
        _readGen++;
        _mutationGen++;
        _inFlightReads = 0;
        _inFlightMutations = 0;
        _providersLoaded = false;
        if (nextClient == null) {
          if (hostChanged || next.isUnauthorized) {
            state = state.copyWith(
              deepseekKeyConfigured: false,
              clearDeepseekKeyPreview: true,
              customProviders: const [],
              loadingProviders: false,
              clearProviderError: true,
            );
          } else {
            state = state.copyWith(loadingProviders: false);
          }
        } else {
          if (hostChanged) {
            state = state.copyWith(
              deepseekKeyConfigured: false,
              clearDeepseekKeyPreview: true,
              customProviders: const [],
              clearProviderError: true,
            );
          }
          unawaited(refreshProviders());
        }
      },
    );

    final conn = ref.read(connectionProvider);
    if (conn.client != null && conn.muxState != DshConnectionState.unauthorized) {
      Future<void>.microtask(() {
        if (!ref.mounted || _inFlightReads > 0 || _providersLoaded) return;
        unawaited(refreshProviders());
      });
    }

    return FeatherSettingsState(
      themeMode: themeMode,
      autoHibernate: autoHibernate,
      hapticsEnabled: hapticsEnabled,
    );
  }

  /// Ensures provider & credential metadata for the current connection has been
  /// fetched at least once without duplicating an in-flight load.
  Future<void> ensureLoaded() async {
    if (_providersLoaded || _inFlightReads > 0) return;
    await refreshProviders();
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    if (state.themeMode == mode) return;
    state = state.copyWith(themeMode: mode);
    if (ref.read(themeModeProvider.exists)) {
      ref.read(themeModeProvider.notifier).syncFromSettings(mode);
    }
    await ref.read(sharedPreferencesProvider).setString(_themeModeKey, mode.name);
  }

  Future<void> setAutoHibernate(bool enabled) async {
    if (state.autoHibernate == enabled) return;
    state = state.copyWith(autoHibernate: enabled);
    if (ref.read(autoHibernatePreferenceProvider.exists)) {
      ref.read(autoHibernatePreferenceProvider.notifier).syncFromSettings(enabled);
    }
    await ref.read(sharedPreferencesProvider).setBool(_autoHibernateKey, enabled);
  }

  Future<void> setHapticsEnabled(bool enabled) async {
    if (state.hapticsEnabled == enabled) return;
    state = state.copyWith(hapticsEnabled: enabled);
    await ref.read(sharedPreferencesProvider).setBool(_hapticsKey, enabled);
  }

  Future<void> refreshProviders() async {
    final conn = ref.read(connectionProvider);
    final client = conn.muxState == DshConnectionState.unauthorized ? null : conn.client;
    if (client == null) return;
    final connGen = _connGen;
    final readGen = ++_readGen;
    final deepseekMutAtStart = _deepseekMutationGen;
    final providersMutAtStart = _providersMutationGen;
    _inFlightReads++;

    state = state.copyWith(loadingProviders: true, clearProviderError: true);
    try {
      final (credentials, providerSettings) = await (
        client.describeCredentials(const [_deepseekKeyRef]),
        client.providerSettings(),
      ).wait;
      if (!ref.mounted || connGen != _connGen || readGen != _readGen) return;

      final deepseekStatus = credentials[_deepseekKeyRef];
      final configured = deepseekStatus?.configured == true;
      final applyDeepseek = _deepseekMutationGen == deepseekMutAtStart;
      final applyProviders = _providersMutationGen == providersMutAtStart;

      String? preview;
      var clearPreview = false;
      if (applyDeepseek) {
        if (!configured) {
          clearPreview = true;
        } else if (deepseekStatus?.source == 'env') {
          preview = 'Configured via environment';
        } else {
          final existingPreview = state.deepseekKeyPreview;
          if (existingPreview == 'Configured via environment') {
            clearPreview = true;
          } else {
            preview = existingPreview;
          }
        }
      }

      _providersLoaded = true;
      state = state.copyWith(
        deepseekKeyConfigured: applyDeepseek ? configured : state.deepseekKeyConfigured,
        deepseekKeyPreview: applyDeepseek ? preview : state.deepseekKeyPreview,
        clearDeepseekKeyPreview: applyDeepseek && clearPreview,
        customProviders: applyProviders
            ? List<ProviderProfile>.unmodifiable(
                providerSettings?.profiles ?? const <ProviderProfile>[],
              )
            : state.customProviders,
        loadingProviders: (_inFlightReads - 1 + _inFlightMutations) > 0,
        clearProviderError: true,
      );
    } on Object catch (error) {
      if (!ref.mounted || connGen != _connGen || readGen != _readGen) return;
      state = state.copyWith(
        loadingProviders: (_inFlightReads - 1 + _inFlightMutations) > 0,
        providerError: _formatError(error),
      );
    } finally {
      if (connGen == _connGen && _inFlightReads > 0) {
        _inFlightReads--;
      }
      if (ref.mounted && connGen == _connGen && !_isBusy && state.loadingProviders) {
        state = state.copyWith(loadingProviders: false);
      }
    }
  }

  Future<void> setDeepSeekApiKey(String apiKey) async {
    final trimmed = apiKey.trim();
    if (trimmed.isEmpty) {
      state = state.copyWith(providerError: 'API key cannot be empty.');
      throw ArgumentError.value('<empty>', 'apiKey', 'API key cannot be empty.');
    }

    final client = ref.read(connectionProvider).client;
    if (client == null) {
      state = state.copyWith(providerError: 'Connect to a host before saving an API key.');
      throw StateError('Connect to a host before saving an API key.');
    }

    final connGen = _connGen;
    final mutGen = ++_mutationGen;
    final deepseekMutGen = ++_deepseekMutationGen;
    _inFlightMutations++;
    state = state.copyWith(loadingProviders: true, clearProviderError: true);
    try {
      await client.setProviderKey(trimmed, ref: _deepseekKeyRef);
      if (!ref.mounted || connGen != _connGen || deepseekMutGen != _deepseekMutationGen) return;
      state = state.copyWith(
        deepseekKeyConfigured: true,
        deepseekKeyPreview: _maskKey(trimmed),
        loadingProviders: (_inFlightReads + _inFlightMutations - 1) > 0,
        clearProviderError: true,
      );
      _refreshChatModelsFallbackIfDisconnected(client);
    } on Object catch (error) {
      if (ref.mounted && connGen == _connGen && mutGen == _mutationGen) {
        state = state.copyWith(
          loadingProviders: (_inFlightReads + _inFlightMutations - 1) > 0,
          providerError: _formatError(error),
        );
      }
      rethrow;
    } finally {
      if (connGen == _connGen && _inFlightMutations > 0) {
        _inFlightMutations--;
      }
      if (ref.mounted && connGen == _connGen && !_isBusy && state.loadingProviders) {
        state = state.copyWith(loadingProviders: false);
      }
    }
  }

  Future<void> clearDeepSeekApiKey() async {
    final client = ref.read(connectionProvider).client;
    if (client == null) {
      state = state.copyWith(providerError: 'Connect to a host before clearing the API key.');
      throw StateError('Connect to a host before clearing the API key.');
    }

    final connGen = _connGen;
    final mutGen = ++_mutationGen;
    final deepseekMutGen = ++_deepseekMutationGen;
    _inFlightMutations++;
    state = state.copyWith(loadingProviders: true, clearProviderError: true);
    try {
      await client.clearProviderKey(ref: _deepseekKeyRef);
      if (!ref.mounted || connGen != _connGen || deepseekMutGen != _deepseekMutationGen) return;
      state = state.copyWith(
        deepseekKeyConfigured: false,
        clearDeepseekKeyPreview: true,
        loadingProviders: (_inFlightReads + _inFlightMutations - 1) > 0,
        clearProviderError: true,
      );
      _refreshChatModelsFallbackIfDisconnected(client);
    } on Object catch (error) {
      if (ref.mounted && connGen == _connGen && mutGen == _mutationGen) {
        state = state.copyWith(
          loadingProviders: (_inFlightReads + _inFlightMutations - 1) > 0,
          providerError: _formatError(error),
        );
      }
      rethrow;
    } finally {
      if (connGen == _connGen && _inFlightMutations > 0) {
        _inFlightMutations--;
      }
      if (ref.mounted && connGen == _connGen && !_isBusy && state.loadingProviders) {
        state = state.copyWith(loadingProviders: false);
      }
    }
  }

  Future<void> saveCustomProvider({
    required ProviderProfile profile,
    String? apiKey,
  }) async {
    final client = ref.read(connectionProvider).client;
    if (client == null) {
      state = state.copyWith(providerError: 'Connect to a host before saving custom providers.');
      throw StateError('Connect to a host before saving custom providers.');
    }

    final connGen = _connGen;
    final mutGen = ++_mutationGen;
    final providersMutGen = ++_providersMutationGen;
    _inFlightMutations++;
    state = state.copyWith(loadingProviders: true, clearProviderError: true);
    try {
      final trimmedKey = apiKey?.trim();
      final hasNewKey = trimmedKey != null && trimmedKey.isNotEmpty;

      // Preserve an existing provider's stored credential reference when editing
      // with an empty API key field instead of clearing it.
      ProviderProfile? existing;
      for (final candidate in state.customProviders) {
        if (candidate.route == profile.route) {
          existing = candidate;
          break;
        }
      }

      String? effectiveApiKeyEnv = profile.apiKeyEnv?.trim();
      if (effectiveApiKeyEnv != null && effectiveApiKeyEnv.isEmpty) {
        effectiveApiKeyEnv = null;
      }
      final existingKeyEnv = existing?.apiKeyEnv?.trim();
      final hasExistingKeyEnv = existingKeyEnv != null && existingKeyEnv.isNotEmpty;

      if (hasNewKey) {
        effectiveApiKeyEnv ??= hasExistingKeyEnv
            ? existingKeyEnv
            : deriveProviderKeyRef(profile.route);
      } else if (effectiveApiKeyEnv == null && hasExistingKeyEnv) {
        effectiveApiKeyEnv = existingKeyEnv;
      }

      final effectiveProfile = effectiveApiKeyEnv == profile.apiKeyEnv
          ? profile
          : ProviderProfile(
              route: profile.route,
              displayName: profile.displayName,
              api: profile.api,
              baseUrl: profile.baseUrl,
              apiKeyEnv: effectiveApiKeyEnv,
              models: profile.models,
              headers: profile.headers,
              modelOverrides: profile.modelOverrides,
              defaultContextWindow: profile.defaultContextWindow,
              defaultMaxTokens: profile.defaultMaxTokens,
              defaultInput: profile.defaultInput,
            );

      // Write provider config BEFORE persisting the API key so a rejected
      // provider definition never leaves an orphaned secret behind.
      final updated = await client.saveProvider(effectiveProfile);
      if (!ref.mounted || connGen != _connGen) return;

      if (trimmedKey != null && trimmedKey.isNotEmpty && effectiveApiKeyEnv != null) {
        await client.setProviderKey(trimmedKey, ref: effectiveApiKeyEnv);
        if (!ref.mounted || connGen != _connGen) return;
      }

      if (providersMutGen != _providersMutationGen) return;
      state = state.copyWith(
        customProviders: List<ProviderProfile>.unmodifiable(updated.profiles),
        loadingProviders: (_inFlightReads + _inFlightMutations - 1) > 0,
        clearProviderError: true,
      );
      _refreshChatModelsFallbackIfDisconnected(client);
    } on Object catch (error) {
      if (ref.mounted && connGen == _connGen && mutGen == _mutationGen) {
        state = state.copyWith(
          loadingProviders: (_inFlightReads + _inFlightMutations - 1) > 0,
          providerError: _formatError(error),
        );
      }
      rethrow;
    } finally {
      if (connGen == _connGen && _inFlightMutations > 0) {
        _inFlightMutations--;
      }
      if (ref.mounted && connGen == _connGen && !_isBusy && state.loadingProviders) {
        state = state.copyWith(loadingProviders: false);
      }
    }
  }

  Future<void> removeCustomProvider(String route) async {
    final client = ref.read(connectionProvider).client;
    if (client == null) {
      state = state.copyWith(providerError: 'Connect to a host before removing custom providers.');
      throw StateError('Connect to a host before removing custom providers.');
    }

    final connGen = _connGen;
    final mutGen = ++_mutationGen;
    final providersMutGen = ++_providersMutationGen;
    _inFlightMutations++;
    state = state.copyWith(loadingProviders: true, clearProviderError: true);
    try {
      final updated = await client.removeProvider(route);
      if (!ref.mounted || connGen != _connGen || providersMutGen != _providersMutationGen) return;
      state = state.copyWith(
        customProviders: List<ProviderProfile>.unmodifiable(updated.profiles),
        loadingProviders: (_inFlightReads + _inFlightMutations - 1) > 0,
        clearProviderError: true,
      );
      _refreshChatModelsFallbackIfDisconnected(client);
    } on Object catch (error) {
      if (ref.mounted && connGen == _connGen && mutGen == _mutationGen) {
        state = state.copyWith(
          loadingProviders: (_inFlightReads + _inFlightMutations - 1) > 0,
          providerError: _formatError(error),
        );
      }
      rethrow;
    } finally {
      if (connGen == _connGen && _inFlightMutations > 0) {
        _inFlightMutations--;
      }
      if (ref.mounted && connGen == _connGen && !_isBusy && state.loadingProviders) {
        state = state.copyWith(loadingProviders: false);
      }
    }
  }

  Future<List<DiscoveredModel>> discoverModels({
    required ProviderApi api,
    required String baseUrl,
    String? apiKey,
  }) async {
    final client = ref.read(connectionProvider).client;
    if (client == null) {
      throw StateError('Not connected to a host.');
    }
    final trimmedKey = apiKey?.trim();
    return client.discoverModels(
      api: api,
      baseUrl: baseUrl.trim(),
      apiKey: trimmedKey != null && trimmedKey.isNotEmpty ? trimmedKey : null,
    );
  }

  /// Host `$events` (`CredentialUpdatedEvent` / `SettingsUpdatedEvent`) already
  /// trigger a catalog refresh in [ChatController]; only issue a manual fallback
  /// when the mux event stream is not currently connected.
  void _refreshChatModelsFallbackIfDisconnected(DshClient client) {
    if (client.mux.state == DshConnectionState.connected) return;
    try {
      unawaited(ref.read(chatProvider.notifier).refreshModels().catchError((Object _) {}));
    } on Object {
      // Best-effort fallback only.
    }
  }

  static ThemeMode _parseThemeMode(String? raw) {
    for (final mode in ThemeMode.values) {
      if (mode.name == raw) return mode;
    }
    return ThemeMode.system;
  }

  static String _maskKey(String key) {
    if (key.length <= 8) return '••••••••';
    return '${key.substring(0, 4)}••••${key.substring(key.length - 4)}';
  }

  static String _formatError(Object error) {
    if (error is DshException) return error.message;
    return error.toString();
  }
}

final settingsProvider = NotifierProvider<SettingsController, FeatherSettingsState>(
  SettingsController.new,
);

/// Lightweight local-only [ThemeMode] notifier backed directly by
/// [SharedPreferences] so [FeatherApp] never instantiates [SettingsController]
/// (or fires remote credential/provider RPCs) on cold start.
class ThemeModeController extends Notifier<ThemeMode> {
  @override
  ThemeMode build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    return SettingsController._parseThemeMode(prefs.getString(SettingsController._themeModeKey));
  }

  void syncFromSettings(ThemeMode mode) {
    if (state == mode) return;
    state = mode;
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    if (state == mode) return;
    state = mode;
    await ref.read(sharedPreferencesProvider).setString(SettingsController._themeModeKey, mode.name);
    if (ref.read(settingsProvider.exists)) {
      await ref.read(settingsProvider.notifier).setThemeMode(mode);
    }
  }
}

final themeModeProvider = NotifierProvider<ThemeModeController, ThemeMode>(
  ThemeModeController.new,
);

/// Lightweight local-only `autoHibernate` preference notifier backed directly by
/// [SharedPreferences] so [EngineHibernateController] never instantiates
/// [SettingsController] or triggers remote provider RPCs on startup.
class AutoHibernatePreferenceController extends Notifier<bool> {
  @override
  bool build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    return prefs.getBool(SettingsController._autoHibernateKey) ?? true;
  }

  void syncFromSettings(bool enabled) {
    if (state == enabled) return;
    state = enabled;
  }
}

final autoHibernatePreferenceProvider = NotifierProvider<AutoHibernatePreferenceController, bool>(
  AutoHibernatePreferenceController.new,
);
