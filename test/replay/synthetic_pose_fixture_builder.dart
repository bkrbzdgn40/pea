import 'dart:math' as math;

import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';

import 'replay_models.dart';

/// Deterministic synthetic 33-landmark pose stream builders for `[1.5a]`.
///
/// Generates zero image/pixel bytes and uses normalized 2D image-plane
/// coordinates with `likelihood = 0.95` on active left-side landmarks.
List<PoseFrame> buildSyntheticSquatFrames({
  int reps = 2,
  int frameIntervalMs = 125,
}) {
  if (reps < 1) {
    throw ArgumentError.value(reps, 'reps', 'Must be at least 1.');
  }
  if (frameIntervalMs <= 0) {
    throw ArgumentError.value(
      frameIntervalMs,
      'frameIntervalMs',
      'Must be positive.',
    );
  }

  final angles = <double>[
    // Initial stabilization + NEUTRAL confirmation frames.
    172, 172, 172, 172,
  ];

  const descentAngles = <double>[
    162,
    152,
    142,
    132,
    122,
    112,
    102,
    92,
    84,
    78,
    78,
  ];
  const ascentAngles = <double>[
    88,
    100,
    115,
    130,
    145,
    158,
    166,
    172,
    172,
    172,
  ];

  for (var rep = 0; rep < reps; rep++) {
    angles.addAll(descentAngles);
    angles.addAll(ascentAngles);
  }

  final frames = <PoseFrame>[];
  for (var index = 0; index < angles.length; index++) {
    frames.add(
      PoseFrame(
        timestampMs: index * frameIntervalMs,
        landmarks: _buildSquatLandmarks(kneeAngleDegrees: angles[index]),
      ),
    );
  }
  return List<PoseFrame>.unmodifiable(frames);
}

List<PoseFrame> buildSyntheticPlankFrames({
  int holdDurationMs = 3000,
  int frameIntervalMs = 250,
}) {
  if (holdDurationMs <= 0) {
    throw ArgumentError.value(
      holdDurationMs,
      'holdDurationMs',
      'Must be positive.',
    );
  }
  if (frameIntervalMs <= 0) {
    throw ArgumentError.value(
      frameIntervalMs,
      'frameIntervalMs',
      'Must be positive.',
    );
  }

  // Frame 0 is pending pose stabilization; frame 1 at 100 ms achieves stable
  // tracking and opens the hold timer window.
  final timestamps = <int>[0, 100];
  final holdEndMs = 100 + holdDurationMs;
  for (var t = 100 + frameIntervalMs; t < holdEndMs; t += frameIntervalMs) {
    timestamps.add(t);
  }
  timestamps.add(holdEndMs);

  final plankLandmarks = _buildPlankLandmarks();
  return List<PoseFrame>.unmodifiable(
    timestamps.map(
      (timestampMs) =>
          PoseFrame(timestampMs: timestampMs, landmarks: plankLandmarks),
    ),
  );
}

List<LandmarkSample> _buildSquatLandmarks({required double kneeAngleDegrees}) {
  final radians = kneeAngleDegrees * (math.pi / 180.0);
  final overrides = <PoseLandmarkType, LandmarkSample>{
    PoseLandmarkType.leftShoulder: const LandmarkSample(
      x: -1.0,
      y: 1.0,
      z: 0.0,
      likelihood: 0.95,
    ),
    PoseLandmarkType.leftHip: const LandmarkSample(
      x: 0.0,
      y: 1.0,
      z: 0.0,
      likelihood: 0.95,
    ),
    PoseLandmarkType.leftKnee: const LandmarkSample(
      x: 0.0,
      y: 0.0,
      z: 0.0,
      likelihood: 0.95,
    ),
    PoseLandmarkType.leftAnkle: LandmarkSample(
      x: math.sin(radians),
      y: math.cos(radians),
      z: 0.0,
      likelihood: 0.95,
    ),
  };
  return _fillBlazePoseFrame(overrides);
}

List<LandmarkSample> _buildPlankLandmarks() {
  const overrides = <PoseLandmarkType, LandmarkSample>{
    PoseLandmarkType.leftShoulder: LandmarkSample(
      x: -1.0,
      y: 0.0,
      z: 0.0,
      likelihood: 0.95,
    ),
    PoseLandmarkType.leftElbow: LandmarkSample(
      x: -0.5,
      y: 0.0,
      z: 0.0,
      likelihood: 0.95,
    ),
    PoseLandmarkType.leftWrist: LandmarkSample(
      x: -0.5,
      y: -1.0,
      z: 0.0,
      likelihood: 0.95,
    ),
    PoseLandmarkType.leftHip: LandmarkSample(
      x: 0.0,
      y: 0.0,
      z: 0.0,
      likelihood: 0.95,
    ),
    PoseLandmarkType.leftKnee: LandmarkSample(
      x: 0.2,
      y: 0.0,
      z: 0.0,
      likelihood: 0.95,
    ),
    PoseLandmarkType.leftAnkle: LandmarkSample(
      x: 1.0,
      y: 0.2,
      z: 0.0,
      likelihood: 0.95,
    ),
  };
  return _fillBlazePoseFrame(overrides);
}

List<LandmarkSample> _fillBlazePoseFrame(
  Map<PoseLandmarkType, LandmarkSample> overrides,
) {
  const undetected = LandmarkSample(x: 0.0, y: 0.0, z: 0.0, likelihood: 0.0);
  return List<LandmarkSample>.generate(
    kBlazePoseLandmarkCount,
    (index) => overrides[PoseLandmarkType.values[index]] ?? undetected,
    growable: false,
  );
}
