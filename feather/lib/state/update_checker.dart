import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/feather_platform.dart';
import 'shared_prefs_provider.dart';

const String kFeatherAppVersion = '3.0.0';
const String kFeatherReleasesApiUrl =
    'https://api.github.com/repos/mjyoke1111/dsh-Go/releases?per_page=30';
const String kFeatherReleasesWebUrl =
    'https://github.com/mjyoke1111/dsh-Go/releases';

final RegExp _semverTagPattern = RegExp(
  r'^v(\d+\.\d+\.\d+(?:-(?:alpha|beta|rc)\.\d+)?)$',
);
final RegExp _legacyFeatherTagPattern = RegExp(
  r'^v(\d+\.\d+\.\d+-feather(?:\.[A-Za-z0-9-]+)*)$',
);

/// Metadata about the latest published DSH Feather release on GitHub.
class FeatherUpdateInfo {
  const FeatherUpdateInfo({
    required this.currentVersion,
    required this.latestTag,
    required this.latestVersion,
    required this.updateAvailable,
    required this.releaseUrl,
    this.apkDownloadUrl,
    this.apkSizeBytes,
    this.downloadUrl,
    this.downloadSizeBytes,
    this.downloadLabel,
  });

  final String currentVersion;
  final String latestTag;
  final String latestVersion;
  final bool updateAvailable;
  final String releaseUrl;
  final String? apkDownloadUrl;
  final int? apkSizeBytes;
  final String? downloadUrl;
  final int? downloadSizeBytes;
  final String? downloadLabel;

  Map<String, Object?> toJson() => {
    'currentVersion': currentVersion,
    'latestTag': latestTag,
    'latestVersion': latestVersion,
    'updateAvailable': updateAvailable,
    'releaseUrl': releaseUrl,
    if (apkDownloadUrl != null) 'apkDownloadUrl': apkDownloadUrl,
    if (apkSizeBytes != null) 'apkSizeBytes': apkSizeBytes,
    if (downloadUrl != null) 'downloadUrl': downloadUrl,
    if (downloadSizeBytes != null) 'downloadSizeBytes': downloadSizeBytes,
    if (downloadLabel != null) 'downloadLabel': downloadLabel,
  };

  static FeatherUpdateInfo? fromJson(
    Object? raw, {
    String currentVersion = kFeatherAppVersion,
  }) {
    if (raw is! Map<Object?, Object?>) return null;
    final latestTag = raw['latestTag'];
    final latestVersion = raw['latestVersion'];
    final releaseUrl = raw['releaseUrl'];
    if (latestTag is! String ||
        latestTag.isEmpty ||
        latestVersion is! String ||
        latestVersion.isEmpty ||
        releaseUrl is! String ||
        releaseUrl.isEmpty) {
      return null;
    }
    final apkUrl = raw['apkDownloadUrl'];
    final apkSize = raw['apkSizeBytes'];
    final dlUrl = raw['downloadUrl'];
    final dlSize = raw['downloadSizeBytes'];
    final dlLabel = raw['downloadLabel'];
    return FeatherUpdateInfo(
      currentVersion: currentVersion,
      latestTag: latestTag,
      latestVersion: latestVersion,
      updateAvailable: compareSemver(latestVersion, currentVersion) > 0,
      releaseUrl: releaseUrl,
      apkDownloadUrl: apkUrl is String && apkUrl.isNotEmpty ? apkUrl : null,
      apkSizeBytes: apkSize is num && apkSize >= 0 ? apkSize.toInt() : null,
      downloadUrl: dlUrl is String && dlUrl.isNotEmpty ? dlUrl : null,
      downloadSizeBytes: dlSize is num && dlSize >= 0 ? dlSize.toInt() : null,
      downloadLabel: dlLabel is String && dlLabel.isNotEmpty ? dlLabel : null,
    );
  }
}

