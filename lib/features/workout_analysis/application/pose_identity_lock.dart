import 'dart:math' as math;

import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';

/// Named, centralized tolerances controlling person identity lock continuity.
///
/// ML Kit pose detection on mobile yields at most one pose per frame, so a
/// background/secondary person enters analysis primarily as an abrupt frame-to-
/// frame jump in torso position or apparent size (or as multiple candidates in
/// synthetic/multi-pose feeds). All normalized ratios below are expressed
/// relative to the locked torso length so tolerances stay resolution- and
/// camera-distance-invariant.
class PoseIdentityLockConfig {
  const PoseIdentityLockConfig({
    this.minimumTorsoLandmarkLikelihood = defaultMinimumTorsoLandmarkLikelihood,
    this.minimumTorsoScale = defaultMinimumTorsoScale,
    this.maxCenterDisplacementRatio = defaultMaxCenterDisplacementRatio,
    this.maxScaleRatio = defaultMaxScaleRatio,
    this.reacquisitionRequiredFrames = defaultReacquisitionRequiredFrames,
    this.reacquisitionMaxCenterDriftRatio =
        defaultReacquisitionMaxCenterDriftRatio,
    this.reacquisitionMaxScaleRatio = defaultReacquisitionMaxScaleRatio,
    this.anchorSmoothingAlpha = defaultAnchorSmoothingAlpha,
    this.maxUnseenFramesBeforeLockExpiry =
        defaultMaxUnseenFramesBeforeLockExpiry,
  }) : assert(
         minimumTorsoLandmarkLikelihood >= 0.0 &&
             minimumTorsoLandmarkLikelihood <= 1.0,
       ),
       assert(minimumTorsoScale > 0.0),
       assert(maxCenterDisplacementRatio > 0.0),
       assert(maxScaleRatio >= 1.0),
       assert(reacquisitionRequiredFrames >= 1),
       assert(reacquisitionMaxCenterDriftRatio > 0.0),
       assert(reacquisitionMaxScaleRatio >= 1.0),
       assert(anchorSmoothingAlpha > 0.0 && anchorSmoothingAlpha <= 1.0),
       assert(maxUnseenFramesBeforeLockExpiry >= 1);

  /// Minimum landmark likelihood required to include a shoulder-hip pair.
  static const double defaultMinimumTorsoLandmarkLikelihood = 0.50;

  /// Minimum non-degenerate shoulder-hip pixel/unit distance for torso scale.
  static const double defaultMinimumTorsoScale = 1e-3;

  /// Maximum normalized torso center displacement `(distance / lockedScale)`
  /// allowed between frames for an identity match.
  ///
  /// Absorbs rapid single-person squats close to the camera (including a single
  /// dropped frame or synthetic side transitions at `1.0x`) while rejecting
  /// side-by-side person jumps (`>= 1.15-1.5x`).
  static const double defaultMaxCenterDisplacementRatio = 1.05;

  /// Maximum symmetric scale ratio `max(a / b, b / a)` allowed between frames.
  ///
  /// Absorbs ~25-30% apparent torso foreshortening during deep squats while
  /// rejecting foreground/background depth jumps.
  static const double defaultMaxScaleRatio = 1.40;

  /// Number of consecutive consistent single-person frames required (~0.8 s at
  /// 10 fps) before reacquiring a new identity after lock loss.
  static const int defaultReacquisitionRequiredFrames = 8;

  /// Tighter center drift cap applied while confirming a steady single person
  /// for reacquisition so an actively squatting intruder keeps resetting the
  /// streak instead of hijacking the lock.
  static const double defaultReacquisitionMaxCenterDriftRatio = 0.45;

  /// Tighter symmetric scale ratio cap used during steady reacquisition.
  static const double defaultReacquisitionMaxScaleRatio = 1.25;

  /// Exponential moving average blend factor toward the matched torso anchor.
  ///
  /// High alpha tracks fast vertical squat drops without lagging behind.
  static const double defaultAnchorSmoothingAlpha = 0.65;

  /// Consecutive non-accepted frames before an existing lock expires cleanly.
  static const int defaultMaxUnseenFramesBeforeLockExpiry = 30;

  /// Scale proximity threshold (`<= 5%`) under which multi-pose candidates tie
  /// on foreground scale and fall back to pose quality heuristics.
  static const double foregroundScaleTieRatio = 1.05;

  final double minimumTorsoLandmarkLikelihood;
  final double minimumTorsoScale;
  final double maxCenterDisplacementRatio;
  final double maxScaleRatio;
  final int reacquisitionRequiredFrames;
  final double reacquisitionMaxCenterDriftRatio;
  final double reacquisitionMaxScaleRatio;
  final double anchorSmoothingAlpha;
  final int maxUnseenFramesBeforeLockExpiry;
}

