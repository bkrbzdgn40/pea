import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';

import '../../../../core/telemetry/non_fatal_reporter.dart';
import '../../../../core/telemetry/non_fatal_reporter_provider.dart';
import '../../../../core/utils/monotonic_datetime_clock.dart';

import '../../application/common_frame_pose_pipeline.dart';
import '../../application/engine_kind.dart';
import '../../application/exercise_metric_registry.dart';
import '../../application/exercise_metrics.dart';
import '../../application/feedback_delivery_controller.dart';
import '../../application/hold_coordinator.dart';
import '../../application/input_image_conversion_result.dart';
import '../../application/pose_acceptance_stabilizer.dart';
import '../../application/range_rep_coordinator.dart';
import '../../application/range_rep_primary_metric_normalizer.dart';
import '../../application/range_rep_tempo_voice_confirmation_policy.dart';
import '../../application/range_rep_temporal_continuity_tracker.dart';
import '../../application/validated_rep_event_tracker.dart';
import '../../application/workout_state.dart';
import '../../application/workout_analysis_failure_policy.dart';
import '../../application/workout_analysis_runtime.dart';
import '../../application/workout_diagnostics.dart';
import '../../application/workout_state_projector.dart';
import '../../application/workout_live_metrics.dart';
import '../../application/workout_frame_processor.dart';
import '../../domain/hold_analysis_engine.dart';
import '../../domain/models/exercise_config.dart';
import '../../domain/models/measurement_confidence_breakdown.dart';
import '../../domain/models/exercise_type.dart';
import '../../domain/models/hold_contract.dart';
import '../../domain/models/range_rep_contract.dart';
import '../../domain/models/range_rep_feedback_code.dart';
import '../../domain/models/range_rep_validation_result.dart';
import '../../domain/models/validated_rep_event.dart';
import '../../domain/range_rep_analysis_engine.dart';
import '../../domain/range_rep_validation_policy.dart';
import '../../domain/tempo_engine.dart';
import '../mappers/range_rep_outcome_ui_mapper.dart';
import '../mappers/workout_feedback_resolver.dart';
import '../models/workout_live_metric_display_state.dart';
import 'active_analysis_exercise_provider.dart';
import 'live_pause_controller.dart';
import 'live_range_rep_outcome_controller.dart';
import 'live_tracking_controller.dart';
import 'exercise_config_provider.dart';
import 'feedback_delivery_provider.dart';
import 'pose_provider.dart';
import 'settings_provider.dart';
import 'workout_analysis_health_controller.dart';

/// Exposes the live workout state produced from camera frames and pose results.
final workoutControllerProvider =
    AutoDisposeNotifierProvider<WorkoutController, WorkoutState>(() {
      return WorkoutController();
    });

final workoutLiveMetricsProvider =
    AutoDisposeNotifierProvider<
      WorkoutLiveMetricsController,
      WorkoutLiveMetricDisplayState
    >(WorkoutLiveMetricsController.new);

class WorkoutLiveMetricsController
    extends AutoDisposeNotifier<WorkoutLiveMetricDisplayState> {
  @override
  WorkoutLiveMetricDisplayState build() {
    // A planned workout can switch exercises without disposing the analysis
    // route. Reset the display projection whenever the active exercise changes.
    ref.watch(activeAnalysisExerciseProvider);
    return WorkoutLiveMetricDisplayState.empty;
  }

  void reset() {
    if (state == WorkoutLiveMetricDisplayState.empty) {
      return;
    }
    state = WorkoutLiveMetricDisplayState.empty;
  }

  void publish({
    int? angleDegrees,
    Duration? tempo,
    int? stabilityScore,
    int? asymmetryScore,
  }) {
    final next = WorkoutLiveMetricDisplayState(
      angleDegrees: angleDegrees,
      tempo: tempo,
      stabilityScore: stabilityScore,
      asymmetryScore: asymmetryScore,
    );
    if (next == state) {
      return;
    }
    state = next;
  }
}

final workoutClockProvider = Provider<DateTime Function()>((ref) {
  final clock = MonotonicDateTimeClock();
  return clock.now;
});

final workoutFramePosePipelineFactoryProvider =
    Provider<WorkoutFramePosePipelineFactory>((ref) {
      final analysisFrameInterval = ref.watch(
        activeAnalysisFrameIntervalProvider,
      );

      return ({required PoseAcceptanceStabilizer poseAcceptanceStabilizer}) {
        return WorkoutFramePosePipeline(
          poseAcceptanceStabilizer: poseAcceptanceStabilizer,
          analysisFrameInterval: analysisFrameInterval,
          collectStageTimings: kDebugMode || kProfileMode,
        );
      };
    });