/// Reactive state exposed by [updateCheckerProvider].
class UpdateCheckerState {
  const UpdateCheckerState({
    this.checking = false,
    this.info,
    this.error,
    this.checkedAt,
  });

  final bool checking;
  final FeatherUpdateInfo? info;
  final String? error;
  final DateTime? checkedAt;

  UpdateCheckerState copyWith({
    bool? checking,
    FeatherUpdateInfo? info,
    bool clearInfo = false,
    String? error,
    bool clearError = false,
    DateTime? checkedAt,
    bool clearCheckedAt = false,
  }) {
    return UpdateCheckerState(
      checking: checking ?? this.checking,
      info: clearInfo ? null : (info ?? this.info),
      error: clearError ? null : (error ?? this.error),
      checkedAt: clearCheckedAt ? null : (checkedAt ?? this.checkedAt),
    );
  }
}

/// Riverpod controller caching GitHub release checks with ETag (`If-None-Match`
/// / `304 Not Modified`), a 6-hour TTL in [SharedPreferences], `X-RateLimit-Reset`
/// backoff, and in-flight Future coalescing.
class UpdateCheckerController extends Notifier<UpdateCheckerState> {
  static const String cachePrefsKey = 'feather.update_cache.v1';
  static const Duration cacheTtl = Duration(hours: 6);
  static const Duration requestTimeout = Duration(seconds: 10);

  Future<void>? _inFlight;

  @override
  UpdateCheckerState build() {
    final cached = _readCache();
    return UpdateCheckerState(
      info: cached.info,
      checkedAt: cached.checkedAt,
    );
  }

  /// Checks GitHub Releases for a newer Feather version.
  ///
  /// Concurrent calls share the same in-flight Future. Unless [force] is `true`,
  /// cached results younger than 6 hours are returned without network I/O and
  /// active GitHub rate-limit cooldowns are respected.
  Future<void> check({bool force = false}) {
    final existing = _inFlight;
    if (existing != null) return existing;

    final future = _runCheck(force: force);
    _inFlight = future;
    return future.whenComplete(() {
      if (identical(_inFlight, future)) {
        _inFlight = null;
      }
    });
  }

