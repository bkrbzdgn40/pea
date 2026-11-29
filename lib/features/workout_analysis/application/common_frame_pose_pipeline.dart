import 'package:camera/camera.dart';
import 'package:flutter/services.dart';
import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';

import 'pose_quality_policy.dart' show PoseQualityAssessment;
import 'pose_acceptance_stabilizer.dart';
import 'pose_identity_lock.dart';
import '../infrastructure/converters/input_image_converter.dart';

enum FrameProcessingGateDecision { proceed, reentrantDrop, throttledDrop }

enum FramePosePipelineResultKind {
  converterDrop,
  noPose,
  rejected,
  identityLockLost,
  pendingAcceptance,
  accepted,
}

typedef PoseQualityAssessor = PoseQualityAssessment Function(Pose pose);

/// Computes the next allowed timestamp in microseconds for deadline-based frame
/// pacing with step [intervalMicros].
///
/// Returns `null` when [nowMicros] precedes [nextAllowedMicros]. When allowed,
/// the next deadline advances from [nextAllowedMicros] to preserve the average
/// target cadence across sub-interval camera periods (e.g. ~10 fps from a
/// 15 fps source), or resets to `nowMicros + intervalMicros` when stalled by at
/// least one full interval so pauses never trigger catch-up bursts.
int? computeNextFrameDeadlineMicros({
  required int? nextAllowedMicros,
  required int nowMicros,
  required int intervalMicros,
}) {
  if (intervalMicros <= 0) {
    return nowMicros;
  }
  if (nextAllowedMicros != null && nowMicros < nextAllowedMicros) {
    return null;
  }
  final baseline =
      (nextAllowedMicros == null ||
          nowMicros - nextAllowedMicros >= intervalMicros)
      ? nowMicros
      : nextAllowedMicros;
  return baseline + intervalMicros;
}

/// Computes the next allowed [DateTime] deadline for deadline-based pacing.
DateTime? computeNextFrameDeadline({
  required DateTime? nextAllowedAt,
  required DateTime now,
  required Duration interval,
}) {
  final nextMicros = computeNextFrameDeadlineMicros(
    nextAllowedMicros: nextAllowedAt?.microsecondsSinceEpoch,
    nowMicros: now.microsecondsSinceEpoch,
    intervalMicros: interval.inMicroseconds,
  );
  if (nextMicros == null) {
    return null;
  }
  return DateTime.fromMicrosecondsSinceEpoch(nextMicros, isUtc: now.isUtc);
}

/// Debug/profile-only timing data for one frame-pose pipeline execution.
///
/// A null stage means that stage did not run. Camera conversion is absent when
/// [WorkoutFramePosePipeline.processInputImage] is used directly, while pose
/// detection and candidate evaluation are absent for converter drops.
class FramePosePipelineTimings {
  const FramePosePipelineTimings({
    this.conversionDuration,
    this.poseDetectionDuration,
    this.candidateEvaluationDuration,
    required this.totalDuration,
  });

  final Duration? conversionDuration;
  final Duration? poseDetectionDuration;
  final Duration? candidateEvaluationDuration;
  final Duration totalDuration;
}

class FramePosePipelineResult {
  const FramePosePipelineResult._({
    required this.kind,
    required this.poseCount,
    this.selectedPose,
    this.selectedAssessment,
    this.didBecomeStableTracking = false,
    this.conversionFailure,
    this.identityLockId,
    this.timings,
  });

  const FramePosePipelineResult.converterDrop({
    InputImageConversionFailure? conversionFailure,
    FramePosePipelineTimings? timings,
  }) : this._(
         kind: FramePosePipelineResultKind.converterDrop,
         poseCount: null,
         conversionFailure: conversionFailure,
         timings: timings,
       );

  const FramePosePipelineResult.noPose({
    required int poseCount,
    FramePosePipelineTimings? timings,
  }) : this._(
         kind: FramePosePipelineResultKind.noPose,
         poseCount: poseCount,
         timings: timings,
       );

  const FramePosePipelineResult.rejected({
    required int poseCount,
    required PoseQualityAssessment? selectedAssessment,
    FramePosePipelineTimings? timings,
  }) : this._(
         kind: FramePosePipelineResultKind.rejected,
         poseCount: poseCount,
         selectedAssessment: selectedAssessment,
         timings: timings,
       );

  const FramePosePipelineResult.identityLockLost({
    required int poseCount,
    PoseQualityAssessment? selectedAssessment,
    FramePosePipelineTimings? timings,
  }) : this._(
         kind: FramePosePipelineResultKind.identityLockLost,
         poseCount: poseCount,
         selectedAssessment: selectedAssessment,
         timings: timings,
       );

