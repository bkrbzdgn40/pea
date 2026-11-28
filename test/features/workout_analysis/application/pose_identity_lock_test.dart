import 'package:flutter_test/flutter_test.dart';
import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/pose_identity_lock.dart';

PoseLandmark _lm(
  PoseLandmarkType type,
  double x,
  double y, {
  double likelihood = 0.95,
}) {
  return PoseLandmark(type: type, x: x, y: y, z: 0.0, likelihood: likelihood);
}

Pose _buildPersonPose({
  required double shoulderMidX,
  required double shoulderMidY,
  required double torsoHeight,
  double shoulderHalfWidth = 0.08,
  double hipHalfWidth = 0.06,
  bool includeLeft = true,
  bool includeRight = true,
  double likelihood = 0.95,
}) {
  final hipMidY = shoulderMidY + torsoHeight;
  final landmarks = <PoseLandmarkType, PoseLandmark>{};
  if (includeLeft) {
    landmarks[PoseLandmarkType.leftShoulder] = _lm(
      PoseLandmarkType.leftShoulder,
      shoulderMidX - shoulderHalfWidth,
      shoulderMidY,
      likelihood: likelihood,
    );
    landmarks[PoseLandmarkType.leftHip] = _lm(
      PoseLandmarkType.leftHip,
      shoulderMidX - hipHalfWidth,
      hipMidY,
      likelihood: likelihood,
    );
  }
  if (includeRight) {
    landmarks[PoseLandmarkType.rightShoulder] = _lm(
      PoseLandmarkType.rightShoulder,
      shoulderMidX + shoulderHalfWidth,
      shoulderMidY,
      likelihood: likelihood,
    );
    landmarks[PoseLandmarkType.rightHip] = _lm(
      PoseLandmarkType.rightHip,
      shoulderMidX + hipHalfWidth,
      hipMidY,
      likelihood: likelihood,
    );
  }
  return Pose(landmarks: landmarks);
}

PoseIdentityCandidate<String> _candidate({
  required String id,
  required Pose pose,
  int detectorIndex = 0,
  double qualityScore = 100.0,
  int acceptedLandmarkCount = 6,
}) {
  return PoseIdentityCandidate<String>(
    value: id,
    detectorIndex: detectorIndex,
    qualityScore: qualityScore,
    acceptedLandmarkCount: acceptedLandmarkCount,
    torsoSignature: PoseTorsoSignature.tryFromPose(pose),
  );
}