  Future<void> _runCheck({required bool force}) async {
    final now = DateTime.now();
    final cached = _readCache();

    if (!force &&
        cached.rateLimitResetAt != null &&
        now.isBefore(cached.rateLimitResetAt!)) {
      final remainingMins = cached.rateLimitResetAt!.difference(now).inMinutes.clamp(1, 120);
      state = state.copyWith(
        checking: false,
        info: cached.info,
        checkedAt: cached.checkedAt,
        error: cached.info != null
            ? null
            : 'GitHub API rate limit resets in ~$remainingMins min.',
        clearError: cached.info != null,
      );
      return;
    }

    if (!force &&
        cached.info != null &&
        cached.checkedAt != null &&
        now.difference(cached.checkedAt!) < cacheTtl) {
      state = UpdateCheckerState(
        checking: false,
        info: cached.info,
        checkedAt: cached.checkedAt,
      );
      return;
    }

    state = state.copyWith(checking: true, clearError: true);

    final client = HttpClient()
      ..connectionTimeout = requestTimeout
      ..autoUncompress = true;
    final stopwatch = Stopwatch()..start();

    Duration remaining() {
      final left = requestTimeout - stopwatch.elapsed;
      return left.isNegative ? Duration.zero : left;
    }

    try {
      final uri = Uri.parse(kFeatherReleasesApiUrl);
      final request = await client.getUrl(uri).timeout(remaining());
      request.headers.set(HttpHeaders.userAgentHeader, 'DSH-Feather/$kFeatherAppVersion');
      request.headers.set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      if (cached.etag != null && cached.etag!.isNotEmpty && cached.info != null) {
        request.headers.set(HttpHeaders.ifNoneMatchHeader, cached.etag!);
      }

      final response = await request.close().timeout(remaining());
      final responseEtag = response.headers.value(HttpHeaders.etagHeader)?.trim();
      final checkedNow = DateTime.now();

      if (response.statusCode == HttpStatus.notModified && cached.info != null) {
        await response.drain<void>().timeout(remaining());
        if (!ref.mounted) return;
        await _writeCache(
          info: cached.info!,
          etag: (responseEtag != null && responseEtag.isNotEmpty) ? responseEtag : cached.etag,
          checkedAt: checkedNow,
        );
        if (!ref.mounted) return;
        state = UpdateCheckerState(
          checking: false,
          info: cached.info,
          checkedAt: checkedNow,
        );
        return;
      }

      final body = await response
          .transform(const Utf8Decoder(allowMalformed: true))
          .join()
          .timeout(remaining());
      if (!ref.mounted) return;

      final remainingHeader = response.headers.value('x-ratelimit-remaining')?.trim();
      final isRateLimited =
          response.statusCode == HttpStatus.tooManyRequests ||
          (response.statusCode == HttpStatus.forbidden && remainingHeader == '0');
      if (isRateLimited) {
        final resetHeader = response.headers.value('x-ratelimit-reset')?.trim();
        final resetEpochSec = resetHeader != null ? int.tryParse(resetHeader) : null;
        final minReset = checkedNow.add(const Duration(minutes: 1));
        final maxReset = checkedNow.add(const Duration(hours: 2));
        final DateTime resetAt;
        if (resetEpochSec != null && resetEpochSec > 0) {
          final parsedReset = DateTime.fromMillisecondsSinceEpoch(
            resetEpochSec * 1000,
            isUtc: true,
          ).toLocal();
          if (!parsedReset.isAfter(checkedNow)) {
            resetAt = minReset;
          } else if (parsedReset.isAfter(maxReset)) {
            resetAt = maxReset;
          } else {
            resetAt = parsedReset;
          }
        } else {
          resetAt = checkedNow.add(const Duration(minutes: 15));
        }
        await _writeRateLimitReset(cached, resetAt);
        if (!ref.mounted) return;
        final waitMins = resetAt.difference(checkedNow).inMinutes.clamp(1, 120);
        state = state.copyWith(
          checking: false,
          error: 'GitHub API rate limit exceeded. Try again in ~$waitMins min.',
        );
        return;
      }

      if (response.statusCode != HttpStatus.ok) {
        state = state.copyWith(
          checking: false,
          error: 'GitHub releases check failed (HTTP ${response.statusCode})',
        );
        return;
      }

      final decoded = jsonDecode(body);
      if (decoded is! List<Object?>) {
        state = state.copyWith(
          checking: false,
          error: 'Unexpected GitHub releases response format.',
        );
        return;
      }

      final latest = parseLatestFeatherRelease(
        decoded,
        currentVersion: kFeatherAppVersion,
        platform: ref.read(featherPlatformProvider),
      );
      if (latest == null) {
        state = state.copyWith(
          checking: false,
          error: 'No DSH Feather releases found.',
        );
        return;
      }

      await _writeCache(
        info: latest,
        etag: responseEtag,
        checkedAt: checkedNow,
      );
      if (!ref.mounted) return;
      state = UpdateCheckerState(
        checking: false,
        info: latest,
        checkedAt: checkedNow,
      );
    } on Object catch (error) {
      if (!ref.mounted) return;
      state = state.copyWith(
        checking: false,
        error: _formatUpdateError(error),
      );
    } finally {
      stopwatch.stop();
      client.close(force: true);
    }
  }

  SharedPreferences? _tryReadPrefs() {
    try {
      return ref.read(sharedPreferencesProvider);
    } on Object {
      return null;
    }
  }

