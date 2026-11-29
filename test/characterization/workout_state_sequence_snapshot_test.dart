import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/exercise_metrics.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/range_rep_coordinator.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/workout_state.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/exercise_config.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/exercise_type.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/range_rep_contract.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/range_rep_analysis_engine.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/range_rep_validation_policy.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/workout_controller.dart';

import '../replay/replay_fixture_io.dart';
import '../replay/replay_harness.dart';
import '../replay/replay_models.dart';
import 'golden_json_support.dart';

void main() {
  const harness = ReplayHarness();

  test(
    'locks WorkoutController squat WorkoutState sequence via ReplayHarness',
    () async {
      final frames = parseLandmarksJsonlFile(
        File('test/replay/fixtures/squat/synthetic_two_reps.landmarks.jsonl'),
      );
      final sequence = <Map<String, Object?>>[];

      final result = await harness.run(
        exerciseType: ExerciseType.squat,
        frames: frames,
        onInitialState: (WorkoutState initialState) {
          sequence.add(<String, Object?>{
            'step': 'initial',
            'frameIndex': null,
            'timestampMs': null,
            'state': _rangeRepWorkoutStateToMap(initialState),
          });
        },
        onFrameProcessed:
            (int frameIndex, PoseFrame frame, WorkoutState state) {
              sequence.add(<String, Object?>{
                'step': 'frame',
                'frameIndex': frameIndex,
                'timestampMs': frame.timestampMs,
                'state': _rangeRepWorkoutStateToMap(state),
              });
            },
      );

      expect(result.repCount, 2);
      expect(sequence, hasLength(frames.length + 1));

      expectMatchesGoldenJson(<String, Object?>{
        'exerciseId': result.exerciseId,
        'frameCount': result.frameCount,
        'repCount': result.repCount,
        'states': sequence,
      }, goldenFileName: 'workout_controller_squat_state_sequence.json');
    },
  );

  test(
    'locks WorkoutController plank WorkoutState sequence via ReplayHarness',
    () async {
      final frames = parseLandmarksJsonlFile(
        File(
          'test/replay/fixtures/plank/synthetic_three_sec_hold.landmarks.jsonl',
        ),
      );
      final sequence = <Map<String, Object?>>[];

      final result = await harness.run(
        exerciseType: ExerciseType.plank,
        frames: frames,
        onInitialState: (WorkoutState initialState) {
          sequence.add(<String, Object?>{
            'step': 'initial',
            'frameIndex': null,
            'timestampMs': null,
            'state': _holdWorkoutStateToMap(initialState),
          });
        },
        onFrameProcessed:
            (int frameIndex, PoseFrame frame, WorkoutState state) {
              sequence.add(<String, Object?>{
                'step': 'frame',
                'frameIndex': frameIndex,
                'timestampMs': frame.timestampMs,
                'state': _holdWorkoutStateToMap(state),
              });
            },
      );

      expect(result.holdSeconds, closeTo(3.0, 0.3));
      expect(sequence, hasLength(frames.length + 1));

      expectMatchesGoldenJson(<String, Object?>{
        'exerciseId': result.exerciseId,
        'frameCount': result.frameCount,
        'holdSeconds': result.holdSeconds,
        'states': sequence,
      }, goldenFileName: 'workout_controller_plank_state_sequence.json');
    },
  );

  test(
    'locks RangeRepCoordinator squat frame-result sequence via ReplayHarness',
    () async {
      final frames = parseLandmarksJsonlFile(
        File('test/replay/fixtures/squat/synthetic_two_reps.landmarks.jsonl'),
      );
      final recordedFrames = <Map<String, Object?>>[];

      final result = await harness.run(
        exerciseType: ExerciseType.squat,
        frames: frames,
        extraOverrides: <Override>[
          rangeRepCoordinatorFactoryProvider.overrideWithValue(({
            required RangeRepAnalysisEngine engine,
            required ExerciseConfig config,
            required RangeRepContract rangeRepContract,
            required RangeRepValidationConfig rangeRepValidationConfig,
          }) {
            return _RecordingRangeRepCoordinator(
              inner: DefaultRangeRepCoordinator(
                engine: engine,
                config: config,
                rangeRepContract: rangeRepContract,
                rangeRepValidationConfig: rangeRepValidationConfig,
              ),
              recordedFrames: recordedFrames,
            );
          }),
        ],
      );

      expect(result.repCount, 2);
      expect(recordedFrames, isNotEmpty);

      expectMatchesGoldenJson(<String, Object?>{
        'exerciseId': result.exerciseId,
        'frameCount': result.frameCount,
        'coordinatorCallCount': recordedFrames.length,
        'frames': recordedFrames,
      }, goldenFileName: 'range_rep_coordinator_squat_state_sequence.json');
    },
  );
}

