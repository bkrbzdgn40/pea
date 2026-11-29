import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';

import 'common_frame_pose_pipeline.dart';
import 'engine_kind.dart';
import 'exercise_metrics.dart';
import 'exercise_metrics_extractor.dart';
import 'input_image_conversion_result.dart';
import 'pose_quality_policy.dart';
import 'workout_analysis_runtime.dart';
import 'workout_diagnostics.dart';

const Duration defaultWorkoutPoseDetectionTimeout = Duration(seconds: 4);

typedef WorkoutPoseDetectorFactory = PoseDetector Function();

typedef WorkoutFrameProcessorFactory =
    WorkoutFrameProcessor Function({
      required WorkoutAnalysisRuntime runtime,
      required DateTime Function() clock,
      required WorkoutFrameProcessorCallbacks callbacks,
      required Duration poseDetectionTimeout,
      WorkoutPoseDetectorFactory? createDetector,
    });

typedef WorkoutPoseDetectorReader = PoseDetector Function();
typedef WorkoutPauseStateReader = bool Function();

final Expando<bool> _closedPoseDetectors = Expando<bool>('closedPoseDetectors');

/// Closes [detector] at most once across timeout recovery and provider disposal.
Future<void> closePoseDetectorOnce(PoseDetector detector) async {
  if (_closedPoseDetectors[detector] == true) {
    return;
  }
  _closedPoseDetectors[detector] = true;
  await detector.close();
}

/// Frame classification delivered to the exercise-specific coordinator path.
enum WorkoutPoseFrameKind {
  noPose,
  rejected,
  identityLockLost,
  pendingAcceptance,
  accepted,
}

class WorkoutDetectedPoseFrame {
  const WorkoutDetectedPoseFrame({
    required this.metrics,
    required this.kind,
    this.didBecomeStableTracking = false,
    this.qualityAcceptedRangeRepSides,
    this.preferredRangeRepSide,
    this.identityLockId,
  });

  final ExerciseMetrics metrics;
  final WorkoutPoseFrameKind kind;
  final bool didBecomeStableTracking;
  final Set<RangeRepSide>? qualityAcceptedRangeRepSides;
  final RangeRepSide? preferredRangeRepSide;
  final int? identityLockId;
}

class WorkoutFrameProcessorCallbacks {
  const WorkoutFrameProcessorCallbacks({
    required this.onCameraFrameObserved,
    required this.onAnalysisFrameObserved,
    required this.onTrackingResult,
    required this.onDetectedPoseFrame,
  });

  final void Function() onCameraFrameObserved;
  final void Function() onAnalysisFrameObserved;
  final void Function(FramePosePipelineResult result, DateTime observedAt)
  onTrackingResult;
  final void Function(WorkoutDetectedPoseFrame frame, DateTime observedAt)
  onDetectedPoseFrame;
}

enum WorkoutFrameProcessingStatus {
  reentrantDrop,
  throttledDrop,
  blocked,
  paused,
  converterDrop,
  analyzed,
  timedOut,
  failed,
}

class WorkoutPoseDetectionTimeoutException implements Exception {
  const WorkoutPoseDetectionTimeoutException(this.timeout);

  final Duration timeout;

  @override
  String toString() => 'Pose detection exceeded ${timeout.inMilliseconds} ms.';
}

class WorkoutFrameProcessingOutcome {
  const WorkoutFrameProcessingOutcome._({
    required this.status,
    this.conversionFailure,
    this.observedAt,
    this.error,
    this.stackTrace,
  });

  const WorkoutFrameProcessingOutcome.reentrantDrop()
    : this._(status: WorkoutFrameProcessingStatus.reentrantDrop);

  const WorkoutFrameProcessingOutcome.throttledDrop()
    : this._(status: WorkoutFrameProcessingStatus.throttledDrop);

  const WorkoutFrameProcessingOutcome.blocked()
    : this._(status: WorkoutFrameProcessingStatus.blocked);

  const WorkoutFrameProcessingOutcome.paused()
    : this._(status: WorkoutFrameProcessingStatus.paused);

  const WorkoutFrameProcessingOutcome.converterDrop({
    InputImageConversionFailure? conversionFailure,
    DateTime? observedAt,
  }) : this._(
         status: WorkoutFrameProcessingStatus.converterDrop,
         conversionFailure: conversionFailure,
         observedAt: observedAt,
       );

