import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/engine_kind.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/feedback_delivery_controller.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/repositories/session_repository.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/workout_session_lifecycle_controller.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/workout_state.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/exercise_type.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/session_measurement_evidence.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/workout_rep.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/workout_session.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/models/live_tracking_state.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/active_analysis_exercise_provider.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/exercise_config_provider.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/feedback_delivery_provider.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/live_tracking_controller.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/pose_provider.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/workout_controller.dart';

import '../support/workout_analysis_test_support.dart';
import 'replay_fixture_io.dart';
import 'replay_models.dart';

/// Feeds [PoseFrame] sequences directly into the production workout analysis
/// pipeline ([WorkoutController], [WorkoutFrameProcessor],
/// [WorkoutFramePosePipeline], runtime engine coordinator, and
/// [WorkoutSessionLifecycleController]) without a physical camera or ML Kit
/// platform channel.
class ReplayHarness {
  const ReplayHarness();

  /// Deterministic UTC anchor epoch added to each frame's `timestampMs`.
  static final DateTime defaultBaseTimeUtc = DateTime.utc(2026, 1, 1, 12);

  Future<ReplayResult> runFixture(
    ReplayFixtureCase fixtureCase, {
    PreparationOutcome preparationOutcome = PreparationOutcome.passed,
    List<Override> extraOverrides = const <Override>[],
    void Function(WorkoutState initialState)? onInitialState,
    void Function(int frameIndex, PoseFrame frame, WorkoutState state)?
    onFrameProcessed,
    void Function(int frameIndex, LiveTrackingPhase phase)? onTrackingPhase,
  }) {
    final frames = parseLandmarksJsonlFile(fixtureCase.landmarksFile);
    return run(
      exerciseType: fixtureCase.exerciseType,
      frames: frames,
      preparationOutcome: preparationOutcome,
      extraOverrides: extraOverrides,
      onInitialState: onInitialState,
      onFrameProcessed: onFrameProcessed,
      onTrackingPhase: onTrackingPhase,
    );
  }

