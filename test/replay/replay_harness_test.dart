import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/exercise_type.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/models/live_tracking_state.dart';

import 'replay_fixture_io.dart';
import 'replay_harness.dart';
import 'replay_models.dart';
import 'synthetic_pose_fixture_builder.dart';

void main() {
  const harness = ReplayHarness();
  final fixturesRoot = Directory('test/replay/fixtures');

  test('all committed replay fixtures load and satisfy expectations', () async {
    final fixtures = discoverReplayFixtures(fixturesRoot);
    expect(fixtures, isNotEmpty);

    for (final fixture in fixtures) {
      final expected = parseExpectedJsonFile(
        fixture.expectedFile,
        expectedExerciseId: fixture.exerciseType.id,
      );
      final result = await harness.runFixture(fixture);
      final evaluation = harness.evaluate(result: result, expected: expected);

      expect(
        evaluation.isAcceptable,
        isTrue,
        reason:
            'Fixture ${fixture.exerciseType.id}/${fixture.fixtureId} '
            'status=${evaluation.status.name}: '
            '${evaluation.mismatches.join('; ')}',
      );
    }
  });

  test('squat synthetic fixture replays through production pipeline with exact '
      'rep count +/-0 and null holdSeconds', () async {
    final frames = parseLandmarksJsonlFile(
      File('test/replay/fixtures/squat/synthetic_two_reps.landmarks.jsonl'),
    );
    final expected = parseExpectedJsonFile(
      File('test/replay/fixtures/squat/synthetic_two_reps.expected.json'),
      expectedExerciseId: ExerciseType.squat.id,
    );

    final result = await harness.run(
      exerciseType: ExerciseType.squat,
      frames: frames,
    );
    final evaluation = harness.evaluate(result: result, expected: expected);

    expect(evaluation.status, ReplayVerificationStatus.passed);
    expect(result.repCount, 2);
    expect(result.holdSeconds, isNull);
    expect(result.averageScore, isNotNull);
    expect(expected.scoreRange!.contains(result.averageScore!), isTrue);
    expect(result.qualityLabels, containsAll(expected.qualityLabels!));
    expect(result.acceptedFrameCount, greaterThan(0));
  });

  test(
    'plank synthetic fixture replays through production pipeline within +/-0.3s '
    'and keeps repCount and averageScore null',
    () async {
      final frames = parseLandmarksJsonlFile(
        File(
          'test/replay/fixtures/plank/synthetic_three_sec_hold.landmarks.jsonl',
        ),
      );
      final expected = parseExpectedJsonFile(
        File(
          'test/replay/fixtures/plank/synthetic_three_sec_hold.expected.json',
        ),
        expectedExerciseId: ExerciseType.plank.id,
      );

      final result = await harness.run(
        exerciseType: ExerciseType.plank,
        frames: frames,
      );
      final evaluation = harness.evaluate(result: result, expected: expected);

      expect(evaluation.status, ReplayVerificationStatus.passed);
      expect(result.repCount, isNull);
      expect(result.averageScore, isNull);
      expect(result.holdSeconds, closeTo(3.0, 0.3));
      expect(result.qualityLabels, containsAll(expected.qualityLabels!));
    },
  );

  test(
    'replaying the same squat and plank fixtures twice is bit-for-bit deterministic',
    () async {
      final squatFrames = buildSyntheticSquatFrames();
      final squatFirst = await harness.run(
        exerciseType: ExerciseType.squat,
        frames: squatFrames,
      );
      final squatSecond = await harness.run(
        exerciseType: ExerciseType.squat,
        frames: squatFrames,
      );
      expect(
        squatSecond.toComparableMap(),
        equals(squatFirst.toComparableMap()),
      );

      final plankFrames = buildSyntheticPlankFrames();
      final plankFirst = await harness.run(
        exerciseType: ExerciseType.plank,
        frames: plankFrames,
      );
      final plankSecond = await harness.run(
        exerciseType: ExerciseType.plank,
        frames: plankFrames,
      );
      expect(
        plankSecond.toComparableMap(),
        equals(plankFirst.toComparableMap()),
      );
    },
  );

  test('committed synthetic fixtures match canonical generator output', () async {
    final committedSquat = parseLandmarksJsonlFile(
      File('test/replay/fixtures/squat/synthetic_two_reps.landmarks.jsonl'),
    );
    expect(
      encodeLandmarksJsonl(committedSquat),
      encodeLandmarksJsonl(buildSyntheticSquatFrames()),
    );

    final committedPlank = parseLandmarksJsonlFile(
      File(
        'test/replay/fixtures/plank/synthetic_three_sec_hold.landmarks.jsonl',
      ),
    );
    expect(
      encodeLandmarksJsonl(committedPlank),
      encodeLandmarksJsonl(buildSyntheticPlankFrames()),
    );

    final committedTwoPersonBg = parseLandmarksJsonlFile(
      File(
        'test/replay/fixtures/squat/synthetic_two_person_background_squat.landmarks.jsonl',
      ),
    );
    expect(
      encodeLandmarksJsonl(committedTwoPersonBg),
      encodeLandmarksJsonl(buildSyntheticTwoPersonBackgroundSquatFrames()),
    );

    final committedSwap = parseLandmarksJsonlFile(
      File(
        'test/replay/fixtures/squat/synthetic_two_person_swap.landmarks.jsonl',
      ),
    );
    expect(
      encodeLandmarksJsonl(committedSwap),
      encodeLandmarksJsonl(buildSyntheticTwoPersonSwapFrames()),
    );

    final committedFastClose = parseLandmarksJsonlFile(
      File(
        'test/replay/fixtures/squat/synthetic_fast_close_squat.landmarks.jsonl',
      ),
    );
    expect(
      encodeLandmarksJsonl(committedFastClose),
      encodeLandmarksJsonl(buildSyntheticFastCloseSquatFrames()),
    );
  });

  group('[2.8] identity lock replay scenarios', () {
    test(
      'background person squatting in two-person multi-pose scene counts 0 reps without losing foreground lock',
      () async {
        final frames = parseLandmarksJsonlFile(
          File(
            'test/replay/fixtures/squat/synthetic_two_person_background_squat.landmarks.jsonl',
          ),
        );
        final expected = parseExpectedJsonFile(
          File(
            'test/replay/fixtures/squat/synthetic_two_person_background_squat.expected.json',
          ),
          expectedExerciseId: ExerciseType.squat.id,
        );
        var identityLockLostCount = 0;

        final result = await harness.run(
          exerciseType: ExerciseType.squat,
          frames: frames,
          onTrackingPhase: (_, phase) {
            if (phase == LiveTrackingPhase.identityLockLost) {
              identityLockLostCount++;
            }
          },
        );
        final evaluation = harness.evaluate(result: result, expected: expected);

        expect(evaluation.status, ReplayVerificationStatus.passed);
        expect(result.repCount, 0);
        expect(identityLockLostCount, 0);
      },
    );

    test(
      'two-person swap stream triggers identityLockLost and counts 0 reps',
      () async {
        final frames = parseLandmarksJsonlFile(
          File(
            'test/replay/fixtures/squat/synthetic_two_person_swap.landmarks.jsonl',
          ),
        );
        final expected = parseExpectedJsonFile(
          File(
            'test/replay/fixtures/squat/synthetic_two_person_swap.expected.json',
          ),
          expectedExerciseId: ExerciseType.squat.id,
        );
        var identityLockLostCount = 0;

        final result = await harness.run(
          exerciseType: ExerciseType.squat,
          frames: frames,
          onTrackingPhase: (_, phase) {
            if (phase == LiveTrackingPhase.identityLockLost) {
              identityLockLostCount++;
            }
          },
        );
        final evaluation = harness.evaluate(result: result, expected: expected);

        expect(evaluation.status, ReplayVerificationStatus.passed);
        expect(result.repCount, 0);
        expect(identityLockLostCount, greaterThan(0));
      },
    );

    test(
      'fast close single-person squats count exact reps without losing identity lock',
      () async {
        final frames = parseLandmarksJsonlFile(
          File(
            'test/replay/fixtures/squat/synthetic_fast_close_squat.landmarks.jsonl',
          ),
        );
        final expected = parseExpectedJsonFile(
          File(
            'test/replay/fixtures/squat/synthetic_fast_close_squat.expected.json',
          ),
          expectedExerciseId: ExerciseType.squat.id,
        );
        var identityLockLostCount = 0;

        final result = await harness.run(
          exerciseType: ExerciseType.squat,
          frames: frames,
          onTrackingPhase: (_, phase) {
            if (phase == LiveTrackingPhase.identityLockLost) {
              identityLockLostCount++;
            }
          },
        );
        final evaluation = harness.evaluate(result: result, expected: expected);

        expect(evaluation.status, ReplayVerificationStatus.passed);
        expect(result.repCount, 2);
        expect(identityLockLostCount, 0);
      },
    );
  });

  group('fixture validation errors', () {
    test('rejects malformed JSONL line with line number context', () {
      expect(
        () => parseLandmarksJsonl(
          '{"timestampMs":0,"landmarks":${_dummy33LandmarksJson()}}\n'
          '{"timestampMs":100,',
          sourcePath: 'corrupt.landmarks.jsonl',
        ),
        throwsA(
          isA<ReplayFixtureFormatException>()
              .having((e) => e.lineNumber, 'lineNumber', 2)
              .having((e) => e.toString(), 'toString', contains('line 2')),
        ),
      );
    });

    test('rejects frame with missing landmarks (fewer than 33)', () {
      final thirtyTwoPoints = List<List<double>>.generate(
        32,
        (_) => const <double>[0, 0, 0, 0.9],
      );
      final line = '{"timestampMs":0,"landmarks":$thirtyTwoPoints}\n';

      expect(
        () => parseLandmarksJsonl(line),
        throwsA(
          isA<ReplayFixtureFormatException>().having(
            (e) => e.message,
            'message',
            contains('Expected 33 landmarks, got 32'),
          ),
        ),
      );
    });

    test('rejects landmark missing likelihood element or invalid range', () {
      final points = List<List<double>>.generate(
        33,
        (_) => const <double>[0, 0, 0, 0.9],
      );
      points[11] = const <double>[0.1, 0.2, 0.3];
      expect(
        () => parseLandmarksJsonl('{"timestampMs":0,"landmarks":$points}\n'),
        throwsA(
          isA<ReplayFixtureFormatException>().having(
            (e) => e.message,
            'message',
            contains('leftShoulder'),
          ),
        ),
      );

      points[11] = const <double>[0.1, 0.2, 0.3, 1.5];
      expect(
        () => parseLandmarksJsonl('{"timestampMs":0,"landmarks":$points}\n'),
        throwsA(
          isA<ReplayFixtureFormatException>().having(
            (e) => e.message,
            'message',
            contains('outside [0.0, 1.0]'),
          ),
        ),
      );
    });

    test('rejects forbidden image keys in JSONL frame', () {
      final line =
          '{"timestampMs":0,"landmarks":${_dummy33LandmarksJson()},"imageBase64":"AAAA"}\n';
      expect(
        () => parseLandmarksJsonl(line),
        throwsA(
          isA<ReplayFixtureFormatException>().having(
            (e) => e.message,
            'message',
            contains('imageBase64'),
          ),
        ),
      );
    });

    test(
      'validates multi-pose JSONL frames and rejects ambiguous or empty poses',
      () {
        final multiLine =
            '{"timestampMs":0,"poses":[${_dummy33LandmarksJson()},${_dummy33LandmarksJson()}]}\n';
        final parsed = parseLandmarksJsonl(multiLine);
        expect(parsed, hasLength(1));
        expect(parsed.first.poses, hasLength(2));

        final bothKeys =
            '{"timestampMs":0,"landmarks":${_dummy33LandmarksJson()},"poses":[${_dummy33LandmarksJson()}]}\n';
        expect(
          () => parseLandmarksJsonl(bothKeys),
          throwsA(isA<ReplayFixtureFormatException>()),
        );

        expect(
          () => parseLandmarksJsonl('{"timestampMs":0,"poses":[]}\n'),
          throwsA(isA<ReplayFixtureFormatException>()),
        );
      },
    );

    test('rejects non-monotonic timestamps in JSONL stream', () {
      final l1 = '{"timestampMs":200,"landmarks":${_dummy33LandmarksJson()}}';
      final l2 = '{"timestampMs":150,"landmarks":${_dummy33LandmarksJson()}}';
      expect(
        () => parseLandmarksJsonl('$l1\n$l2\n'),
        throwsA(
          isA<ReplayFixtureFormatException>()
              .having((e) => e.lineNumber, 'lineNumber', 2)
              .having((e) => e.message, 'message', contains('monotonically')),
        ),
      );
    });

    test('rejects unknown fields or inverted scoreRange in expected JSON', () {
      expect(
        () => parseExpectedJson('{"unknownField":1}'),
        throwsA(isA<ReplayFixtureFormatException>()),
      );
      expect(
        () => parseExpectedJson('{"scoreRange":{"min":90,"max":80}}'),
        throwsA(isA<ReplayFixtureFormatException>()),
      );
    });
  });

  group('knownFailure ratchet semantics', () {
    test(
      'treats knownFailure mismatch as acceptable knownFailure and stale knownFailure as unexpectedPass',
      () async {
        final squatResult = await harness.run(
          exerciseType: ExerciseType.squat,
          frames: buildSyntheticSquatFrames(reps: 1),
        );

        final expectedKnownFail = ReplayExpectedOutcome(
          exercise: 'squat',
          repCount: 99,
          knownFailure: 'Faz 2 target threshold adjustment',
        );
        final knownFailEval = harness.evaluate(
          result: squatResult,
          expected: expectedKnownFail,
        );
        expect(knownFailEval.status, ReplayVerificationStatus.knownFailure);
        expect(knownFailEval.isAcceptable, isTrue);
        expect(knownFailEval.mismatches, isNotEmpty);

        final staleExpected = ReplayExpectedOutcome(
          exercise: 'squat',
          repCount: squatResult.repCount,
          knownFailure: 'Already resolved',
        );
        final staleEval = harness.evaluate(
          result: squatResult,
          expected: staleExpected,
        );
        expect(staleEval.status, ReplayVerificationStatus.unexpectedPass);
        expect(staleEval.isAcceptable, isFalse);
      },
    );
  });
}

String _dummy33LandmarksJson() {
  final points = List<List<double>>.generate(
    33,
    (_) => const <double>[0, 0, 0, 0.9],
  );
  return points.toString();
}
