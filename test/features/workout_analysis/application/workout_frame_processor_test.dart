import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/common_frame_pose_pipeline.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/engine_kind.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/exercise_metrics.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/hold_coordinator.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/pose_acceptance_stabilizer.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/pose_quality_policy.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/range_rep_coordinator.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/workout_analysis_runtime.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/workout_frame_processor.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/hold_analysis_engine.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/exercise_config.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/exercise_type.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/hold_contract.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/range_rep_contract.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/range_rep_analysis_engine.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/range_rep_validation_policy.dart';
import 'package:pose_estimation_app/features/workout_analysis/infrastructure/converters/input_image_converter.dart';

import '../../../support/workout_analysis_test_support.dart';

void main() {
  test(
    'camera orchestration owns reentrant and throttled drops and always releases the gate',
    () async {
      final clock = TestFakeClock();
      final cameraResult = Completer<FramePosePipelineResult>();
      final pipeline = _ControlledFramePosePipeline(
        cameraResult: cameraResult.future,
        inputResult: Future<FramePosePipelineResult>.value(
          const FramePosePipelineResult.noPose(poseCount: 0),
        ),
      );
      final runtime = _buildRuntime(
        clock: clock,
        pipeline: pipeline,
        diagnosticsEnabled: true,
      );
      final events = <String>[];
      var detectorReads = 0;
      final processor = WorkoutFrameProcessor(
        runtime: runtime,
        clock: clock.now,
        callbacks: WorkoutFrameProcessorCallbacks(
          onCameraFrameObserved: () => events.add('camera'),
          onAnalysisFrameObserved: () => events.add('analysis'),
          onTrackingResult: (result, observedAt) {
            events.add('tracking:${result.kind.name}');
          },
          onDetectedPoseFrame: (frame, observedAt) {
            events.add('frame:${frame.kind.name}');
          },
        ),
      );

      final firstFuture = processor.processCameraImage(
        image: _FakeCameraImage(),
        sensorOrientation: 90,
        cameraLensDirection: CameraLensDirection.back,
        deviceOrientation: DeviceOrientation.portraitUp,
        readDetector: () {
          detectorReads++;
          return TestQueuedPoseDetector();
        },
        isPaused: () => false,
      );
      final second = await processor.processCameraImage(
        image: _FakeCameraImage(),
        sensorOrientation: 90,
        cameraLensDirection: CameraLensDirection.back,
        deviceOrientation: DeviceOrientation.portraitUp,
        readDetector: () {
          detectorReads++;
          return TestQueuedPoseDetector();
        },
        isPaused: () => false,
      );

      expect(second.status, WorkoutFrameProcessingStatus.reentrantDrop);
      cameraResult.complete(const FramePosePipelineResult.noPose(poseCount: 0));
      final first = await firstFuture;
      final third = await processor.processCameraImage(
        image: _FakeCameraImage(),
        sensorOrientation: 90,
        cameraLensDirection: CameraLensDirection.back,
        deviceOrientation: DeviceOrientation.portraitUp,
        readDetector: () {
          detectorReads++;
          return TestQueuedPoseDetector();
        },
        isPaused: () => false,
      );

      expect(first.status, WorkoutFrameProcessingStatus.analyzed);
      expect(third.status, WorkoutFrameProcessingStatus.throttledDrop);
      expect(detectorReads, 1);
      expect(pipeline.cameraProcessCallCount, 1);
      expect(pipeline.finishCallCount, 1);
      expect(events, <String>[
        'camera',
        'camera',
        'analysis',
        'tracking:noPose',
        'frame:noPose',
        'camera',
      ]);

      final snapshot = runtime.diagnosticsReporter.snapshot(now: clock.now());
      expect(snapshot.cameraFrameCount, 3);
      expect(snapshot.analysisAttemptCount, 1);
      expect(snapshot.analysisCompletedCount, 1);
      expect(snapshot.reentrantDropCount, 1);
      expect(snapshot.throttledFrameCount, 1);
      expect(snapshot.noPoseFrameCount, 1);
    },
  );

  test('camera timeout releases the frame gate for a safe retry', () async {
    final clock = TestFakeClock();
    final pipeline = _DetectorCallingFramePosePipeline();
    final runtime = _buildRuntime(
      clock: clock,
      pipeline: pipeline,
      diagnosticsEnabled: true,
    );
    final pendingPoses = Completer<List<Pose>>();
    final processor = WorkoutFrameProcessor(
      runtime: runtime,
      clock: clock.now,
      poseDetectionTimeout: const Duration(milliseconds: 10),
      callbacks: WorkoutFrameProcessorCallbacks(
        onCameraFrameObserved: () {},
        onAnalysisFrameObserved: () {},
        onTrackingResult: (result, observedAt) {},
        onDetectedPoseFrame: (frame, observedAt) {},
      ),
    );

    final timedOut = await processor.processCameraImage(
      image: _FakeCameraImage(),
      sensorOrientation: 90,
      cameraLensDirection: CameraLensDirection.back,
      deviceOrientation: DeviceOrientation.portraitUp,
      readDetector: () => _PendingPoseDetector(pendingPoses.future),
      isPaused: () => false,
    );

    expect(timedOut.status, WorkoutFrameProcessingStatus.timedOut);
    expect(pipeline.finishCallCount, 1);

    processor.resetAfterFailure();
    clock.advance(const Duration(milliseconds: 100));
    final recoveryDetector = TestQueuedPoseDetector()..enqueue(const <Pose>[]);
    final recovered = await processor.processCameraImage(
      image: _FakeCameraImage(),
      sensorOrientation: 90,
      cameraLensDirection: CameraLensDirection.back,
      deviceOrientation: DeviceOrientation.portraitUp,
      readDetector: () => recoveryDetector,
      isPaused: () => false,
    );

    expect(recovered.status, WorkoutFrameProcessingStatus.analyzed);
    expect(pipeline.finishCallCount, 2);
    pendingPoses.complete(const <Pose>[]);
  });

  test(
    'accepted direct input is converted to an exercise-neutral detected frame',
    () async {
      final clock = TestFakeClock();
      final pose = buildSquatPose(angle: 170, defaultLikelihood: 0.80);
      final assessment = const PoseQualityPolicy().assess(
        pose: pose,
        config: buildSquatConfig(),
        engineKind: EngineKind.rangeRep,
        rangeRepContract: RangeRepContracts.squat,
      );
      final pipeline = _ControlledFramePosePipeline(
        cameraResult: Future<FramePosePipelineResult>.value(
          const FramePosePipelineResult.noPose(poseCount: 0),
        ),
        inputResult: Future<FramePosePipelineResult>.value(
          FramePosePipelineResult.accepted(
            poseCount: 1,
            selectedPose: pose,
            selectedAssessment: assessment,
            didBecomeStableTracking: true,
          ),
        ),
      );
      final runtime = _buildRuntime(
        clock: clock,
        pipeline: pipeline,
        diagnosticsEnabled: true,
      );
      WorkoutDetectedPoseFrame? detectedFrame;
      var analysisFrames = 0;
      final processor = WorkoutFrameProcessor(
        runtime: runtime,
        clock: clock.now,
        callbacks: WorkoutFrameProcessorCallbacks(
          onCameraFrameObserved: () {},
          onAnalysisFrameObserved: () => analysisFrames++,
          onTrackingResult: (result, observedAt) {},
          onDetectedPoseFrame: (frame, observedAt) {
            detectedFrame = frame;
          },
        ),
      );

      final outcome = await processor.processInputImage(
        inputImage: dummyInputImage(),
        readDetector: TestQueuedPoseDetector.new,
        isPaused: () => false,
      );

      expect(outcome.status, WorkoutFrameProcessingStatus.analyzed);
      expect(analysisFrames, 1);
      expect(detectedFrame, isNotNull);
      expect(detectedFrame!.kind, WorkoutPoseFrameKind.accepted);
      expect(detectedFrame!.didBecomeStableTracking, isTrue);
      expect(detectedFrame!.metrics.hasPose, isTrue);
      expect(detectedFrame!.metrics.primaryAngle, closeTo(170, 0.001));
      expect(
        detectedFrame!.qualityAcceptedRangeRepSides,
        contains(RangeRepSide.left),
      );

      final snapshot = runtime.diagnosticsReporter.snapshot(now: clock.now());
      expect(snapshot.analysisAttemptCount, 1);
      expect(snapshot.analysisCompletedCount, 1);
      expect(snapshot.detectedPoseFrameCount, 1);
      expect(snapshot.analysisExceptionCount, 0);
    },
  );

  test(
    'pose timeout suspends processing and late detector results stay stale',
    () async {
      final clock = TestFakeClock();
      final pendingPoses = Completer<List<Pose>>();
      final pendingDetector = _PendingPoseDetector(pendingPoses.future);
      final runtime = _buildRuntime(clock: clock, diagnosticsEnabled: true);
      final detectedKinds = <WorkoutPoseFrameKind>[];
      var detectorReads = 0;
      final processor = WorkoutFrameProcessor(
        runtime: runtime,
        clock: clock.now,
        poseDetectionTimeout: const Duration(milliseconds: 10),
        callbacks: WorkoutFrameProcessorCallbacks(
          onCameraFrameObserved: () {},
          onAnalysisFrameObserved: () {},
          onTrackingResult: (result, observedAt) {},
          onDetectedPoseFrame: (frame, observedAt) {
            detectedKinds.add(frame.kind);
          },
        ),
      );

      final timedOut = await processor.processInputImage(
        inputImage: dummyInputImage(),
        readDetector: () {
          detectorReads++;
          return pendingDetector;
        },
        isPaused: () => false,
      );
      final blocked = await processor.processInputImage(
        inputImage: dummyInputImage(),
        readDetector: () {
          detectorReads++;
          return pendingDetector;
        },
        isPaused: () => false,
      );

      expect(timedOut.status, WorkoutFrameProcessingStatus.timedOut);
      expect(timedOut.error, isA<WorkoutPoseDetectionTimeoutException>());
      expect(processor.isSuspendedAfterTimeout, isTrue);
      expect(blocked.status, WorkoutFrameProcessingStatus.blocked);
      expect(detectorReads, 1);

      processor.resetAfterFailure();
      expect(processor.isSuspendedAfterTimeout, isFalse);
      pendingPoses.complete(<Pose>[buildSquatPose(angle: 170)]);
      await pumpEventQueue();

      final recoveryDetector = TestQueuedPoseDetector()
        ..enqueue(<Pose>[buildSquatPose(angle: 170)])
        ..enqueue(<Pose>[buildSquatPose(angle: 170)]);
      final firstRecovery = await processor.processInputImage(
        inputImage: dummyInputImage(),
        readDetector: () => recoveryDetector,
        isPaused: () => false,
      );
      final secondRecovery = await processor.processInputImage(
        inputImage: dummyInputImage(),
        readDetector: () => recoveryDetector,
        isPaused: () => false,
      );

      expect(firstRecovery.status, WorkoutFrameProcessingStatus.analyzed);
      expect(secondRecovery.status, WorkoutFrameProcessingStatus.analyzed);
      expect(detectedKinds, <WorkoutPoseFrameKind>[
        WorkoutPoseFrameKind.pendingAcceptance,
        WorkoutPoseFrameKind.accepted,
      ]);

      final snapshot = runtime.diagnosticsReporter.snapshot(now: clock.now());
      expect(snapshot.analysisAttemptCount, 3);
      expect(snapshot.analysisCompletedCount, 2);
      expect(snapshot.analysisExceptionCount, 1);
      expect(snapshot.analysisTimeoutCount, 1);
    },
  );

  test(
    'non-detector timeout exceptions stay ordinary processing failures',
    () async {
      final clock = TestFakeClock();
      final pipeline = _ControlledFramePosePipeline(
        cameraResult: Future<FramePosePipelineResult>.value(
          const FramePosePipelineResult.noPose(poseCount: 0),
        ),
        inputError: TimeoutException('metric extraction timeout'),
      );
      final runtime = _buildRuntime(
        clock: clock,
        pipeline: pipeline,
        diagnosticsEnabled: true,
      );
      final processor = WorkoutFrameProcessor(
        runtime: runtime,
        clock: clock.now,
        poseDetectionTimeout: const Duration(milliseconds: 10),
        callbacks: WorkoutFrameProcessorCallbacks(
          onCameraFrameObserved: () {},
          onAnalysisFrameObserved: () {},
          onTrackingResult: (result, observedAt) {},
          onDetectedPoseFrame: (frame, observedAt) {},
        ),
      );

      final outcome = await processor.processInputImage(
        inputImage: dummyInputImage(),
        readDetector: TestQueuedPoseDetector.new,
        isPaused: () => false,
      );

      expect(outcome.status, WorkoutFrameProcessingStatus.failed);
      expect(outcome.error, isA<TimeoutException>());
      expect(processor.isSuspendedAfterTimeout, isFalse);

      final snapshot = runtime.diagnosticsReporter.snapshot(now: clock.now());
      expect(snapshot.analysisExceptionCount, 1);
      expect(snapshot.analysisTimeoutCount, 0);
    },
  );

  test(
    'pipeline failures are returned with their stack and recorded once',
    () async {
      final clock = TestFakeClock();
      final pipeline = _ControlledFramePosePipeline(
        cameraError: StateError('camera failed'),
        inputError: StateError('input failed'),
      );
      final runtime = _buildRuntime(
        clock: clock,
        pipeline: pipeline,
        diagnosticsEnabled: true,
      );
      final processor = WorkoutFrameProcessor(
        runtime: runtime,
        clock: clock.now,
        callbacks: WorkoutFrameProcessorCallbacks(
          onCameraFrameObserved: () {},
          onAnalysisFrameObserved: () {},
          onTrackingResult: (result, observedAt) {},
          onDetectedPoseFrame: (frame, observedAt) {},
        ),
      );

      final outcome = await processor.processInputImage(
        inputImage: dummyInputImage(),
        readDetector: TestQueuedPoseDetector.new,
        isPaused: () => false,
      );

      expect(outcome.status, WorkoutFrameProcessingStatus.failed);
      expect(outcome.error, isA<StateError>());
      expect(outcome.stackTrace, isNotNull);
      final snapshot = runtime.diagnosticsReporter.snapshot(now: clock.now());
      expect(snapshot.analysisAttemptCount, 1);
      expect(snapshot.analysisCompletedCount, 0);
      expect(snapshot.analysisExceptionCount, 1);
    },
  );

  test(
    'timeout closes old detector once, creates replacement, and ignores late results and errors',
    () async {
      final clock = TestFakeClock();
      final pendingLatePose = Completer<List<Pose>>();
      final timedOutDetector = _CloseTrackingPoseDetector()
        ..enqueueFuture(pendingLatePose.future);
      final replacementDetector = _CloseTrackingPoseDetector()
        ..enqueuePoses(<Pose>[buildSquatPose(angle: 170)]);
      var factoryCalls = 0;
      final detectedKinds = <WorkoutPoseFrameKind>[];
      final runtime = _buildRuntime(clock: clock, diagnosticsEnabled: true);
      final processor = WorkoutFrameProcessor(
        runtime: runtime,
        clock: clock.now,
        poseDetectionTimeout: const Duration(milliseconds: 10),
        createDetector: () {
          factoryCalls++;
          return replacementDetector;
        },
        callbacks: WorkoutFrameProcessorCallbacks(
          onCameraFrameObserved: () {},
          onAnalysisFrameObserved: () {},
          onTrackingResult: (result, observedAt) {},
          onDetectedPoseFrame: (frame, observedAt) {
            detectedKinds.add(frame.kind);
          },
        ),
      );

      final timedOut = await processor.processInputImage(
        inputImage: dummyInputImage(),
        readDetector: () => timedOutDetector,
        isPaused: () => false,
      );

      expect(timedOut.status, WorkoutFrameProcessingStatus.timedOut);
      expect(timedOutDetector.closeCount, 1);
      expect(factoryCalls, 1);
      expect(processor.consumeDetectorRefreshedFlag(), isTrue);
      expect(processor.consumeDetectorRefreshedFlag(), isFalse);

      // Idempotent guard should never invoke native close() twice.
      await closePoseDetectorOnce(timedOutDetector);
      expect(timedOutDetector.closeCount, 1);

      // Late result on the closed detector must not reach callbacks.
      pendingLatePose.complete(<Pose>[buildSquatPose(angle: 90)]);
      await Future<void>.delayed(Duration.zero);
      expect(detectedKinds, isEmpty);

      processor.resetAfterFailure();
      final recovery = await processor.processInputImage(
        inputImage: dummyInputImage(),
        // Even if the caller's reader still points at the old instance,
        // the processor uses its freshly created replacement detector.
        readDetector: () => timedOutDetector,
        isPaused: () => false,
      );
      expect(recovery.status, WorkoutFrameProcessingStatus.analyzed);
      expect(timedOutDetector.processCallCount, 1);
      expect(replacementDetector.processCallCount, 1);

      // Also verify late errors from a timed-out detector after timeout do not
      // trigger unhandled async Zone errors.
      final pendingLateError = Completer<List<Pose>>();
      replacementDetector.enqueueFuture(pendingLateError.future);
      final thirdDetector = _CloseTrackingPoseDetector()
        ..enqueuePoses(<Pose>[buildSquatPose(angle: 170)]);
      final processorWithLateError = WorkoutFrameProcessor(
        runtime: _buildRuntime(clock: clock, diagnosticsEnabled: false),
        clock: clock.now,
        poseDetectionTimeout: const Duration(milliseconds: 10),
        createDetector: () => thirdDetector,
        callbacks: WorkoutFrameProcessorCallbacks(
          onCameraFrameObserved: () {},
          onAnalysisFrameObserved: () {},
          onTrackingResult: (result, observedAt) {},
          onDetectedPoseFrame: (frame, observedAt) {},
        ),
      );
      final timedOut2 = await processorWithLateError.processInputImage(
        inputImage: dummyInputImage(),
        readDetector: () => replacementDetector,
        isPaused: () => false,
      );
      expect(timedOut2.status, WorkoutFrameProcessingStatus.timedOut);
      expect(replacementDetector.closeCount, 1);
      pendingLateError.completeError(StateError('late native error'));
      await Future<void>.delayed(Duration.zero);
    },
  );

  test(
    'camera path surfaces detector close failure via failed outcome and still uses replacement detector',
    () async {
      final clock = TestFakeClock();
      final pendingPose = Completer<List<Pose>>();
      final failingCloseDetector = _CloseTrackingPoseDetector(
        closeError: StateError('close failure'),
      )..enqueueFuture(pendingPose.future);
      final replacementDetector = _CloseTrackingPoseDetector()
        ..enqueuePoses(<Pose>[buildSquatPose(angle: 170)]);
      final runtime = _buildRuntime(
        clock: clock,
        pipeline: _DetectorCallingFramePosePipeline(),
        diagnosticsEnabled: true,
      );
      final processor = WorkoutFrameProcessor(
        runtime: runtime,
        clock: clock.now,
        poseDetectionTimeout: const Duration(milliseconds: 10),
        createDetector: () => replacementDetector,
        callbacks: WorkoutFrameProcessorCallbacks(
          onCameraFrameObserved: () {},
          onAnalysisFrameObserved: () {},
          onTrackingResult: (result, observedAt) {},
          onDetectedPoseFrame: (frame, observedAt) {},
        ),
      );

      final loggedMessages = <String>[];
      final originalDebugPrint = debugPrint;
      late final WorkoutFrameProcessingOutcome outcome;
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message != null) {
          loggedMessages.add(message);
        }
      };
      try {
        outcome = await processor.processCameraImage(
          image: _FakeCameraImage(),
          sensorOrientation: 0,
          cameraLensDirection: null,
          deviceOrientation: null,
          readDetector: () => failingCloseDetector,
          isPaused: () => false,
        );
      } finally {
        debugPrint = originalDebugPrint;
      }

      expect(outcome.status, WorkoutFrameProcessingStatus.failed);
      expect(
        outcome.error,
        isA<StateError>().having((e) => e.message, 'message', 'close failure'),
      );
      expect(failingCloseDetector.closeCount, 1);
      expect(processor.isSuspendedAfterTimeout, isFalse);
      expect(
        loggedMessages,
        contains(contains('PoseDetector close failed after timeout')),
      );

      pendingPose.complete(const <Pose>[]);
      await Future<void>.delayed(Duration.zero);

      clock.advance(const Duration(milliseconds: 100));
      final nextOutcome = await processor.processCameraImage(
        image: _FakeCameraImage(),
        sensorOrientation: 0,
        cameraLensDirection: null,
        deviceOrientation: null,
        readDetector: () => failingCloseDetector,
        isPaused: () => false,
      );
      expect(nextOutcome.status, WorkoutFrameProcessingStatus.analyzed);
      expect(replacementDetector.processCallCount, 1);
      expect(failingCloseDetector.processCallCount, 1);

      final snapshot = runtime.diagnosticsReporter.snapshot(now: clock.now());
      expect(snapshot.analysisTimeoutCount, 1);
      expect(snapshot.analysisExceptionCount, 2);
    },
  );

  test(
    'resetAfterFailure clears camera throttle gate and temporal camera context',
    () async {
      final clock = TestFakeClock();
      final pipeline = WorkoutFramePosePipeline(
        inputImageConverter: const _FakeInputImageConverter(),
        analysisFrameInterval: const Duration(milliseconds: 100),
      );
      final runtime = _buildRuntime(
        clock: clock,
        pipeline: pipeline,
        diagnosticsEnabled: false,
      );
      final detector = TestQueuedPoseDetector()
        ..enqueue(const <Pose>[])
        ..enqueue(const <Pose>[]);
      final processor = WorkoutFrameProcessor(
        runtime: runtime,
        clock: clock.now,
        callbacks: WorkoutFrameProcessorCallbacks(
          onCameraFrameObserved: () {},
          onAnalysisFrameObserved: () {},
          onTrackingResult: (result, observedAt) {},
          onDetectedPoseFrame: (frame, observedAt) {},
        ),
      );

      final first = await processor.processCameraImage(
        image: _FakeCameraImage(),
        sensorOrientation: 90,
        cameraLensDirection: CameraLensDirection.back,
        deviceOrientation: DeviceOrientation.portraitUp,
        readDetector: () => detector,
        isPaused: () => false,
      );
      expect(first.status, WorkoutFrameProcessingStatus.analyzed);

      final throttled = await processor.processCameraImage(
        image: _FakeCameraImage(),
        sensorOrientation: 90,
        cameraLensDirection: CameraLensDirection.back,
        deviceOrientation: DeviceOrientation.portraitUp,
        readDetector: () => detector,
        isPaused: () => false,
      );
      expect(throttled.status, WorkoutFrameProcessingStatus.throttledDrop);

      processor.resetAfterFailure();

      // Without advancing the clock, the cleared throttle gate lets the post-retry
      // camera frame proceed immediately.
      final postReset = await processor.processCameraImage(
        image: _FakeCameraImage(),
        sensorOrientation: 90,
        cameraLensDirection: CameraLensDirection.back,
        deviceOrientation: DeviceOrientation.portraitUp,
        readDetector: () => detector,
        isPaused: () => false,
      );
      expect(postReset.status, WorkoutFrameProcessingStatus.analyzed);
    },
  );

  test(
    'records elapsed processing duration using injected processingStopwatchFactory',
    () async {
      final clock = TestFakeClock();
      final stopwatch = _FakeStopwatch();
      final pipeline = _ControlledFramePosePipeline(
        cameraResult: Future<FramePosePipelineResult>.value(
          const FramePosePipelineResult.noPose(poseCount: 0),
        ),
        inputResult: Future<FramePosePipelineResult>.value(
          const FramePosePipelineResult.converterDrop(),
        ),
        onProcessInputImage: () {
          stopwatch.advance(const Duration(milliseconds: 3));
        },
      );
      final runtime = _buildRuntime(
        clock: clock,
        pipeline: pipeline,
        diagnosticsEnabled: true,
      );
      final processor = WorkoutFrameProcessor(
        runtime: runtime,
        clock: clock.now,
        processingStopwatchFactory: () => stopwatch,
        callbacks: WorkoutFrameProcessorCallbacks(
          onCameraFrameObserved: () {},
          onAnalysisFrameObserved: () {},
          onTrackingResult: (result, observedAt) {},
          onDetectedPoseFrame: (frame, observedAt) {},
        ),
      );

      final outcome = await processor.processInputImage(
        inputImage: dummyInputImage(),
        readDetector: TestQueuedPoseDetector.new,
        isPaused: () => false,
      );

      expect(outcome.status, WorkoutFrameProcessingStatus.converterDrop);
      final snapshot = runtime.diagnosticsReporter.snapshot(now: clock.now());
      expect(stopwatch.didStart, isTrue);
      expect(snapshot.converterDropCount, 1);
      expect(snapshot.frameProcessingMsMax, 3);
    },
  );
}

