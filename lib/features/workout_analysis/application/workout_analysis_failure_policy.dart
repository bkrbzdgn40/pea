/// Sliding window length (X seconds) used to evaluate camera converter drop rate.
///
/// Selected conservatively without field telemetry yet (roadmap [2.5]): 2 seconds
/// provides enough samples at throttled (~10 Hz) and low-FPS beta rates (~4-5 Hz)
/// while meeting the <= 2s detection target for unsupported YUV streams.
const int defaultConverterDropWindowSeconds = 2;

/// Duration representation of [defaultConverterDropWindowSeconds].
const Duration defaultConverterDropWindow = Duration(
  seconds: defaultConverterDropWindowSeconds,
);

/// Drop-rate threshold (Y = 80%) inside [defaultConverterDropWindow] above which
/// live analysis blocks with [WorkoutAnalysisFailureKind.unsupportedImageFormat].
const double defaultConverterDropRateThreshold = 0.80;

/// Minimum frame samples required inside [defaultConverterDropWindow] before
/// drop-rate blocking can fire, preventing 1-4 frame startup false positives.
const int defaultConverterDropMinSamples = 5;

/// Failure categories that require different live-analysis recovery behavior.
enum WorkoutAnalysisFailureKind {
  processingException,
  poseDetectionTimeout,
  unsupportedImageFormat,
}

/// User-facing disposition selected after one frame-processing failure.
enum WorkoutAnalysisFailureDisposition { recovering, blocked }

class WorkoutAnalysisFailureDecision {
  const WorkoutAnalysisFailureDecision({
    required this.kind,
    required this.disposition,
    required this.consecutiveFailureCount,
    this.converterDropRate,
    this.converterDropWindowSamples,
  });

  final WorkoutAnalysisFailureKind kind;
  final WorkoutAnalysisFailureDisposition disposition;
  final int consecutiveFailureCount;
  final double? converterDropRate;
  final int? converterDropWindowSamples;

  bool get isBlocked =>
      disposition == WorkoutAnalysisFailureDisposition.blocked;
}

typedef _ConverterWindowSample = ({
  DateTime timestamp,
  bool isDrop,
  bool isError,
});

