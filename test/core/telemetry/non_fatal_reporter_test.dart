import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pose_estimation_app/core/telemetry/non_fatal_reporter.dart';
import 'package:pose_estimation_app/core/telemetry/non_fatal_reporter_provider.dart';

import '../../support/fake_non_fatal_reporter.dart';
import '../../support/workout_analysis_test_support.dart';

void main() {
  test('NonFatalEvent rejects raw bytes and non-primitive metadata', () {
    expect(
      () => NonFatalEvent(
        code: 'bad_event',
        category: 'workout_analysis',
        metadata: <String, Object>{'bytes': Uint8List(4)},
      ),
      throwsArgumentError,
    );

    expect(
      () => NonFatalEvent(
        code: 'bad_list',
        category: 'workout_analysis',
        metadata: <String, Object>{
          'landmarks': <int>[1, 2, 3],
        },
      ),
      throwsArgumentError,
    );

    final event = NonFatalEvent(
      code: 'valid_event',
      category: 'workout_analysis',
      metadata: <String, Object>{
        'platform': 'android',
        'plane_count': 3,
        'drop_rate': 1.0,
        'blocked': true,
      },
    );
    expect(event.effectiveDeduplicationKey, 'workout_analysis:valid_event');
    expect(() => event.metadata['extra'] = 1, throwsUnsupportedError);
  });

  test(
    'DebugLogNonFatalReporter logs exception runtimeType without message',
    () {
      final loggedMessages = <String>[];
      final reporter = DebugLogNonFatalReporter(printer: loggedMessages.add);

      reporter.recordNonFatal(
        NonFatalEvent(
          code: 'input_image_converter_error',
          category: 'workout_analysis',
          metadata: const <String, Object>{'platform': 'android'},
        ),
        error: StateError('secret user payload or path /home/alice'),
        stackTrace: StackTrace.current,
      );

      expect(loggedMessages, hasLength(1));
      final message = loggedMessages.single;
      expect(message, contains('[NonFatal][workout_analysis]'));
      expect(message, contains('input_image_converter_error'));
      expect(message, contains('errorType=StateError'));
      expect(message, contains('platform=android'));
      expect(message, isNot(contains('secret user payload')));
      expect(message, isNot(contains('alice')));
    },
  );

  test(
    'RateLimitedNonFatalReporter suppresses duplicate keys during cooldown',
    () {
      final clock = TestFakeClock();
      final delegate = FakeNonFatalReporter();
      final reporter = RateLimitedNonFatalReporter(
        delegate: delegate,
        clock: clock.now,
        cooldown: const Duration(seconds: 60),
      );

      final unsupportedYuvEvent = NonFatalEvent(
        code: 'input_image_unsupported_format',
        category: 'workout_analysis',
        deduplicationKey: 'workout_analysis:unsupported:multiPlaneYuv',
      );
      final otherEvent = NonFatalEvent(
        code: 'analysis_blocked_unsupported_format',
        category: 'workout_analysis',
      );

      for (var i = 0; i < 10; i++) {
        clock.advance(const Duration(milliseconds: 200));
        reporter.recordNonFatal(unsupportedYuvEvent);
      }
      reporter.recordNonFatal(otherEvent);

      expect(delegate.records, hasLength(2));
      expect(delegate.codes, <String>[
        'input_image_unsupported_format',
        'analysis_blocked_unsupported_format',
      ]);

      // Still inside 60s window after ~2s.
      clock.advance(const Duration(seconds: 50));
      reporter.recordNonFatal(unsupportedYuvEvent);
      expect(delegate.records, hasLength(2));

      // Past cooldown allows another report.
      clock.advance(const Duration(seconds: 15));
      reporter.recordNonFatal(unsupportedYuvEvent);
      expect(delegate.records, hasLength(3));

      // reset() clears session cooldown state immediately.
      reporter.reset();
      reporter.recordNonFatal(unsupportedYuvEvent);
      expect(delegate.records, hasLength(4));
    },
  );

  test('nonFatalReporterProvider defaults to DebugLogNonFatalReporter', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    expect(
      container.read(nonFatalReporterProvider),
      isA<DebugLogNonFatalReporter>(),
    );
  });
}