  const WorkoutFrameProcessingOutcome.analyzed({DateTime? observedAt})
    : this._(
        status: WorkoutFrameProcessingStatus.analyzed,
        observedAt: observedAt,
      );

  const WorkoutFrameProcessingOutcome.timedOut({
    required Object error,
    required StackTrace stackTrace,
  }) : this._(
         status: WorkoutFrameProcessingStatus.timedOut,
         error: error,
         stackTrace: stackTrace,
       );

  const WorkoutFrameProcessingOutcome.failed({
    required Object error,
    required StackTrace stackTrace,
  }) : this._(
         status: WorkoutFrameProcessingStatus.failed,
         error: error,
         stackTrace: stackTrace,
       );

  final WorkoutFrameProcessingStatus status;
  final InputImageConversionFailure? conversionFailure;
  final DateTime? observedAt;
  final Object? error;
  final StackTrace? stackTrace;
}

/// Owns the family-independent frame orchestration around the pose pipeline.
///
/// The processor deliberately stops at an exercise-neutral detected frame. The
/// controller remains responsible for Riverpod tracking state and for routing
/// the resulting metrics to the range-rep or hold coordinator.
class WorkoutFrameProcessor {
  WorkoutFrameProcessor({
    required WorkoutAnalysisRuntime runtime,
    required DateTime Function() clock,
    required WorkoutFrameProcessorCallbacks callbacks,
    ExerciseMetricsExtractor metricsExtractor =
        const ExerciseMetricsExtractor(),
    PoseQualityPolicy poseQualityPolicy = const PoseQualityPolicy(),
    Duration poseDetectionTimeout = defaultWorkoutPoseDetectionTimeout,
    Stopwatch Function() processingStopwatchFactory = Stopwatch.new,
    WorkoutPoseDetectorFactory? createDetector,
  }) : _runtime = runtime,
       _clock = clock,
       _callbacks = callbacks,
       _metricsExtractor = metricsExtractor,
       _poseQualityPolicy = poseQualityPolicy,
       _poseDetectionTimeout = poseDetectionTimeout,
       _processingStopwatchFactory = processingStopwatchFactory,
       _createDetector = createDetector {
    if (poseDetectionTimeout <= Duration.zero) {
      throw ArgumentError.value(
        poseDetectionTimeout,
        'poseDetectionTimeout',
        'Must be greater than zero.',
      );
    }
  }

  final WorkoutAnalysisRuntime _runtime;
  final DateTime Function() _clock;
  final WorkoutFrameProcessorCallbacks _callbacks;
  final ExerciseMetricsExtractor _metricsExtractor;
  final PoseQualityPolicy _poseQualityPolicy;
  final Duration _poseDetectionTimeout;
  final Stopwatch Function() _processingStopwatchFactory;
  final WorkoutPoseDetectorFactory? _createDetector;

  PoseDetector? _managedDetector;
  bool _detectorRefreshedSinceReset = false;
  int _detectorEpoch = 0;
  bool _isSuspendedAfterTimeout = false;
  bool _hasTemporalCameraContext = false;
  int? _temporalSensorOrientation;
  CameraLensDirection? _temporalCameraLensDirection;
  DeviceOrientation? _temporalDeviceOrientation;

  WorkoutFramePosePipeline get _pipeline => _runtime.framePosePipeline;
  WorkoutDiagnosticsAccumulator get _diagnostics =>
      _runtime.diagnosticsReporter.accumulator;
  bool get _diagnosticsEnabled => _runtime.diagnosticsReporter.enabled;
  bool get isSuspendedAfterTimeout => _isSuspendedAfterTimeout;

  PoseDetector _resolveActiveDetector(WorkoutPoseDetectorReader readDetector) {
    return _managedDetector ?? readDetector();
  }

  /// Returns whether a replacement detector was created since the last reset.
  bool consumeDetectorRefreshedFlag() {
    final refreshed = _detectorRefreshedSinceReset;
    _detectorRefreshedSinceReset = false;
    return refreshed;
  }

  /// Drops any timeout-managed detector reference so the next frame reads fresh.
  void clearManagedDetector() {
    _managedDetector = null;
    _detectorRefreshedSinceReset = false;
  }

