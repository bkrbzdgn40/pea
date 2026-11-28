import 'package:flutter_test/flutter_test.dart';
import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/common_frame_pose_pipeline.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/engine_kind.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/exercise_metrics.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/pose_quality_policy.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/range_rep_contract.dart';

import '../../../support/workout_analysis_test_support.dart';

void main() {
  group('WorkoutFramePosePipeline', () {
    test(
      'camera frame gate blocks reentrant and throttled frames until the interval elapses',
      () {
        final pipeline = WorkoutFramePosePipeline();
        final clock = TestFakeClock();

        expect(
          pipeline.prepareCameraFrame(now: clock.now()),
          FrameProcessingGateDecision.proceed,
        );
        expect(
          pipeline.prepareCameraFrame(now: clock.now()),
          FrameProcessingGateDecision.reentrantDrop,
        );

        pipeline.finishCameraFrame();

        expect(
          pipeline.prepareCameraFrame(now: clock.now()),
          FrameProcessingGateDecision.throttledDrop,
        );

        clock.advance(const Duration(milliseconds: 100));

        expect(
          pipeline.prepareCameraFrame(now: clock.now()),
          FrameProcessingGateDecision.proceed,
        );
      },
    );

    test(
      'deadline pacing sustains ~10 fps on 15/30 fps sources and passes all frames under 10 fps',
      () {
        int runStream({
          required Duration period,
          required int frameCount,
          List<int> jitterOffsetsMs = const <int>[0],
        }) {
          final pipeline = WorkoutFramePosePipeline();
          final origin = DateTime.utc(2030, 1, 1, 12);
          var accepted = 0;

          for (var i = 0; i < frameCount; i += 1) {
            final nominal = origin.add(period * i);
            final jitterMs = jitterOffsetsMs[i % jitterOffsetsMs.length];
            final now = nominal.add(Duration(milliseconds: jitterMs));
            if (pipeline.prepareCameraFrame(now: now) ==
                FrameProcessingGateDecision.proceed) {
              accepted += 1;
              pipeline.finishCameraFrame();
            }
          }
          return accepted;
        }

        // Steady 15 fps (66.667 ms) over 10 s -> 150 callbacks, 100 accepted (~10 fps).
        final steady15 = runStream(
          period: const Duration(microseconds: 66667),
          frameCount: 150,
        );
        expect(steady15, 100);

        // Steady 30 fps (33.333 ms) over 10 s -> 300 callbacks, 100 accepted (~10 fps).
        final steady30 = runStream(
          period: const Duration(microseconds: 33333),
          frameCount: 300,
        );
        expect(steady30, 100);

        // Steady 8 fps (125 ms) over 10 s -> every frame accepted, zero interval drops.
        final steady8 = runStream(
          period: const Duration(milliseconds: 125),
          frameCount: 80,
        );
        expect(steady8, 80);

        const jitterMs = <int>[-10, -4, 0, 6, 10, -7, 3, 8, -5, 0];

        // 15 fps with +-10 ms jitter over 10 s keeps ~10 fps average.
        final jittered15 = runStream(
          period: const Duration(microseconds: 66667),
          frameCount: 150,
          jitterOffsetsMs: jitterMs,
        );
        expect(jittered15, inInclusiveRange(95, 105));

        // 30 fps with +-10 ms jitter over 10 s keeps ~10 fps average.
        final jittered30 = runStream(
          period: const Duration(microseconds: 33333),
          frameCount: 300,
          jitterOffsetsMs: jitterMs,
        );
        expect(jittered30, inInclusiveRange(95, 105));

        // 8 fps with +-10 ms jitter over 10 s still keeps every frame (>= 105 ms apart).
        final jittered8 = runStream(
          period: const Duration(milliseconds: 125),
          frameCount: 80,
          jitterOffsetsMs: jitterMs,
        );
        expect(jittered8, 80);
      },
    );

    test(
      'clamps deadline after a long pause so resuming does not burst frames',
      () {
        for (final period in const <Duration>[
          Duration(microseconds: 33333),
          Duration(microseconds: 66667),
        ]) {
          final pipeline = WorkoutFramePosePipeline();
          var timestamp = DateTime.utc(2030, 1, 1, 12);

          expect(
            pipeline.prepareCameraFrame(now: timestamp),
            FrameProcessingGateDecision.proceed,
          );
          pipeline.finishCameraFrame();

          // Stall for 5 seconds, then resume for 1 second.
          timestamp = timestamp.add(const Duration(seconds: 5));
          final decisions = <FrameProcessingGateDecision>[];
          for (var i = 0; i < 30; i += 1) {
            final current = timestamp.add(period * i);
            if (current.difference(timestamp) >= const Duration(seconds: 1)) {
              break;
            }
            final decision = pipeline.prepareCameraFrame(now: current);
            decisions.add(decision);
            if (decision == FrameProcessingGateDecision.proceed) {
              pipeline.finishCameraFrame();
            }
          }

          expect(decisions.first, FrameProcessingGateDecision.proceed);
          expect(decisions[1], FrameProcessingGateDecision.throttledDrop);
          final acceptedAfterResume = decisions
              .where((d) => d == FrameProcessingGateDecision.proceed)
              .length;
          expect(acceptedAfterResume, lessThanOrEqualTo(10));
        }
      },
    );

    test('resetSchedulingState clears the deadline only when idle', () {
      final pipeline = WorkoutFramePosePipeline();
      final clock = TestFakeClock();

      expect(
        pipeline.prepareCameraFrame(now: clock.now()),
        FrameProcessingGateDecision.proceed,
      );

      // Calling while processing leaves active/scheduling state protected.
      clock.advance(const Duration(milliseconds: 40));
      pipeline.resetSchedulingState();
      expect(
        pipeline.prepareCameraFrame(now: clock.now()),
        FrameProcessingGateDecision.reentrantDrop,
      );

      // Once idle, resetSchedulingState allows the very next frame immediately.
      pipeline.finishCameraFrame();
      expect(
        pipeline.prepareCameraFrame(now: clock.now()),
        FrameProcessingGateDecision.throttledDrop,
      );
      pipeline.resetSchedulingState();
      expect(
        pipeline.prepareCameraFrame(now: clock.now()),
        FrameProcessingGateDecision.proceed,
      );
    });

    test(
      'processInputImage keeps the first accepted frame pending and then accepts the best candidate',
      () async {
        final pipeline = WorkoutFramePosePipeline();
        final detector = TestQueuedPoseDetector();
        final poseQualityPolicy = const PoseQualityPolicy();
        PoseQualityAssessment assessPose(Pose pose) {
          return poseQualityPolicy.assess(
            pose: pose,
            config: buildSquatConfig(),
            engineKind: EngineKind.rangeRep,
            rangeRepContract: RangeRepContracts.squat,
          );
        }

        final acceptedPose = buildSquatPose(
          angle: 170,
          defaultLikelihood: 0.66,
        );
        final rejectedPose = buildSquatPose(
          angle: 90,
          defaultLikelihood: 1.0,
          likelihoodOverrides: const <PoseLandmarkType, double>{
            PoseLandmarkType.leftAnkle: 0.49,
          },
        );

        detector.enqueue(<Pose>[acceptedPose, rejectedPose]);
        final first = await pipeline.processInputImage(
          inputImage: dummyInputImage(),
          detector: detector,
          assessPose: assessPose,
        );

        detector.enqueue(<Pose>[acceptedPose, rejectedPose]);
        final second = await pipeline.processInputImage(
          inputImage: dummyInputImage(),
          detector: detector,
          assessPose: assessPose,
        );

        expect(first.kind, FramePosePipelineResultKind.pendingAcceptance);
        expect(first.invalidatesRangeRepTemporalHistory, isTrue);
        expect(first.timings, isNull);
        expect(second.kind, FramePosePipelineResultKind.accepted);
        expect(second.timings, isNull);
        expect(second.invalidatesRangeRepTemporalHistory, isFalse);
        expect(second.selectedPose, same(acceptedPose));
        expect(
          second.selectedAssessment?.acceptedRangeRepSides,
          const <RangeRepSide>{RangeRepSide.left},
        );
        expect(
          second.selectedAssessment?.preferredRangeRepSide,
          RangeRepSide.left,
        );
      },
    );

    test('profiled input-image processing exposes stage timings', () async {
      final pipeline = WorkoutFramePosePipeline(collectStageTimings: true);
      final detector = TestQueuedPoseDetector()
        ..enqueue(<Pose>[buildSquatPose(angle: 170)]);
      final poseQualityPolicy = const PoseQualityPolicy();

      final result = await pipeline.processInputImage(
        inputImage: dummyInputImage(),
        detector: detector,
        assessPose: (pose) => poseQualityPolicy.assess(
          pose: pose,
          config: buildSquatConfig(),
          engineKind: EngineKind.rangeRep,
          rangeRepContract: RangeRepContracts.squat,
        ),
      );

      final timings = result.timings;
      expect(timings, isNotNull);
      expect(timings!.conversionDuration, isNull);
      expect(timings.poseDetectionDuration, isNotNull);
      expect(timings.candidateEvaluationDuration, isNotNull);
      expect(timings.totalDuration.isNegative, isFalse);
    });

    test('missing and rejected pose results invalidate temporal history', () {
      expect(
        const FramePosePipelineResult.converterDrop()
            .invalidatesRangeRepTemporalHistory,
        isFalse,
      );
      expect(
        const FramePosePipelineResult.noPose(
          poseCount: 0,
        ).invalidatesRangeRepTemporalHistory,
        isTrue,
      );
      expect(
        const FramePosePipelineResult.rejected(
          poseCount: 1,
          selectedAssessment: null,
        ).invalidatesRangeRepTemporalHistory,
        isTrue,
      );
      expect(
        const FramePosePipelineResult.identityLockLost(
          poseCount: 1,
          selectedAssessment: null,
        ).invalidatesRangeRepTemporalHistory,
        isTrue,
      );
    });

    test(
      'locks onto initial foreground pose and emits identityLockLost on person jump until steady reacquisition',
      () async {
        final pipeline = WorkoutFramePosePipeline();
        final detector = TestQueuedPoseDetector();
        const poseQualityPolicy = PoseQualityPolicy();
        PoseQualityAssessment assessPose(Pose pose) {
          return poseQualityPolicy.assess(
            pose: pose,
            config: buildSquatConfig(),
            engineKind: EngineKind.rangeRep,
            rangeRepContract: RangeRepContracts.squat,
          );
        }

        Pose personAt({
          required double xOffset,
          required double yOffset,
          required double scale,
        }) {
          return Pose(
            landmarks: <PoseLandmarkType, PoseLandmark>{
              PoseLandmarkType.leftShoulder: buildLandmark(
                PoseLandmarkType.leftShoulder,
                xOffset - (1.0 * scale),
                yOffset + (1.0 * scale),
              ),
              PoseLandmarkType.leftHip: buildLandmark(
                PoseLandmarkType.leftHip,
                xOffset,
                yOffset + (1.0 * scale),
              ),
              PoseLandmarkType.leftKnee: buildLandmark(
                PoseLandmarkType.leftKnee,
                xOffset,
                yOffset,
              ),
              PoseLandmarkType.leftAnkle: buildLandmark(
                PoseLandmarkType.leftAnkle,
                xOffset,
                yOffset - (1.0 * scale),
              ),
            },
          );
        }

        final foreground = personAt(xOffset: 0.0, yOffset: 0.0, scale: 1.0);
        final background = personAt(xOffset: 5.0, yOffset: 1.0, scale: 0.45);

        // Two initial frames stabilize and lock onto foreground person (lockId 1).
        detector.enqueue(<Pose>[foreground]);
        final f0 = await pipeline.processInputImage(
          inputImage: dummyInputImage(),
          detector: detector,
          assessPose: assessPose,
        );
        expect(f0.kind, FramePosePipelineResultKind.pendingAcceptance);
        expect(f0.identityLockId, 1);

        detector.enqueue(<Pose>[foreground]);
        final f1 = await pipeline.processInputImage(
          inputImage: dummyInputImage(),
          detector: detector,
          assessPose: assessPose,
        );
        expect(f1.kind, FramePosePipelineResultKind.accepted);
        expect(f1.identityLockId, 1);

        // Jump to distant smaller person -> immediate identityLockLost.
        detector.enqueue(<Pose>[background]);
        final jumped = await pipeline.processInputImage(
          inputImage: dummyInputImage(),
          detector: detector,
          assessPose: assessPose,
        );
        expect(jumped.kind, FramePosePipelineResultKind.identityLockLost);
        expect(jumped.invalidatesRangeRepTemporalHistory, isTrue);

        // Steady frames 2..7 keep identityLockLost; frame 8 reacquires lockId 2
        // as pendingAcceptance, frame 9 resumes accepted with lockId 2.
        for (var i = 2; i <= 7; i++) {
          detector.enqueue(<Pose>[background]);
          final r = await pipeline.processInputImage(
            inputImage: dummyInputImage(),
            detector: detector,
            assessPose: assessPose,
          );
          expect(r.kind, FramePosePipelineResultKind.identityLockLost);
        }

        detector.enqueue(<Pose>[background]);
        final pendingReacquired = await pipeline.processInputImage(
          inputImage: dummyInputImage(),
          detector: detector,
          assessPose: assessPose,
        );
        expect(
          pendingReacquired.kind,
          FramePosePipelineResultKind.pendingAcceptance,
        );
        expect(pendingReacquired.identityLockId, 2);

        detector.enqueue(<Pose>[background]);
        final acceptedReacquired = await pipeline.processInputImage(
          inputImage: dummyInputImage(),
          detector: detector,
          assessPose: assessPose,
        );
        expect(acceptedReacquired.kind, FramePosePipelineResultKind.accepted);
        expect(acceptedReacquired.didBecomeStableTracking, isTrue);
        expect(acceptedReacquired.identityLockId, 2);
      },
    );
  });
}