void main() {
  group('PoseIdentityLockConfig', () {
    test('validates bounds on configuration constants', () {
      expect(const PoseIdentityLockConfig().reacquisitionRequiredFrames, 8);
      expect(
        () => PoseIdentityLockConfig(minimumTorsoLandmarkLikelihood: 1.2),
        throwsAssertionError,
      );
      expect(
        () => PoseIdentityLockConfig(maxScaleRatio: 0.9),
        throwsAssertionError,
      );
      expect(
        () => PoseIdentityLockConfig(reacquisitionRequiredFrames: 0),
        throwsAssertionError,
      );
    });
  });

  group('PoseTorsoSignature', () {
    test('extracts bilateral, single-side, and rejects invalid poses', () {
      final bilateralPose = _buildPersonPose(
        shoulderMidX: 0.50,
        shoulderMidY: 0.30,
        torsoHeight: 0.30,
      );
      final bilateralSig = PoseTorsoSignature.tryFromPose(bilateralPose);
      expect(bilateralSig, isNotNull);
      expect(bilateralSig!.combined.centerX, closeTo(0.50, 1e-6));
      expect(bilateralSig.combined.centerY, closeTo(0.45, 1e-6));
      expect(bilateralSig.combined.scale, closeTo(0.30, 1e-6));
      expect(bilateralSig.leftSide, isNotNull);
      expect(bilateralSig.rightSide, isNotNull);

      final leftOnlyPose = _buildPersonPose(
        shoulderMidX: 0.40,
        shoulderMidY: 0.25,
        torsoHeight: 0.20,
        includeRight: false,
      );
      final leftSig = PoseTorsoSignature.tryFromPose(leftOnlyPose);
      expect(leftSig, isNotNull);
      expect(leftSig!.leftSide, isNotNull);
      expect(leftSig.rightSide, isNull);
      expect(leftSig.combined.scale, closeTo(leftSig.leftSide!.scale, 1e-6));

      final rightOnlyPose = _buildPersonPose(
        shoulderMidX: 0.60,
        shoulderMidY: 0.25,
        torsoHeight: 0.20,
        includeLeft: false,
      );
      final rightSig = PoseTorsoSignature.tryFromPose(rightOnlyPose);
      expect(rightSig, isNotNull);
      expect(rightSig!.leftSide, isNull);
      expect(rightSig.rightSide, isNotNull);

      final lowLikelihoodPose = _buildPersonPose(
        shoulderMidX: 0.50,
        shoulderMidY: 0.30,
        torsoHeight: 0.30,
        likelihood: 0.49,
      );
      expect(PoseTorsoSignature.tryFromPose(lowLikelihoodPose), isNull);

      final degeneratePose = Pose(
        landmarks: <PoseLandmarkType, PoseLandmark>{
          PoseLandmarkType.leftShoulder: _lm(
            PoseLandmarkType.leftShoulder,
            0.5,
            0.5,
          ),
          PoseLandmarkType.leftHip: _lm(PoseLandmarkType.leftHip, 0.5, 0.5),
        },
      );
      expect(PoseTorsoSignature.tryFromPose(degeneratePose), isNull);

      final nonFinitePose = Pose(
        landmarks: <PoseLandmarkType, PoseLandmark>{
          PoseLandmarkType.leftShoulder: _lm(
            PoseLandmarkType.leftShoulder,
            double.nan,
            0.5,
          ),
          PoseLandmarkType.leftHip: _lm(PoseLandmarkType.leftHip, 0.5, 0.8),
        },
      );
      expect(PoseTorsoSignature.tryFromPose(nonFinitePose), isNull);
    });
  });

  group('PoseIdentityLock', () {
    test(
      'acquires largest foreground person over higher-quality background and keeps lock',
      () {
        final lock = PoseIdentityLock();
        final foreground = _buildPersonPose(
          shoulderMidX: 0.52,
          shoulderMidY: 0.25,
          torsoHeight: 0.32,
        );
        final backgroundHigherQuality = _buildPersonPose(
          shoulderMidX: 0.15,
          shoulderMidY: 0.35,
          torsoHeight: 0.16,
        );

        final first = lock.resolve(<PoseIdentityCandidate<String>>[
          _candidate(
            id: 'background',
            pose: backgroundHigherQuality,
            detectorIndex: 0,
            qualityScore: 2000.0,
          ),
          _candidate(
            id: 'foreground',
            pose: foreground,
            detectorIndex: 1,
            qualityScore: 900.0,
          ),
        ]);
        expect(first.kind, PoseIdentityResolutionKind.matched);
        expect(first.selected, 'foreground');
        expect(first.lockId, 1);
        expect(lock.status, PoseIdentityLockStatus.locked);

        // Background person squats deep (still smaller/displaced) with higher quality.
        final squattingBackground = _buildPersonPose(
          shoulderMidX: 0.16,
          shoulderMidY: 0.50,
          torsoHeight: 0.15,
        );
        final second = lock.resolve(<PoseIdentityCandidate<String>>[
          _candidate(
            id: 'background',
            pose: squattingBackground,
            detectorIndex: 0,
            qualityScore: 3000.0,
          ),
          _candidate(
            id: 'foreground',
            pose: foreground,
            detectorIndex: 1,
            qualityScore: 850.0,
          ),
        ]);
        expect(second.kind, PoseIdentityResolutionKind.matched);
        expect(second.selected, 'foreground');
        expect(second.lockId, 1);
      },
    );

    test(
      'breaks near-equal foreground scale ties using pose quality score',
      () {
        final lock = PoseIdentityLock();
        final personA = _buildPersonPose(
          shoulderMidX: 0.25,
          shoulderMidY: 0.30,
          torsoHeight: 0.30,
        );
        final personB = _buildPersonPose(
          shoulderMidX: 0.75,
          shoulderMidY: 0.30,
          torsoHeight: 0.31,
        );

        final res = lock.resolve(<PoseIdentityCandidate<String>>[
          _candidate(id: 'A', pose: personA, qualityScore: 1500.0),
          _candidate(id: 'B', pose: personB, qualityScore: 1100.0),
        ]);
        expect(res.kind, PoseIdentityResolutionKind.matched);
        expect(res.selected, 'A');
      },
    );

    test(
      'detects single-pose jump, returns immediately to original person, or reacquires steady single person after 8 frames',
      () {
        final lock = PoseIdentityLock();
        final personA = _buildPersonPose(
          shoulderMidX: 0.52,
          shoulderMidY: 0.25,
          torsoHeight: 0.32,
        );
        final personB = _buildPersonPose(
          shoulderMidX: 0.14,
          shoulderMidY: 0.35,
          torsoHeight: 0.16,
        );

        final initial = lock.resolve(<PoseIdentityCandidate<String>>[
          _candidate(id: 'A', pose: personA),
        ]);
        expect(initial.lockId, 1);

        // ML Kit jumps to person B on next frame -> immediate lockLost.
        final jumped = lock.resolve(<PoseIdentityCandidate<String>>[
          _candidate(id: 'B', pose: personB),
        ]);
        expect(jumped.kind, PoseIdentityResolutionKind.lockLost);
        expect(jumped.reacquisitionProgressFrames, 1);
        expect(lock.status, PoseIdentityLockStatus.lockLost);

        // If person A immediately returns, original lock matches on the spot.
        final returned = lock.resolve(<PoseIdentityCandidate<String>>[
          _candidate(id: 'A', pose: personA),
        ]);
        expect(returned.kind, PoseIdentityResolutionKind.matched);
        expect(returned.selected, 'A');
        expect(returned.lockId, 1);
        expect(returned.didReacquireNewIdentity, isFalse);

        // Jump to B again and confirm 2+ poses never advance reacquisition.
        lock.resolve(<PoseIdentityCandidate<String>>[
          _candidate(id: 'B', pose: personB),
        ]);
        final multiNonMatch = lock.resolve(<PoseIdentityCandidate<String>>[
          _candidate(id: 'B', pose: personB, detectorIndex: 0),
          _candidate(
            id: 'C',
            pose: _buildPersonPose(
              shoulderMidX: 0.88,
              shoulderMidY: 0.35,
              torsoHeight: 0.16,
            ),
            detectorIndex: 1,
          ),
        ]);
        expect(multiNonMatch.kind, PoseIdentityResolutionKind.lockLost);
        expect(multiNonMatch.reacquisitionProgressFrames, 0);

        // Moving background person B keeps resetting steady reacquisition streak.
        for (var i = 0; i < 6; i++) {
          final movingY = i.isEven ? 0.35 : 0.55;
          final r = lock.resolve(<PoseIdentityCandidate<String>>[
            _candidate(
              id: 'B_moving',
              pose: _buildPersonPose(
                shoulderMidX: 0.14,
                shoulderMidY: movingY,
                torsoHeight: 0.16,
              ),
            ),
          ]);
          expect(r.kind, PoseIdentityResolutionKind.lockLost);
          expect(r.reacquisitionProgressFrames, 1);
        }

        // Now B holds steady: frames 2..7 stay lockLost, frame 8 reacquires new lockId.
        for (var streak = 2; streak <= 7; streak++) {
          final step = lock.resolve(<PoseIdentityCandidate<String>>[
            _candidate(
              id: 'B_steady',
              pose: _buildPersonPose(
                shoulderMidX: 0.14,
                shoulderMidY: 0.55,
                torsoHeight: 0.16,
              ),
            ),
          ]);
          expect(step.kind, PoseIdentityResolutionKind.lockLost);
          expect(step.reacquisitionProgressFrames, streak);
        }

        final reacquired = lock.resolve(<PoseIdentityCandidate<String>>[
          _candidate(
            id: 'B_steady',
            pose: _buildPersonPose(
              shoulderMidX: 0.14,
              shoulderMidY: 0.55,
              torsoHeight: 0.16,
            ),
          ),
        ]);
        expect(reacquired.kind, PoseIdentityResolutionKind.matched);
        expect(reacquired.selected, 'B_steady');
        expect(reacquired.didReacquireNewIdentity, isTrue);
        expect(reacquired.lockId, 2);
      },
    );

    test('detects pure scale jump even at identical torso center', () {
      final lock = PoseIdentityLock();
      final foreground = _buildPersonPose(
        shoulderMidX: 0.50,
        shoulderMidY: 0.25,
        torsoHeight: 0.40,
      );
      final distant = _buildPersonPose(
        shoulderMidX: 0.50,
        shoulderMidY: 0.35,
        torsoHeight: 0.20,
      );

      expect(
        lock.resolve(<PoseIdentityCandidate<String>>[
          _candidate(id: 'fg', pose: foreground),
        ]).kind,
        PoseIdentityResolutionKind.matched,
      );
      final jumped = lock.resolve(<PoseIdentityCandidate<String>>[
        _candidate(id: 'bg', pose: distant),
      ]);
      expect(jumped.kind, PoseIdentityResolutionKind.lockLost);
    });

    test(
      'keeps lock across bilateral <-> single-side transitions on same person',
      () {
        final lock = PoseIdentityLock();
        final leftOnly = _buildPersonPose(
          shoulderMidX: 0.50,
          shoulderMidY: 0.25,
          torsoHeight: 0.32,
          includeRight: false,
        );
        final bothSides = _buildPersonPose(
          shoulderMidX: 0.50,
          shoulderMidY: 0.25,
          torsoHeight: 0.32,
        );

        expect(
          lock.resolve(<PoseIdentityCandidate<String>>[
            _candidate(id: 'left', pose: leftOnly),
          ]).lockId,
          1,
        );
        final transitioned = lock.resolve(<PoseIdentityCandidate<String>>[
          _candidate(id: 'both', pose: bothSides),
        ]);
        expect(transitioned.kind, PoseIdentityResolutionKind.matched);
        expect(transitioned.lockId, 1);

        final backToLeft = lock.resolve(<PoseIdentityCandidate<String>>[
          _candidate(id: 'left_again', pose: leftOnly),
        ]);
        expect(backToLeft.kind, PoseIdentityResolutionKind.matched);
        expect(backToLeft.lockId, 1);
      },
    );

    test(
      'keeps lock during rapid single-person close squat with foreshortening',
      () {
        final lock = PoseIdentityLock();
        const ys = <double>[0.20, 0.32, 0.48, 0.56, 0.42, 0.26, 0.20];
        const heights = <double>[0.40, 0.38, 0.34, 0.32, 0.35, 0.38, 0.40];

        for (var i = 0; i < ys.length; i++) {
          final res = lock.resolve(<PoseIdentityCandidate<String>>[
            _candidate(
              id: 'frame_$i',
              pose: _buildPersonPose(
                shoulderMidX: 0.50 + (i.isEven ? 0.01 : -0.01),
                shoulderMidY: ys[i],
                torsoHeight: heights[i],
              ),
            ),
          ]);
          expect(res.kind, PoseIdentityResolutionKind.matched);
          expect(res.lockId, 1);
        }
      },
    );

    test(
      'expires lock after max unseen frames and keeps lockId monotonic on reset',
      () {
        final lock = PoseIdentityLock();
        final person = _buildPersonPose(
          shoulderMidX: 0.50,
          shoulderMidY: 0.30,
          torsoHeight: 0.30,
        );

        final first = lock.resolve(<PoseIdentityCandidate<String>>[
          _candidate(id: 'p1', pose: person),
        ]);
        expect(first.lockId, 1);

        for (
          var i = 0;
          i < PoseIdentityLockConfig.defaultMaxUnseenFramesBeforeLockExpiry - 1;
          i++
        ) {
          lock.recordNoAcceptedPose();
          expect(lock.status, PoseIdentityLockStatus.locked);
        }
        lock.recordNoAcceptedPose();
        expect(lock.status, PoseIdentityLockStatus.unlocked);
        expect(lock.currentLockId, isNull);

        final next = lock.resolve(<PoseIdentityCandidate<String>>[
          _candidate(id: 'p2', pose: person),
        ]);
        expect(next.lockId, 2);

        lock.reset();
        expect(lock.status, PoseIdentityLockStatus.unlocked);
        final afterReset = lock.resolve(<PoseIdentityCandidate<String>>[
          _candidate(id: 'p3', pose: person),
        ]);
        expect(afterReset.lockId, 3);
      },
    );

    test(
      'intruder drifting steadily by 0.15x scale per frame never reacquires identity lock',
      () {
        final lock = PoseIdentityLock();
        final foreground = _buildPersonPose(
          shoulderMidX: 0.50,
          shoulderMidY: 0.25,
          torsoHeight: 0.32,
        );
        expect(
          lock.resolve(<PoseIdentityCandidate<String>>[
            _candidate(id: 'fg', pose: foreground),
          ]).lockId,
          1,
        );

        // Background intruder squats steadily by 0.15 * 0.20 = 0.03 per frame
        // across 10 frames; fixed reacquisition anchor catches cumulative drift
        // before 8 frames complete, preventing anchor-dragging hijacks.
        const intruderScale = 0.20;
        for (var i = 0; i < 10; i++) {
          final intruder = _buildPersonPose(
            shoulderMidX: 0.12,
            shoulderMidY: 0.25 + (i * 0.15 * intruderScale),
            torsoHeight: intruderScale,
          );
          final res = lock.resolve(<PoseIdentityCandidate<String>>[
            _candidate(id: 'intruder_$i', pose: intruder),
          ]);
          expect(res.kind, PoseIdentityResolutionKind.lockLost);
          expect(lock.status, PoseIdentityLockStatus.lockLost);
        }
      },
    );
  });
}
