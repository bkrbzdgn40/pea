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

/// Multi-person synthetic squat stream (`[2.8]`) where a smaller background person
/// performs 2 full squats with higher landmark likelihood while the locked
/// foreground person stays standing upright with subtle sway.
List<PoseFrame> buildSyntheticTwoPersonBackgroundSquatFrames({
  int frameIntervalMs = 125,
}) {
  final backgroundAngles = _twoRepSquatAngles();
  final frames = <PoseFrame>[];

  for (var i = 0; i < backgroundAngles.length; i++) {
    final swayX = math.sin(i * 0.4) * 0.012;
    final swayY = math.cos(i * 0.3) * 0.008;
    final foregroundPose = _buildScaledSquatLandmarks(
      originX: 0.66 + swayX,
      originY: 0.56 + swayY,
      torsoScale: 0.32,
      legScale: 0.32,
      kneeAngleDegrees: 172.0,
      likelihood: 0.85,
    );

    final bgAngle = backgroundAngles[i];
    final bgSquatDrop = ((172.0 - bgAngle) / (172.0 - 78.0)).clamp(0.0, 1.0);
    final backgroundPose = _buildScaledSquatLandmarks(
      originX: 0.24,
      originY: 0.54 - (0.14 * bgSquatDrop),
      torsoScale: 0.16,
      legScale: 0.16,
      kneeAngleDegrees: bgAngle,
      likelihood: 0.98,
    );

    frames.add(
      PoseFrame.multiPose(
        timestampMs: i * frameIntervalMs,
        poses: <List<LandmarkSample>>[foregroundPose, backgroundPose],
      ),
    );
  }

  return List<PoseFrame>.unmodifiable(frames);
}

/// Single-pose synthetic stream (`[2.8]`) modeling ML Kit's single-pose person
/// swap between a foreground person attempting a squat and an active secondary
/// person in the scene. Rapid swaps keep interrupting lock before steady
/// reacquisition completes so `0` reps are counted and `identityLockLost` fires.
List<PoseFrame> buildSyntheticTwoPersonSwapFrames({int frameIntervalMs = 125}) {
  const foregroundAngles = <double>[
    172,
    172,
    172,
    172,
    162,
    150,
    138,
    126,
    114,
    102,
    92,
  ];
  const intruderSquatSegment = <double>[172, 150, 124, 96, 78, 102, 138, 172];

  final frames = <PoseFrame>[];
  var frameIndex = 0;

  void addForeground({required double angle}) {
    final drop = ((172.0 - angle) / (172.0 - 78.0)).clamp(0.0, 1.0);
    frames.add(
      PoseFrame(
        timestampMs: frameIndex * frameIntervalMs,
        landmarks: _buildScaledSquatLandmarks(
          originX: 0.66,
          originY: 0.56 - (0.24 * drop),
          torsoScale: 0.32,
          legScale: 0.32,
          kneeAngleDegrees: angle,
          likelihood: 0.92,
        ),
      ),
    );
    frameIndex++;
  }

  void addIntruder({required double angle, required double lateralOffset}) {
    final drop = ((172.0 - angle) / (172.0 - 78.0)).clamp(0.0, 1.0);
    frames.add(
      PoseFrame(
        timestampMs: frameIndex * frameIntervalMs,
        landmarks: _buildScaledSquatLandmarks(
          originX: 0.22 + lateralOffset,
          originY: 0.54 - (0.14 * drop),
          torsoScale: 0.16,
          legScale: 0.16,
          kneeAngleDegrees: angle,
          likelihood: 0.96,
        ),
      ),
    );
    frameIndex++;
  }

  // Person A locks in, reaches active descent, then leaves / swaps to B.
  for (final angle in foregroundAngles) {
    addForeground(angle: angle);
  }

  // Repeated swap cycles between active squatting Person B (first and second
  // reps) and brief glimpses of moving Person C/A, so reacquisition never stabilizes
  // onto the intruder and zero false reps are ever counted.
  for (var rep = 0; rep < 2; rep++) {
    for (var i = 0; i < intruderSquatSegment.length; i++) {
      // At the midpoint of each intruder squat, detector jumps once to a second
      // displaced candidate before snapping back to B.
      if (i == 4) {
        addForeground(angle: 170.0);
      }
      addIntruder(
        angle: intruderSquatSegment[i],
        lateralOffset: (i % 4) * 0.03,
      );
    }
  }

  // End with displaced candidate so stream terminates locked out (`0` reps).
  for (var i = 0; i < 4; i++) {
    addIntruder(angle: 168.0 - (i * 20.0), lateralOffset: i * 0.04);
  }

  return List<PoseFrame>.unmodifiable(frames);
}