/// Center position and shoulder-hip scale representing a torso anchor.
class TorsoAnchor {
  const TorsoAnchor({
    required this.centerX,
    required this.centerY,
    required this.scale,
  });

  final double centerX;
  final double centerY;
  final double scale;

  double distanceTo(TorsoAnchor other) {
    final dx = centerX - other.centerX;
    final dy = centerY - other.centerY;
    return math.sqrt((dx * dx) + (dy * dy));
  }

  double normalizedCenterDisplacementFrom(TorsoAnchor reference) {
    if (reference.scale <= 0.0 || !reference.scale.isFinite) {
      return double.infinity;
    }
    return distanceTo(reference) / reference.scale;
  }

  double scaleRatioWith(TorsoAnchor reference) {
    if (scale <= 0.0 ||
        reference.scale <= 0.0 ||
        !scale.isFinite ||
        !reference.scale.isFinite) {
      return double.infinity;
    }
    return math.max(scale / reference.scale, reference.scale / scale);
  }

  TorsoAnchor blendToward(TorsoAnchor target, double alpha) {
    return TorsoAnchor(
      centerX: centerX + ((target.centerX - centerX) * alpha),
      centerY: centerY + ((target.centerY - centerY) * alpha),
      scale: scale + ((target.scale - scale) * alpha),
    );
  }
}

/// Extracted torso geometry carrying combined plus optional per-side anchors.
class PoseTorsoSignature {
  const PoseTorsoSignature({
    required this.combined,
    this.leftSide,
    this.rightSide,
  });

  final TorsoAnchor combined;
  final TorsoAnchor? leftSide;
  final TorsoAnchor? rightSide;

  /// Extracts a torso signature from shoulder/hip pairs when at least one side
  /// meets [minimumLikelihood] and [minimumScale].
  static PoseTorsoSignature? tryFromPose(
    Pose pose, {
    double minimumLikelihood =
        PoseIdentityLockConfig.defaultMinimumTorsoLandmarkLikelihood,
    double minimumScale = PoseIdentityLockConfig.defaultMinimumTorsoScale,
  }) {
    final leftShoulder = _validLandmark(
      pose.landmarks[PoseLandmarkType.leftShoulder],
      minimumLikelihood: minimumLikelihood,
    );
    final leftHip = _validLandmark(
      pose.landmarks[PoseLandmarkType.leftHip],
      minimumLikelihood: minimumLikelihood,
    );
    final rightShoulder = _validLandmark(
      pose.landmarks[PoseLandmarkType.rightShoulder],
      minimumLikelihood: minimumLikelihood,
    );
    final rightHip = _validLandmark(
      pose.landmarks[PoseLandmarkType.rightHip],
      minimumLikelihood: minimumLikelihood,
    );

    final leftAnchor = _trySideAnchor(
      shoulder: leftShoulder,
      hip: leftHip,
      minimumScale: minimumScale,
    );
    final rightAnchor = _trySideAnchor(
      shoulder: rightShoulder,
      hip: rightHip,
      minimumScale: minimumScale,
    );

    if (leftAnchor == null && rightAnchor == null) {
      return null;
    }

    if (leftAnchor != null && rightAnchor != null) {
      final shoulderMidX = (leftShoulder!.x + rightShoulder!.x) / 2.0;
      final shoulderMidY = (leftShoulder.y + rightShoulder.y) / 2.0;
      final hipMidX = (leftHip!.x + rightHip!.x) / 2.0;
      final hipMidY = (leftHip.y + rightHip.y) / 2.0;
      final dx = shoulderMidX - hipMidX;
      final dy = shoulderMidY - hipMidY;
      final rawScale = math.sqrt((dx * dx) + (dy * dy));
      final combinedScale = rawScale.isFinite && rawScale >= minimumScale
          ? rawScale
          : (leftAnchor.scale + rightAnchor.scale) / 2.0;
      return PoseTorsoSignature(
        combined: TorsoAnchor(
          centerX: (shoulderMidX + hipMidX) / 2.0,
          centerY: (shoulderMidY + hipMidY) / 2.0,
          scale: combinedScale,
        ),
        leftSide: leftAnchor,
        rightSide: rightAnchor,
      );
    }

    return PoseTorsoSignature(
      combined: leftAnchor ?? rightAnchor!,
      leftSide: leftAnchor,
      rightSide: rightAnchor,
    );
  }

