import 'dart:collection';
import 'dart:typed_data';

import 'package:flutter/scheduler.dart';

/// Immutable redacted crash/error record stored in [FeatherCrashLog].
class FeatherCrashEntry {
  const FeatherCrashEntry({
    required this.timestamp,
    required this.source,
    required this.message,
    this.stackPreview,
  });

  final DateTime timestamp;
  final String source;
  final String message;
  final String? stackPreview;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FeatherCrashEntry &&
          other.timestamp == timestamp &&
          other.source == source &&
          other.message == message &&
          other.stackPreview == stackPreview;

  @override
  int get hashCode => Object.hash(timestamp, source, message, stackPreview);

  @override
  String toString() =>
      'FeatherCrashEntry(timestamp: ${timestamp.toUtc().toIso8601String()}, '
      'source: $source, message: $message)';
}

/// Bounded in-memory ring buffer of recent redacted runtime/Flutter errors.
///
/// Entries are stored newest-first (`entries.first` is the most recent error)
/// and capped at [maxEntries] (20). All recorded messages and stack previews
/// pass through [redact] before storage so secrets are never retained.
abstract final class FeatherCrashLog {
  static const int maxEntries = 20;
  static const int _maxMessageChars = 1024;
  static const int _maxStackLines = 8;
  static const int _maxStackChars = 800;

  static final ListQueue<FeatherCrashEntry> _buffer = ListQueue<FeatherCrashEntry>();
  static List<FeatherCrashEntry>? _cachedEntries;

  // PEM private key blocks (complete or truncated).
  static final RegExp _pemBlockPattern = RegExp(
    r'-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----',
    caseSensitive: false,
  );
  static final RegExp _pemTruncatedPattern = RegExp(
    r'-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*',
    caseSensitive: false,
  );

  // URL basic-auth credentials (`scheme://user:pass@host`).
  static final RegExp _urlCredentialsPattern = RegExp(
    r'\b((?:https?|wss?|ssh|ftp)://)([^:/@\s]+):([^@/\s]+)@',
    caseSensitive: false,
  );

  // HTTP Authorization schemes (`Bearer ...`, `Basic ...`).
  static final RegExp _bearerBasicPattern = RegExp(
    r'\b(Bearer|Basic)\s+(?!\[REDACTED\b)[A-Za-z0-9\-._~+/=]{4,}',
    caseSensitive: false,
  );

  // Well-known secret token formats (`sk-...`, GitHub/GitLab/HF/npm/Gemini/AWS/JWT, DSH auth cookies, Keystore blobs).
  static final RegExp _skKeyPattern = RegExp(r'\bsk-[A-Za-z0-9_\-]{6,}');
  static final RegExp _githubTokenPattern = RegExp(
    r'\b(?:gh[pousr]_[A-Za-z0-9_]{8,}|github_pat_[A-Za-z0-9_]{8,})',
  );
  static final RegExp _providerTokenPattern = RegExp(
    r'\b(?:AIza[A-Za-z0-9_\-]{35}|glpat-[A-Za-z0-9_\-]{16,}|hf_[A-Za-z0-9]{20,}|'
    r'npm_[A-Za-z0-9]{20,}|(?:AKIA|ASIA)[0-9A-Z]{16}|'
    r'eyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,})',
  );
  static final RegExp _dshAuthPattern = RegExp(
    r'\b(dsh[-_]auth[-_][A-Za-z0-9_\-.]+)(\s*=\s*)([^;\s"'
    "'"
    r',]+)|\bdsh[-_]auth[-_][A-Za-z0-9_\-.]+',
    caseSensitive: false,
  );
  static final RegExp _keystoreBlobPattern = RegExp(
    r'\benc:v1:(?!\[REDACTED\])[A-Za-z0-9+/=_\-]+',
  );

  // JSON-encoded secret fields (`"token": "..."`, `"password": "..."`, etc.).
  static final RegExp _jsonSecretFieldPattern = RegExp(
    r'("(?:[A-Za-z0-9_.-]*(?:token|api[_-]?key|apikey|password|passwd|pwd|'
    r'private[_-]?key|secret|authorization))"\s*:\s*)"([^"]*)"',
    caseSensitive: false,
  );

  // Query-string & key-value secret assignments (`token=...`, `sshPassword=...`, `session_token=...`, etc.).
  static final RegExp _kvSecretPattern = RegExp(
    r'\b([A-Za-z0-9_.-]*(?:token|api[_-]?key|apikey|password|passwd|pwd|secret|'
    r'private[_-]?key|authorization))(\s*[=:]\s*)("[^"]*"|'
    r"'[^']*'|[^\s&,;)}\]]+)",
    caseSensitive: false,
  );