WorkoutAnalysisRuntime _buildRuntime({
  required TestFakeClock clock,
  WorkoutFramePosePipeline? pipeline,
  required bool diagnosticsEnabled,
}) {
  return const WorkoutAnalysisRuntimeFactory().create(
    activeExercise: ExerciseType.squat,
    config: buildSquatConfig(),
    clock: clock.now,
    framePosePipelineFactory:
        ({required PoseAcceptanceStabilizer poseAcceptanceStabilizer}) {
          return pipeline ??
              WorkoutFramePosePipeline(
                poseAcceptanceStabilizer: poseAcceptanceStabilizer,
              );
        },
    rangeRepCoordinatorFactory:
        ({
          required RangeRepAnalysisEngine engine,
          required ExerciseConfig config,
          required RangeRepContract rangeRepContract,
          required RangeRepValidationConfig rangeRepValidationConfig,
        }) {
          return DefaultRangeRepCoordinator(
            engine: engine,
            config: config,
            rangeRepContract: rangeRepContract,
            rangeRepValidationConfig: rangeRepValidationConfig,
          );
        },
    holdCoordinatorFactory:
        ({
          required HoldAnalysisEngine engine,
          required ExerciseConfig config,
          required HoldContract holdContract,
        }) {
          return DefaultHoldCoordinator(
            engine: engine,
            config: config,
            holdContract: holdContract,
          );
        },
    diagnosticsEnabled: diagnosticsEnabled,
  );
}