  ({
    FeatherUpdateInfo? info,
    String? etag,
    DateTime? checkedAt,
    DateTime? rateLimitResetAt,
  }) _readCache() {
    final prefs = _tryReadPrefs();
    final raw = prefs?.getString(cachePrefsKey);
    if (raw == null || raw.isEmpty) {
      return (info: null, etag: null, checkedAt: null, rateLimitResetAt: null);
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<Object?, Object?>) {
        return (info: null, etag: null, checkedAt: null, rateLimitResetAt: null);
      }
      final info = FeatherUpdateInfo.fromJson(decoded['info'], currentVersion: kFeatherAppVersion);
      final etag = decoded['etag'] is String ? decoded['etag'] as String : null;
      final checkedAtMs = decoded['checkedAtMs'];
      final rateLimitResetMs = decoded['rateLimitResetMs'];
      return (
        info: info,
        etag: etag,
        checkedAt: checkedAtMs is num ? DateTime.fromMillisecondsSinceEpoch(checkedAtMs.toInt()) : null,
        rateLimitResetAt: rateLimitResetMs is num
            ? DateTime.fromMillisecondsSinceEpoch(rateLimitResetMs.toInt())
            : null,
      );
    } on Object {
      return (info: null, etag: null, checkedAt: null, rateLimitResetAt: null);
    }
  }

  Future<void> _writeCache({
    required FeatherUpdateInfo info,
    String? etag,
    required DateTime checkedAt,
  }) async {
    final prefs = _tryReadPrefs();
    if (prefs == null) return;
    final payload = <String, Object?>{
      'v': 1,
      'checkedAtMs': checkedAt.millisecondsSinceEpoch,
      if (etag != null && etag.isNotEmpty) 'etag': etag,
      'info': info.toJson(),
    };
    try {
      await prefs.setString(cachePrefsKey, jsonEncode(payload));
    } on Object {
      // Best-effort cache write.
    }
  }

  Future<void> _writeRateLimitReset(
    ({
      FeatherUpdateInfo? info,
      String? etag,
      DateTime? checkedAt,
      DateTime? rateLimitResetAt,
    }) existing,
    DateTime resetAt,
  ) async {
    final prefs = _tryReadPrefs();
    if (prefs == null) return;
    final payload = <String, Object?>{
      'v': 1,
      'rateLimitResetMs': resetAt.millisecondsSinceEpoch,
      if (existing.checkedAt != null) 'checkedAtMs': existing.checkedAt!.millisecondsSinceEpoch,
      if (existing.etag != null && existing.etag!.isNotEmpty) 'etag': existing.etag,
      if (existing.info != null) 'info': existing.info!.toJson(),
    };
    try {
      await prefs.setString(cachePrefsKey, jsonEncode(payload));
    } on Object {
      // Best-effort cache write.
    }
  }

  static String _formatUpdateError(Object error) {
    if (error is HttpException) return error.message;
    if (error is FormatException) return error.message;
    if (error is TimeoutException) return 'Update check timed out.';
    return error.toString();
  }
}

final updateCheckerProvider = NotifierProvider<UpdateCheckerController, UpdateCheckerState>(
  UpdateCheckerController.new,
);

/// Compares two semantic version strings (`major.minor.patch`, optional leading `v`,
/// optional `-prerelease`, ignoring `+build` metadata).
///
/// Returns a negative integer if [a] < [b], `0` if equal, or a positive integer if [a] > [b].
int compareSemver(String a, String b) {
  final parsedA = _parseSemver(a);
  final parsedB = _parseSemver(b);

  for (var i = 0; i < 3; i++) {
    final diff = parsedA.core[i].compareTo(parsedB.core[i]);
    if (diff != 0) return diff;
  }

  final preA = parsedA.prerelease;
  final preB = parsedB.prerelease;
  if (preA.isEmpty && preB.isEmpty) return 0;
  if (preA.isEmpty) return 1;
  if (preB.isEmpty) return -1;

  final len = preA.length < preB.length ? preA.length : preB.length;
  for (var i = 0; i < len; i++) {
    final idA = preA[i];
    final idB = preB[i];
    final numA = int.tryParse(idA);
    final numB = int.tryParse(idB);
    final int diff;
    if (numA != null && numB != null) {
      diff = numA.compareTo(numB);
    } else if (numA != null) {
      diff = -1;
    } else if (numB != null) {
      diff = 1;
    } else {
      diff = idA.compareTo(idB);
    }
    if (diff != 0) return diff;
  }
  return preA.length.compareTo(preB.length);
}