  /// Compares this signature against [reference] using matching side anchors
  /// when one signature only exposes left or right landmarks.
  ({double centerDisplacementRatio, double scaleRatio}) compareTo(
    PoseTorsoSignature reference,
  ) {
    final TorsoAnchor candidateAnchor;
    final TorsoAnchor referenceAnchor;

    final bothHaveBothSides =
        leftSide != null &&
        rightSide != null &&
        reference.leftSide != null &&
        reference.rightSide != null;
    if (bothHaveBothSides) {
      candidateAnchor = combined;
      referenceAnchor = reference.combined;
    } else if (leftSide != null && reference.leftSide != null) {
      candidateAnchor = leftSide!;
      referenceAnchor = reference.leftSide!;
    } else if (rightSide != null && reference.rightSide != null) {
      candidateAnchor = rightSide!;
      referenceAnchor = reference.rightSide!;
    } else {
      candidateAnchor = combined;
      referenceAnchor = reference.combined;
    }

    return (
      centerDisplacementRatio: candidateAnchor.normalizedCenterDisplacementFrom(
        referenceAnchor,
      ),
      scaleRatio: candidateAnchor.scaleRatioWith(referenceAnchor),
    );
  }

  /// Returns an updated lock signature smoothed toward [matched].
  static PoseTorsoSignature updateLockedSignature({
    required PoseTorsoSignature locked,
    required PoseTorsoSignature matched,
    required double alpha,
  }) {
    final nextLeft = _blendOptional(locked.leftSide, matched.leftSide, alpha);
    final nextRight = _blendOptional(
      locked.rightSide,
      matched.rightSide,
      alpha,
    );
    final sameVisibility =
        (locked.leftSide != null) == (matched.leftSide != null) &&
        (locked.rightSide != null) == (matched.rightSide != null);
    final nextCombined = sameVisibility
        ? locked.combined.blendToward(matched.combined, alpha)
        : matched.combined;

    return PoseTorsoSignature(
      combined: nextCombined,
      leftSide: nextLeft,
      rightSide: nextRight,
    );
  }

  static PoseLandmark? _validLandmark(
    PoseLandmark? landmark, {
    required double minimumLikelihood,
  }) {
    if (landmark == null ||
        !landmark.x.isFinite ||
        !landmark.y.isFinite ||
        !landmark.likelihood.isFinite ||
        landmark.likelihood < minimumLikelihood) {
      return null;
    }
    return landmark;
  }

  static TorsoAnchor? _trySideAnchor({
    required PoseLandmark? shoulder,
    required PoseLandmark? hip,
    required double minimumScale,
  }) {
    if (shoulder == null || hip == null) {
      return null;
    }
    final dx = shoulder.x - hip.x;
    final dy = shoulder.y - hip.y;
    final scale = math.sqrt((dx * dx) + (dy * dy));
    if (!scale.isFinite || scale < minimumScale) {
      return null;
    }
    return TorsoAnchor(
      centerX: (shoulder.x + hip.x) / 2.0,
      centerY: (shoulder.y + hip.y) / 2.0,
      scale: scale,
    );
  }

  static TorsoAnchor? _blendOptional(
    TorsoAnchor? current,
    TorsoAnchor? incoming,
    double alpha,
  ) {
    if (incoming == null) {
      return current;
    }
    if (current == null) {
      return incoming;
    }
    return current.blendToward(incoming, alpha);
  }
}

enum PoseIdentityLockStatus { unlocked, locked, lockLost }

class PoseIdentityCandidate<T> {
  const PoseIdentityCandidate({
    required this.value,
    required this.detectorIndex,
    required this.qualityScore,
    required this.acceptedLandmarkCount,
    required this.torsoSignature,
  });

  final T value;
  final int detectorIndex;
  final double qualityScore;
  final int acceptedLandmarkCount;
  final PoseTorsoSignature? torsoSignature;
}

enum PoseIdentityResolutionKind { matched, lockLost }

class PoseIdentityResolution<T> {
  const PoseIdentityResolution.matched({
    required this.selected,
    required this.lockId,
    this.didReacquireNewIdentity = false,
  }) : kind = PoseIdentityResolutionKind.matched,
       reacquisitionProgressFrames = 0;

  const PoseIdentityResolution.lockLost({
    required this.reacquisitionProgressFrames,
  }) : kind = PoseIdentityResolutionKind.lockLost,
       selected = null,
       lockId = null,
       didReacquireNewIdentity = false;

  final PoseIdentityResolutionKind kind;
  final T? selected;
  final int? lockId;
  final bool didReacquireNewIdentity;
  final int reacquisitionProgressFrames;
}