  const FramePosePipelineResult.pendingAcceptance({
    required int poseCount,
    required PoseQualityAssessment selectedAssessment,
    int? identityLockId,
    FramePosePipelineTimings? timings,
  }) : this._(
         kind: FramePosePipelineResultKind.pendingAcceptance,
         poseCount: poseCount,
         selectedAssessment: selectedAssessment,
         identityLockId: identityLockId,
         timings: timings,
       );

  const FramePosePipelineResult.accepted({
    required int poseCount,
    required Pose selectedPose,
    required PoseQualityAssessment selectedAssessment,
    required bool didBecomeStableTracking,
    int? identityLockId,
    FramePosePipelineTimings? timings,
  }) : this._(
         kind: FramePosePipelineResultKind.accepted,
         poseCount: poseCount,
         selectedPose: selectedPose,
         selectedAssessment: selectedAssessment,
         didBecomeStableTracking: didBecomeStableTracking,
         identityLockId: identityLockId,
         timings: timings,
       );

  final FramePosePipelineResultKind kind;
  final int? poseCount;
  final Pose? selectedPose;
  final PoseQualityAssessment? selectedAssessment;
  final bool didBecomeStableTracking;
  final InputImageConversionFailure? conversionFailure;
  final int? identityLockId;
  final FramePosePipelineTimings? timings;

  bool get ranPoseDetection => poseCount != null;

  /// Whether this result breaks frame-to-frame range-rep continuity.
  ///
  /// Converter drops do not contain pose evidence and accepted frames continue
  /// history. Missing, rejected, identity-loss, and stabilization-pending pose
  /// results require the next accepted frame to start a fresh temporal history.
  bool get invalidatesRangeRepTemporalHistory {
    return switch (kind) {
      FramePosePipelineResultKind.noPose ||
      FramePosePipelineResultKind.rejected ||
      FramePosePipelineResultKind.identityLockLost ||
      FramePosePipelineResultKind.pendingAcceptance => true,
      FramePosePipelineResultKind.converterDrop ||
      FramePosePipelineResultKind.accepted => false,
    };
  }

  FramePosePipelineResult withTimings(FramePosePipelineTimings timings) {
    return switch (kind) {
      FramePosePipelineResultKind.converterDrop =>
        FramePosePipelineResult.converterDrop(
          conversionFailure: conversionFailure,
          timings: timings,
        ),
      FramePosePipelineResultKind.noPose => FramePosePipelineResult.noPose(
        poseCount: poseCount!,
        timings: timings,
      ),
      FramePosePipelineResultKind.rejected => FramePosePipelineResult.rejected(
        poseCount: poseCount!,
        selectedAssessment: selectedAssessment,
        timings: timings,
      ),
      FramePosePipelineResultKind.identityLockLost =>
        FramePosePipelineResult.identityLockLost(
          poseCount: poseCount!,
          selectedAssessment: selectedAssessment,
          timings: timings,
        ),
      FramePosePipelineResultKind.pendingAcceptance =>
        FramePosePipelineResult.pendingAcceptance(
          poseCount: poseCount!,
          selectedAssessment: selectedAssessment!,
          identityLockId: identityLockId,
          timings: timings,
        ),
      FramePosePipelineResultKind.accepted => FramePosePipelineResult.accepted(
        poseCount: poseCount!,
        selectedPose: selectedPose!,
        selectedAssessment: selectedAssessment!,
        didBecomeStableTracking: didBecomeStableTracking,
        identityLockId: identityLockId,
        timings: timings,
      ),
    };
  }
}

/// Owns the family-independent camera-frame and pose candidate processing flow.
class WorkoutFramePosePipeline {
  WorkoutFramePosePipeline({
    InputImageConverter inputImageConverter = const InputImageConverter(),
    PoseAcceptanceStabilizer? poseAcceptanceStabilizer,
    PoseIdentityLock? poseIdentityLock,
    this.analysisFrameInterval = const Duration(milliseconds: 100),
    this.collectStageTimings = false,
  }) : _inputImageConverter = inputImageConverter,
       _poseAcceptanceStabilizer =
           poseAcceptanceStabilizer ?? PoseAcceptanceStabilizer(),
       _poseIdentityLock = poseIdentityLock ?? PoseIdentityLock();

  final InputImageConverter _inputImageConverter;
  final PoseAcceptanceStabilizer _poseAcceptanceStabilizer;
  final PoseIdentityLock _poseIdentityLock;
  final Duration analysisFrameInterval;