final rangeRepCoordinatorFactoryProvider = Provider<RangeRepCoordinatorFactory>(
  (ref) {
    return ({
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
    };
  },
);

final holdCoordinatorFactoryProvider = Provider<HoldCoordinatorFactory>((ref) {
  return ({
    required HoldAnalysisEngine engine,
    required ExerciseConfig config,
    required HoldContract holdContract,
  }) {
    return DefaultHoldCoordinator(
      engine: engine,
      config: config,
      holdContract: holdContract,
    );
  };
});

final workoutAnalysisRuntimeFactoryProvider =
    Provider<WorkoutAnalysisRuntimeFactory>((ref) {
      return const WorkoutAnalysisRuntimeFactory();
    });

final workoutPoseDetectionTimeoutProvider = Provider<Duration>(
  (ref) => defaultWorkoutPoseDetectionTimeout,
);

final workoutFrameProcessorFactoryProvider =
    Provider<WorkoutFrameProcessorFactory>((ref) {
      return ({
        required WorkoutAnalysisRuntime runtime,
        required DateTime Function() clock,
        required WorkoutFrameProcessorCallbacks callbacks,
        required Duration poseDetectionTimeout,
        WorkoutPoseDetectorFactory? createDetector,
      }) {
        return WorkoutFrameProcessor(
          runtime: runtime,
          clock: clock,
          callbacks: callbacks,
          poseDetectionTimeout: poseDetectionTimeout,
          createDetector: createDetector,
        );
      };
    });

/// Coordinates frame conversion, pose detection, smoothing, and rep state.
class WorkoutController extends AutoDisposeNotifier<WorkoutState> {
  late DateTime _lastFpsCalculationTime;
  int _cameraFrameCount = 0;
  int _analysisFrameCount = 0;
  double _cameraFps = 0.0;
  double _analysisFps = 0.0;

  // Riverpod may rerun build() on the same Notifier instance when watched
  // dependencies change (for example when a planned workout advances from a
  // rep exercise to a hold exercise). These values therefore describe the
  // current analysis build, not immutable lifetime state of the notifier.
  late WorkoutAnalysisRuntime _runtime;
  late DateTime Function() _clock;
  final WorkoutStateProjector _stateProjector = const WorkoutStateProjector();
  final WorkoutFeedbackResolver _feedbackResolver = WorkoutFeedbackResolver();
  late WorkoutFrameProcessor _frameProcessor;
  late WorkoutAnalysisFailurePolicy _analysisFailurePolicy;
  late RateLimitedNonFatalReporter _nonFatalReporter;
  ExerciseMetrics _lastExerciseMetrics = const ExerciseMetrics.noPose();
  int? _liveMetricsRepCount;
  int? _liveMetricsAlternatingRepCount;
  Duration? _liveMetricsTempo;
  int? _liveMetricsAsymmetryScore;
  final TempoSessionAccumulator _eligibleTempoSessionAccumulator =
      TempoSessionAccumulator();
  int? _lastRecordedTempoRepIndex;
  late FeedbackDeliveryPort _feedbackDelivery;
  late RangeRepTempoVoiceConfirmationPolicy
  _rangeRepTempoVoiceConfirmationPolicy;

  EngineKind get _engineKind => _runtime.engineKind;
  ExerciseType get _activeExercise => _runtime.activeExercise;
  RangeRepContract? get _rangeRepContract => _runtime.rangeRepContract;
  HoldContract? get _holdContract => _runtime.holdContract;
  RangeRepAnalysisEngine? get _rangeRepEngine => _runtime.rangeRepEngine;
  ValidatedRepEventTracker? get _validatedRepEventTracker =>
      _runtime.validatedRepEventTracker;
  RangeRepPrimaryMetricNormalizer? get _primaryMetricNormalizer =>
      _runtime.primaryMetricNormalizer;
  RangeRepTemporalContinuityTracker? get _rangeRepTemporalContinuityTracker =>
      _runtime.rangeRepTemporalContinuityTracker;
  HoldCoordinator? get _holdCoordinator => _runtime.holdCoordinator;
  PoseAcceptanceStabilizer get _poseAcceptanceStabilizer =>
      _runtime.poseAcceptanceStabilizer;
  WorkoutDiagnosticsAccumulator get _diagnostics =>
      _runtime.diagnosticsReporter.accumulator;

  @override
  WorkoutState build() {
    // Watched exercise and configuration dependencies rebuild this notifier
    // with a fresh WorkoutAnalysisRuntime when the active exercise changes.
    // poseDetectorProvider is intentionally retained via ref.listen rather than
    // ref.watch so replacing a timed-out or retried PoseDetector does not
    // rebuild WorkoutController or wipe in-session progress; retryAnalysis()
    // explicitly resets stabilizer, temporal, filter, and failure-policy state.
    ref.listen<PoseDetector>(
      poseDetectorProvider,
      (_, _) {},
      fireImmediately: true,
    );
    ref.watch(workoutAnalysisHealthControllerProvider.notifier);
    _clock = ref.watch(workoutClockProvider);
    _feedbackDelivery = ref.watch(feedbackDeliveryProvider);
    _feedbackDelivery.reset();
    _analysisFailurePolicy = WorkoutAnalysisFailurePolicy(clock: _clock);
    _nonFatalReporter = RateLimitedNonFatalReporter(
      delegate: ref.watch(nonFatalReporterProvider),
      clock: _clock,
    );
    _rangeRepTempoVoiceConfirmationPolicy =
        RangeRepTempoVoiceConfirmationPolicy(tempoAnnouncementsEnabled: true);
    _eligibleTempoSessionAccumulator.reset();
    _lastRecordedTempoRepIndex = null;
    final framePosePipelineFactory = ref.watch(
      workoutFramePosePipelineFactoryProvider,
    );
    final rangeRepCoordinatorFactory = ref.watch(
      rangeRepCoordinatorFactoryProvider,
    );
    final holdCoordinatorFactory = ref.watch(holdCoordinatorFactoryProvider);

    final activeExercise = ref.watch(activeAnalysisExerciseProvider);
    if (activeExercise == null) {
      throw StateError('No active analysis exercise selected.');
    }
    final config = ref.watch(exerciseConfigProvider).requireValue;
    final runtimeFactory = ref.watch(workoutAnalysisRuntimeFactoryProvider);

    _lastExerciseMetrics = const ExerciseMetrics.noPose();
    _liveMetricsRepCount = null;
    _liveMetricsAlternatingRepCount = null;
    _liveMetricsTempo = null;
    _liveMetricsAsymmetryScore = null;
    _runtime = runtimeFactory.create(
      activeExercise: activeExercise,
      config: config,
      clock: _clock,
      framePosePipelineFactory: framePosePipelineFactory,
      rangeRepCoordinatorFactory: rangeRepCoordinatorFactory,
      holdCoordinatorFactory: holdCoordinatorFactory,
      diagnosticsEnabled: kDebugMode || kProfileMode,
    );
    final frameProcessorFactory = ref.watch(
      workoutFrameProcessorFactoryProvider,
    );
    _frameProcessor = frameProcessorFactory(
      runtime: _runtime,
      clock: _clock,
      poseDetectionTimeout: ref.watch(workoutPoseDetectionTimeoutProvider),
      createDetector: () {
        ref.invalidate(poseDetectorProvider);
        return ref.read(poseDetectorProvider);
      },
      callbacks: WorkoutFrameProcessorCallbacks(
        onCameraFrameObserved: _recordCameraFrameObserved,
        onAnalysisFrameObserved: _recordAnalysisFrameObserved,
        onTrackingResult: _updateLiveTrackingFromPipelineResult,
        onDetectedPoseFrame: _processDetectedPoseFrame,
      ),
    );
    _lastFpsCalculationTime = _runtime.fpsWindowStartedAt;
    _cameraFrameCount = 0;
    _analysisFrameCount = 0;
    _cameraFps = 0.0;
    _analysisFps = 0.0;

    final initialHoldSnapshot = _engineKind == EngineKind.hold
        ? _holdCoordinatorOrThrow().currentStateSnapshot()
        : null;
    final initialState = _engineKind == EngineKind.hold
        ? _stateProjector.initialHold(
            snapshot: initialHoldSnapshot!,
            feedbackMessage: _resolveHoldFeedback(initialHoldSnapshot).message,
          )
        : _stateProjector.initialRangeRep(
            feedbackMessage: _resolveRangeRepFeedback(
              RangeRepFeedbackCode.awaitNeutral,
            ).message,
            currentPhase: _rangeRepEngineOrThrow().phaseLabel,
          );
    _updateDiagnosticsFromPublishedState(initialState);
    return initialState;
  }

  /// Processes one camera frame and publishes the latest live telemetry.
  Future<void> processCameraImage(
    CameraImage image,
    int sensorOrientation, {
    CameraLensDirection? cameraLensDirection,
    DeviceOrientation? deviceOrientation,
  }) async {
    if (_analysisFailurePolicy.isBlocked) {
      return;
    }

    final outcome = await _frameProcessor.processCameraImage(
      image: image,
      sensorOrientation: sensorOrientation,
      cameraLensDirection: cameraLensDirection,
      deviceOrientation: deviceOrientation,
      readDetector: () => ref.read(poseDetectorProvider),
      isPaused: () => ref.read(livePauseControllerProvider).isPaused,
    );
    if (_isDiagnosticsEnabled &&
        outcome.status == WorkoutFrameProcessingStatus.analyzed) {
      _diagnostics.updateLivePerformance(
        cameraFps: _cameraFps,
        analysisFps: _analysisFps,
      );
    }
    _handleFrameProcessingOutcome(outcome);
  }

  @visibleForTesting
  Future<void> processInputImageForAnalysis(InputImage inputImage) async {
    if (_analysisFailurePolicy.isBlocked) {
      throw StateError('Workout analysis is blocked until retryAnalysis().');
    }

    final outcome = await _frameProcessor.processInputImage(
      inputImage: inputImage,
      readDetector: () => ref.read(poseDetectorProvider),
      isPaused: () => ref.read(livePauseControllerProvider).isPaused,
    );
    if (_isDiagnosticsEnabled &&
        (outcome.status == WorkoutFrameProcessingStatus.analyzed ||
            outcome.status == WorkoutFrameProcessingStatus.converterDrop)) {
      _diagnostics.updateLivePerformance(
        cameraFps: _cameraFps,
        analysisFps: _analysisFps,
      );
    }
    _handleFrameProcessingOutcome(outcome);
    if (outcome.status == WorkoutFrameProcessingStatus.failed ||
        outcome.status == WorkoutFrameProcessingStatus.timedOut) {
      Error.throwWithStackTrace(outcome.error!, outcome.stackTrace!);
    }
  }

  void _handleFrameProcessingOutcome(WorkoutFrameProcessingOutcome outcome) {
    switch (outcome.status) {
      case WorkoutFrameProcessingStatus.analyzed:
        final didRecover = _analysisFailurePolicy.recordSuccess(
          now: outcome.observedAt,
        );
        if (didRecover) {
          ref
              .read(workoutAnalysisHealthControllerProvider.notifier)
              .markHealthy();
          _feedbackDelivery.reset();
        }
        return;
      case WorkoutFrameProcessingStatus.failed:
        _handleAnalysisFailure(
          WorkoutAnalysisFailureKind.processingException,
          error: outcome.error,
          stackTrace: outcome.stackTrace,
        );
        return;
      case WorkoutFrameProcessingStatus.timedOut:
        _handleAnalysisFailure(
          WorkoutAnalysisFailureKind.poseDetectionTimeout,
          error: outcome.error,
          stackTrace: outcome.stackTrace,
        );
        return;
      case WorkoutFrameProcessingStatus.converterDrop:
        _handleConverterDropOutcome(outcome);
        return;
      case WorkoutFrameProcessingStatus.blocked:
      case WorkoutFrameProcessingStatus.reentrantDrop:
      case WorkoutFrameProcessingStatus.throttledDrop:
      case WorkoutFrameProcessingStatus.paused:
        return;
    }
  }

  void _handleConverterDropOutcome(WorkoutFrameProcessingOutcome outcome) {
    final failure = outcome.conversionFailure;
    final isConversionError = failure is InputImageConversionError;
    if (failure is InputImageConversionError) {
      _nonFatalReporter.recordNonFatal(
        NonFatalEvent(
          code: 'input_image_converter_error',
          category: 'workout_analysis',
          deduplicationKey:
              'workout_analysis:input_image_converter_error:${failure.error.runtimeType}',
          metadata: <String, Object>{
            'exercise': _activeExercise.name,
            if (failure.diagnostics != null)
              ...failure.diagnostics!.toMetadataMap(),
          },
        ),
        error: failure.error,
        stackTrace: failure.stackTrace,
      );
    } else if (failure is InputImageConversionUnsupportedFormat) {
      final diagnostics = failure.diagnostics;
      _nonFatalReporter.recordNonFatal(
        NonFatalEvent(
          code: 'input_image_unsupported_format',
          category: 'workout_analysis',
          deduplicationKey:
              'workout_analysis:unsupported_format:${failure.reason.name}:${diagnostics.platformName}:${diagnostics.rawFormatCode}:${diagnostics.planeCount}',
          metadata: <String, Object>{
            'exercise': _activeExercise.name,
            'reason': failure.reason.name,
            ...diagnostics.toMetadataMap(),
          },
        ),
      );
    }

    final decision = _analysisFailurePolicy.recordConverterDrop(
      now: outcome.observedAt,
      isError: isConversionError,
    );
    if (decision == null) {
      return;
    }

    final blockCode =
        decision.kind == WorkoutAnalysisFailureKind.unsupportedImageFormat
        ? 'analysis_blocked_unsupported_format'
        : 'analysis_blocked_converter_error';
    _nonFatalReporter.recordNonFatal(
      NonFatalEvent(
        code: blockCode,
        category: 'workout_analysis',
        metadata: <String, Object>{
          'exercise': _activeExercise.name,
          'window_seconds':
              _analysisFailurePolicy.converterDropWindow.inSeconds,
          if (decision.converterDropWindowSamples != null)
            'window_samples': decision.converterDropWindowSamples!,
          'drop_count': decision.consecutiveFailureCount,
          if (decision.converterDropRate != null)
            'drop_rate': decision.converterDropRate!,
          if (failure
              is InputImageConversionUnsupportedFormat) ...<String, Object>{
            'reason': failure.reason.name,
            ...failure.diagnostics.toMetadataMap(),
          },
          if (failure is InputImageConversionError) ...<String, Object>{
            'error_type': '${failure.error.runtimeType}',
            if (failure.diagnostics != null)
              ...failure.diagnostics!.toMetadataMap(),
          },
        },
      ),
      error: failure is InputImageConversionError ? failure.error : null,
      stackTrace: failure is InputImageConversionError
          ? failure.stackTrace
          : null,
    );
    _applyAnalysisFailureDecision(decision);
  }

  void _handleAnalysisFailure(
    WorkoutAnalysisFailureKind kind, {
    Object? error,
    StackTrace? stackTrace,
  }) {
    final decision = _analysisFailurePolicy.recordFailure(kind);
    debugPrint('ANALIZ HATASI (${kind.name}): ${error?.runtimeType}');
    _nonFatalReporter.recordNonFatal(
      NonFatalEvent(
        code: switch (kind) {
          WorkoutAnalysisFailureKind.processingException =>
            'analysis_processing_exception',
          WorkoutAnalysisFailureKind.poseDetectionTimeout =>
            'analysis_pose_detection_timeout',
          WorkoutAnalysisFailureKind.unsupportedImageFormat =>
            'analysis_blocked_unsupported_format',
        },
        category: 'workout_analysis',
        deduplicationKey:
            'workout_analysis:failure:${kind.name}:${decision.disposition.name}',
        metadata: <String, Object>{
          'exercise': _activeExercise.name,
          'disposition': decision.disposition.name,
          'consecutive_failures': decision.consecutiveFailureCount,
          if (error != null) 'error_type': '${error.runtimeType}',
        },
      ),
      error: error,
      stackTrace: stackTrace,
    );
    _applyAnalysisFailureDecision(decision);
  }

  void _applyAnalysisFailureDecision(WorkoutAnalysisFailureDecision decision) {
    ref
        .read(workoutAnalysisHealthControllerProvider.notifier)
        .publish(decision);
    unawaited(_feedbackDelivery.stop());
    _feedbackDelivery.reset();
    _rangeRepTempoVoiceConfirmationPolicy.reset();
    ref.read(liveRangeRepOutcomeProvider.notifier).dismiss();
    ref.read(liveTrackingControllerProvider.notifier).reset();
    _lastExerciseMetrics = const ExerciseMetrics.noPose();
    _liveMetricsRepCount = null;
    _liveMetricsAlternatingRepCount = null;
    _liveMetricsTempo = null;
    _liveMetricsAsymmetryScore = null;
    _interruptAnalysisForFailure(decision.kind);
    ref.read(workoutLiveMetricsProvider.notifier).reset();
  }

  void _interruptAnalysisForFailure(WorkoutAnalysisFailureKind kind) {
    _frameProcessor.resetTemporalState();
    _interruptCoordinatorAndClearLiveOutput(reason: 'analysis ${kind.name}');
  }

  void _interruptCoordinatorAndClearLiveOutput({required String reason}) {
    if (_engineKind == EngineKind.rangeRep) {
      final snapshot = _rangeRepCoordinatorOrThrow()
          .handleLifecycleInterruption(reason: reason);
      state = _stateProjector
          .rangeRep(
            snapshot: snapshot,
            feedbackMessage: '',
            cameraFps: _cameraFps,
            analysisFps: _analysisFps,
          )
          .copyWith(landmarks: null, feedbackMessage: '');
      _updateDiagnosticsFromState();
      return;
    }

    final snapshot = _holdCoordinatorOrThrow().handleLifecycleInterruption(
      reason: reason,
    );
    state = _stateProjector
        .hold(
          snapshot: snapshot,
          feedbackMessage: '',
          cameraFps: _cameraFps,
          analysisFps: _analysisFps,
        )
        .copyWith(landmarks: null, feedbackMessage: '');
    _updateDiagnosticsFromState();
  }

  void retryAnalysis() {
    _analysisFailurePolicy.reset();
    _nonFatalReporter.reset();
    _frameProcessor.resetAfterFailure();
    _lastExerciseMetrics = const ExerciseMetrics.noPose();
    _liveMetricsRepCount = null;
    _liveMetricsAlternatingRepCount = null;
    _feedbackDelivery.reset();
    _rangeRepTempoVoiceConfirmationPolicy.reset();
    _interruptCoordinatorAndClearLiveOutput(reason: 'analysis retry');
    ref.read(workoutAnalysisHealthControllerProvider.notifier).reset();
    ref.read(liveRangeRepOutcomeProvider.notifier).reset();
    ref.read(liveTrackingControllerProvider.notifier).reset();
    ref.read(workoutLiveMetricsProvider.notifier).reset();
    if (!_frameProcessor.consumeDetectorRefreshedFlag()) {
      _frameProcessor.clearManagedDetector();
      ref.invalidate(poseDetectorProvider);
    }
  }

  void _recordCameraFrameObserved() {
    _cameraFrameCount++;
    _updateFpsIfNeeded();
  }

  void _recordAnalysisFrameObserved() {
    _analysisFrameCount++;
    _updateFpsIfNeeded();
  }

  void _processDetectedPoseFrame(
    WorkoutDetectedPoseFrame detectedFrame,
    DateTime observedAt,
  ) {
    _processExerciseMetrics(
      metrics: detectedFrame.metrics,
      now: observedAt,
      frameKind: detectedFrame.kind,
      didBecomeStableTracking: detectedFrame.didBecomeStableTracking,
      qualityAcceptedRangeRepSides: detectedFrame.qualityAcceptedRangeRepSides,
      preferredRangeRepSide: detectedFrame.preferredRangeRepSide,
    );
  }

  void _updateLiveTrackingFromPipelineResult(
    FramePosePipelineResult result,
    DateTime now,
  ) {
    if (result.kind == FramePosePipelineResultKind.converterDrop) {
      return;
    }

    final previousState = ref.read(liveTrackingControllerProvider);
    final trackingController = ref.read(
      liveTrackingControllerProvider.notifier,
    );
    switch (result.kind) {
      case FramePosePipelineResultKind.noPose:
      case FramePosePipelineResultKind.rejected:
        trackingController.recordInvalidFrame(now: now);
        break;
      case FramePosePipelineResultKind.identityLockLost:
        trackingController.recordIdentityLockLost(now: now);
        break;
      case FramePosePipelineResultKind.pendingAcceptance:
        trackingController.recordPendingAcceptance(now: now);
        break;
      case FramePosePipelineResultKind.accepted:
        trackingController.recordAcceptedFrame(now: now);
        break;
      case FramePosePipelineResultKind.converterDrop:
        break;
    }

    final nextState = ref.read(liveTrackingControllerProvider);
    if (previousState.isTracking && !nextState.isTracking) {
      unawaited(_feedbackDelivery.stop());
    } else if (!previousState.isTracking && nextState.isTracking) {
      _feedbackDelivery.reset();
    }
  }

  bool get _isDiagnosticsEnabled => _runtime.diagnosticsReporter.enabled;

  WorkoutDiagnosticsSnapshot diagnosticsSnapshot({DateTime? now}) {
    return _runtime.diagnosticsReporter.snapshot(now: now ?? _clock());
  }

  void resetDiagnostics({DateTime? now}) {
    _runtime.diagnosticsReporter.reset(
      now: now ?? _clock(),
      analysisKind: _engineKind.name,
    );
    if (_isDiagnosticsEnabled) {
      if (_engineKind == EngineKind.rangeRep) {
        final rangeRepDiagnosticsState = _rangeRepCoordinatorOrThrow()
            .diagnosticsState();
        _diagnostics.recordSelectedSide(
          selectedSide: rangeRepDiagnosticsState.selectedSideLabel,
          hasActiveRepContext: rangeRepDiagnosticsState.hasActiveRepContext,
        );
      }
      _updateDiagnosticsFromState();
    }
  }

  @visibleForTesting
  void processExerciseMetricsForTesting({
    required ExerciseMetrics metrics,
    required DateTime now,
  }) {
    _processExerciseMetrics(metrics: metrics, now: now);
  }

  void _processExerciseMetrics({
    required ExerciseMetrics metrics,
    required DateTime now,
    WorkoutPoseFrameKind frameKind = WorkoutPoseFrameKind.accepted,
    bool didBecomeStableTracking = false,
    Set<RangeRepSide>? qualityAcceptedRangeRepSides,
    RangeRepSide? preferredRangeRepSide,
  }) {
    _lastExerciseMetrics = metrics;
    if (_engineKind == EngineKind.rangeRep) {
      _processRangeRepMetrics(
        metrics: metrics,
        now: now,
        frameKind: frameKind,
        didBecomeStableTracking: didBecomeStableTracking,
        qualityAcceptedRangeRepSides: qualityAcceptedRangeRepSides,
        preferredRangeRepSide: preferredRangeRepSide,
      );
      return;
    }

    _processHoldMetrics(
      metrics: metrics,
      now: now,
      frameKind: frameKind,
      didBecomeStableTracking: didBecomeStableTracking,
    );
  }

  void _processRangeRepMetrics({
    required ExerciseMetrics metrics,
    required DateTime now,
    required WorkoutPoseFrameKind frameKind,
    required bool didBecomeStableTracking,
    required Set<RangeRepSide>? qualityAcceptedRangeRepSides,
    required RangeRepSide? preferredRangeRepSide,
  }) {
    final result = _rangeRepCoordinatorOrThrow().processFrame(
      metrics: metrics,
      now: now,
      isAcceptedPoseFrame: frameKind == WorkoutPoseFrameKind.accepted,
      didBecomeStableTracking: didBecomeStableTracking,
      qualityAcceptedRangeRepSides: qualityAcceptedRangeRepSides,
      preferredRangeRepSide: preferredRangeRepSide,
    );
    if (result.shouldRecordInvalidPoseAcceptance) {
      _poseAcceptanceStabilizer.recordInvalidFrame();
    }
    if (result.shouldResetPoseAcceptance) {
      _poseAcceptanceStabilizer.reset();
      _rangeRepTemporalContinuityTracker?.reset();
    }
    if (result.diagnosticsUpdate.visibilityStatus == 'hard_resync') {
      _rangeRepTemporalContinuityTracker?.reset();
    }
    final hasCompletedRepOutcome =
        result.diagnosticsUpdate.completedRepValidationStatus != null;
    final validatedRepEvent = result.validatedRepEvent?.copyWith(
      exerciseType: _activeExercise.id,
    );
    _recordValidatedRepEvent(validatedRepEvent);
    _publishRangeRepState(
      result.stateSnapshot,
      validatedRepEvent: validatedRepEvent,
      deliverFeedback: !hasCompletedRepOutcome,
    );
    _publishRangeRepOutcomeIfAny(result, validatedRepEvent: validatedRepEvent);
    _applyRangeRepDiagnosticsUpdate(result.diagnosticsUpdate);
    _updateDiagnosticsFromState();
  }

  void _processHoldMetrics({
    required ExerciseMetrics metrics,
    required DateTime now,
    required WorkoutPoseFrameKind frameKind,
    required bool didBecomeStableTracking,
  }) {
    if (frameKind == WorkoutPoseFrameKind.identityLockLost) {
      final snapshot = _holdCoordinatorOrThrow().handleLifecycleInterruption(
        reason: 'identity_lock_lost',
      );
      _publishHoldState(snapshot, isMeasurementFrameAccepted: false);
      state = state.copyWith(landmarks: null);
      _applyHoldDiagnosticsUpdate(
        const HoldCoordinatorDiagnosticsUpdate(
          visibilityStatus: 'identity_lock_lost',
        ),
      );
      _updateDiagnosticsFromState();
      return;
    }

    final result = _holdCoordinatorOrThrow().processFrame(
      metrics: metrics,
      now: now,
      isAcceptedPoseFrame: frameKind == WorkoutPoseFrameKind.accepted,
      didBecomeStableTracking: didBecomeStableTracking,
    );
    _publishHoldState(
      result.stateSnapshot,
      measurementConfidence: frameKind == WorkoutPoseFrameKind.accepted
          ? metrics.holdMeasurementConfidence
          : null,
      isMeasurementFrameAccepted:
          frameKind == WorkoutPoseFrameKind.accepted && metrics.hasPose,
    );
    _applyHoldDiagnosticsUpdate(result.diagnosticsUpdate);
    _updateDiagnosticsFromState();
  }

  void _publishRangeRepState(
    RangeRepCoordinatorStateSnapshot snapshot, {
    ValidatedRepEvent? validatedRepEvent,
    bool deliverFeedback = true,
  }) {
    final feedbackCode = snapshot.feedbackDirective.feedbackCode;
    final resolvedFeedback = _resolveRangeRepFeedback(feedbackCode);
    state = _stateProjector.rangeRep(
      snapshot: snapshot,
      feedbackMessage: resolvedFeedback.message,
      cameraFps: _cameraFps,
      analysisFps: _analysisFps,
      validatedRepEvent: validatedRepEvent,
    );
    _publishRangeRepLiveMetricDisplay(snapshot.repCount);
    if (deliverFeedback && !_suppressesExerciseFeedback) {
      unawaited(_feedbackDelivery.deliver(resolvedFeedback.cue));
    }
  }

  void _publishRangeRepOutcomeIfAny(
    RangeRepCoordinatorFrameResult result, {
    required ValidatedRepEvent? validatedRepEvent,
  }) {
    final event = validatedRepEvent;
    if (event == null) {
      return;
    }

    final status = event.validationStatus;
    final reasons = event.validationReasons;
    final tempoAssessment = event.tempoAssessment;
    if (event.countsTowardReps &&
        tempoAssessment?.isAvailable == true &&
        _lastRecordedTempoRepIndex != event.attemptIndex) {
      final measuredTempo = tempoAssessment!.measurement.measuredTempo;
      if (measuredTempo != null) {
        _eligibleTempoSessionAccumulator.record(measuredTempo);
        _lastRecordedTempoRepIndex = event.attemptIndex;
        _liveMetricsTempo = measuredTempo.totalRepDuration;
        _refreshRangeRepSessionMetricDisplay();
        _publishRangeRepLiveMetricDisplay(result.stateSnapshot.repCount);
      }
    }
    final outcome = mapRangeRepOutcomeToViewData(
      repIndex: event.attemptIndex,
      status: status,
      reasons: reasons,
      localizations: ref.read(appLocalizationsProvider),
      exerciseType: _activeExercise,
      tempoAssessment: tempoAssessment,
      measurementConfidence: event.measurementConfidence,
      towardPeakIsEccentric:
          _rangeRepContract?.towardPeakMuscleAction ==
          RangeRepTowardPeakMuscleAction.eccentric,
    );
    final didShow = ref
        .read(liveRangeRepOutcomeProvider.notifier)
        .show(outcome);
    if (!didShow) {
      return;
    }
    if (_suppressesExerciseFeedback) {
      _rangeRepTempoVoiceConfirmationPolicy.reset();
      return;
    }
    if (!_rangeRepTempoVoiceConfirmationPolicy.shouldAnnounce(
      status: status,
      reasons: reasons,
      tempoAssessment: tempoAssessment,
    )) {
      return;
    }

    unawaited(
      _feedbackDelivery.deliver(
        FeedbackDeliveryCue(
          id: outcome.deliveryId,
          message: outcome.message,
          kind: outcome.status == RangeRepValidationStatus.valid
              ? FeedbackDeliveryKind.movement
              : FeedbackDeliveryKind.corrective,
        ),
      ),
    );
  }

  bool get _suppressesExerciseFeedback {
    return ref
            .read(liveTrackingControllerProvider)
            .suppressesExerciseFeedback ||
        !ref.read(workoutAnalysisHealthControllerProvider).isHealthy;
  }

  void _recordValidatedRepEvent(ValidatedRepEvent? event) {
    if (event == null) {
      return;
    }
    final tracker = _validatedRepEventTracker;
    if (tracker == null) {
      return;
    }
    tracker.record(event);
  }

  void _publishHoldState(
    HoldCoordinatorStateSnapshot snapshot, {
    bool deliverFeedback = true,
    MeasurementConfidenceBreakdown? measurementConfidence,
    bool isMeasurementFrameAccepted = false,
  }) {
    final resolvedFeedback = _resolveHoldFeedback(snapshot);
    state = _stateProjector.hold(
      snapshot: snapshot,
      feedbackMessage: resolvedFeedback.message,
      cameraFps: _cameraFps,
      analysisFps: _analysisFps,
      measurementConfidence: measurementConfidence,
      isMeasurementFrameAccepted: isMeasurementFrameAccepted,
    );
    _publishHoldLiveMetricDisplay();
    if (deliverFeedback && !_suppressesExerciseFeedback) {
      unawaited(_feedbackDelivery.deliver(resolvedFeedback.cue));
    }
  }

  void _publishRangeRepLiveMetricDisplay(int repCount) {
    final alternatingRepCount = _validatedRepEventTracker?.totalRepCount ?? 0;
    if (_liveMetricsRepCount != repCount ||
        _liveMetricsAlternatingRepCount != alternatingRepCount) {
      _liveMetricsRepCount = repCount;
      _liveMetricsAlternatingRepCount = alternatingRepCount;
      _refreshRangeRepSessionMetricDisplay();
    }

    ref
        .read(workoutLiveMetricsProvider.notifier)
        .publish(
          angleDegrees: _roundedPrimaryMovement(),
          tempo: _liveMetricsTempo,
          asymmetryScore: _liveMetricsAsymmetryScore,
        );
  }

  void _refreshRangeRepSessionMetricDisplay() {
    _liveMetricsAsymmetryScore = null;

    final alternating = _validatedRepEventTracker;
    final asymmetryScore =
        alternating?.symmetrySessionSummary.overallAsymmetryScore;
    if (asymmetryScore != null && asymmetryScore.isFinite) {
      _liveMetricsAsymmetryScore = asymmetryScore.round();
    }
  }

  void _publishHoldLiveMetricDisplay() {
    final diagnostics = _holdCoordinatorOrThrow().diagnosticsSnapshot();
    final stability =
        diagnostics.currentStabilityScore ?? diagnostics.sessionStabilityScore;
    final stabilityScore = stability == null || !stability.isFinite
        ? null
        : stability.round();
    ref
        .read(workoutLiveMetricsProvider.notifier)
        .publish(
          angleDegrees: _roundedPrimaryMovement(),
          stabilityScore: stabilityScore,
        );
  }

  int? _roundedPrimaryMovement() {
    if (!_lastExerciseMetrics.hasPrimaryAngle ||
        !_lastExerciseMetrics.primaryAngle.isFinite) {
      return null;
    }
    return _lastExerciseMetrics.primaryAngle.round();
  }

  WorkoutLiveMetricsSnapshot liveMetricsSnapshot() {
    final frameBuilder = ExerciseMetricSnapshotBuilder(
      scope: ExerciseMetricScope.frame,
    );
    if (_lastExerciseMetrics.hasPrimaryAngle) {
      frameBuilder.set(
        ExerciseMetricRegistry.primaryMovement,
        _lastExerciseMetrics.primaryAngle,
      );
    }
    if (_lastExerciseMetrics.hasFormMetric) {
      frameBuilder.set(
        ExerciseMetricRegistry.form,
        _lastExerciseMetrics.formMetric,
      );
    }

    final leftMetrics = _lastExerciseMetrics.leftRangeRepMetrics;
    final rightMetrics = _lastExerciseMetrics.rightRangeRepMetrics;
    if (_validatedRepEventTracker != null &&
        leftMetrics.hasPrimaryAngle &&
        rightMetrics.hasPrimaryAngle) {
      frameBuilder.set(
        ExerciseMetricRegistry.symmetry,
        (leftMetrics.primaryAngle - rightMetrics.primaryAngle).abs(),
      );
    }

    final sessionBuilder = ExerciseMetricSnapshotBuilder(
      scope: ExerciseMetricScope.session,
    );
    int? leftRepCount;
    int? rightRepCount;
    if (_engineKind == EngineKind.rangeRep) {
      sessionBuilder.set(
        ExerciseMetricRegistry.repetitionCount,
        state.repCount,
      );

      final tempoSummary = _eligibleTempoSessionAccumulator.summary;
      final averageRepDuration = tempoSummary.averageRepDuration;
      if (tempoSummary.repCount > 0 && averageRepDuration != null) {
        sessionBuilder.set(ExerciseMetricRegistry.tempo, averageRepDuration);
      }

      final alternating = _validatedRepEventTracker;
      if (alternating != null) {
        final symmetry = alternating.symmetrySessionSummary;
        leftRepCount = symmetry.leftRepCount;
        rightRepCount = symmetry.rightRepCount;
        final romDifference = symmetry.averageRomDifference;
        if (romDifference != null) {
          sessionBuilder.set(ExerciseMetricRegistry.symmetry, romDifference);
        }
        final asymmetryScore = symmetry.overallAsymmetryScore;
        if (asymmetryScore != null) {
          sessionBuilder.set(
            ExerciseMetricRegistry.asymmetryScore,
            asymmetryScore,
          );
        }

        final totalRomSamples =
            alternating.leftRomSampleCount + alternating.rightRomSampleCount;
        if (totalRomSamples > 0) {
          final weightedRom =
              ((symmetry.leftAverageRom ?? 0) * alternating.leftRomSampleCount +
                  (symmetry.rightAverageRom ?? 0) *
                      alternating.rightRomSampleCount) /
              totalRomSamples;
          sessionBuilder.set(ExerciseMetricRegistry.rangeOfMotion, weightedRom);
        }
      }
    } else if (_engineKind == EngineKind.hold) {
      sessionBuilder.set(
        ExerciseMetricRegistry.holdDuration,
        Duration(milliseconds: (state.currentHoldSeconds * 1000).round()),
      );
      final holdDiagnostics = _holdCoordinatorOrThrow().diagnosticsSnapshot();
      final currentStability = holdDiagnostics.currentStabilityScore;
      if (currentStability != null) {
        frameBuilder.set(ExerciseMetricRegistry.stability, currentStability);
      }
      final sessionStability = holdDiagnostics.sessionStabilityScore;
      if (sessionStability != null) {
        sessionBuilder.set(ExerciseMetricRegistry.stability, sessionStability);
      }
    }

    return WorkoutLiveMetricsSnapshot(
      frameMetrics: frameBuilder.build(),
      sessionMetrics: sessionBuilder.build(),
      leftRepCount: leftRepCount,
      rightRepCount: rightRepCount,
      tempoConsistencyScore:
          _eligibleTempoSessionAccumulator.summary.repCount > 0
          ? _eligibleTempoSessionAccumulator.summary.consistencyScore
          : null,
      fastestRepDuration: _eligibleTempoSessionAccumulator.summary.repCount > 0
          ? _eligibleTempoSessionAccumulator.summary.fastestRepDuration
          : null,
      slowestRepDuration: _eligibleTempoSessionAccumulator.summary.repCount > 0
          ? _eligibleTempoSessionAccumulator.summary.slowestRepDuration
          : null,
    );
  }

  void _applyRangeRepDiagnosticsUpdate(
    RangeRepCoordinatorDiagnosticsUpdate update,
  ) {
    _runtime.diagnosticsReporter.applyRangeRepCoordinatorUpdate(update);
  }

  void _applyHoldDiagnosticsUpdate(HoldCoordinatorDiagnosticsUpdate update) {
    _runtime.diagnosticsReporter.applyHoldCoordinatorUpdate(update);
  }

  void _updateDiagnosticsFromState() {
    _updateDiagnosticsFromPublishedState(state);
  }

  void _updateDiagnosticsFromPublishedState(WorkoutState publishedState) {
    _runtime.diagnosticsReporter.updateFromPublishedState(
      publishedState: publishedState,
      engineKind: _engineKind,
      cameraFps: _cameraFps,
      analysisFps: _analysisFps,
      lastExerciseMetrics: _lastExerciseMetrics,
      rangeRepEngine: _rangeRepEngine,
      rangeRepContract: _rangeRepContract,
      holdCoordinator: _holdCoordinator,
      holdContract: _holdContract,
    );
  }

  void _updateFpsIfNeeded() {
    final now = _clock();
    final elapsedMs = now.difference(_lastFpsCalculationTime).inMilliseconds;

    if (elapsedMs < 1000) return;

    _cameraFps = _cameraFrameCount * 1000 / elapsedMs;
    _analysisFps = _analysisFrameCount * 1000 / elapsedMs;
    if (_isDiagnosticsEnabled) {
      _diagnostics.recordLivePerformanceSample(
        cameraFps: _cameraFps,
        analysisFps: _analysisFps,
      );
    }

    _cameraFrameCount = 0;
    _analysisFrameCount = 0;
    _lastFpsCalculationTime = now;

    state = state.copyWith(cameraFps: _cameraFps, analysisFps: _analysisFps);
  }

  RangeRepCoordinator _rangeRepCoordinatorOrThrow() {
    return _runtime.requireRangeRepCoordinator();
  }

  RangeRepAnalysisEngine _rangeRepEngineOrThrow() {
    return _runtime.requireRangeRepEngine();
  }

  HoldCoordinator _holdCoordinatorOrThrow() {
    return _runtime.requireHoldCoordinator();
  }

  ResolvedWorkoutFeedback _resolveRangeRepFeedback(RangeRepFeedbackCode code) {
    return _feedbackResolver.resolveRangeRep(
      code: code,
      localizations: ref.read(appLocalizationsProvider),
      exerciseType: _activeExercise,
    );
  }

  ResolvedWorkoutFeedback _resolveHoldFeedback(
    HoldCoordinatorStateSnapshot snapshot,
  ) {
    return _feedbackResolver.resolveHold(
      code: snapshot.holdFeedbackCode,
      localizations: ref.read(appLocalizationsProvider),
    );
  }

  void handleManualPause() {
    unawaited(_feedbackDelivery.stop());
    handleLifecycleInterruption(reason: 'manual pause');
  }

  void handleManualResume() {
    _feedbackDelivery.reset();
    _rangeRepTempoVoiceConfirmationPolicy.reset();
    ref.read(liveTrackingControllerProvider.notifier).reset();
  }

  void handleLifecycleInterruption({String? reason}) {
    _rangeRepTempoVoiceConfirmationPolicy.reset();
    ref.read(liveRangeRepOutcomeProvider.notifier).dismiss();
    ref.read(liveTrackingControllerProvider.notifier).reset();
    if (_engineKind == EngineKind.rangeRep) {
      _poseAcceptanceStabilizer.reset();
      _runtime.framePosePipeline.resetIdentityLock();
      _primaryMetricNormalizer?.reset();
      _rangeRepTemporalContinuityTracker?.reset();
      _publishRangeRepState(
        _rangeRepCoordinatorOrThrow().handleLifecycleInterruption(
          reason: reason ?? 'lifecycle interruption',
        ),
      );
      _updateDiagnosticsFromState();
      return;
    }

    if (_engineKind != EngineKind.hold) {
      return;
    }

    _poseAcceptanceStabilizer.reset();
    _runtime.framePosePipeline.resetIdentityLock();
    _publishHoldState(
      _holdCoordinatorOrThrow().handleLifecycleInterruption(
        reason: reason ?? 'lifecycle interruption',
      ),
    );
    _updateDiagnosticsFromState();
  }
}