  Future<ReplayResult> run({
    required ExerciseType exerciseType,
    required List<PoseFrame> frames,
    PreparationOutcome preparationOutcome = PreparationOutcome.passed,
    List<Override> extraOverrides = const <Override>[],
    void Function(WorkoutState initialState)? onInitialState,
    void Function(int frameIndex, PoseFrame frame, WorkoutState state)?
    onFrameProcessed,
    void Function(int frameIndex, LiveTrackingPhase phase)? onTrackingPhase,
  }) async {
    if (frames.isEmpty) {
      throw ArgumentError.value(frames, 'frames', 'Must not be empty.');
    }

    TestWidgetsFlutterBinding.ensureInitialized();

    final clock = _ReplayClock(
      defaultBaseTimeUtc.add(Duration(milliseconds: frames.first.timestampMs)),
    );
    final detector = TestQueuedPoseDetector();
    final feedbackDelivery = _NoOpFeedbackDelivery();
    final sessionRepository = _InMemorySessionRepository();

    final container = ProviderContainer(
      overrides: <Override>[
        activeAnalysisExerciseProvider.overrideWithValue(exerciseType),
        poseDetectorProvider.overrideWith((ref) => detector),
        workoutClockProvider.overrideWithValue(clock.now),
        feedbackDeliveryProvider.overrideWithValue(feedbackDelivery),
        ...extraOverrides,
      ],
    );

    ProviderSubscription<WorkoutState>? subscription;
    try {
      await container.read(exerciseConfigProvider.future);

      final lifecycleController = WorkoutSessionLifecycleController(
        sessionRepository: sessionRepository,
        resolveOwnerId: () => 'replay-owner',
        invalidateUserSessionsSnapshot: () {},
        publishCompletedSession: (_) {},
        resolvePreparationOutcome: () => preparationOutcome,
        clock: clock.now,
      )..startSession(exercise: exerciseType);

      subscription = container.listen<WorkoutState>(workoutControllerProvider, (
        previous,
        next,
      ) {
        lifecycleController.collect(next);
      }, fireImmediately: true);

      onInitialState?.call(container.read(workoutControllerProvider));

      final controller = container.read(workoutControllerProvider.notifier);
      final inputImage = dummyInputImage();

      for (var frameIndex = 0; frameIndex < frames.length; frameIndex++) {
        final frame = frames[frameIndex];
        clock.setCurrent(
          defaultBaseTimeUtc.add(Duration(milliseconds: frame.timestampMs)),
        );
        detector.enqueue(frame.toMlKitPoses());
        await controller.processInputImageForAnalysis(inputImage);
        onFrameProcessed?.call(
          frameIndex,
          frame,
          container.read(workoutControllerProvider),
        );
        onTrackingPhase?.call(
          frameIndex,
          container.read(liveTrackingControllerProvider).phase,
        );
      }

      final finalState = container.read(workoutControllerProvider);
      final finishResult = await lifecycleController.finishSession(
        finalState: finalState,
      );
      final session = finishResult.session;
      if (session == null) {
        throw StateError(
          'Replay lifecycle failed to build a session: ${finishResult.failure}',
        );
      }

      final diagnostics = controller.diagnosticsSnapshot(now: clock.now());
      final isHoldSession = finalState.analysisKind == EngineKind.hold;

      final repScores =
          session.reps
              ?.map((rep) => rep.score)
              .whereType<double>()
              .toList(growable: false) ??
          const <double>[];
      final double? averageScore = isHoldSession || repScores.isEmpty
          ? null
          : repScores.reduce((a, b) => a + b) / repScores.length;
      final double? minRepScore = isHoldSession || repScores.isEmpty
          ? null
          : repScores.reduce((a, b) => a < b ? a : b);
      final double? maxRepScore = isHoldSession || repScores.isEmpty
          ? null
          : repScores.reduce((a, b) => a > b ? a : b);

      final qualityLabels = _buildQualityLabels(
        session: session,
        isHoldSession: isHoldSession,
      );

      return ReplayResult(
        exerciseId: exerciseType.id,
        analysisKind: session.analysisKind,
        frameCount: frames.length,
        acceptedFrameCount: diagnostics.acceptedPoseFrameCount,
        rejectedFrameCount: diagnostics.rejectedPoseFrameCount,
        repCount: isHoldSession ? null : session.totalReps,
        holdSeconds: isHoldSession ? session.totalHoldSeconds : null,
        averageScore: averageScore,
        minRepScore: minRepScore,
        maxRepScore: maxRepScore,
        qualityLabels: qualityLabels,
        session: session,
      );
    } finally {
      subscription?.close();
      container.dispose();
    }
  }

  ReplayEvaluation evaluate({
    required ReplayResult result,
    required ReplayExpectedOutcome expected,
  }) {
    final mismatches = <String>[];

    if (expected.exercise != null && expected.exercise != result.exerciseId) {
      mismatches.add(
        'exercise expected "${expected.exercise}" but got "${result.exerciseId}"',
      );
    }

    if (expected.repCount != null) {
      if (result.repCount == null) {
        mismatches.add(
          'repCount expected ${expected.repCount} but result.repCount is null (${result.analysisKind})',
        );
      } else if (result.repCount != expected.repCount) {
        mismatches.add(
          'repCount expected ${expected.repCount} but got ${result.repCount}',
        );
      }
    }

    if (expected.holdSeconds != null) {
      final actualHold = result.holdSeconds;
      if (actualHold == null) {
        mismatches.add(
          'holdSeconds expected ${expected.holdSeconds} but result.holdSeconds is null (${result.analysisKind})',
        );
      } else {
        final delta = (actualHold - expected.holdSeconds!).abs();
        if (delta > expected.holdToleranceSeconds) {
          mismatches.add(
            'holdSeconds expected ${expected.holdSeconds!.toStringAsFixed(3)} '
            '+/-${expected.holdToleranceSeconds.toStringAsFixed(3)}s, '
            'got ${actualHold.toStringAsFixed(3)}s',
          );
        }
      }
    }

    if (expected.scoreRange != null) {
      final actualScore = result.averageScore;
      if (actualScore == null) {
        mismatches.add(
          'scoreRange expected [${expected.scoreRange!.min}, ${expected.scoreRange!.max}] '
          'but result.averageScore is null',
        );
      } else if (!expected.scoreRange!.contains(actualScore)) {
        mismatches.add(
          'averageScore ${actualScore.toStringAsFixed(2)} outside expected '
          '[${expected.scoreRange!.min}, ${expected.scoreRange!.max}]',
        );
      }
    }

    if (expected.qualityLabels != null) {
      final actualSet = result.qualityLabels.toSet();
      for (final requiredLabel in expected.qualityLabels!) {
        if (!actualSet.contains(requiredLabel)) {
          mismatches.add(
            'missing expected quality label "$requiredLabel" '
            '(actual: ${result.qualityLabels})',
          );
        }
      }
    }

    final knownFailure = expected.knownFailure;
    if (knownFailure != null) {
      if (mismatches.isEmpty) {
        return ReplayEvaluation(
          status: ReplayVerificationStatus.unexpectedPass,
          mismatches: const <String>[
            'Fixture marked knownFailure now passes; remove knownFailure to lock it in.',
          ],
          knownFailure: knownFailure,
        );
      }
      return ReplayEvaluation(
        status: ReplayVerificationStatus.knownFailure,
        mismatches: mismatches,
        knownFailure: knownFailure,
      );
    }

    return ReplayEvaluation(
      status: mismatches.isEmpty
          ? ReplayVerificationStatus.passed
          : ReplayVerificationStatus.failed,
      mismatches: mismatches,
    );
  }

