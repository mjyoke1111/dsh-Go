import 'package:dsh_app/state/chat_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('computeStreamFlushDelay', () {
    final t0 = DateTime.utc(2026, 12, 5, 12, 0, 0);

    test('keeps first delta responsive at 32 ms', () {
      expect(
        computeStreamFlushDelay(lastPublishAt: null, now: t0),
        const Duration(milliseconds: 32),
      );
    });

    test('keeps post-idle deltas (>= 100 ms) responsive at 32 ms', () {
      expect(
        computeStreamFlushDelay(
          lastPublishAt: t0,
          now: t0.add(const Duration(milliseconds: 100)),
        ),
        const Duration(milliseconds: 32),
      );
      expect(
        computeStreamFlushDelay(
          lastPublishAt: t0,
          now: t0.add(const Duration(milliseconds: 250)),
        ),
        const Duration(milliseconds: 32),
      );
    });

    test('steps down sustained foreground bursts (< 100 ms) to 64 ms under Feather defaults', () {
      expect(
        computeStreamFlushDelay(
          lastPublishAt: t0,
          now: t0.add(const Duration(milliseconds: 32)),
          featherBurstCoalescing: true,
        ),
        const Duration(milliseconds: 64),
      );
      expect(
        computeStreamFlushDelay(
          lastPublishAt: t0,
          now: t0.add(const Duration(milliseconds: 99)),
          featherBurstCoalescing: true,
        ),
        const Duration(milliseconds: 64),
      );
    });

    test('keeps 32 ms foreground cadence when featherBurstCoalescing is false', () {
      expect(
        computeStreamFlushDelay(
          lastPublishAt: t0,
          now: t0.add(const Duration(milliseconds: 32)),
          featherBurstCoalescing: false,
        ),
        const Duration(milliseconds: 32),
      );
    });

    test('throttles backgrounded streaming flushes to 250 ms regardless of burst gap', () {
      expect(
        computeStreamFlushDelay(lastPublishAt: null, now: t0, backgrounded: true),
        const Duration(milliseconds: 250),
      );
      expect(
        computeStreamFlushDelay(
          lastPublishAt: t0,
          now: t0.add(const Duration(milliseconds: 32)),
          backgrounded: true,
          featherBurstCoalescing: false,
        ),
        const Duration(milliseconds: 250),
      );
    });
  });
}
