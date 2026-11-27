import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/exercise_metrics.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/feedback_delivery_controller.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/range_rep_coordinator.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/workout_frame_processor.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/workout_state.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/exercise_config.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/exercise_type.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/hold_contract.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/hold_side.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/measurement_confidence_breakdown.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/range_rep_contract.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/range_rep_analysis_engine.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/range_rep_validation_policy.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/models/workout_analysis_health_state.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/active_analysis_exercise_provider.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/exercise_config_provider.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/feedback_delivery_provider.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/pose_provider.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/workout_analysis_health_controller.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/workout_controller.dart';

import '../../../../support/workout_analysis_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'transient failure clears stale output and recovers on success',
    () async {
      final detector = _ControlledPoseDetector();
      final clock = TestFakeClock();
      final feedbackDelivery = _RecordingFeedbackDelivery();
      final harness = _buildHarness(
        detector: detector,
        clock: clock,
        feedbackDelivery: feedbackDelivery,
      );
      addTearDown(harness.dispose);

      final pose = buildSquatPose(angle: 170);
      detector.enqueuePoses(<Pose>[pose]);
      await harness.controller.processInputImageForAnalysis(dummyInputImage());
      clock.advance(const Duration(milliseconds: 100));
      detector.enqueuePoses(<Pose>[pose]);
      await harness.controller.processInputImageForAnalysis(dummyInputImage());

      final beforeFailure = harness.container.read(workoutControllerProvider);
      expect(beforeFailure.landmarks, isNotEmpty);
      expect(beforeFailure.feedbackMessage, isNotEmpty);

      final deliveredBeforeFailure = feedbackDelivery.deliveredCount;
      final failureStates = <WorkoutState>[];
      final failureStateSubscription = harness.container.listen<WorkoutState>(
        workoutControllerProvider,
        (previous, next) => failureStates.add(next),
      );
      addTearDown(failureStateSubscription.close);
      detector.enqueueError(StateError('temporary detector failure'));
      await expectLater(
        harness.controller.processInputImageForAnalysis(dummyInputImage()),
        throwsA(isA<StateError>()),
      );

      final failedState = harness.container.read(workoutControllerProvider);
      final recovering = harness.container.read(
        workoutAnalysisHealthControllerProvider,
      );
      expect(failedState.landmarks, isNull);
      expect(failedState.feedbackMessage, isEmpty);
      expect(recovering.status, WorkoutAnalysisHealthStatus.recovering);
      expect(recovering.consecutiveFailureCount, 1);
      expect(feedbackDelivery.stopCount, 1);
      expect(failureStates, isNotEmpty);
      expect(
        failureStates.every((emittedState) => emittedState.landmarks == null),
        isTrue,
      );

      detector.enqueuePoses(const <Pose>[]);
      await harness.controller.processInputImageForAnalysis(dummyInputImage());

      expect(
        harness.container.read(workoutAnalysisHealthControllerProvider).status,
        WorkoutAnalysisHealthStatus.healthy,
      );
      expect(feedbackDelivery.deliveredCount, deliveredBeforeFailure);
    },
  );

  test(
    'hold failure interrupts the active hold and clears stale output',
    () async {
      final detector = _ControlledPoseDetector();
      final clock = TestFakeClock();
      final harness = _buildHarness(
        detector: detector,
        clock: clock,
        exerciseType: ExerciseType.plank,
      );
      addTearDown(harness.dispose);

      final pose = buildPlankPose();
      detector.enqueuePoses(<Pose>[pose]);
      await harness.controller.processInputImageForAnalysis(dummyInputImage());
      clock.advance(const Duration(milliseconds: 100));
      detector.enqueuePoses(<Pose>[pose]);
      await harness.controller.processInputImageForAnalysis(dummyInputImage());

      final beforeFailure = harness.container.read(workoutControllerProvider);
      expect(beforeFailure.landmarks, isNotEmpty);

      detector.enqueueError(StateError('hold detector failure'));
      await expectLater(
        harness.controller.processInputImageForAnalysis(dummyInputImage()),
        throwsA(isA<StateError>()),
      );

      final failedState = harness.container.read(workoutControllerProvider);
      expect(failedState.landmarks, isNull);
      expect(failedState.feedbackMessage, isEmpty);
      expect(failedState.isHolding, isFalse);
      expect(failedState.currentHoldSeconds, 0);
      expect(
        harness.container.read(workoutAnalysisHealthControllerProvider).status,
        WorkoutAnalysisHealthStatus.recovering,
      );
    },
  );

  test('three consecutive exceptions block analysis until retry', () async {
    final detector = _ControlledPoseDetector();
    final harness = _buildHarness(detector: detector, clock: TestFakeClock());
    addTearDown(harness.dispose);

    for (var index = 0; index < 3; index++) {
      detector.enqueueError(StateError('failure-$index'));
      await expectLater(
        harness.controller.processInputImageForAnalysis(dummyInputImage()),
        throwsA(isA<StateError>()),
      );
    }

    final blocked = harness.container.read(
      workoutAnalysisHealthControllerProvider,
    );
    expect(blocked.status, WorkoutAnalysisHealthStatus.blocked);
    expect(blocked.consecutiveFailureCount, 3);
    expect(detector.processCallCount, 3);

    await expectLater(
      harness.controller.processInputImageForAnalysis(dummyInputImage()),
      throwsA(isA<StateError>()),
    );
    expect(detector.processCallCount, 3);

    harness.controller.retryAnalysis();
    expect(
      harness.container.read(workoutAnalysisHealthControllerProvider).status,
      WorkoutAnalysisHealthStatus.healthy,
    );
  });

  test('detector timeout blocks immediately and requires retry', () async {
    final detector = _ControlledPoseDetector();
    final pending = Completer<List<Pose>>();
    detector.enqueueFuture(pending.future);
    final harness = _buildHarness(
      detector: detector,
      clock: TestFakeClock(),
      poseDetectionTimeout: const Duration(milliseconds: 10),
    );
    addTearDown(harness.dispose);

    await expectLater(
      harness.controller.processInputImageForAnalysis(dummyInputImage()),
      throwsA(isA<WorkoutPoseDetectionTimeoutException>()),
    );

    final blocked = harness.container.read(
      workoutAnalysisHealthControllerProvider,
    );
    expect(blocked.status, WorkoutAnalysisHealthStatus.blocked);
    expect(blocked.failureKind?.name, 'poseDetectionTimeout');
    expect(detector.processCallCount, 1);

    harness.controller.retryAnalysis();
    expect(
      harness.container.read(workoutAnalysisHealthControllerProvider).status,
      WorkoutAnalysisHealthStatus.healthy,
    );
    pending.complete(const <Pose>[]);
  });

  test(
    'timeout closes detector once, creates replacement via factory, and preserves repCount across retry',
    () async {
      final createdDetectors = <_ControlledPoseDetector>[];
      final clock = TestFakeClock();
      final container = ProviderContainer(
        overrides: <Override>[
          activeAnalysisExerciseProvider.overrideWithValue(ExerciseType.squat),
          exerciseConfigProvider.overrideWith((ref) => buildSquatConfig()),
          poseDetectorFactoryProvider.overrideWithValue(() {
            final detector = _ControlledPoseDetector();
            createdDetectors.add(detector);
            return detector;
          }),
          workoutClockProvider.overrideWithValue(clock.now),
          workoutPoseDetectionTimeoutProvider.overrideWithValue(
            const Duration(milliseconds: 10),
          ),
          feedbackDeliveryProvider.overrideWithValue(
            const _NoopFeedbackDelivery(),
          ),
        ],
      );
      final subscription = container.listen<WorkoutState>(
        workoutControllerProvider,
        (previous, next) {},
        fireImmediately: true,
      );
      final controller = container.read(workoutControllerProvider.notifier);

      expect(createdDetectors, hasLength(1));
      final detector1 = createdDetectors.single;

      Future<void> pumpSquat(double angle, Duration advance) async {
        detector1.enqueuePoses(<Pose>[buildSquatPose(angle: angle)]);
        await controller.processInputImageForAnalysis(dummyInputImage());
        clock.advance(advance);
      }

      // Complete 1 valid squat repetition on detector1.
      for (var i = 0; i < 3; i++) {
        await pumpSquat(170, const Duration(milliseconds: 120));
      }
      for (var i = 0; i < 6; i++) {
        await pumpSquat(140, const Duration(milliseconds: 90));
        if (container.read(workoutControllerProvider).currentPhase ==
            'DESCENDING') {
          break;
        }
      }
      for (var i = 0; i < 6; i++) {
        await pumpSquat(90, const Duration(milliseconds: 90));
        if (container.read(workoutControllerProvider).currentPhase == 'PEAK') {
          break;
        }
      }
      for (var i = 0; i < 6; i++) {
        await pumpSquat(110, const Duration(milliseconds: 90));
        if (container.read(workoutControllerProvider).currentPhase ==
            'ASCENDING') {
          break;
        }
      }
      for (var i = 0; i < 6; i++) {
        await pumpSquat(170, const Duration(milliseconds: 120));
        if (container.read(workoutControllerProvider).currentPhase ==
            'NEUTRAL') {
          break;
        }
      }

      expect(container.read(workoutControllerProvider).repCount, 1);

      final pendingLatePose = Completer<List<Pose>>();
      detector1.enqueueFuture(pendingLatePose.future);
      await expectLater(
        controller.processInputImageForAnalysis(dummyInputImage()),
        throwsA(isA<WorkoutPoseDetectionTimeoutException>()),
      );

      expect(detector1.closeCount, 1);
      expect(createdDetectors, hasLength(2));
      final detector2 = createdDetectors[1];
      expect(detector2.processCallCount, 0);
      expect(
        container.read(workoutAnalysisHealthControllerProvider).status,
        WorkoutAnalysisHealthStatus.blocked,
      );
      // Invalidating poseDetectorProvider must not rebuild WorkoutController.
      expect(container.read(workoutControllerProvider).repCount, 1);

      // Late completion from timed-out detector1 does not affect state/repCount.
      pendingLatePose.complete(<Pose>[buildSquatPose(angle: 170)]);
      await Future<void>.delayed(Duration.zero);
      expect(container.read(workoutControllerProvider).repCount, 1);
      expect(detector2.processCallCount, 0);

      // retryAnalysis reuses already-recreated detector2 without creating #3.
      controller.retryAnalysis();
      expect(createdDetectors, hasLength(2));
      expect(
        container.read(workoutAnalysisHealthControllerProvider).status,
        WorkoutAnalysisHealthStatus.healthy,
      );
      expect(container.read(workoutControllerProvider).repCount, 1);

      final detector1CallsBeforeRecovery = detector1.processCallCount;
      detector2.enqueuePoses(<Pose>[buildSquatPose(angle: 170)]);
      await controller.processInputImageForAnalysis(dummyInputImage());
      expect(detector2.processCallCount, 1);
      expect(detector1.processCallCount, detector1CallsBeforeRecovery);

      subscription.close();
      container.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(detector1.closeCount, 1);
      expect(detector2.closeCount, 1);
    },
  );

  test(
    'detector close error on timeout surfaces via WorkoutController error path and switches detector',
    () async {
      final createdDetectors = <_ControlledPoseDetector>[];
      final clock = TestFakeClock();
      final container = ProviderContainer(
        overrides: <Override>[
          activeAnalysisExerciseProvider.overrideWithValue(ExerciseType.squat),
          exerciseConfigProvider.overrideWith((ref) => buildSquatConfig()),
          poseDetectorFactoryProvider.overrideWithValue(() {
            final detector = _ControlledPoseDetector(
              closeError: createdDetectors.isEmpty
                  ? StateError('native close failed')
                  : null,
            );
            createdDetectors.add(detector);
            return detector;
          }),
          workoutClockProvider.overrideWithValue(clock.now),
          workoutPoseDetectionTimeoutProvider.overrideWithValue(
            const Duration(milliseconds: 10),
          ),
          feedbackDeliveryProvider.overrideWithValue(
            const _NoopFeedbackDelivery(),
          ),
        ],
      );
      final subscription = container.listen<WorkoutState>(
        workoutControllerProvider,
        (previous, next) {},
        fireImmediately: true,
      );
      addTearDown(() {
        subscription.close();
        container.dispose();
      });
      final controller = container.read(workoutControllerProvider.notifier);

      final detector1 = createdDetectors.single;
      final lateErrorCompleter = Completer<List<Pose>>();
      detector1.enqueueFuture(lateErrorCompleter.future);

      final loggedMessages = <String>[];
      final originalDebugPrint = debugPrint;
      Object? caughtError;
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message != null) {
          loggedMessages.add(message);
        }
      };
      try {
        await controller.processInputImageForAnalysis(dummyInputImage());
      } catch (error) {
        caughtError = error;
      } finally {
        debugPrint = originalDebugPrint;
      }

      expect(
        caughtError,
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'native close failed',
        ),
      );
      expect(detector1.closeCount, 1);
      expect(createdDetectors, hasLength(2));
      expect(
        loggedMessages,
        contains(contains('PoseDetector close failed after timeout')),
      );
      expect(
        container.read(workoutAnalysisHealthControllerProvider).status,
        WorkoutAnalysisHealthStatus.recovering,
      );

      lateErrorCompleter.completeError(StateError('late native error'));
      await Future<void>.delayed(Duration.zero);

      final detector2 = createdDetectors[1];
      detector2.enqueuePoses(<Pose>[buildSquatPose(angle: 170)]);
      await controller.processInputImageForAnalysis(dummyInputImage());
      expect(detector2.processCallCount, 1);
      expect(
        container.read(workoutAnalysisHealthControllerProvider).status,
        WorkoutAnalysisHealthStatus.healthy,
      );
    },
  );

  test(
    'retryAnalysis preserves repCount while resetting stabilizer, temporal, filter, and failure policy state',
    () async {
      final createdDetectors = <_ControlledPoseDetector>[];
      final clock = TestFakeClock();
      final recordedAcceptedConfidences = <MeasurementConfidenceBreakdown?>[];

      final container = ProviderContainer(
        overrides: <Override>[
          activeAnalysisExerciseProvider.overrideWithValue(ExerciseType.squat),
          exerciseConfigProvider.overrideWith((ref) => buildSquatConfig()),
          poseDetectorFactoryProvider.overrideWithValue(() {
            final detector = _ControlledPoseDetector();
            createdDetectors.add(detector);
            return detector;
          }),
          workoutClockProvider.overrideWithValue(clock.now),
          workoutPoseDetectionTimeoutProvider.overrideWithValue(
            const Duration(milliseconds: 10),
          ),
          feedbackDeliveryProvider.overrideWithValue(
            const _NoopFeedbackDelivery(),
          ),
          rangeRepCoordinatorFactoryProvider.overrideWithValue(({
            required RangeRepAnalysisEngine engine,
            required ExerciseConfig config,
            required RangeRepContract rangeRepContract,
            required RangeRepValidationConfig rangeRepValidationConfig,
          }) {
            return _RecordingConfidenceRangeRepCoordinator(
              inner: DefaultRangeRepCoordinator(
                engine: engine,
                config: config,
                rangeRepContract: rangeRepContract,
                rangeRepValidationConfig: rangeRepValidationConfig,
              ),
              recordedAcceptedConfidences: recordedAcceptedConfidences,
            );
          }),
        ],
      );
      final subscription = container.listen<WorkoutState>(
        workoutControllerProvider,
        (previous, next) {},
        fireImmediately: true,
      );
      addTearDown(() async {
        subscription.close();
        container.dispose();
        await Future<void>.delayed(Duration.zero);
      });
      final controller = container.read(workoutControllerProvider.notifier);

      Future<void> pumpSquat(
        _ControlledPoseDetector detector,
        double angle,
        Duration advance,
      ) async {
        detector.enqueuePoses(<Pose>[buildSquatPose(angle: angle)]);
        await controller.processInputImageForAnalysis(dummyInputImage());
        clock.advance(advance);
      }

      final detector1 = createdDetectors.single;

      // Complete 1 valid squat repetition on detector1.
      for (var i = 0; i < 3; i++) {
        await pumpSquat(detector1, 170, const Duration(milliseconds: 120));
      }
      for (var i = 0; i < 6; i++) {
        await pumpSquat(detector1, 140, const Duration(milliseconds: 90));
        if (container.read(workoutControllerProvider).currentPhase ==
            'DESCENDING') {
          break;
        }
      }
      for (var i = 0; i < 6; i++) {
        await pumpSquat(detector1, 90, const Duration(milliseconds: 90));
        if (container.read(workoutControllerProvider).currentPhase == 'PEAK') {
          break;
        }
      }
      for (var i = 0; i < 6; i++) {
        await pumpSquat(detector1, 110, const Duration(milliseconds: 90));
        if (container.read(workoutControllerProvider).currentPhase ==
            'ASCENDING') {
          break;
        }
      }
      for (var i = 0; i < 6; i++) {
        await pumpSquat(detector1, 170, const Duration(milliseconds: 120));
        if (container.read(workoutControllerProvider).currentPhase ==
            'NEUTRAL') {
          break;
        }
      }
      expect(container.read(workoutControllerProvider).repCount, 1);

      // Drive a second incomplete attempt deep into PEAK at 90 degrees so the
      // moving-average filter, active phase, stabilizer, and temporal history
      // are all populated right before timeout + retry.
      for (var i = 0; i < 6; i++) {
        await pumpSquat(detector1, 140, const Duration(milliseconds: 90));
        if (container.read(workoutControllerProvider).currentPhase ==
            'DESCENDING') {
          break;
        }
      }
      for (var i = 0; i < 8; i++) {
        await pumpSquat(detector1, 90, const Duration(milliseconds: 90));
        if (container.read(workoutControllerProvider).currentPhase == 'PEAK') {
          break;
        }
      }
      for (var i = 0; i < 3; i++) {
        await pumpSquat(detector1, 90, const Duration(milliseconds: 90));
      }
      expect(container.read(workoutControllerProvider).currentPhase, 'PEAK');
      expect(recordedAcceptedConfidences.last?.temporalContinuity, isNotNull);

      final pendingTimeout = Completer<List<Pose>>();
      detector1.enqueueFuture(pendingTimeout.future);
      await expectLater(
        controller.processInputImageForAnalysis(dummyInputImage()),
        throwsA(isA<WorkoutPoseDetectionTimeoutException>()),
      );
      pendingTimeout.complete(const <Pose>[]);
      await Future<void>.delayed(Duration.zero);

      expect(createdDetectors, hasLength(2));
      final detector2 = createdDetectors[1];

      controller.retryAnalysis();
      expect(container.read(workoutControllerProvider).repCount, 1);

      // Failure policy counter was reset: 2 errors remain recovering (< 3).
      final healthAfterRetry = container.read(
        workoutAnalysisHealthControllerProvider,
      );
      expect(healthAfterRetry.status, WorkoutAnalysisHealthStatus.healthy);
      expect(healthAfterRetry.consecutiveFailureCount, 0);
      for (var i = 0; i < 2; i++) {
        detector2.enqueueError(StateError('post-retry-error-$i'));
        await expectLater(
          controller.processInputImageForAnalysis(dummyInputImage()),
          throwsA(isA<StateError>()),
        );
      }
      final recoveringAfterTwo = container.read(
        workoutAnalysisHealthControllerProvider,
      );
      expect(recoveringAfterTwo.status, WorkoutAnalysisHealthStatus.recovering);
      expect(recoveringAfterTwo.consecutiveFailureCount, 2);

      // Third error blocks, then retryAnalysis() clears everything again.
      detector2.enqueueError(StateError('post-retry-error-2'));
      await expectLater(
        controller.processInputImageForAnalysis(dummyInputImage()),
        throwsA(isA<StateError>()),
      );
      expect(
        container.read(workoutAnalysisHealthControllerProvider).status,
        WorkoutAnalysisHealthStatus.blocked,
      );

      controller.retryAnalysis();
      final detector3 =
          container.read(poseDetectorProvider) as _ControlledPoseDetector;
      expect(createdDetectors, hasLength(3));
      expect(detector3, same(createdDetectors[2]));
      expect(container.read(workoutControllerProvider).repCount, 1);
      expect(
        container.read(workoutAnalysisHealthControllerProvider).status,
        WorkoutAnalysisHealthStatus.healthy,
      );

      // 1st valid frame after retry stays pending in PoseAcceptanceStabilizer.
      final acceptedCountBeforeRetryFrames = recordedAcceptedConfidences.length;
      await pumpSquat(detector3, 170, const Duration(milliseconds: 120));
      expect(
        controller.diagnosticsSnapshot().currentPoseQualityStatus,
        'accepted_pending_stabilization',
      );
      expect(
        recordedAcceptedConfidences,
        hasLength(acceptedCountBeforeRetryFrames),
      );

      // 2nd valid frame is accepted with fresh filter/phase/temporal history.
      await pumpSquat(detector3, 170, const Duration(milliseconds: 120));
      final firstAcceptedAfterRetryState = container.read(
        workoutControllerProvider,
      );
      expect(
        controller.diagnosticsSnapshot().currentPoseQualityStatus,
        'accepted',
      );
      expect(firstAcceptedAfterRetryState.repCount, 1);
      expect(firstAcceptedAfterRetryState.currentPhase, 'AWAITING_NEUTRAL');
      expect(firstAcceptedAfterRetryState.currentAngle, closeTo(170.0, 0.01));
      expect(
        recordedAcceptedConfidences,
        hasLength(acceptedCountBeforeRetryFrames + 1),
      );
      final firstAcceptedConfidence = recordedAcceptedConfidences.last;
      expect(firstAcceptedConfidence, isNotNull);
      expect(firstAcceptedConfidence!.temporalContinuity, isNull);
      expect(
        firstAcceptedConfidence.issues,
        contains(MeasurementConfidenceIssue.temporalHistoryUnavailable),
      );

      // 3rd frame builds a fresh temporal continuity window post-retry and
      // confirms neutral reacquisition.
      await pumpSquat(detector3, 170, const Duration(milliseconds: 120));
      expect(recordedAcceptedConfidences.last?.temporalContinuity, isNotNull);
      expect(container.read(workoutControllerProvider).currentPhase, 'NEUTRAL');

      // Now pollute coordinator filters, active phase, stabilizer, and temporal
      // history WITHOUT a failure interruption, then invoke retryAnalysis()
      // directly to confirm retry itself resets all of them while keeping reps.
      for (var i = 0; i < 6; i++) {
        await pumpSquat(detector3, 140, const Duration(milliseconds: 90));
        if (container.read(workoutControllerProvider).currentPhase ==
            'DESCENDING') {
          break;
        }
      }
      for (var i = 0; i < 8; i++) {
        await pumpSquat(detector3, 90, const Duration(milliseconds: 90));
        if (container.read(workoutControllerProvider).currentPhase == 'PEAK') {
          break;
        }
      }
      for (var i = 0; i < 3; i++) {
        await pumpSquat(detector3, 90, const Duration(milliseconds: 90));
      }
      expect(container.read(workoutControllerProvider).currentPhase, 'PEAK');
      expect(recordedAcceptedConfidences.last?.temporalContinuity, isNotNull);

      controller.retryAnalysis();
      final detector4 =
          container.read(poseDetectorProvider) as _ControlledPoseDetector;
      expect(createdDetectors, hasLength(4));
      expect(detector4, same(createdDetectors[3]));
      expect(container.read(workoutControllerProvider).repCount, 1);

      final acceptedCountBeforeDirectRetry = recordedAcceptedConfidences.length;
      await pumpSquat(detector4, 170, const Duration(milliseconds: 120));
      expect(
        controller.diagnosticsSnapshot().currentPoseQualityStatus,
        'accepted_pending_stabilization',
      );
      expect(
        recordedAcceptedConfidences,
        hasLength(acceptedCountBeforeDirectRetry),
      );

      await pumpSquat(detector4, 170, const Duration(milliseconds: 120));
      final directRetryState = container.read(workoutControllerProvider);
      expect(directRetryState.repCount, 1);
      expect(directRetryState.currentPhase, 'AWAITING_NEUTRAL');
      expect(directRetryState.currentAngle, closeTo(170.0, 0.01));
      expect(recordedAcceptedConfidences.last?.temporalContinuity, isNull);
      expect(
        recordedAcceptedConfidences.last?.issues,
        contains(MeasurementConfidenceIssue.temporalHistoryUnavailable),
      );
    },
  );

  test(
    'retryAnalysis preserves bestHoldSeconds while resetting hold stabilizer and metric filters',
    () async {
      final createdDetectors = <_ControlledPoseDetector>[];
      final clock = TestFakeClock();
      final container = ProviderContainer(
        overrides: <Override>[
          activeAnalysisExerciseProvider.overrideWithValue(
            ExerciseType.wallSit,
          ),
          exerciseConfigProvider.overrideWith((ref) => _buildWallSitConfig()),
          poseDetectorFactoryProvider.overrideWithValue(() {
            final detector = _ControlledPoseDetector();
            createdDetectors.add(detector);
            return detector;
          }),
          workoutClockProvider.overrideWithValue(clock.now),
          workoutPoseDetectionTimeoutProvider.overrideWithValue(
            const Duration(milliseconds: 10),
          ),
          feedbackDeliveryProvider.overrideWithValue(
            const _NoopFeedbackDelivery(),
          ),
        ],
      );
      final subscription = container.listen<WorkoutState>(
        workoutControllerProvider,
        (previous, next) {},
        fireImmediately: true,
      );
      addTearDown(() async {
        subscription.close();
        container.dispose();
        await Future<void>.delayed(Duration.zero);
      });
      final controller = container.read(workoutControllerProvider.notifier);

      Future<void> pumpPose(
        _ControlledPoseDetector detector,
        Pose pose,
        Duration advance,
      ) async {
        detector.enqueuePoses(<Pose>[pose]);
        await controller.processInputImageForAnalysis(dummyInputImage());
        clock.advance(advance);
      }

      final detector1 = createdDetectors.single;
      // Establish a 2-second wall-sit hold at 90 deg knee / 90 deg hip.
      await pumpPose(
        detector1,
        buildWallSitPose(),
        const Duration(milliseconds: 100),
      );
      await pumpPose(detector1, buildWallSitPose(), const Duration(seconds: 2));
      await pumpPose(
        detector1,
        buildWallSitPose(),
        const Duration(milliseconds: 100),
      );

      final activeHoldState = container.read(workoutControllerProvider);
      expect(activeHoldState.isHolding, isTrue);
      expect(activeHoldState.bestHoldSeconds, closeTo(2.0, 0.001));

      // Fill primary, form, and hold-signal MovingAverageFilters with 135 deg
      // wall-sit poses right before timeout + retry.
      final wideWallSitPose = _buildWallSitPoseWithAngles135();
      for (var i = 0; i < 5; i++) {
        await pumpPose(
          detector1,
          wideWallSitPose,
          const Duration(milliseconds: 100),
        );
      }
      final bestHoldBeforeRetry = container
          .read(workoutControllerProvider)
          .bestHoldSeconds;
      expect(bestHoldBeforeRetry, greaterThanOrEqualTo(2.0));

      final pendingTimeout = Completer<List<Pose>>();
      detector1.enqueueFuture(pendingTimeout.future);
      await expectLater(
        controller.processInputImageForAnalysis(dummyInputImage()),
        throwsA(isA<WorkoutPoseDetectionTimeoutException>()),
      );
      pendingTimeout.complete(const <Pose>[]);
      await Future<void>.delayed(Duration.zero);

      expect(createdDetectors, hasLength(2));
      final detector2 = createdDetectors[1];

      controller.retryAnalysis();
      final afterRetry = container.read(workoutControllerProvider);
      expect(afterRetry.bestHoldSeconds, closeTo(bestHoldBeforeRetry, 0.001));
      expect(afterRetry.currentHoldSeconds, 0.0);
      expect(afterRetry.isHolding, isFalse);

      // 1st valid frame stays pending in PoseAcceptanceStabilizer.
      await pumpPose(
        detector2,
        buildWallSitPose(),
        const Duration(milliseconds: 100),
      );
      expect(
        controller.diagnosticsSnapshot().currentPoseQualityStatus,
        'accepted_pending_stabilization',
      );

      // 2nd valid frame is accepted with clean 90-degree filters (not averaged
      // with stale 135-degree pre-retry frames).
      await pumpPose(
        detector2,
        buildWallSitPose(),
        const Duration(milliseconds: 100),
      );
      final recoveredHoldState = container.read(workoutControllerProvider);
      expect(
        controller.diagnosticsSnapshot().currentPoseQualityStatus,
        'accepted',
      );
      expect(
        recoveredHoldState.bestHoldSeconds,
        closeTo(bestHoldBeforeRetry, 0.001),
      );
      expect(recoveredHoldState.currentHoldSeconds, 0.0);
      expect(recoveredHoldState.currentAngle, closeTo(90.0, 0.01));
      expect(
        recoveredHoldState.calibrationMetrics.currentBackAngle,
        closeTo(90.0, 0.01),
      );
      expect(
        recoveredHoldState.calibrationMetrics.currentHoldSignalValues.valueFor(
          HoldSignal.kneeFlexion,
        ),
        closeTo(90.0, 0.01),
      );
      expect(
        recoveredHoldState.calibrationMetrics.currentHoldSignalValues.valueFor(
          HoldSignal.hipFlexion,
        ),
        closeTo(90.0, 0.01),
      );
    },
  );
}