  void resetTemporalState() {
    _hasTemporalCameraContext = false;
    _temporalSensorOrientation = null;
    _temporalCameraLensDirection = null;
    _temporalDeviceOrientation = null;
    _runtime.poseAcceptanceStabilizer.reset();
    _pipeline.resetIdentityLock();
    _runtime.primaryMetricNormalizer?.reset();
    _runtime.rangeRepTemporalContinuityTracker?.reset();
  }

  void resetAfterFailure() {
    _isSuspendedAfterTimeout = false;
    _pipeline.resetSchedulingState();
    resetTemporalState();
  }

  Future<WorkoutFrameProcessingOutcome> processCameraImage({
    required CameraImage image,
    required int sensorOrientation,
    required CameraLensDirection? cameraLensDirection,
    required DeviceOrientation? deviceOrientation,
    required WorkoutPoseDetectorReader readDetector,
    required WorkoutPauseStateReader isPaused,
  }) async {
    if (_isSuspendedAfterTimeout) {
      return const WorkoutFrameProcessingOutcome.blocked();
    }

    final now = _clock();
    _resetTemporalHistoryIfCameraContextChanged(
      sensorOrientation: sensorOrientation,
      cameraLensDirection: cameraLensDirection,
      deviceOrientation: deviceOrientation,
    );
    if (_diagnosticsEnabled) {
      _diagnostics
        ..recordCameraFrame()
        ..updateCameraRuntimeContext(
          sensorOrientationDegrees: sensorOrientation,
          cameraLensDirection: cameraLensDirection?.name,
          deviceOrientation: deviceOrientation?.name,
        );
    }
    _callbacks.onCameraFrameObserved();

    final schedulingDecision = _pipeline.prepareCameraFrame(now: now);
    if (schedulingDecision == FrameProcessingGateDecision.reentrantDrop) {
      if (_diagnosticsEnabled) {
        _diagnostics.recordReentrantDrop();
      }
      return const WorkoutFrameProcessingOutcome.reentrantDrop();
    }
    if (schedulingDecision == FrameProcessingGateDecision.throttledDrop) {
      if (_diagnosticsEnabled) {
        _diagnostics.recordThrottledFrame();
      }
      return const WorkoutFrameProcessingOutcome.throttledDrop();
    }

    final processingStopwatch = _processingStopwatchFactory()..start();
    if (_diagnosticsEnabled) {
      _diagnostics.recordAnalysisAttempt();
    }

    final activeEpoch = _detectorEpoch;
    final activeDetector = _resolveActiveDetector(readDetector);

    try {
      final result = await _pipeline.processCameraFrame(
        image: image,
        sensorOrientation: sensorOrientation,
        deviceOrientation: deviceOrientation,
        lensDirection: cameraLensDirection,
        detector: _PoseDetectorWithTimeout(
          delegate: activeDetector,
          timeout: _poseDetectionTimeout,
        ),
        assessPose: _poseQualityAssessor(),
      );
      if (activeEpoch != _detectorEpoch) {
        return const WorkoutFrameProcessingOutcome.blocked();
      }
      if (isPaused()) {
        return const WorkoutFrameProcessingOutcome.paused();
      }
      return _consumePipelineResult(
        result,
        frameCapturedAt: now,
        processingStopwatch: processingStopwatch,
      );
    } catch (error, stackTrace) {
      if (_diagnosticsEnabled) {
        _diagnostics.recordAnalysisException();
        _diagnostics.recordProcessingDuration(processingStopwatch.elapsed);
      }
      if (error is WorkoutPoseDetectionTimeoutException) {
        return await _handlePoseDetectionTimeout(
          timedOutDetector: activeDetector,
          timeoutError: error,
          timeoutStackTrace: stackTrace,
        );
      }
      return WorkoutFrameProcessingOutcome.failed(
        error: error,
        stackTrace: stackTrace,
      );
    } finally {
      _pipeline.finishCameraFrame();
    }
  }