/// Parses a GitHub `/releases` JSON array and selects the highest-semver non-draft
/// DSH Feather v2+ release (clean SemVer 2.0.0 tags like `v2.1.0` or `v2.3.0-rc.1`,
/// plus legacy `v2.0.0-feather.<sha>` tags).
///
/// By default, prereleases are excluded unless [includePrereleases] is `true`
/// (automatically enabled when [currentVersion] itself is a prerelease).
/// Ties are broken by first occurrence in GitHub's newest-first ordering.
FeatherUpdateInfo? parseLatestFeatherRelease(
  List<Object?> releasesJson, {
  String currentVersion = kFeatherAppVersion,
  bool? includePrereleases,
  FeatherPlatform? platform,
}) {
  final allowPrereleases = includePrereleases ?? currentVersion.contains('-');
  final targetPlatform = platform ?? FeatherPlatform.detect();
  FeatherUpdateInfo? best;

  for (final entry in releasesJson) {
    if (entry is! Map<Object?, Object?>) continue;
    if (entry['draft'] == true) continue;

    final rawTag = entry['tag_name'];
    if (rawTag is! String) continue;
    final tag = rawTag.trim();
    final match = _semverTagPattern.firstMatch(tag) ?? _legacyFeatherTagPattern.firstMatch(tag);
    if (match == null) continue;

    final version = match.group(1)!;
    final parsed = _parseSemver(version);
    // DSH Feather clean-slate releases start at v2.0.0; ignore v1.x legacy app/ tags.
    if (parsed.core[0] < 2) continue;

    final isPrerelease = entry['prerelease'] == true || parsed.prerelease.isNotEmpty;
    if (isPrerelease && !allowPrereleases) continue;

    if (best != null && compareSemver(version, best.latestVersion) <= 0) {
      continue;
    }

    final rawHtmlUrl = entry['html_url'];
    final releaseUrl = rawHtmlUrl is String && rawHtmlUrl.trim().isNotEmpty
        ? rawHtmlUrl.trim()
        : kFeatherReleasesWebUrl;
    final assets = entry['assets'];
    final apk = _selectApkAsset(assets);
    final platformAsset = _selectPlatformAsset(assets, targetPlatform);

    best = FeatherUpdateInfo(
      currentVersion: currentVersion,
      latestTag: tag,
      latestVersion: version,
      updateAvailable: compareSemver(version, currentVersion) > 0,
      releaseUrl: releaseUrl,
      apkDownloadUrl: apk?.downloadUrl,
      apkSizeBytes: apk?.sizeBytes,
      downloadUrl: platformAsset?.downloadUrl,
      downloadSizeBytes: platformAsset?.sizeBytes,
      downloadLabel: platformAsset?.label,
    );
  }

  return best;
}