/// Stateful circuit-breaker policy for the live pose-analysis pipeline.
///
/// A detector timeout is treated as an immediate hard failure because the
/// underlying native operation cannot be cancelled safely. Ordinary processing
/// exceptions are allowed to recover automatically until the configured
/// consecutive-failure threshold is reached. Sustained camera-frame converter
/// drops exceeding [converterDropRateThreshold] inside [converterDropWindow]
/// (once [converterDropMinSamples] are observed) block with
/// [WorkoutAnalysisFailureKind.unsupportedImageFormat].
class WorkoutAnalysisFailurePolicy {
  WorkoutAnalysisFailurePolicy({
    this.consecutiveFailureThreshold = 3,
    this.converterDropWindow = defaultConverterDropWindow,
    this.converterDropRateThreshold = defaultConverterDropRateThreshold,
    this.converterDropMinSamples = defaultConverterDropMinSamples,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now {
    if (consecutiveFailureThreshold < 1) {
      throw ArgumentError.value(
        consecutiveFailureThreshold,
        'consecutiveFailureThreshold',
        'Must be at least one.',
      );
    }
    if (converterDropWindow <= Duration.zero) {
      throw ArgumentError.value(
        converterDropWindow,
        'converterDropWindow',
        'Must be greater than zero.',
      );
    }
    if (converterDropRateThreshold <= 0 || converterDropRateThreshold > 1.0) {
      throw ArgumentError.value(
        converterDropRateThreshold,
        'converterDropRateThreshold',
        'Must be in (0, 1].',
      );
    }
    if (converterDropMinSamples < 1) {
      throw ArgumentError.value(
        converterDropMinSamples,
        'converterDropMinSamples',
        'Must be at least one.',
      );
    }
  }

  final int consecutiveFailureThreshold;
  final Duration converterDropWindow;
  final double converterDropRateThreshold;
  final int converterDropMinSamples;
  final DateTime Function() _clock;

  final List<_ConverterWindowSample> _converterSamples =
      <_ConverterWindowSample>[];
  int _consecutiveFailureCount = 0;
  bool _isBlocked = false;

  int get consecutiveFailureCount => _consecutiveFailureCount;
  bool get isBlocked => _isBlocked;
  int get converterWindowSampleCount => _converterSamples.length;

  double get currentConverterDropRate {
    if (_converterSamples.isEmpty) {
      return 0.0;
    }
    final dropCount = _converterSamples.where((sample) => sample.isDrop).length;
    return dropCount / _converterSamples.length;
  }

  WorkoutAnalysisFailureDecision recordFailure(
    WorkoutAnalysisFailureKind kind,
  ) {
    _consecutiveFailureCount++;
    _isBlocked =
        kind == WorkoutAnalysisFailureKind.poseDetectionTimeout ||
        kind == WorkoutAnalysisFailureKind.unsupportedImageFormat ||
        _consecutiveFailureCount >= consecutiveFailureThreshold;

    return WorkoutAnalysisFailureDecision(
      kind: kind,
      disposition: _isBlocked
          ? WorkoutAnalysisFailureDisposition.blocked
          : WorkoutAnalysisFailureDisposition.recovering,
      consecutiveFailureCount: _consecutiveFailureCount,
    );
  }

  /// Records a camera-frame conversion drop and returns a blocking decision if
  /// the sliding-window drop rate exceeds [converterDropRateThreshold].
  ///
  /// Returns `null` when the policy is already blocked so an earlier blocking
  /// reason (such as [WorkoutAnalysisFailureKind.poseDetectionTimeout]) is
  /// preserved instead of being overwritten.
  WorkoutAnalysisFailureDecision? recordConverterDrop({
    DateTime? now,
    bool isError = false,
  }) {
    if (_isBlocked) {
      return null;
    }

    final observedAt = now ?? _clock();
    _pruneConverterWindow(observedAt);
    _converterSamples.add((
      timestamp: observedAt,
      isDrop: true,
      isError: isError,
    ));

    final sampleCount = _converterSamples.length;
    final dropCount = _converterSamples.where((sample) => sample.isDrop).length;
    final errorDropCount = _converterSamples
        .where((sample) => sample.isDrop && sample.isError)
        .length;
    final dropRate = dropCount / sampleCount;

    if (sampleCount < converterDropMinSamples ||
        dropRate <= converterDropRateThreshold) {
      return null;
    }

    _isBlocked = true;
    final kind = errorDropCount > 0
        ? WorkoutAnalysisFailureKind.processingException
        : WorkoutAnalysisFailureKind.unsupportedImageFormat;
    return WorkoutAnalysisFailureDecision(
      kind: kind,
      disposition: WorkoutAnalysisFailureDisposition.blocked,
      consecutiveFailureCount: dropCount,
      converterDropRate: dropRate,
      converterDropWindowSamples: sampleCount,
    );
  }

  /// Records a successfully converted and processed frame, returning whether
  /// a previous failure state was cleared.
  bool recordSuccess({DateTime? now}) {
    final observedAt = now ?? _clock();
    _pruneConverterWindow(observedAt);
    _converterSamples.add((
      timestamp: observedAt,
      isDrop: false,
      isError: false,
    ));

    final didRecover = _consecutiveFailureCount > 0 || _isBlocked;
    _consecutiveFailureCount = 0;
    _isBlocked = false;
    return didRecover;
  }

  void reset() {
    _consecutiveFailureCount = 0;
    _isBlocked = false;
    _converterSamples.clear();
  }

  void _pruneConverterWindow(DateTime observedAt) {
    if (_converterSamples.isNotEmpty &&
        observedAt.isBefore(_converterSamples.last.timestamp)) {
      _converterSamples.clear();
      return;
    }
    _converterSamples.removeWhere(
      (sample) => observedAt.difference(sample.timestamp) > converterDropWindow,
    );
  }
}
