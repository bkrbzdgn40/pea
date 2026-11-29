import 'package:flutter_test/flutter_test.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/workout_analysis_failure_policy.dart';

import '../../../support/workout_analysis_test_support.dart';

void main() {
  test('ordinary failures recover until the consecutive threshold', () {
    final policy = WorkoutAnalysisFailurePolicy(consecutiveFailureThreshold: 3);

    final first = policy.recordFailure(
      WorkoutAnalysisFailureKind.processingException,
    );
    final second = policy.recordFailure(
      WorkoutAnalysisFailureKind.processingException,
    );
    final third = policy.recordFailure(
      WorkoutAnalysisFailureKind.processingException,
    );

    expect(first.disposition, WorkoutAnalysisFailureDisposition.recovering);
    expect(second.disposition, WorkoutAnalysisFailureDisposition.recovering);
    expect(third.disposition, WorkoutAnalysisFailureDisposition.blocked);
    expect(policy.isBlocked, isTrue);
    expect(policy.consecutiveFailureCount, 3);
  });

  test('timeout blocks immediately and success clears transient failures', () {
    final policy = WorkoutAnalysisFailurePolicy();

    policy.recordFailure(WorkoutAnalysisFailureKind.processingException);
    expect(policy.recordSuccess(), isTrue);
    expect(policy.isBlocked, isFalse);
    expect(policy.consecutiveFailureCount, 0);
    expect(policy.recordSuccess(), isFalse);

    final timeout = policy.recordFailure(
      WorkoutAnalysisFailureKind.poseDetectionTimeout,
    );
    expect(timeout.disposition, WorkoutAnalysisFailureDisposition.blocked);
    expect(timeout.consecutiveFailureCount, 1);
    expect(policy.isBlocked, isTrue);
  });

  test('policy configuration parameters reject invalid values', () {
    expect(
      () => WorkoutAnalysisFailurePolicy(consecutiveFailureThreshold: 0),
      throwsArgumentError,
    );
    expect(
      () => WorkoutAnalysisFailurePolicy(converterDropWindow: Duration.zero),
      throwsArgumentError,
    );
    expect(
      () => WorkoutAnalysisFailurePolicy(converterDropRateThreshold: 0.0),
      throwsArgumentError,
    );
    expect(
      () => WorkoutAnalysisFailurePolicy(converterDropMinSamples: 0),
      throwsArgumentError,
    );
  });

  test(
    'converter drop rate blocks with unsupportedImageFormat once window minimum and >80% rate are reached',
    () {
      final clock = TestFakeClock();
      final policy = WorkoutAnalysisFailurePolicy(clock: clock.now);

      for (var i = 0; i < 4; i++) {
        clock.advance(const Duration(milliseconds: 200));
        expect(policy.recordConverterDrop(), isNull);
        expect(policy.isBlocked, isFalse);
      }

      clock.advance(const Duration(milliseconds: 200));
      final decision = policy.recordConverterDrop();
      expect(decision, isNotNull);
      expect(decision!.isBlocked, isTrue);
      expect(decision.kind, WorkoutAnalysisFailureKind.unsupportedImageFormat);
      expect(decision.converterDropWindowSamples, 5);
      expect(decision.converterDropRate, closeTo(1.0, 0.0001));
      expect(policy.isBlocked, isTrue);

      policy.reset();
      expect(policy.isBlocked, isFalse);
      expect(policy.converterWindowSampleCount, 0);
      expect(policy.currentConverterDropRate, 0.0);
    },
  );

  test('sporadic converter drops and aged-out drops do not block analysis', () {
    final clock = TestFakeClock();
    final policy = WorkoutAnalysisFailurePolicy(clock: clock.now);

    // 4 drops followed by 1 success = 80.0%, strictly <= threshold (0.80).
    for (var i = 0; i < 4; i++) {
      clock.advance(const Duration(milliseconds: 150));
      expect(policy.recordConverterDrop(), isNull);
    }
    clock.advance(const Duration(milliseconds: 150));
    expect(policy.recordSuccess(), isFalse);
    expect(policy.currentConverterDropRate, closeTo(0.80, 0.0001));
    expect(policy.isBlocked, isFalse);

    // Advancing past the 2-second window prunes older drops cleanly.
    clock.advance(const Duration(milliseconds: 2500));
    expect(policy.recordConverterDrop(), isNull);
    expect(policy.converterWindowSampleCount, 1);
    expect(policy.isBlocked, isFalse);

    // Sporadic 1-in-5 drop pattern stays healthy indefinitely.
    for (var cycle = 0; cycle < 4; cycle++) {
      for (var ok = 0; ok < 4; ok++) {
        clock.advance(const Duration(milliseconds: 120));
        expect(policy.recordSuccess(), isFalse);
      }
      clock.advance(const Duration(milliseconds: 120));
      expect(policy.recordConverterDrop(), isNull);
      expect(policy.isBlocked, isFalse);
    }
  });

  test(
    'recordConverterDrop returns null when already blocked by another reason',
    () {
      final clock = TestFakeClock();
      final timeoutPolicy = WorkoutAnalysisFailurePolicy(clock: clock.now);
      final timeoutDecision = timeoutPolicy.recordFailure(
        WorkoutAnalysisFailureKind.poseDetectionTimeout,
      );
      expect(timeoutDecision.isBlocked, isTrue);
      expect(
        timeoutDecision.kind,
        WorkoutAnalysisFailureKind.poseDetectionTimeout,
      );

      for (var i = 0; i < 6; i++) {
        clock.advance(const Duration(milliseconds: 150));
        expect(timeoutPolicy.recordConverterDrop(), isNull);
      }
      expect(timeoutPolicy.isBlocked, isTrue);

      final exceptionPolicy = WorkoutAnalysisFailurePolicy(
        consecutiveFailureThreshold: 3,
        clock: clock.now,
      );
      for (var i = 0; i < 3; i++) {
        exceptionPolicy.recordFailure(
          WorkoutAnalysisFailureKind.processingException,
        );
      }
      expect(exceptionPolicy.isBlocked, isTrue);
      for (var i = 0; i < 6; i++) {
        clock.advance(const Duration(milliseconds: 150));
        expect(exceptionPolicy.recordConverterDrop(), isNull);
      }
    },
  );

  test(
    'error drops in converter window classify sustained block as processingException',
    () {
      final clock = TestFakeClock();
      final policy = WorkoutAnalysisFailurePolicy(clock: clock.now);

      for (var i = 0; i < 4; i++) {
        clock.advance(const Duration(milliseconds: 200));
        expect(policy.recordConverterDrop(isError: true), isNull);
        expect(policy.isBlocked, isFalse);
      }

      clock.advance(const Duration(milliseconds: 200));
      final decision = policy.recordConverterDrop(isError: true);
      expect(decision, isNotNull);
      expect(decision!.isBlocked, isTrue);
      expect(decision.kind, WorkoutAnalysisFailureKind.processingException);
    },
  );
}