  PoseIdentityLock get poseIdentityLock => _poseIdentityLock;

  void resetIdentityLock() => _poseIdentityLock.reset();

  /// Enables low-overhead Stopwatch profiling in debug/profile builds.
  ///
  /// Production wiring keeps this disabled in release mode so measurement does
  /// not become part of the user-facing hot path.
  final bool collectStageTimings;

  bool _isProcessing = false;
  DateTime? _nextAllowedAnalysisAt;

  FrameProcessingGateDecision prepareCameraFrame({required DateTime now}) {
    if (_isProcessing) {
      return FrameProcessingGateDecision.reentrantDrop;
    }

    final nextDeadline = computeNextFrameDeadline(
      nextAllowedAt: _nextAllowedAnalysisAt,
      now: now,
      interval: analysisFrameInterval,
    );
    if (nextDeadline == null) {
      return FrameProcessingGateDecision.throttledDrop;
    }

    _nextAllowedAnalysisAt = nextDeadline;
    _isProcessing = true;
    return FrameProcessingGateDecision.proceed;
  }

  void finishCameraFrame() {
    _isProcessing = false;
  }

  void resetSchedulingState() {
    if (!_isProcessing) {
      _nextAllowedAnalysisAt = null;
    }
  }

  Future<FramePosePipelineResult> processCameraFrame({
    required CameraImage image,
    required int sensorOrientation,
    required DeviceOrientation? deviceOrientation,
    required CameraLensDirection? lensDirection,
    required PoseDetector detector,
    required PoseQualityAssessor assessPose,
  }) async {
    if (!collectStageTimings) {
      final conversionResult = _inputImageConverter.convert(
        image,
        sensorOrientation: sensorOrientation,
        deviceOrientation: deviceOrientation,
        lensDirection: lensDirection,
      );
      switch (conversionResult) {
        case InputImageConversionSuccess(:final inputImage):
          return processInputImage(
            inputImage: inputImage,
            detector: detector,
            assessPose: assessPose,
          );
        case final InputImageConversionFailure failure:
          return FramePosePipelineResult.converterDrop(
            conversionFailure: failure,
          );
      }
    }

    final totalStopwatch = Stopwatch()..start();
    final conversionStopwatch = Stopwatch()..start();
    final conversionResult = _inputImageConverter.convert(
      image,
      sensorOrientation: sensorOrientation,
      deviceOrientation: deviceOrientation,
      lensDirection: lensDirection,
    );
    conversionStopwatch.stop();

    switch (conversionResult) {
      case InputImageConversionSuccess(:final inputImage):
        return _processInputImageProfiled(
          inputImage: inputImage,
          detector: detector,
          assessPose: assessPose,
          conversionDuration: conversionStopwatch.elapsed,
          totalStopwatch: totalStopwatch,
        );
      case final InputImageConversionFailure failure:
        totalStopwatch.stop();
        return FramePosePipelineResult.converterDrop(
          conversionFailure: failure,
          timings: FramePosePipelineTimings(
            conversionDuration: conversionStopwatch.elapsed,
            totalDuration: totalStopwatch.elapsed,
          ),
        );
    }
  }

  Future<FramePosePipelineResult> processInputImage({
    required InputImage inputImage,
    required PoseDetector detector,
    required PoseQualityAssessor assessPose,
  }) async {
    if (!collectStageTimings) {
      return _processInputImageUnprofiled(
        inputImage: inputImage,
        detector: detector,
        assessPose: assessPose,
      );
    }

    return _processInputImageProfiled(
      inputImage: inputImage,
      detector: detector,
      assessPose: assessPose,
      conversionDuration: null,
      totalStopwatch: Stopwatch()..start(),
    );
  }

  Future<FramePosePipelineResult> _processInputImageUnprofiled({
    required InputImage inputImage,
    required PoseDetector detector,
    required PoseQualityAssessor assessPose,
  }) async {
    final poses = await detector.processImage(inputImage);
    return _evaluateDetectedPoses(poses, assessPose: assessPose);
  }

  Future<FramePosePipelineResult> _processInputImageProfiled({
    required InputImage inputImage,
    required PoseDetector detector,
    required PoseQualityAssessor assessPose,
    required Duration? conversionDuration,
    required Stopwatch totalStopwatch,
  }) async {
    final detectionStopwatch = Stopwatch()..start();
    final poses = await detector.processImage(inputImage);
    detectionStopwatch.stop();

    final evaluationStopwatch = Stopwatch()..start();
    final result = _evaluateDetectedPoses(poses, assessPose: assessPose);
    evaluationStopwatch.stop();
    totalStopwatch.stop();

    return result.withTimings(
      FramePosePipelineTimings(
        conversionDuration: conversionDuration,
        poseDetectionDuration: detectionStopwatch.elapsed,
        candidateEvaluationDuration: evaluationStopwatch.elapsed,
        totalDuration: totalStopwatch.elapsed,
      ),
    );
  }