Map<String, Object?> _rangeRepWorkoutStateToMap(WorkoutState state) {
  final metrics = state.calibrationMetrics;
  final event = state.validatedRepEvent;
  return <String, Object?>{
    'analysisKind': state.analysisKind.name,
    'currentPhase': state.currentPhase,
    'repCount': state.repCount,
    'isFormBad': state.isFormBad,
    'currentAngle': state.currentAngle,
    'lastRepScore': state.lastRepScore,
    'lastRepROM': state.lastRepROM,
    'feedbackMessage': state.feedbackMessage,
    'hasLandmarks': state.landmarks != null,
    'landmarkCount': state.landmarks?.length,
    'techniqueObservations':
        state.rangeRepAnalysis?.techniqueObservations
            .map((obs) => obs.toMap())
            .toList(growable: false) ??
        const <Map<String, Object?>>[],
    'validatedRepEvent': event == null
        ? null
        : <String, Object?>{
            'attemptIndex': event.attemptIndex,
            'validationStatus': event.validationStatus.name,
            'validationReasons': event.validationReasons
                .map((r) => r.name)
                .toList(growable: false),
            'finalScore': event.finalScore,
            'minPrimaryMetric': event.minPrimaryMetric,
            'worstFormMetric': event.worstFormMetric,
            'primaryRom': event.primaryRom,
            'descentMillis': event.descentDuration?.inMilliseconds,
            'ascentMillis': event.ascentDuration?.inMilliseconds,
            'tempoQuality': event.tempoAssessment?.quality.name,
          },
    'calibrationMetrics': _rangeRepCalibrationToMap(metrics),
  };
}

Map<String, Object?> _holdWorkoutStateToMap(WorkoutState state) {
  final metrics = state.calibrationMetrics;
  final holdAnalysis = state.holdAnalysis;
  final currentSignals = <String, Object?>{};
  for (final entry in metrics.currentHoldSignalValues.asMap().entries) {
    currentSignals[entry.key.name] = entry.value;
  }
  final signalValidities = <String, Object?>{};
  for (final entry in metrics.holdSignalValidity.asMap().entries) {
    signalValidities[entry.key.name] = entry.value;
  }

  return <String, Object?>{
    'analysisKind': state.analysisKind.name,
    'currentPhase': state.currentPhase,
    'holdEnginePhase': state.holdEnginePhase?.name,
    'isHolding': state.isHolding,
    'currentHoldSeconds': state.currentHoldSeconds,
    'bestHoldSeconds': state.bestHoldSeconds,
    'isFormBad': state.isFormBad,
    'currentAngle': state.currentAngle,
    'selectedHoldSide': state.selectedHoldSide?.name,
    'holdFeedbackCode': state.holdFeedbackCode?.name,
    'isHoldVisibilitySuspended': state.isHoldVisibilitySuspended,
    'hadHoldFormBreak': state.hadHoldFormBreak,
    'isHoldMeasurementFrameAccepted':
        holdAnalysis?.isHoldMeasurementFrameAccepted,
    'holdMeasurementConfidence': holdAnalysis?.holdMeasurementConfidence
        ?.toMap(),
    'feedbackMessage': state.feedbackMessage,
    'hasLandmarks': state.landmarks != null,
    'landmarkCount': state.landmarks?.length,
    'currentHoldSignalValues': currentSignals,
    'holdSignalValidity': signalValidities,
  };
}

Map<String, Object?> _rangeRepCalibrationToMap(
  WorkoutCalibrationMetrics metrics,
) {
  return <String, Object?>{
    'selectedRangeRepSide': metrics.selectedRangeRepSide,
    'rangeRepSideSelectionReason': metrics.rangeRepSideSelectionReason,
    'currentBackAngle': metrics.currentBackAngle,
    'formThreshold': metrics.formThreshold,
    'isRangeRepFrameValid': metrics.isRangeRepFrameValid,
    'hasPrimaryAngle': metrics.hasPrimaryAngle,
    'hasFormMetric': metrics.hasFormMetric,
    'rangeRepInvalidReason': metrics.rangeRepInvalidReason,
    'rangeRepPhaseGateStatus': metrics.rangeRepPhaseGateStatus,
    'rangeRepPendingTransition': metrics.rangeRepPendingTransition,
    'rangeRepLastConfirmedTransition': metrics.rangeRepLastConfirmedTransition,
    'rangeRepVisibilityStatus': metrics.rangeRepVisibilityStatus,
    'hasLastRangeRepValidation': metrics.hasLastRangeRepValidation,
    'lastRangeRepValidationStatus': metrics.lastRangeRepValidationStatus,
    'lastRangeRepValidationReasons': metrics.lastRangeRepValidationReasons,
    'rangeRepValidatedCount': metrics.rangeRepValidatedCount,
    'rangeRepLowConfidenceCount': metrics.rangeRepLowConfidenceCount,
    'rangeRepInvalidCount': metrics.rangeRepInvalidCount,
    'hasLastRepBreakdown': metrics.hasLastRepBreakdown,
    'lastRepRomScore': metrics.lastRepRomScore,
    'lastRepDescentScore': metrics.lastRepDescentScore,
    'lastRepAscentScore': metrics.lastRepAscentScore,
    'lastRepWorstBackAngle': metrics.lastRepWorstBackAngle,
  };
}