  /// Unmodifiable snapshot of recorded entries ordered newest-first.
  static List<FeatherCrashEntry> get entries =>
      _cachedEntries ??= List<FeatherCrashEntry>.unmodifiable(_buffer);

  /// Records [error] (and optional [stack]) into the bounded ring buffer after
  /// running [redact] on both message and stack preview.
  static void record(
    Object error, {
    StackTrace? stack,
    String source = 'flutter',
  }) {
    String rawMessage;
    try {
      rawMessage = error.toString();
    } on Object {
      rawMessage = error.runtimeType.toString();
    }
    final sanitizedMessage = _clipSafe(redact(rawMessage).trim(), _maxMessageChars);
    final effectiveMessage = sanitizedMessage.isEmpty ? error.runtimeType.toString() : sanitizedMessage;

    String? preview;
    if (stack != null) {
      final rawStack = stack.toString().trim();
      if (rawStack.isNotEmpty) {
        final lines = <String>[];
        for (final line in rawStack.split('\n')) {
          final trimmed = line.trimRight();
          if (trimmed.isEmpty) continue;
          lines.add(trimmed);
          if (lines.length >= _maxStackLines) break;
        }
        if (lines.isNotEmpty) {
          preview = _clipSafe(redact(lines.join('\n')), _maxStackChars);
        }
      }
    }

    final cleanSource = source.trim().isEmpty ? 'flutter' : source.trim();
    _buffer.addFirst(
      FeatherCrashEntry(
        timestamp: DateTime.now().toUtc(),
        source: cleanSource,
        message: effectiveMessage,
        stackPreview: preview,
      ),
    );
    while (_buffer.length > maxEntries) {
      _buffer.removeLast();
    }
    _cachedEntries = null;
  }

  /// Removes all recorded error entries.
  static void clear() {
    _buffer.clear();
    _cachedEntries = const <FeatherCrashEntry>[];
  }

  /// Scrubs API keys, bearer tokens, URL passwords, query tokens, PEM private
  /// keys, GitHub tokens, and DSH auth tokens from [raw].
  static String redact(String raw) {
    if (raw.isEmpty) return raw;
    var out = raw;
    out = out.replaceAll(_pemBlockPattern, '[REDACTED_PEM_KEY]');
    out = out.replaceAll(_pemTruncatedPattern, '[REDACTED_PEM_KEY]');
    out = out.replaceAllMapped(
      _urlCredentialsPattern,
      (m) => '${m.group(1)}${m.group(2)}:[REDACTED]@',
    );
    out = out.replaceAllMapped(
      _bearerBasicPattern,
      (m) => '${m.group(1)} [REDACTED]',
    );
    out = out.replaceAll(_skKeyPattern, '[REDACTED_KEY]');
    out = out.replaceAll(_githubTokenPattern, '[REDACTED_TOKEN]');
    out = out.replaceAll(_providerTokenPattern, '[REDACTED_KEY]');
    out = out.replaceAllMapped(_dshAuthPattern, (m) {
      final cookieName = m.group(1);
      final sep = m.group(2);
      if (cookieName != null && sep != null) {
        return '$cookieName$sep[REDACTED_TOKEN]';
      }
      return '[REDACTED_TOKEN]';
    });
    out = out.replaceAll(_keystoreBlobPattern, 'enc:v1:[REDACTED]');
    out = out.replaceAllMapped(_jsonSecretFieldPattern, (m) {
      final value = m.group(2) ?? '';
      if (value.isEmpty || value.contains('[REDACTED')) return m.group(0)!;
      return '${m.group(1)}"[REDACTED]"';
    });
    out = out.replaceAllMapped(_kvSecretPattern, (m) {
      final key = m.group(1)!;
      final sep = m.group(2)!;
      final value = m.group(3)!;
      final lowerVal = value.toLowerCase();
      if (lowerVal.startsWith('[redacted') ||
          lowerVal == '"[redacted]"' ||
          lowerVal == "'[redacted]'") {
        return m.group(0)!;
      }
      if (lowerVal == 'bearer' || lowerVal == 'basic') {
        // Already scrubbed by `_bearerBasicPattern` (e.g. `Authorization: Bearer [REDACTED]`).
        final tail = out.substring(m.end);
        if (tail.startsWith(' [REDACTED]')) {
          return m.group(0)!;
        }
      }
      return '$key$sep[REDACTED]';
    });
    return out;
  }