  List<String> _buildQualityLabels({
    required WorkoutSession session,
    required bool isHoldSession,
  }) {
    final labels = <String>{
      'measurementQuality:${session.measurementQuality.name}',
    };
    if (!isHoldSession) {
      for (final rep in session.reps ?? const <WorkoutRep>[]) {
        labels.add('repValidation:${rep.validationStatus}');
      }
    } else if (session.formBreakCount > 0) {
      labels.add('holdFormBreak');
    }
    return labels.toList()..sort();
  }
}

class _ReplayClock {
  _ReplayClock(this._current);

  DateTime _current;

  DateTime now() => _current;

  void setCurrent(DateTime value) {
    _current = value;
  }
}

class _NoOpFeedbackDelivery implements FeedbackDeliveryPort {
  @override
  Future<FeedbackDeliveryResult> deliver(FeedbackDeliveryCue cue) async {
    return FeedbackDeliveryResult(
      disposition: FeedbackDeliveryDisposition.disabled,
      cue: cue,
    );
  }

  @override
  void reset() {}

  @override
  Future<void> stop() async {}
}

class _InMemorySessionRepository implements SessionRepository {
  final List<WorkoutSession> savedSessions = <WorkoutSession>[];

  @override
  Future<void> saveSession(WorkoutSession session) async {
    savedSessions.add(session);
  }

  @override
  Future<WorkoutSession?> getSessionById({
    required String ownerId,
    required String sessionId,
  }) async {
    for (final session in savedSessions) {
      if (session.ownerId == ownerId && session.id == sessionId) {
        return session;
      }
    }
    return null;
  }

  @override
  Future<List<WorkoutRep>> listSessionReps({
    required String ownerId,
    required String sessionId,
  }) async {
    final session = await getSessionById(
      ownerId: ownerId,
      sessionId: sessionId,
    );
    return session?.reps ?? const <WorkoutRep>[];
  }

  @override
  Future<List<WorkoutSession>> listSessions({
    required String ownerId,
    int limit = 20,
    String? exerciseType,
    WorkoutSession? startAfter,
  }) async {
    return savedSessions
        .where(
          (session) =>
              session.ownerId == ownerId &&
              (exerciseType == null || session.exerciseType == exerciseType),
        )
        .take(limit)
        .toList(growable: false);
  }

  @override
  Future<void> deleteSession({
    required String ownerId,
    required String sessionId,
  }) async {
    savedSessions.removeWhere(
      (session) => session.ownerId == ownerId && session.id == sessionId,
    );
  }

  @override
  Future<void> deleteAllSessions({required String ownerId}) async {
    savedSessions.removeWhere((session) => session.ownerId == ownerId);
  }
}