_Harness _buildHarness({
  required _ControlledPoseDetector detector,
  required TestFakeClock clock,
  ExerciseType exerciseType = ExerciseType.squat,
  Duration poseDetectionTimeout = defaultWorkoutPoseDetectionTimeout,
  FeedbackDeliveryPort? feedbackDelivery,
}) {
  final container = ProviderContainer(
    overrides: <Override>[
      activeAnalysisExerciseProvider.overrideWithValue(exerciseType),
      exerciseConfigProvider.overrideWith(
        (ref) => exerciseType == ExerciseType.plank
            ? buildPlankConfig()
            : buildSquatConfig(),
      ),
      poseDetectorProvider.overrideWith((ref) => detector),
      workoutClockProvider.overrideWithValue(clock.now),
      workoutPoseDetectionTimeoutProvider.overrideWithValue(
        poseDetectionTimeout,
      ),
      feedbackDeliveryProvider.overrideWithValue(
        feedbackDelivery ?? const _NoopFeedbackDelivery(),
      ),
    ],
  );
  final subscription = container.listen<WorkoutState>(
    workoutControllerProvider,
    (previous, next) {},
    fireImmediately: true,
  );
  return _Harness(
    container: container,
    subscription: subscription,
    controller: container.read(workoutControllerProvider.notifier),
  );
}

