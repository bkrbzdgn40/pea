import 'package:flutter/foundation.dart';
import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/workout_session.dart';

/// Canonical BlazePose landmark count per frame (ordered by
/// [PoseLandmarkType.values]).
const int kBlazePoseLandmarkCount = 33;

/// Raised when a `.landmarks.jsonl` or `.expected.json` fixture violates the
/// replay schema, carries forbidden image payloads, or has missing/corrupt data.
class ReplayFixtureFormatException implements FormatException {
  const ReplayFixtureFormatException(
    this.message, {
    this.sourcePath,
    this.lineNumber,
    this.source,
    this.offset,
  });

  @override
  final String message;

  final String? sourcePath;
  final int? lineNumber;

  @override
  final Object? source;

  @override
  final int? offset;

  @override
  String toString() {
    final location = <String>[
      ?sourcePath,
      if (lineNumber != null) 'line $lineNumber',
    ].join(':');
    return location.isEmpty
        ? 'ReplayFixtureFormatException: $message'
        : 'ReplayFixtureFormatException ($location): $message';
  }
}

/// One serialized 3D BlazePose landmark `[x, y, z, likelihood]`.
@immutable
class LandmarkSample {
  const LandmarkSample({
    required this.x,
    required this.y,
    required this.z,
    required this.likelihood,
  });

  final double x;
  final double y;
  final double z;
  final double likelihood;

  List<double> toJsonList([int fractionDigits = 4]) {
    double round(double value) =>
        double.parse(value.toStringAsFixed(fractionDigits));
    return <double>[round(x), round(y), round(z), round(likelihood)];
  }
}

/// One timestamped pose frame containing 1+ BlazePose 33-landmark poses and zero
/// image or pixel bytes.
@immutable
class PoseFrame {
  PoseFrame({
    required this.timestampMs,
    required List<LandmarkSample> landmarks,
  }) : _poses = List<List<LandmarkSample>>.unmodifiable(<List<LandmarkSample>>[
         _validatePoseLandmarks(landmarks),
       ]) {
    _validateTimestamp(timestampMs);
  }

  PoseFrame.multiPose({
    required this.timestampMs,
    required List<List<LandmarkSample>> poses,
  }) : _poses = List<List<LandmarkSample>>.unmodifiable(
         _validateMultiPoses(poses),
       ) {
    _validateTimestamp(timestampMs);
  }

  final int timestampMs;
  final List<List<LandmarkSample>> _poses;

  List<LandmarkSample> get landmarks => _poses.first;

  List<List<LandmarkSample>> get poses => _poses;

  Pose toMlKitPose() => _landmarksToMlKitPose(landmarks);

  List<Pose> toMlKitPoses() =>
      _poses.map(_landmarksToMlKitPose).toList(growable: false);

  static void _validateTimestamp(int timestampMs) {
    if (timestampMs < 0) {
      throw ArgumentError.value(
        timestampMs,
        'timestampMs',
        'Must be non-negative.',
      );
    }
  }

  static List<LandmarkSample> _validatePoseLandmarks(
    List<LandmarkSample> landmarks,
  ) {
    if (landmarks.length != kBlazePoseLandmarkCount) {
      throw ArgumentError.value(
        landmarks.length,
        'landmarks',
        'Expected exactly $kBlazePoseLandmarkCount BlazePose landmarks.',
      );
    }
    return List<LandmarkSample>.unmodifiable(landmarks);
  }

  static List<List<LandmarkSample>> _validateMultiPoses(
    List<List<LandmarkSample>> poses,
  ) {
    if (poses.isEmpty) {
      throw ArgumentError.value(
        poses,
        'poses',
        'Must contain at least 1 pose.',
      );
    }
    return poses.map(_validatePoseLandmarks).toList(growable: false);
  }

  static Pose _landmarksToMlKitPose(List<LandmarkSample> landmarks) {
    assert(PoseLandmarkType.values.length == kBlazePoseLandmarkCount);
    final mapped = <PoseLandmarkType, PoseLandmark>{};
    for (var index = 0; index < kBlazePoseLandmarkCount; index++) {
      final type = PoseLandmarkType.values[index];
      final sample = landmarks[index];
      mapped[type] = PoseLandmark(
        type: type,
        x: sample.x,
        y: sample.y,
        z: sample.z,
        likelihood: sample.likelihood,
      );
    }
    return Pose(landmarks: mapped);
  }
}