class _DetectorCallingFramePosePipeline extends WorkoutFramePosePipeline {
  int finishCallCount = 0;

  @override
  Future<FramePosePipelineResult> processCameraFrame({
    required CameraImage image,
    required int sensorOrientation,
    required DeviceOrientation? deviceOrientation,
    required CameraLensDirection? lensDirection,
    required PoseDetector detector,
    required PoseQualityAssessor assessPose,
  }) async {
    final poses = await detector.processImage(dummyInputImage());
    return FramePosePipelineResult.noPose(poseCount: poses.length);
  }

  @override
  void finishCameraFrame() {
    finishCallCount++;
    super.finishCameraFrame();
  }
}

class _ControlledFramePosePipeline extends WorkoutFramePosePipeline {
  _ControlledFramePosePipeline({
    this.cameraResult,
    this.inputResult,
    this.cameraError,
    this.inputError,
    this.onProcessInputImage,
  }) : assert(cameraResult != null || cameraError != null),
       assert(inputResult != null || inputError != null);

  final Future<FramePosePipelineResult>? cameraResult;
  final Future<FramePosePipelineResult>? inputResult;
  final Object? cameraError;
  final Object? inputError;
  final void Function()? onProcessInputImage;
  int cameraProcessCallCount = 0;
  int finishCallCount = 0;

