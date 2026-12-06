import 'dart:convert';
import 'dart:io';

const String kFeatherAppVersion = '2.2.0';
const String kFeatherReleasesApiUrl =
    'https://api.github.com/repos/mjyoke1111/dsh-Go/releases?per_page=10';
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
  });

  final String currentVersion;
  final String latestTag;
  final String latestVersion;
  final bool updateAvailable;
  final String releaseUrl;
  final String? apkDownloadUrl;
  final int? apkSizeBytes;
}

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
/// DSH Feather v2+ release (clean SemVer 2.0.0 tags like `v2.1.0` or `v2.2.0-rc.1`,
/// plus legacy `v2.0.0-feather.<sha>` tags).
///
/// By default, prereleases are excluded unless [includePrereleases] is `true`
/// (automatically enabled when [currentVersion] itself is a prerelease).
/// Ties are broken by first occurrence in GitHub's newest-first ordering.
FeatherUpdateInfo? parseLatestFeatherRelease(
  List<Object?> releasesJson, {
  String currentVersion = kFeatherAppVersion,
  bool? includePrereleases,
}) {
  final allowPrereleases = includePrereleases ?? currentVersion.contains('-');
  FeatherUpdateInfo? best;

  for (final entry in releasesJson) {
    if (entry is! Map) continue;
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
    final apk = _selectApkAsset(entry['assets']);

    best = FeatherUpdateInfo(
      currentVersion: currentVersion,
      latestTag: tag,
      latestVersion: version,
      updateAvailable: compareSemver(version, currentVersion) > 0,
      releaseUrl: releaseUrl,
      apkDownloadUrl: apk?.downloadUrl,
      apkSizeBytes: apk?.sizeBytes,
    );
  }

  return best;
}

/// Queries GitHub Releases for the latest published DSH Feather build.
Future<FeatherUpdateInfo> checkForFeatherUpdates({
  String currentVersion = kFeatherAppVersion,
  Duration timeout = const Duration(seconds: 10),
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
      if (response.statusCode == HttpStatus.forbidden) {
        throw HttpException('GitHub API rate limit exceeded (HTTP 403)', uri: uri);
      }
      throw HttpException(
        'GitHub releases check failed (HTTP ${response.statusCode})',
        uri: uri,
      );
    }

    final decoded = jsonDecode(body);
    if (decoded is! List) {
      throw const FormatException('Unexpected GitHub releases response format.');
    }

    final latest = parseLatestFeatherRelease(
      decoded.cast<Object?>(),
      currentVersion: currentVersion,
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
  if (rawAssets is! List) return null;

  ({String downloadUrl, int? sizeBytes})? fallbackApk;
  ({String downloadUrl, int? sizeBytes})? arm64Apk;

  for (final asset in rawAssets) {
    if (asset is! Map) continue;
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
