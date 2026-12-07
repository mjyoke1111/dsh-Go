import 'package:dsh_client/dsh_client.dart';

import '../state/hosts_state.dart';

/// Resolved direct-HTTP server base URI and optional launch token.
class DirectHttpEndpoint {
  const DirectHttpEndpoint({
    required this.baseUri,
    this.token,
  });

  final Uri baseUri;
  final String? token;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DirectHttpEndpoint &&
          other.baseUri == baseUri &&
          other.token == token;

  @override
  int get hashCode => Object.hash(baseUri, token);

  @override
  String toString() =>
      'DirectHttpEndpoint(baseUri: $baseUri, hasToken: ${token != null && token!.isNotEmpty})';
}

/// Extracts and trims a launch token from either a full `dsh web` launch URL
/// (`http://host:port/?token=...`) or a bare token string.
String? extractLaunchToken(String? rawUrl) {
  final trimmed = rawUrl?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;

  final launch = DshLaunchUrl.tryParse(trimmed);
  if (launch != null) {
    final token = launch.token.trim();
    return token.isNotEmpty ? token : null;
  }

  if (trimmed.contains('://')) {
    final uri = Uri.tryParse(trimmed);
    if (uri != null) {
      final queryToken = _extractQueryToken(uri);
      if (queryToken != null) return queryToken;
    }
  }

  return trimmed;
}

/// Resolves and validates a [HostProfile]'s direct HTTP target and launch token.
///
/// Enforces `http`/`https` scheme, non-empty host, valid TCP port (`1..65535`),
/// and consistent `?token=` trimming across both live connections and host probes.
DirectHttpEndpoint resolveDirectHttpEndpoint(
  HostProfile host, {
  bool requireToken = true,
}) {
  final rawUrl = host.url?.trim() ?? '';
  if (rawUrl.isEmpty) {
    throw const FormatException('Server URL is required.');
  }

  final explicitToken = extractLaunchToken(host.token);
  final parsedLaunch = DshLaunchUrl.tryParse(rawUrl);
  if (parsedLaunch != null) {
    final base = parsedLaunch.baseUri;
    if ((base.scheme != 'http' && base.scheme != 'https') ||
        base.host.isEmpty ||
        base.port < 1 ||
        base.port > 65535) {
      throw const FormatException('Enter a valid http:// or https:// URL.');
    }
    final launchToken = parsedLaunch.token.trim();
    final token = (explicitToken != null && explicitToken.isNotEmpty)
        ? explicitToken
        : (launchToken.isNotEmpty ? launchToken : null);
    if (requireToken && (token == null || token.isEmpty)) {
      throw const FormatException('Launch token is required (copy the full dsh web URL or token).');
    }
    return DirectHttpEndpoint(baseUri: base, token: token);
  }

  final candidate = rawUrl.contains('://') ? rawUrl : 'http://$rawUrl';
  final uri = Uri.tryParse(candidate);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty ||
      (uri.hasPort && (uri.port < 1 || uri.port > 65535))) {
    throw const FormatException('Enter a valid http:// or https:// URL.');
  }

  final queryToken = _extractQueryToken(uri);
  final token = explicitToken ?? queryToken;
  if (requireToken && (token == null || token.isEmpty)) {
    throw const FormatException('Launch token is required (copy the full dsh web URL or token).');
  }

  final cleanUri = Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80),
    path: uri.path == '/' ? '' : uri.path,
  );
  return DirectHttpEndpoint(baseUri: cleanUri, token: token);
}

/// Extracts a concise human-readable error message for Feather UI & state layers.
String formatFeatherError(Object error) {
  if (error is DshException) return error.message;
  if (error is FormatException) return error.message;
  if (error is StateError) return error.message;
  return error.toString();
}

String? _extractQueryToken(Uri uri) {
  for (final entry in uri.queryParametersAll.entries) {
    if (entry.key.toLowerCase() != 'token') continue;
    for (final value in entry.value) {
      final trimmed = value.trim();
      if (trimmed.isNotEmpty) return trimmed;
    }
  }
  return null;
}