class _Harness {
  const _Harness({
    required this.container,
    required this.subscription,
    required this.controller,
  });

  final ProviderContainer container;
  final ProviderSubscription<WorkoutState> subscription;
  final WorkoutController controller;

  void dispose() {
    subscription.close();
    container.dispose();
  }
}

class _ControlledPoseDetector implements PoseDetector {
  _ControlledPoseDetector({this.closeError});

  final Object? closeError;
  final Queue<Future<List<Pose>> Function()> _outcomes =
      Queue<Future<List<Pose>> Function()>();
  int processCallCount = 0;
  int closeCount = 0;

  void enqueuePoses(List<Pose> poses) {
    _outcomes.add(() => Future<List<Pose>>.value(poses));
  }

  void enqueueError(Object error) {
    _outcomes.add(() => Future<List<Pose>>.error(error, StackTrace.current));
  }

  void enqueueFuture(Future<List<Pose>> outcome) {
    _outcomes.add(() => outcome);
  }

  @override
  Future<List<Pose>> processImage(InputImage inputImage) {
    processCallCount++;
    if (_outcomes.isEmpty) {
      throw StateError('No queued detector outcome.');
    }
    return _outcomes.removeFirst()();
  }

  @override
  Future<void> close() async {
    closeCount++;
    if (closeError != null) {
      throw closeError!;
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RecordingFeedbackDelivery implements FeedbackDeliveryPort {
  int deliveredCount = 0;
  int stopCount = 0;

  @override
  Future<FeedbackDeliveryResult> deliver(FeedbackDeliveryCue cue) async {
    deliveredCount++;
    return FeedbackDeliveryResult(
      disposition: FeedbackDeliveryDisposition.delivered,
      cue: cue,
    );
  }

  @override
  void reset() {}

  @override
  Future<void> stop() async {
    stopCount++;
  }
}

class _NoopFeedbackDelivery implements FeedbackDeliveryPort {
  const _NoopFeedbackDelivery();

  @override
  Future<FeedbackDeliveryResult> deliver(FeedbackDeliveryCue cue) async {
    return FeedbackDeliveryResult(
      disposition: FeedbackDeliveryDisposition.delivered,
      cue: cue,
    );
  }

  @override
  void reset() {}

  @override
  Future<void> stop() async {}
}

ExerciseConfig _buildWallSitConfig() {
  return ExerciseConfig(
    name: 'Wall Sit',
    primaryJoint: PoseLandmarkType.leftKnee,
    joint1: PoseLandmarkType.leftHip,
    joint2: PoseLandmarkType.leftAnkle,
    thresholdNeutral: 130.0,
    thresholdActive: 120.0,
    thresholdPeak: 0.0,
    wallSitPosture: const WallSitPostureConfig(
      activeKneeMaxAngle: 130.0,
      kneeMinAngle: 80.0,
      kneeMaxAngle: 120.0,
      hipMinAngle: 70.0,
      hipMaxAngle: 120.0,
      torsoMinAngle: 155.0,
      breakGraceDuration: Duration(milliseconds: 500),
    ),
    holdSignals: HoldSignalExtractionConfig(
      referenceSide: HoldSide.left,
      definitions: const <HoldSignal, PoseAngleLandmarks>{
        HoldSignal.kneeFlexion: PoseAngleLandmarks(
          first: PoseLandmarkType.leftHip,
          middle: PoseLandmarkType.leftKnee,
          last: PoseLandmarkType.leftAnkle,
        ),
        HoldSignal.hipFlexion: PoseAngleLandmarks(
          first: PoseLandmarkType.leftShoulder,
          middle: PoseLandmarkType.leftHip,
          last: PoseLandmarkType.leftKnee,
        ),
        HoldSignal.torsoAlignment: PoseAngleLandmarks(
          first: PoseLandmarkType.leftEar,
          middle: PoseLandmarkType.leftShoulder,
          last: PoseLandmarkType.leftHip,
        ),
      },
    ),
  );
}

Pose _buildWallSitPoseWithAngles135() {
  const diagonalOffset = 0.7071067811865476;
  return Pose(
    landmarks: <PoseLandmarkType, PoseLandmark>{
      PoseLandmarkType.leftEar: buildLandmark(PoseLandmarkType.leftEar, -2, 0),
      PoseLandmarkType.leftShoulder: buildLandmark(
        PoseLandmarkType.leftShoulder,
        -1,
        0,
      ),
      PoseLandmarkType.leftHip: buildLandmark(PoseLandmarkType.leftHip, 0, 0),
      PoseLandmarkType.leftKnee: buildLandmark(
        PoseLandmarkType.leftKnee,
        diagonalOffset,
        diagonalOffset,
      ),
      PoseLandmarkType.leftAnkle: buildLandmark(
        PoseLandmarkType.leftAnkle,
        diagonalOffset + 1.0,
        diagonalOffset,
      ),
    },
  );
}

class _RecordingConfidenceRangeRepCoordinator implements RangeRepCoordinator {
  _RecordingConfidenceRangeRepCoordinator({
    required RangeRepCoordinator inner,
    required List<MeasurementConfidenceBreakdown?> recordedAcceptedConfidences,
  }) : _inner = inner,
       _recordedAcceptedConfidences = recordedAcceptedConfidences;

  final RangeRepCoordinator _inner;
  final List<MeasurementConfidenceBreakdown?> _recordedAcceptedConfidences;

  @override
  RangeRepCoordinatorFrameResult processFrame({
    required ExerciseMetrics metrics,
    required DateTime now,
    required bool isAcceptedPoseFrame,
    required bool didBecomeStableTracking,
    required Set<RangeRepSide>? qualityAcceptedRangeRepSides,
    required RangeRepSide? preferredRangeRepSide,
  }) {
    if (isAcceptedPoseFrame) {
      _recordedAcceptedConfidences.add(
        metrics.leftRangeRepMetrics.measurementConfidence,
      );
    }
    return _inner.processFrame(
      metrics: metrics,
      now: now,
      isAcceptedPoseFrame: isAcceptedPoseFrame,
      didBecomeStableTracking: didBecomeStableTracking,
      qualityAcceptedRangeRepSides: qualityAcceptedRangeRepSides,
      preferredRangeRepSide: preferredRangeRepSide,
    );
  }

  @override
  RangeRepCoordinatorStateSnapshot handleLifecycleInterruption({
    String? reason,
  }) {
    return _inner.handleLifecycleInterruption(reason: reason);
  }

  @override
  RangeRepCoordinatorDiagnosticsState diagnosticsState() {
    return _inner.diagnosticsState();
  }
}