  FramePosePipelineResult _evaluateDetectedPoses(
    List<Pose> poses, {
    required PoseQualityAssessor assessPose,
  }) {
    if (poses.isEmpty) {
      _poseAcceptanceStabilizer.recordInvalidFrame();
      _poseIdentityLock.recordNoAcceptedPose();
      return FramePosePipelineResult.noPose(poseCount: poses.length);
    }

    final candidates = <_SelectedPoseCandidate>[];
    for (var index = 0; index < poses.length; index++) {
      final pose = poses[index];
      final assessment = assessPose(pose);
      candidates.add(
        _SelectedPoseCandidate(
          detectorIndex: index,
          pose: pose,
          assessment: assessment,
        ),
      );
    }

    final acceptedCandidates = candidates
        .where((candidate) => candidate.assessment.isAccepted)
        .toList(growable: false);
    if (acceptedCandidates.isEmpty) {
      _poseAcceptanceStabilizer.recordInvalidFrame();
      _poseIdentityLock.recordNoAcceptedPose();
      final bestRejected = candidates.reduce(_preferDetectedPoseCandidate);
      return FramePosePipelineResult.rejected(
        poseCount: poses.length,
        selectedAssessment: bestRejected.assessment,
      );
    }

    final identityCandidates = acceptedCandidates
        .map(
          (candidate) => PoseIdentityCandidate<_SelectedPoseCandidate>(
            value: candidate,
            detectorIndex: candidate.detectorIndex,
            qualityScore: candidate.assessment.qualityScore,
            acceptedLandmarkCount: candidate.assessment.acceptedLandmarkCount,
            torsoSignature: PoseTorsoSignature.tryFromPose(
              candidate.pose,
              minimumLikelihood:
                  _poseIdentityLock.config.minimumTorsoLandmarkLikelihood,
              minimumScale: _poseIdentityLock.config.minimumTorsoScale,
            ),
          ),
        )
        .toList(growable: false);
    final identityResolution = _poseIdentityLock.resolve(identityCandidates);
    if (identityResolution.kind == PoseIdentityResolutionKind.lockLost) {
      _poseAcceptanceStabilizer.recordInvalidFrame();
      final bestAccepted = acceptedCandidates.reduce(
        _preferDetectedPoseCandidate,
      );
      return FramePosePipelineResult.identityLockLost(
        poseCount: poses.length,
        selectedAssessment: bestAccepted.assessment,
      );
    }

    final selectedCandidate = identityResolution.selected!;
    final acceptance = _poseAcceptanceStabilizer.recordAcceptedFrame();
    if (!acceptance.shouldAcceptForAnalysis) {
      return FramePosePipelineResult.pendingAcceptance(
        poseCount: poses.length,
        selectedAssessment: selectedCandidate.assessment,
        identityLockId: identityResolution.lockId,
      );
    }

    return FramePosePipelineResult.accepted(
      poseCount: poses.length,
      selectedPose: selectedCandidate.pose,
      selectedAssessment: selectedCandidate.assessment,
      didBecomeStableTracking: acceptance.didBecomeStable,
      identityLockId: identityResolution.lockId,
    );
  }

  _SelectedPoseCandidate _preferDetectedPoseCandidate(
    _SelectedPoseCandidate current,
    _SelectedPoseCandidate candidate,
  ) {
    final scoreComparison = candidate.assessment.qualityScore.compareTo(
      current.assessment.qualityScore,
    );
    if (scoreComparison > 0) {
      return candidate;
    }
    if (scoreComparison < 0) {
      return current;
    }

    final landmarkComparison = candidate.assessment.acceptedLandmarkCount
        .compareTo(current.assessment.acceptedLandmarkCount);
    if (landmarkComparison > 0) {
      return candidate;
    }
    if (landmarkComparison < 0) {
      return current;
    }

    return candidate.detectorIndex < current.detectorIndex
        ? candidate
        : current;
  }
}

class _SelectedPoseCandidate {
  const _SelectedPoseCandidate({
    required this.detectorIndex,
    required this.pose,
    required this.assessment,
  });

  final int detectorIndex;
  final Pose pose;
  final PoseQualityAssessment assessment;
}