/// Queries GitHub Releases for the latest published DSH Feather build.
Future<FeatherUpdateInfo> checkForFeatherUpdates({
  String currentVersion = kFeatherAppVersion,
  Duration timeout = const Duration(seconds: 10),
  FeatherPlatform? platform,
}) async {
  final client = HttpClient()
    ..connectionTimeout = timeout
    ..autoUncompress = true;
  final stopwatch = Stopwatch()..start();

  Duration remaining() {
    final left = timeout - stopwatch.elapsed;
    return left.isNegative ? Duration.zero : left;
  }

  try {
    final uri = Uri.parse(kFeatherReleasesApiUrl);
    final request = await client.getUrl(uri).timeout(remaining());
    request.headers.set(HttpHeaders.userAgentHeader, 'DSH-Feather/$currentVersion');
    request.headers.set(HttpHeaders.acceptHeader, 'application/vnd.github+json');

    final response = await request.close().timeout(remaining());
    final body = await response
        .transform(const Utf8Decoder(allowMalformed: true))
        .join()
        .timeout(remaining());

    if (response.statusCode != HttpStatus.ok) {
      final remainingHeader = response.headers.value('x-ratelimit-remaining')?.trim();
      final isRateLimited =
          response.statusCode == HttpStatus.tooManyRequests ||
          (response.statusCode == HttpStatus.forbidden && remainingHeader == '0');
      if (isRateLimited) {
        throw HttpException(
          'GitHub API rate limit exceeded (HTTP ${response.statusCode})',
          uri: uri,
        );
      }
      throw HttpException(
        'GitHub releases check failed (HTTP ${response.statusCode})',
        uri: uri,
      );
    }

    final decoded = jsonDecode(body);
    if (decoded is! List<Object?>) {
      throw const FormatException('Unexpected GitHub releases response format.');
    }

    final latest = parseLatestFeatherRelease(
      decoded,
      currentVersion: currentVersion,
      platform: platform,
    );
    if (latest == null) {
      throw const FormatException('No DSH Feather releases found.');
    }
    return latest;
  } finally {
    stopwatch.stop();
    client.close(force: true);
  }
}

({List<int> core, List<String> prerelease}) _parseSemver(String raw) {
  var value = raw.trim();
  if (value.startsWith('v') || value.startsWith('V')) {
    value = value.substring(1);
  }
  final plusIndex = value.indexOf('+');
  if (plusIndex >= 0) {
    value = value.substring(0, plusIndex);
  }

  var corePart = value;
  var prerelease = const <String>[];
  final dashIndex = value.indexOf('-');
  if (dashIndex >= 0) {
    corePart = value.substring(0, dashIndex);
    final preRaw = value.substring(dashIndex + 1).trim();
    if (preRaw.isNotEmpty) {
      prerelease = preRaw.split('.');
    }
  }

  final segments = corePart.split('.');
  final core = <int>[0, 0, 0];
  for (var i = 0; i < 3 && i < segments.length; i++) {
    core[i] = int.tryParse(segments[i].trim()) ?? 0;
  }
  return (core: core, prerelease: prerelease);
}

({String downloadUrl, int? sizeBytes})? _selectApkAsset(Object? rawAssets) {
  if (rawAssets is! List<Object?>) return null;

  ({String downloadUrl, int? sizeBytes})? fallbackApk;
  ({String downloadUrl, int? sizeBytes})? arm64Apk;

  for (final asset in rawAssets) {
    if (asset is! Map<Object?, Object?>) continue;
    final rawName = asset['name'];
    final rawUrl = asset['browser_download_url'];
    if (rawUrl is! String || rawUrl.trim().isEmpty) continue;

    final name = rawName is String ? rawName.trim().toLowerCase() : '';
    final url = rawUrl.trim();
    final isApk = name.endsWith('.apk') || url.toLowerCase().endsWith('.apk');
    if (!isApk) continue;

    final rawSize = asset['size'];
    final sizeBytes = rawSize is num && rawSize >= 0 ? rawSize.toInt() : null;
    final info = (downloadUrl: url, sizeBytes: sizeBytes);

    if (name.contains('feather') && name.contains('arm64')) {
      return info;
    }
    if (name.contains('arm64')) {
      arm64Apk ??= info;
    }
    fallbackApk ??= info;
  }

  return arm64Apk ?? fallbackApk;
}