  @override
  Future<FramePosePipelineResult> processCameraFrame({
    required CameraImage image,
    required int sensorOrientation,
    required DeviceOrientation? deviceOrientation,
    required CameraLensDirection? lensDirection,
    required PoseDetector detector,
    required PoseQualityAssessor assessPose,
  }) {
    cameraProcessCallCount++;
    final error = cameraError;
    if (error != null) {
      return Future<FramePosePipelineResult>.error(error, StackTrace.current);
    }
    return cameraResult!;
  }

  @override
  Future<FramePosePipelineResult> processInputImage({
    required InputImage inputImage,
    required PoseDetector detector,
    required PoseQualityAssessor assessPose,
  }) {
    onProcessInputImage?.call();
    final error = inputError;
    if (error != null) {
      return Future<FramePosePipelineResult>.error(error, StackTrace.current);
    }
    return inputResult!;
  }

  @override
  void finishCameraFrame() {
    finishCallCount++;
    super.finishCameraFrame();
  }
}

class _FakeStopwatch implements Stopwatch {
  Duration _elapsed = Duration.zero;
  bool didStart = false;
  bool _isRunning = false;

  void advance(Duration duration) {
    if (_isRunning) {
      _elapsed += duration;
    }
  }

  @override
  Duration get elapsed => _elapsed;