  Future<WorkoutFrameProcessingOutcome> processInputImage({
    required InputImage inputImage,
    required WorkoutPoseDetectorReader readDetector,
    required WorkoutPauseStateReader isPaused,
  }) async {
    if (_isSuspendedAfterTimeout) {
      return const WorkoutFrameProcessingOutcome.blocked();
    }

    final now = _clock();
    final processingStopwatch = _processingStopwatchFactory()..start();
    if (_diagnosticsEnabled) {
      _diagnostics.recordAnalysisAttempt();
    }

    final activeEpoch = _detectorEpoch;
    final activeDetector = _resolveActiveDetector(readDetector);

    try {
      final result = await _pipeline.processInputImage(
        inputImage: inputImage,
        detector: _PoseDetectorWithTimeout(
          delegate: activeDetector,
          timeout: _poseDetectionTimeout,
        ),
        assessPose: _poseQualityAssessor(),
      );
      if (activeEpoch != _detectorEpoch) {
        return const WorkoutFrameProcessingOutcome.blocked();
      }
      if (isPaused()) {
        return const WorkoutFrameProcessingOutcome.paused();
      }
      return _consumePipelineResult(
        result,
        frameCapturedAt: now,
        processingStopwatch: processingStopwatch,
      );
    } catch (error, stackTrace) {
      if (_diagnosticsEnabled) {
        _diagnostics.recordAnalysisException();
        _diagnostics.recordProcessingDuration(processingStopwatch.elapsed);
      }
      if (error is WorkoutPoseDetectionTimeoutException) {
        return await _handlePoseDetectionTimeout(
          timedOutDetector: activeDetector,
          timeoutError: error,
          timeoutStackTrace: stackTrace,
        );
      }
      return WorkoutFrameProcessingOutcome.failed(
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<WorkoutFrameProcessingOutcome> _handlePoseDetectionTimeout({
    required PoseDetector timedOutDetector,
    required WorkoutPoseDetectionTimeoutException timeoutError,
    required StackTrace timeoutStackTrace,
  }) async {
    if (_diagnosticsEnabled) {
      _diagnostics.recordAnalysisTimeout();
    }
    _detectorEpoch++;

    Object? closeError;
    StackTrace? closeStackTrace;
    try {
      await closePoseDetectorOnce(timedOutDetector);
    } catch (error, stackTrace) {
      closeError = error;
      closeStackTrace = stackTrace;
      debugPrint('PoseDetector close failed after timeout: $error');
      if (_diagnosticsEnabled) {
        _diagnostics.recordAnalysisException();
      }
    }

    if (_createDetector != null) {
      try {
        _managedDetector = _createDetector();
        _detectorRefreshedSinceReset = true;
      } catch (factoryError, factoryStackTrace) {
        _managedDetector = null;
        _detectorRefreshedSinceReset = false;
        debugPrint(
          'PoseDetector recreation failed after timeout: $factoryError',
        );
        if (_diagnosticsEnabled) {
          _diagnostics.recordAnalysisException();
        }
        return WorkoutFrameProcessingOutcome.failed(
          error: closeError ?? factoryError,
          stackTrace: closeStackTrace ?? factoryStackTrace,
        );
      }
    }

    if (closeError != null) {
      return WorkoutFrameProcessingOutcome.failed(
        error: closeError,
        stackTrace: closeStackTrace ?? timeoutStackTrace,
      );
    }

    _isSuspendedAfterTimeout = true;
    return WorkoutFrameProcessingOutcome.timedOut(
      error: timeoutError,
      stackTrace: timeoutStackTrace,
    );
  }

  void _resetTemporalHistoryIfCameraContextChanged({
    required int sensorOrientation,
    required CameraLensDirection? cameraLensDirection,
    required DeviceOrientation? deviceOrientation,
  }) {
    if (_runtime.engineKind != EngineKind.rangeRep) {
      return;
    }

    final contextChanged =
        _hasTemporalCameraContext &&
        (_temporalSensorOrientation != sensorOrientation ||
            _temporalCameraLensDirection != cameraLensDirection ||
            _temporalDeviceOrientation != deviceOrientation);
    if (contextChanged) {
      _runtime.rangeRepTemporalContinuityTracker?.reset();
    }
    _hasTemporalCameraContext = true;
    _temporalSensorOrientation = sensorOrientation;
    _temporalCameraLensDirection = cameraLensDirection;
    _temporalDeviceOrientation = deviceOrientation;
  }

  WorkoutFrameProcessingOutcome _consumePipelineResult(
    FramePosePipelineResult result, {
    required DateTime frameCapturedAt,
    required Stopwatch processingStopwatch,
  }) {
    final pipelineTimings = result.timings;
    if (_diagnosticsEnabled && pipelineTimings != null) {
      _diagnostics.recordFramePosePipelineDurations(
        conversionDuration: pipelineTimings.conversionDuration,
        poseDetectionDuration: pipelineTimings.poseDetectionDuration,
        candidateEvaluationDuration:
            pipelineTimings.candidateEvaluationDuration,
        totalDuration: pipelineTimings.totalDuration,
      );
    }

    if (result.kind == FramePosePipelineResultKind.converterDrop) {
      if (_diagnosticsEnabled) {
        _diagnostics.recordConverterDrop();
        _diagnostics.recordProcessingDuration(processingStopwatch.elapsed);
      }
      return WorkoutFrameProcessingOutcome.converterDrop(
        conversionFailure: result.conversionFailure,
        observedAt: frameCapturedAt,
      );
    }

    if (result.poseCount != null && _diagnosticsEnabled) {
      _diagnostics.recordPoseCount(result.poseCount!);
    }
    _callbacks.onAnalysisFrameObserved();

    _updatePoseDiagnosticsFromPipelineResult(result);
    _callbacks.onTrackingResult(result, frameCapturedAt);
    if (result.invalidatesRangeRepTemporalHistory) {
      _runtime.rangeRepTemporalContinuityTracker?.reset();
    }
    final detectedFrame = _detectedPoseFrameFromPipelineResult(
      result,
      observedAt: frameCapturedAt,
    );
    _callbacks.onDetectedPoseFrame(detectedFrame, frameCapturedAt);

    if (_diagnosticsEnabled) {
      _diagnostics.recordAnalysisCompleted();
      _diagnostics.recordProcessingDuration(processingStopwatch.elapsed);
    }
    return WorkoutFrameProcessingOutcome.analyzed(observedAt: frameCapturedAt);
  }

  void _updatePoseDiagnosticsFromPipelineResult(
    FramePosePipelineResult result,
  ) {
    if (!_diagnosticsEnabled) {
      return;
    }

    final assessment = result.selectedAssessment;
    if (assessment != null) {
      _diagnostics.recordPoseQualitySample(
        minimumRequiredLikelihood: assessment.minimumRequiredLikelihood,
        meanRequiredLikelihood: assessment.meanRequiredLikelihood,
        qualityScore: assessment.qualityScore,
      );
    }

    switch (result.kind) {
      case FramePosePipelineResultKind.noPose:
        _diagnostics.updatePoseQualityStatus(status: 'no_pose');
        return;
      case FramePosePipelineResultKind.rejected:
        final rejectionReason = result.selectedAssessment?.rejectionReason;
        if (rejectionReason != null) {
          _diagnostics.recordRejectedPose(
            rejectionReasonCode: rejectionReason.code,
          );
          if (rejectionReason.isLowConfidence) {
            _diagnostics.recordLowConfidencePose();
          }
          if (rejectionReason.isGeometryFailure) {
            _diagnostics.recordInvalidPoseGeometry();
          }
          _diagnostics.updatePoseQualityStatus(
            status: 'rejected',
            lastRejectionReason: rejectionReason.code,
          );
        }
        return;
      case FramePosePipelineResultKind.pendingAcceptance:
        _diagnostics.updatePoseQualityStatus(
          status: 'accepted_pending_stabilization',
        );
        return;
      case FramePosePipelineResultKind.identityLockLost:
        _diagnostics.recordRejectedPose(
          rejectionReasonCode: 'identity_lock_lost',
        );
        _diagnostics.updatePoseQualityStatus(
          status: 'identity_lock_lost',
          lastRejectionReason: 'identity_lock_lost',
        );
        return;
      case FramePosePipelineResultKind.accepted:
        _diagnostics.updatePoseQualityStatus(status: 'accepted');
        return;
      case FramePosePipelineResultKind.converterDrop:
        return;
    }
  }

  WorkoutDetectedPoseFrame _detectedPoseFrameFromPipelineResult(
    FramePosePipelineResult result, {
    required DateTime observedAt,
  }) {
    switch (result.kind) {
      case FramePosePipelineResultKind.noPose:
        return const WorkoutDetectedPoseFrame(
          metrics: ExerciseMetrics.noPose(),
          kind: WorkoutPoseFrameKind.noPose,
        );
      case FramePosePipelineResultKind.rejected:
        return const WorkoutDetectedPoseFrame(
          metrics: ExerciseMetrics.noPose(),
          kind: WorkoutPoseFrameKind.rejected,
        );
      case FramePosePipelineResultKind.identityLockLost:
        return const WorkoutDetectedPoseFrame(
          metrics: ExerciseMetrics.noPose(),
          kind: WorkoutPoseFrameKind.identityLockLost,
        );
      case FramePosePipelineResultKind.pendingAcceptance:
        return WorkoutDetectedPoseFrame(
          metrics: const ExerciseMetrics.noPose(),
          kind: WorkoutPoseFrameKind.pendingAcceptance,
          identityLockId: result.identityLockId,
        );
      case FramePosePipelineResultKind.accepted:
        final selectedPose = result.selectedPose;
        final selectedAssessment = result.selectedAssessment;
        if (selectedPose == null || selectedAssessment == null) {
          throw StateError(
            'Accepted frame-pose pipeline result requires pose and assessment.',
          );
        }

        final extractedMetrics = _metricsExtractor
            .extract(
              selectedPose,
              _runtime.config,
              engineKind: _runtime.engineKind,
              rangeRepContract: _runtime.rangeRepContract,
              holdContract: _runtime.holdContract,
              preparedContext: _runtime.preparedAnalysisContext,
              poseQualityAssessment: selectedAssessment,
              holdSide: _runtime.engineKind == EngineKind.hold
                  ? _runtime
                        .requireHoldCoordinator()
                        .selectHoldSideForAcceptedPose(selectedAssessment)
                  : null,
            )
            .copyWith(identityLockId: result.identityLockId);
        final normalizedMetrics = _runtime.primaryMetricNormalizer?.normalize(
          pose: selectedPose,
          metrics: extractedMetrics,
        );
        final baseMetrics = normalizedMetrics ?? extractedMetrics;
        final confidenceMetrics = _runtime.rangeRepTemporalContinuityTracker
            ?.updateMetrics(
              pose: selectedPose,
              metrics: baseMetrics,
              preparedContext: _runtime.preparedAnalysisContext,
              observedAt: observedAt,
            );

        return WorkoutDetectedPoseFrame(
          metrics: confidenceMetrics ?? baseMetrics,
          kind: WorkoutPoseFrameKind.accepted,
          didBecomeStableTracking: result.didBecomeStableTracking,
          qualityAcceptedRangeRepSides:
              selectedAssessment.acceptedRangeRepSides,
          preferredRangeRepSide: selectedAssessment.preferredRangeRepSide,
          identityLockId: result.identityLockId,
        );
      case FramePosePipelineResultKind.converterDrop:
        throw StateError(
          'Converter-drop results must not be mapped to detected frames.',
        );
    }
  }

  PoseQualityAssessor _poseQualityAssessor() {
    final requiredHoldSide = _runtime.engineKind == EngineKind.hold
        ? _runtime.requireHoldCoordinator().requiredHoldSideForAssessment()
        : null;
    return (pose) => _poseQualityPolicy.assessPrepared(
      pose: pose,
      config: _runtime.config,
      preparedContext: _runtime.preparedAnalysisContext,
      requiredHoldSide: requiredHoldSide,
    );
  }
}

class _PoseDetectorWithTimeout implements PoseDetector {
  const _PoseDetectorWithTimeout({
    required PoseDetector delegate,
    required Duration timeout,
  }) : _delegate = delegate,
       _timeout = timeout;

  final PoseDetector _delegate;
  final Duration _timeout;

  @override
  Future<List<Pose>> processImage(InputImage inputImage) async {
    final detectionFuture = _delegate.processImage(inputImage);
    // Attach an error handler so an abandoned native detection completing after
    // timeout (or close) does not turn into an unhandled async Zone error.
    unawaited(
      detectionFuture.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
    try {
      return await detectionFuture.timeout(_timeout);
    } on TimeoutException {
      throw WorkoutPoseDetectionTimeoutException(_timeout);
    }
  }

  @override
  Future<void> close() => _delegate.close();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