/// Inclusive acceptable average/rep score interval `[min, max]`.
@immutable
class ReplayScoreRange {
  const ReplayScoreRange({required this.min, required this.max});

  final double min;
  final double max;

  bool contains(double score) => score >= min && score <= max;

  Map<String, Object?> toMap() => <String, Object?>{'min': min, 'max': max};
}

/// Expected outcomes loaded from `<id>.expected.json`.
///
/// Unknown or non-applicable metrics are represented strictly as `null` rather
/// than `0`.
@immutable
class ReplayExpectedOutcome {
  ReplayExpectedOutcome({
    this.exercise,
    this.repCount,
    this.holdSeconds,
    this.holdToleranceSeconds = 0.3,
    this.scoreRange,
    List<String>? qualityLabels,
    this.knownFailure,
  }) : qualityLabels = qualityLabels == null
           ? null
           : List<String>.unmodifiable(qualityLabels);

  final String? exercise;
  final int? repCount;
  final double? holdSeconds;
  final double holdToleranceSeconds;
  final ReplayScoreRange? scoreRange;
  final List<String>? qualityLabels;
  final String? knownFailure;

  Map<String, Object?> toJsonMap() {
    return <String, Object?>{
      'exercise': exercise,
      'repCount': repCount,
      'holdSeconds': holdSeconds,
      'holdToleranceSeconds': holdToleranceSeconds,
      'scoreRange': scoreRange?.toMap(),
      'qualityLabels': qualityLabels,
      'knownFailure': knownFailure,
    };
  }
}

/// Deterministic production pipeline output captured from one replay run.
///
/// Unknown or non-applicable fields (such as `repCount` or `averageScore` on
/// hold sessions, or `holdSeconds` on range-rep sessions) remain `null`.
@immutable
class ReplayResult {
  ReplayResult({
    required this.exerciseId,
    required this.analysisKind,
    required this.frameCount,
    required this.acceptedFrameCount,
    required this.rejectedFrameCount,
    required this.repCount,
    required this.holdSeconds,
    required this.averageScore,
    required this.minRepScore,
    required this.maxRepScore,
    required List<String> qualityLabels,
    required this.session,
  }) : qualityLabels = List<String>.unmodifiable(qualityLabels);

  final String exerciseId;
  final String analysisKind;
  final int frameCount;
  final int acceptedFrameCount;
  final int rejectedFrameCount;
  final int? repCount;
  final double? holdSeconds;
  final double? averageScore;
  final double? minRepScore;
  final double? maxRepScore;
  final List<String> qualityLabels;
  final WorkoutSession session;

  /// Canonical comparable snapshot for determinism assertions.
  Map<String, Object?> toComparableMap() {
    return <String, Object?>{
      'exerciseId': exerciseId,
      'analysisKind': analysisKind,
      'frameCount': frameCount,
      'acceptedFrameCount': acceptedFrameCount,
      'rejectedFrameCount': rejectedFrameCount,
      'repCount': repCount,
      'holdSeconds': holdSeconds,
      'averageScore': averageScore,
      'minRepScore': minRepScore,
      'maxRepScore': maxRepScore,
      'qualityLabels': qualityLabels,
      'session': session.toMap(),
    };
  }
}

enum ReplayVerificationStatus { passed, failed, knownFailure, unexpectedPass }

/// Outcome of verifying a [ReplayResult] against [ReplayExpectedOutcome].
@immutable
class ReplayEvaluation {
  ReplayEvaluation({
    required this.status,
    required List<String> mismatches,
    this.knownFailure,
  }) : mismatches = List<String>.unmodifiable(mismatches);

  final ReplayVerificationStatus status;
  final List<String> mismatches;
  final String? knownFailure;

  bool get isAcceptable =>
      status == ReplayVerificationStatus.passed ||
      status == ReplayVerificationStatus.knownFailure;
}