  @override
  int get elapsedMicroseconds => _elapsed.inMicroseconds;

  @override
  int get elapsedMilliseconds => _elapsed.inMilliseconds;

  @override
  int get elapsedTicks => _elapsed.inMicroseconds;

  @override
  int get frequency => 1000000;

  @override
  bool get isRunning => _isRunning;

  @override
  void reset() {
    _elapsed = Duration.zero;
  }

  @override
  void start() {
    didStart = true;
    _isRunning = true;
  }

  @override
  void stop() {
    _isRunning = false;
  }
}

class _PendingPoseDetector implements PoseDetector {
  _PendingPoseDetector(this._result);

  final Future<List<Pose>> _result;

  @override
  Future<List<Pose>> processImage(InputImage inputImage) => _result;

  @override
  Future<void> close() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeCameraImage implements CameraImage {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeInputImageConverter implements InputImageConverter {
  const _FakeInputImageConverter();

  @override
  InputImageConversionResult convert(
    CameraImage image, {
    required int sensorOrientation,
    required DeviceOrientation? deviceOrientation,
    required CameraLensDirection? lensDirection,
  }) {
    return InputImageConversionSuccess(dummyInputImage());
  }
}

class _CloseTrackingPoseDetector implements PoseDetector {
  _CloseTrackingPoseDetector({this.closeError});

  final Object? closeError;
  final List<Future<List<Pose>> Function()> _outcomes =
      <Future<List<Pose>> Function()>[];
  int processCallCount = 0;
  int closeCount = 0;

  void enqueuePoses(List<Pose> poses) {
    _outcomes.add(() => Future<List<Pose>>.value(poses));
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
    return _outcomes.removeAt(0)();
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
