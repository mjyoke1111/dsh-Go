import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Isolated per-turn streaming telemetry (TTFT, throughput, duration).
///
/// Kept in its own provider so updating live metrics never triggers rebuilds
/// of the chat message list.
class ChatTelemetryState {
  const ChatTelemetryState({
    this.active = false,
    this.ttftMs,
    this.tokensPerSec,
    this.durationMs,
    this.outputChars = 0,
  });

  final bool active;
  final int? ttftMs;
  final double? tokensPerSec;
  final int? durationMs;
  final int outputChars;

  /// Compact display string such as `TTFT 420ms · 54 tok/s · 2.3s`.
  String? get formattedSummary {
    final parts = <String>[];
    if (ttftMs != null && ttftMs! >= 0) {
      parts.add('TTFT ${_formatMs(ttftMs!)}');
    }
    if (tokensPerSec != null && tokensPerSec! > 0) {
      final rate = tokensPerSec! >= 10
          ? tokensPerSec!.round().toString()
          : tokensPerSec!.toStringAsFixed(1);
      parts.add('$rate tok/s');
    }
    if (durationMs != null && durationMs! > 0) {
      parts.add(_formatMs(durationMs!));
    }
    if (parts.isEmpty) return null;
    return parts.join(' · ');
  }

  static String _formatMs(int ms) {
    if (ms < 1000) return '${ms}ms';
    final seconds = ms / 1000.0;
    if (seconds < 10) return '${seconds.toStringAsFixed(1)}s';
    return '${seconds.round()}s';
  }

  ChatTelemetryState copyWith({
    bool? active,
    int? ttftMs,
    bool clearTtftMs = false,
    double? tokensPerSec,
    bool clearTokensPerSec = false,
    int? durationMs,
    bool clearDurationMs = false,
    int? outputChars,
  }) {
    return ChatTelemetryState(
      active: active ?? this.active,
      ttftMs: clearTtftMs ? null : (ttftMs ?? this.ttftMs),
      tokensPerSec: clearTokensPerSec ? null : (tokensPerSec ?? this.tokensPerSec),
      durationMs: clearDurationMs ? null : (durationMs ?? this.durationMs),
      outputChars: outputChars ?? this.outputChars,
    );
  }
}

/// Tracks turn start, time-to-first-token (TTFT), output throughput, and duration.
class ChatTelemetryController extends Notifier<ChatTelemetryState> {
  final Stopwatch _stopwatch = Stopwatch();
  bool _hasKnownTurnStart = false;
  bool _receivedFirstChunk = false;
  int _firstChunkMs = 0;
  int _outputChars = 0;
  int _lastPublishMs = 0;

  @override
  ChatTelemetryState build() => const ChatTelemetryState();

  /// Marks the start of a new prompt/turn submission.
  void onTurnStarted() {
    _stopwatch
      ..reset()
      ..start();
    _hasKnownTurnStart = true;
    _receivedFirstChunk = false;
    _firstChunkMs = 0;
    _outputChars = 0;
    _lastPublishMs = 0;
    state = const ChatTelemetryState(active: true);
  }

  /// Marks joining a turn that is already streaming (e.g. via a snapshot
  /// carrying an active attempt) so TTFT is reported as `null` rather than a
  /// fabricated `0ms`.
  void onJoinedMidStream() {
    if (_stopwatch.isRunning && state.active) return;
    _stopwatch
      ..reset()
      ..start();
    _hasKnownTurnStart = false;
    _receivedFirstChunk = false;
    _firstChunkMs = 0;
    _outputChars = 0;
    _lastPublishMs = 0;
    state = const ChatTelemetryState(active: true);
  }

  /// Records a streamed text or reasoning delta chunk.
  ///
  /// Publishes immediately on the first chunk (capturing exact TTFT when turn
  /// start was observed, or `null` when joined mid-stream) and throttles
  /// subsequent live updates to ~250ms intervals.
  void onChunkDelta(int deltaChars) {
    if (deltaChars <= 0) return;
    if (!_stopwatch.isRunning) {
      _stopwatch
        ..reset()
        ..start();
      _hasKnownTurnStart = false;
      _receivedFirstChunk = false;
      _firstChunkMs = 0;
      _outputChars = 0;
      _lastPublishMs = 0;
    }

    final elapsedMs = _stopwatch.elapsedMilliseconds;
    final isFirst = !_receivedFirstChunk;
    if (isFirst) {
      _receivedFirstChunk = true;
      _firstChunkMs = elapsedMs;
    }
    _outputChars += deltaChars;

    if (!isFirst && (elapsedMs - _lastPublishMs) < 250) {
      return;
    }
    _lastPublishMs = elapsedMs;

    final genMs = elapsedMs - _firstChunkMs;
    final approxTokens = _outputChars / 4.0;
    final tps = genMs >= 200 && approxTokens > 0 ? approxTokens / (genMs / 1000.0) : state.tokensPerSec;

    state = ChatTelemetryState(
      active: true,
      ttftMs: _hasKnownTurnStart ? _firstChunkMs : null,
      tokensPerSec: tps,
      durationMs: elapsedMs,
      outputChars: _outputChars,
    );
  }

  /// Finalizes metrics at turn completion using authoritative [usage] when present.
  void onTurnEnded({TokenUsage? usage}) {
    if (!_stopwatch.isRunning && !state.active) return;
    _stopwatch.stop();
    final totalMs = _stopwatch.elapsedMilliseconds;
    final ttftMs = _hasKnownTurnStart
        ? (_receivedFirstChunk ? _firstChunkMs : state.ttftMs)
        : null;
    final genMs = _receivedFirstChunk ? (totalMs - _firstChunkMs) : totalMs;

    double? tps;
    final outputTokens = usage?.outputTokens;
    if (outputTokens != null && outputTokens > 0 && genMs > 50) {
      tps = outputTokens / (genMs / 1000.0);
    } else if (_outputChars > 0 && genMs > 50) {
      tps = (_outputChars / 4.0) / (genMs / 1000.0);
    } else {
      tps = state.tokensPerSec;
    }

    state = ChatTelemetryState(
      active: false,
      ttftMs: ttftMs,
      tokensPerSec: tps,
      durationMs: totalMs > 0 ? totalMs : state.durationMs,
      outputChars: _outputChars,
    );
  }

  /// Clears all telemetry state (e.g. on session or host switch).
  void reset() {
    _stopwatch
      ..stop()
      ..reset();
    _hasKnownTurnStart = false;
    _receivedFirstChunk = false;
    _firstChunkMs = 0;
    _outputChars = 0;
    _lastPublishMs = 0;
    state = const ChatTelemetryState();
  }
}

final chatTelemetryProvider = NotifierProvider<ChatTelemetryController, ChatTelemetryState>(
  ChatTelemetryController.new,
);