/// Single-person close-to-camera fast squat regression stream (`[2.8]`).
///
/// Exercises large vertical torso displacement (~0.86x standing torso scale),
/// ~21% torso scale foreshortening at bottom depth, and fast 600 ms / 500 ms
/// descent/ascent phases at 100 ms intervals. Must retain lock on every frame
/// (`0` identity lock losses) and count `2` valid reps.
List<PoseFrame> buildSyntheticFastCloseSquatFrames({
  int frameIntervalMs = 100,
}) {
  final angles = <double>[
    // Stabilization + NEUTRAL confirmation frames.
    172, 172, 172, 172,
  ];
  const fastDescent = <double>[156, 138, 120, 102, 86, 78, 78];
  const fastAscent = <double>[96, 118, 140, 160, 172, 172, 172, 172, 172];
  for (var rep = 0; rep < 2; rep++) {
    angles.addAll(fastDescent);
    angles.addAll(fastAscent);
  }

  final frames = <PoseFrame>[];
  for (var i = 0; i < angles.length; i++) {
    final angle = angles[i];
    final depth = ((172.0 - angle) / (172.0 - 78.0)).clamp(0.0, 1.0);
    final swayX = math.sin(i * 0.5) * 0.025;
    frames.add(
      PoseFrame(
        timestampMs: i * frameIntervalMs,
        landmarks: _buildScaledSquatLandmarks(
          originX: 0.70 + swayX,
          originY: 0.72 - (0.36 * depth),
          torsoScale: 0.42 - (0.09 * depth),
          legScale: 0.42,
          kneeAngleDegrees: angle,
          likelihood: 0.95,
        ),
      ),
    );
  }

  return List<PoseFrame>.unmodifiable(frames);
}

List<double> _twoRepSquatAngles() {
  final angles = <double>[172, 172, 172, 172];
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
  for (var rep = 0; rep < 2; rep++) {
    angles.addAll(descentAngles);
    angles.addAll(ascentAngles);
  }
  return angles;
}

List<LandmarkSample> _buildScaledSquatLandmarks({
  required double originX,
  required double originY,
  required double torsoScale,
  required double legScale,
  required double kneeAngleDegrees,
  required double likelihood,
}) {
  final radians = kneeAngleDegrees * (math.pi / 180.0);
  final kneeY = originY - legScale;
  final overrides = <PoseLandmarkType, LandmarkSample>{
    PoseLandmarkType.leftShoulder: LandmarkSample(
      x: originX - torsoScale,
      y: originY,
      z: 0.0,
      likelihood: likelihood,
    ),
    PoseLandmarkType.leftHip: LandmarkSample(
      x: originX,
      y: originY,
      z: 0.0,
      likelihood: likelihood,
    ),
    PoseLandmarkType.leftKnee: LandmarkSample(
      x: originX,
      y: kneeY,
      z: 0.0,
      likelihood: likelihood,
    ),
    PoseLandmarkType.leftAnkle: LandmarkSample(
      x: originX + (legScale * math.sin(radians)),
      y: kneeY + (legScale * math.cos(radians)),
      z: 0.0,
      likelihood: likelihood,
    ),
  };
  return _fillBlazePoseFrame(overrides);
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
