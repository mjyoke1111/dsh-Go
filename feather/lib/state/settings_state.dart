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

  int _generation = 0;

  @override
  FeatherSettingsState build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    final themeMode = _parseThemeMode(prefs.getString(_themeModeKey));
    final autoHibernate = prefs.getBool(_autoHibernateKey) ?? true;
    final hapticsEnabled = prefs.getBool(_hapticsKey) ?? true;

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

        _generation++;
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
        if (!ref.mounted) return;
        unawaited(refreshProviders());
      });
    }

    return FeatherSettingsState(
      themeMode: themeMode,
      autoHibernate: autoHibernate,
      hapticsEnabled: hapticsEnabled,
    );
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    if (state.themeMode == mode) return;
    state = state.copyWith(themeMode: mode);
    await ref.read(sharedPreferencesProvider).setString(_themeModeKey, mode.name);
  }

  Future<void> setAutoHibernate(bool enabled) async {
    if (state.autoHibernate == enabled) return;
    state = state.copyWith(autoHibernate: enabled);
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
    final gen = ++_generation;

    state = state.copyWith(loadingProviders: true, clearProviderError: true);
    try {
      final (credentials, providerSettings) = await (
        client.describeCredentials(const [_deepseekKeyRef]),
        client.providerSettings(),
      ).wait;
      if (!ref.mounted || gen != _generation) return;

      final deepseekStatus = credentials[_deepseekKeyRef];
      final configured = deepseekStatus?.configured == true;

      String? preview;
      if (configured) {
        preview = state.deepseekKeyPreview ??
            (deepseekStatus?.source == 'env' ? 'Configured via environment' : null);
      }

      state = state.copyWith(
        deepseekKeyConfigured: configured,
        deepseekKeyPreview: preview,
        clearDeepseekKeyPreview: !configured,
        customProviders: List<ProviderProfile>.unmodifiable(
          providerSettings?.profiles ?? const <ProviderProfile>[],
        ),
        loadingProviders: false,
        clearProviderError: true,
      );
    } on Object catch (error) {
      if (!ref.mounted || gen != _generation) return;
      state = state.copyWith(
        loadingProviders: false,
        providerError: _formatError(error),
      );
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

    final gen = ++_generation;
    state = state.copyWith(loadingProviders: true, clearProviderError: true);
    try {
      await client.setProviderKey(trimmed, ref: _deepseekKeyRef);
      if (!ref.mounted || gen != _generation) return;
      state = state.copyWith(
        deepseekKeyConfigured: true,
        deepseekKeyPreview: _maskKey(trimmed),
        loadingProviders: false,
        clearProviderError: true,
      );
      _refreshChatModelsFallbackIfDisconnected(client);
    } on Object catch (error) {
      if (ref.mounted && gen == _generation) {
        state = state.copyWith(
          loadingProviders: false,
          providerError: _formatError(error),
        );
      }
      rethrow;
    }
  }

  Future<void> clearDeepSeekApiKey() async {
    final client = ref.read(connectionProvider).client;
    if (client == null) {
      state = state.copyWith(providerError: 'Connect to a host before clearing the API key.');
      throw StateError('Connect to a host before clearing the API key.');
    }

    final gen = ++_generation;
    state = state.copyWith(loadingProviders: true, clearProviderError: true);
    try {
      await client.clearProviderKey(ref: _deepseekKeyRef);
      if (!ref.mounted || gen != _generation) return;
      state = state.copyWith(
        deepseekKeyConfigured: false,
        clearDeepseekKeyPreview: true,
        loadingProviders: false,
        clearProviderError: true,
      );
      _refreshChatModelsFallbackIfDisconnected(client);
    } on Object catch (error) {
      if (ref.mounted && gen == _generation) {
        state = state.copyWith(
          loadingProviders: false,
          providerError: _formatError(error),
        );
      }
      rethrow;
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

    final gen = ++_generation;
    state = state.copyWith(loadingProviders: true, clearProviderError: true);
    try {
      var effectiveProfile = profile;
      final trimmedKey = apiKey?.trim();
      if (trimmedKey != null && trimmedKey.isNotEmpty) {
        final keyRef = (profile.apiKeyEnv != null && profile.apiKeyEnv!.trim().isNotEmpty)
            ? profile.apiKeyEnv!.trim()
            : deriveProviderKeyRef(profile.route);
        await client.setProviderKey(trimmedKey, ref: keyRef);
        if (!ref.mounted || gen != _generation) return;
        if (profile.apiKeyEnv != keyRef) {
          effectiveProfile = ProviderProfile(
            route: profile.route,
            displayName: profile.displayName,
            api: profile.api,
            baseUrl: profile.baseUrl,
            apiKeyEnv: keyRef,
            models: profile.models,
            headers: profile.headers,
            modelOverrides: profile.modelOverrides,
            defaultContextWindow: profile.defaultContextWindow,
            defaultMaxTokens: profile.defaultMaxTokens,
            defaultInput: profile.defaultInput,
          );
        }
      }

      final updated = await client.saveProvider(effectiveProfile);
      if (!ref.mounted || gen != _generation) return;
      state = state.copyWith(
        customProviders: List<ProviderProfile>.unmodifiable(updated.profiles),
        loadingProviders: false,
        clearProviderError: true,
      );
      _refreshChatModelsFallbackIfDisconnected(client);
    } on Object catch (error) {
      if (ref.mounted && gen == _generation) {
        state = state.copyWith(
          loadingProviders: false,
          providerError: _formatError(error),
        );
      }
      rethrow;
    }
  }

  Future<void> removeCustomProvider(String route) async {
    final client = ref.read(connectionProvider).client;
    if (client == null) {
      state = state.copyWith(providerError: 'Connect to a host before removing custom providers.');
      throw StateError('Connect to a host before removing custom providers.');
    }

    final gen = ++_generation;
    state = state.copyWith(loadingProviders: true, clearProviderError: true);
    try {
      final updated = await client.removeProvider(route);
      if (!ref.mounted || gen != _generation) return;
      state = state.copyWith(
        customProviders: List<ProviderProfile>.unmodifiable(updated.profiles),
        loadingProviders: false,
        clearProviderError: true,
      );
      _refreshChatModelsFallbackIfDisconnected(client);
    } on Object catch (error) {
      if (ref.mounted && gen == _generation) {
        state = state.copyWith(
          loadingProviders: false,
          providerError: _formatError(error),
        );
      }
      rethrow;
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