class _RecordingRangeRepCoordinator implements RangeRepCoordinator {
  _RecordingRangeRepCoordinator({
    required RangeRepCoordinator inner,
    required List<Map<String, Object?>> recordedFrames,
  }) : _inner = inner,
       _recordedFrames = recordedFrames;

  final RangeRepCoordinator _inner;
  final List<Map<String, Object?>> _recordedFrames;

  @override
  RangeRepCoordinatorFrameResult processFrame({
    required ExerciseMetrics metrics,
    required DateTime now,
    required bool isAcceptedPoseFrame,
    required bool didBecomeStableTracking,
    required Set<RangeRepSide>? qualityAcceptedRangeRepSides,
    required RangeRepSide? preferredRangeRepSide,
  }) {
    final result = _inner.processFrame(
      metrics: metrics,
      now: now,
      isAcceptedPoseFrame: isAcceptedPoseFrame,
      didBecomeStableTracking: didBecomeStableTracking,
      qualityAcceptedRangeRepSides: qualityAcceptedRangeRepSides,
      preferredRangeRepSide: preferredRangeRepSide,
    );
    final snapshot = result.stateSnapshot;
    final diagnostics = result.diagnosticsUpdate;
    final event = result.validatedRepEvent;

    _recordedFrames.add(<String, Object?>{
      'callIndex': _recordedFrames.length,
      'observedAtIso': now.toUtc().toIso8601String(),
      'isAcceptedPoseFrame': isAcceptedPoseFrame,
      'didBecomeStableTracking': didBecomeStableTracking,
      'stateSnapshot': <String, Object?>{
        'repCount': snapshot.repCount,
        'isFormBad': snapshot.isFormBad,
        'currentAngle': snapshot.currentAngle,
        'lastRepScore': snapshot.lastRepScore,
        'lastRepRom': snapshot.lastRepRom,
        'currentPhase': snapshot.currentPhase,
        'feedbackCode': snapshot.feedbackDirective.feedbackCode.name,
        'hasLandmarks': snapshot.landmarks != null,
        'landmarkCount': snapshot.landmarks?.length,
        'techniqueObservations': snapshot.techniqueObservations
            .map((obs) => obs.toMap())
            .toList(growable: false),
        'calibrationMetrics': _rangeRepCalibrationToMap(
          snapshot.calibrationMetrics,
        ),
      },
      'diagnosticsUpdate': <String, Object?>{
        'visibilityStatus': diagnostics.visibilityStatus,
        'selectedSideLabel': diagnostics.selectedSideLabel,
        'hasActiveRepContext': diagnostics.hasActiveRepContext,
        'confirmedTransitionCode': diagnostics.confirmedTransitionCode,
        'confirmedTransitionCodes': diagnostics.confirmedTransitionCodes,
        'completedRepValidationStatus':
            diagnostics.completedRepValidationStatus,
        'completedRepValidationReasons':
            diagnostics.completedRepValidationReasons,
      },
      'validatedRepEvent': event == null
          ? null
          : <String, Object?>{
              'attemptIndex': event.attemptIndex,
              'validationStatus': event.validationStatus.name,
              'finalScore': event.finalScore,
              'minPrimaryMetric': event.minPrimaryMetric,
              'primaryRom': event.primaryRom,
              'descentMillis': event.descentDuration?.inMilliseconds,
              'ascentMillis': event.ascentDuration?.inMilliseconds,
              'tempoQuality': event.tempoAssessment?.quality.name,
            },
      'shouldResetPoseAcceptance': result.shouldResetPoseAcceptance,
      'shouldRecordInvalidPoseAcceptance':
          result.shouldRecordInvalidPoseAcceptance,
    });

    return result;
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