({String downloadUrl, int? sizeBytes, String label})? _selectPlatformAsset(
  Object? rawAssets,
  FeatherPlatform platform,
) {
  switch (platform.os) {
    case FeatherHostOs.android:
      final apk = _selectApkAsset(rawAssets);
      if (apk == null) return null;
      return (
        downloadUrl: apk.downloadUrl,
        sizeBytes: apk.sizeBytes,
        label: 'Download Android APK',
      );
    case FeatherHostOs.linux:
      return _selectAssetByMatcher(
        rawAssets,
        label: 'Download Linux Archive',
        score: (name, url) {
          final isTarGz = name.endsWith('.tar.gz') || url.endsWith('.tar.gz');
          final isAppImage = name.endsWith('.appimage') || url.endsWith('.appimage');
          if (!isTarGz && !isAppImage) return 0;
          if (name.contains('macos') || name.contains('darwin') || name.contains('windows')) return 0;
          if (name.contains('linux') && name.contains('feather') && isTarGz) return 4;
          if (name.contains('linux') && isTarGz) return 3;
          if (name.contains('linux') && isAppImage) return 2;
          if (name.contains('feather') && isTarGz) return 1;
          return 0;
        },
      );
    case FeatherHostOs.macos:
      return _selectAssetByMatcher(
        rawAssets,
        score: (name, url) {
          final isDmg = name.endsWith('.dmg') || url.endsWith('.dmg');
          final isZip = name.endsWith('.zip') || url.endsWith('.zip');
          if (!isDmg && !isZip) return 0;
          if (name.contains('windows') || name.contains('linux') || name.contains('ios') || name.contains('android')) {
            return 0;
          }
          final isMacNamed = name.contains('macos') || name.contains('darwin') || name.contains('mac');
          if (isDmg && isMacNamed) return 4;
          if (isDmg) return 3;
          if (isZip && isMacNamed && name.contains('feather')) return 2;
          if (isZip && isMacNamed) return 1;
          return 0;
        },
        labelFor: (name) => name.endsWith('.dmg') ? 'Download macOS Installer' : 'Download macOS Archive',
      );
    case FeatherHostOs.windows:
      return _selectAssetByMatcher(
        rawAssets,
        label: 'Download Windows Archive',
        score: (name, url) {
          final isZip = name.endsWith('.zip') || url.endsWith('.zip');
          final isExe = name.endsWith('.exe') || url.endsWith('.exe');
          final isMsix = name.endsWith('.msix') || url.endsWith('.msix');
          if (!isZip && !isExe && !isMsix) return 0;
          if (name.contains('macos') ||
              name.contains('darwin') ||
              name.contains('linux') ||
              name.contains('ios') ||
              name.contains('android')) {
            return 0;
          }
          final isWinNamed = name.contains('windows') || name.contains('win64') || name.contains('win-');
          if (isZip && isWinNamed && name.contains('feather')) return 4;
          if (isZip && isWinNamed) return 3;
          if ((isMsix || isExe) && isWinNamed) return 2;
          if (isZip && name.contains('feather')) return 1;
          return 0;
        },
      );
    case FeatherHostOs.ios:
    case FeatherHostOs.other:
      return null;
  }
}

({String downloadUrl, int? sizeBytes, String label})? _selectAssetByMatcher(
  Object? rawAssets, {
  required int Function(String lowerName, String lowerUrl) score,
  String? label,
  String Function(String lowerName)? labelFor,
}) {
  if (rawAssets is! List<Object?>) return null;
  var bestScore = 0;
  ({String downloadUrl, int? sizeBytes, String label})? best;

  for (final asset in rawAssets) {
    if (asset is! Map<Object?, Object?>) continue;
    final rawName = asset['name'];
    final rawUrl = asset['browser_download_url'];
    if (rawUrl is! String || rawUrl.trim().isEmpty) continue;
    final name = rawName is String ? rawName.trim().toLowerCase() : '';
    final url = rawUrl.trim();
    final assetScore = score(name, url.toLowerCase());
    if (assetScore <= bestScore) continue;
    final rawSize = asset['size'];
    final sizeBytes = rawSize is num && rawSize >= 0 ? rawSize.toInt() : null;
    bestScore = assetScore;
    best = (
      downloadUrl: url,
      sizeBytes: sizeBytes,
      label: labelFor != null ? labelFor(name) : (label ?? 'Download Update'),
    );
  }
  return best;
}