/// Locks exercise analysis to a single person using torso center and scale.
class PoseIdentityLock {
  PoseIdentityLock({this.config = const PoseIdentityLockConfig()});

  final PoseIdentityLockConfig config;

  PoseIdentityLockStatus _status = PoseIdentityLockStatus.unlocked;
  PoseTorsoSignature? _lockedSignature;
  int _nextLockId = 0;
  int? _currentLockId;
  int _unseenFrameCount = 0;
  PoseTorsoSignature? _reacquisitionAnchor;
  int _reacquisitionConsistentFrames = 0;

  PoseIdentityLockStatus get status => _status;

  int? get currentLockId => _currentLockId;

  PoseTorsoSignature? get lockedSignature => _lockedSignature;

  int get reacquisitionProgressFrames => _reacquisitionConsistentFrames;

  /// Records a frame with no accepted pose candidate (empty or low quality).
  void recordNoAcceptedPose() {
    _clearReacquisitionProgress();
    if (_lockedSignature == null) {
      return;
    }
    _unseenFrameCount += 1;
    if (_unseenFrameCount >= config.maxUnseenFramesBeforeLockExpiry) {
      _expireLock();
    }
  }

  /// Resolves the locked person among quality-accepted pose candidates.
  PoseIdentityResolution<T> resolve<T>(
    List<PoseIdentityCandidate<T>> acceptedCandidates,
  ) {
    if (acceptedCandidates.isEmpty) {
      recordNoAcceptedPose();
      return PoseIdentityResolution<T>.lockLost(
        reacquisitionProgressFrames: _reacquisitionConsistentFrames,
      );
    }

    final lockedSignature = _lockedSignature;
    if (lockedSignature == null) {
      return _resolveUnlocked(acceptedCandidates);
    }

    final matching = _findMatchingCandidates(
      acceptedCandidates,
      lockedSignature,
    );
    if (matching.isNotEmpty) {
      final bestMatch = _selectClosestMatch(matching);
      _lockedSignature = PoseTorsoSignature.updateLockedSignature(
        locked: lockedSignature,
        matched: bestMatch.candidate.torsoSignature!,
        alpha: config.anchorSmoothingAlpha,
      );
      _status = PoseIdentityLockStatus.locked;
      _unseenFrameCount = 0;
      _clearReacquisitionProgress();
      return PoseIdentityResolution<T>.matched(
        selected: bestMatch.candidate.value,
        lockId: _currentLockId,
        didReacquireNewIdentity: false,
      );
    }

    _status = PoseIdentityLockStatus.lockLost;
    _unseenFrameCount = 0;

    if (acceptedCandidates.length == 1 &&
        acceptedCandidates.first.torsoSignature != null) {
      final reacquired = _tryReacquireSingleCandidate(acceptedCandidates.first);
      if (reacquired != null) {
        return reacquired;
      }
    } else {
      _clearReacquisitionProgress();
    }

    return PoseIdentityResolution<T>.lockLost(
      reacquisitionProgressFrames: _reacquisitionConsistentFrames,
    );
  }

  /// Clears active lock and reacquisition state while keeping lock IDs
  /// monotonic so engines never confuse a new lock with a previous identity.
  void reset() {
    _expireLock();
    _clearReacquisitionProgress();
  }

  PoseIdentityResolution<T> _resolveUnlocked<T>(
    List<PoseIdentityCandidate<T>> acceptedCandidates,
  ) {
    final withTorso = acceptedCandidates
        .where((candidate) => candidate.torsoSignature != null)
        .toList(growable: false);
    if (withTorso.isEmpty) {
      // Preserve minimal synthetic fixtures (e.g. partial joint tests lacking
      // shoulders or hips) when only a single candidate exists.
      if (acceptedCandidates.length == 1) {
        return PoseIdentityResolution<T>.matched(
          selected: acceptedCandidates.first.value,
          lockId: null,
        );
      }
      _clearReacquisitionProgress();
      return const PoseIdentityResolution.lockLost(
        reacquisitionProgressFrames: 0,
      );
    }

    final chosen = withTorso.length == 1
        ? withTorso.first
        : withTorso.reduce(_preferForegroundCandidate);
    final lockId = _acquireLock(chosen.torsoSignature!);
    return PoseIdentityResolution<T>.matched(
      selected: chosen.value,
      lockId: lockId,
    );
  }