  static String _clipSafe(String text, int maxChars) {
    if (text.length <= maxChars) return text;
    var cut = maxChars - 1;
    if (cut > 0 && text.codeUnitAt(cut - 1) >= 0xD800 && text.codeUnitAt(cut - 1) <= 0xDBFF) {
      cut--;
    }
    return '${text.substring(0, cut)}…';
  }
}

/// Rolling-window UI frame-timing metrics (last [windowSize] frames) attached
/// via `SchedulerBinding.instance.addTimingsCallback`.
abstract final class FeatherFrameMetrics {
  static const int windowSize = 120;
  static const double jankThresholdMs = 16.67;

  static final Float64List _window = Float64List(windowSize);
  static int _writeIndex = 0;
  static int _windowCount = 0;
  static int _totalFrames = 0;
  static int _jankFrameCount = 0;
  static bool _installed = false;
  static double? _cachedP95;
  static bool _p95Dirty = false;
  static double? _overrideRefreshRateHz;

  /// Active jank threshold in milliseconds derived from the current display's
  /// refresh rate, falling back to [jankThresholdMs] (`16.67 ms`) when
  /// unavailable or at 60 Hz.
  static double get activeJankThresholdMs {
    final hz = displayRefreshRateHz;
    if (hz == null || hz.isNaN || hz.isInfinite || hz <= 0) {
      return jankThresholdMs;
    }
    if ((hz - 60.0).abs() < 0.5) return jankThresholdMs;
    return double.parse((1000.0 / hz).toStringAsFixed(2));
  }

  /// Active display refresh rate in Hz, or `null` when unavailable.
  static double? get displayRefreshRateHz => _overrideRefreshRateHz ?? _detectDisplayRefreshRateHz();

  /// Overrides display refresh rate in tests (`null` restores auto-detection).
  static void setRefreshRateForTest(double? hz) {
    _overrideRefreshRateHz = hz;
  }

  static double? _detectDisplayRefreshRateHz() {
    try {
      final dispatcher = SchedulerBinding.instance.platformDispatcher;
      final displays = dispatcher.displays;
      if (displays.isNotEmpty) {
        final rate = displays.first.refreshRate;
        if (rate.isFinite && rate > 0) return rate;
      }
      final implicit = dispatcher.implicitView;
      if (implicit != null) {
        final rate = implicit.display.refreshRate;
        if (rate.isFinite && rate > 0) return rate;
      }
    } on Object {
      // Ignore before Flutter binding is initialized.
    }
    return null;
  }

  /// Idempotently attaches a `FrameTiming` callback to [SchedulerBinding].
  static void install() {
    if (_installed) return;
    try {
      SchedulerBinding.instance.addTimingsCallback(_onTimings);
      _installed = true;
    } on Object {
      // Ignore when called before WidgetsFlutterBinding is initialized.
    }
  }

  static void _onTimings(List<FrameTiming> timings) {
    for (final timing in timings) {
      recordFrameMs(timing.totalSpan.inMicroseconds / 1000.0);
    }
  }

  /// Records a single frame duration in milliseconds into the rolling window.
  static void recordFrameMs(double totalMs) {
    if (totalMs.isNaN || totalMs.isInfinite || totalMs < 0) return;
    _window[_writeIndex] = totalMs;
    _writeIndex = (_writeIndex + 1) % windowSize;
    if (_windowCount < windowSize) {
      _windowCount++;
    }
    _totalFrames++;
    if (totalMs > activeJankThresholdMs) {
      _jankFrameCount++;
    }
    _p95Dirty = true;
  }

  /// 95th percentile frame duration in milliseconds over the last [windowSize]
  /// recorded frames, or `null` when no frames have been recorded yet.
  static double? get p95FrameMs {
    if (_windowCount == 0) return null;
    if (!_p95Dirty) return _cachedP95;
    final sample = Float64List(_windowCount);
    for (var i = 0; i < _windowCount; i++) {
      sample[i] = _window[i];
    }
    sample.sort();
    final idx = ((_windowCount * 0.95).ceil() - 1).clamp(0, _windowCount - 1);
    _cachedP95 = sample[idx];
    _p95Dirty = false;
    return _cachedP95;
  }

  /// Count of recorded frames exceeding [activeJankThresholdMs].
  static int get jankFrameCount => _jankFrameCount;

  /// Total number of recorded frames since startup or last [reset].
  static int get totalFrames => _totalFrames;

  /// Resets all recorded frame samples and counters.
  static void reset() {
    _writeIndex = 0;
    _windowCount = 0;
    _totalFrames = 0;
    _jankFrameCount = 0;
    _cachedP95 = null;
    _p95Dirty = false;
    _overrideRefreshRateHz = null;
  }
}