  List<_MatchedCandidate<T>> _findMatchingCandidates<T>(
    List<PoseIdentityCandidate<T>> candidates,
    PoseTorsoSignature lockedSignature,
  ) {
    final matching = <_MatchedCandidate<T>>[];
    for (final candidate in candidates) {
      final signature = candidate.torsoSignature;
      if (signature == null) {
        continue;
      }
      final comparison = signature.compareTo(lockedSignature);
      final isWithinCenterTolerance =
          comparison.centerDisplacementRatio <=
          config.maxCenterDisplacementRatio;
      final isWithinScaleTolerance =
          comparison.scaleRatio <= config.maxScaleRatio;
      if (isWithinCenterTolerance && isWithinScaleTolerance) {
        matching.add(
          _MatchedCandidate<T>(
            candidate: candidate,
            distanceScore:
                comparison.centerDisplacementRatio +
                (comparison.scaleRatio - 1.0),
          ),
        );
      }
    }
    return matching;
  }

  _MatchedCandidate<T> _selectClosestMatch<T>(
    List<_MatchedCandidate<T>> matches,
  ) {
    return matches.reduce((current, candidate) {
      final distanceComparison = candidate.distanceScore.compareTo(
        current.distanceScore,
      );
      if (distanceComparison < 0) {
        return candidate;
      }
      if (distanceComparison > 0) {
        return current;
      }
      return _isHigherQualityCandidate(candidate.candidate, current.candidate)
          ? candidate
          : current;
    });
  }

  PoseIdentityCandidate<T> _preferForegroundCandidate<T>(
    PoseIdentityCandidate<T> current,
    PoseIdentityCandidate<T> candidate,
  ) {
    final currentAnchor = current.torsoSignature!.combined;
    final candidateAnchor = candidate.torsoSignature!.combined;
    final scaleRatio = currentAnchor.scaleRatioWith(candidateAnchor);
    if (scaleRatio > PoseIdentityLockConfig.foregroundScaleTieRatio) {
      return candidateAnchor.scale > currentAnchor.scale ? candidate : current;
    }
    return _isHigherQualityCandidate(candidate, current) ? candidate : current;
  }

  bool _isHigherQualityCandidate<T>(
    PoseIdentityCandidate<T> candidate,
    PoseIdentityCandidate<T> current,
  ) {
    final scoreComparison = candidate.qualityScore.compareTo(
      current.qualityScore,
    );
    if (scoreComparison != 0) {
      return scoreComparison > 0;
    }
    final landmarkComparison = candidate.acceptedLandmarkCount.compareTo(
      current.acceptedLandmarkCount,
    );
    if (landmarkComparison != 0) {
      return landmarkComparison > 0;
    }
    return candidate.detectorIndex < current.detectorIndex;
  }

  PoseIdentityResolution<T>? _tryReacquireSingleCandidate<T>(
    PoseIdentityCandidate<T> single,
  ) {
    final signature = single.torsoSignature!;
    final anchor = _reacquisitionAnchor;
    if (anchor == null) {
      _reacquisitionAnchor = signature;
      _reacquisitionConsistentFrames = 1;
    } else {
      final comparison = signature.compareTo(anchor);
      final isSteady =
          comparison.centerDisplacementRatio <=
              config.reacquisitionMaxCenterDriftRatio &&
          comparison.scaleRatio <= config.reacquisitionMaxScaleRatio;
      if (isSteady) {
        _reacquisitionConsistentFrames += 1;
        _reacquisitionAnchor = PoseTorsoSignature.updateLockedSignature(
          locked: anchor,
          matched: signature,
          alpha: config.anchorSmoothingAlpha,
        );
      } else {
        _reacquisitionAnchor = signature;
        _reacquisitionConsistentFrames = 1;
      }
    }

    if (_reacquisitionConsistentFrames >= config.reacquisitionRequiredFrames) {
      final lockId = _acquireLock(signature);
      return PoseIdentityResolution<T>.matched(
        selected: single.value,
        lockId: lockId,
        didReacquireNewIdentity: true,
      );
    }

    return null;
  }

  int _acquireLock(PoseTorsoSignature signature) {
    _lockedSignature = signature;
    _currentLockId = ++_nextLockId;
    _status = PoseIdentityLockStatus.locked;
    _unseenFrameCount = 0;
    _clearReacquisitionProgress();
    return _currentLockId!;
  }

  void _expireLock() {
    _status = PoseIdentityLockStatus.unlocked;
    _lockedSignature = null;
    _currentLockId = null;
    _unseenFrameCount = 0;
  }

  void _clearReacquisitionProgress() {
    _reacquisitionAnchor = null;
    _reacquisitionConsistentFrames = 0;
  }
}

class _MatchedCandidate<T> {
  const _MatchedCandidate({
    required this.candidate,
    required this.distanceScore,
  });

  final PoseIdentityCandidate<T> candidate;
  final double distanceScore;
}
