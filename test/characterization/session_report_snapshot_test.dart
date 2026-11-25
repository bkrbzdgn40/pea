import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/exercise_type.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/session_report.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/workout_rep.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/workout_session.dart';
import 'package:pose_estimation_app/features/workout_analysis/infrastructure/mappers/workout_rep_firestore_mapper.dart';
import 'package:pose_estimation_app/features/workout_analysis/infrastructure/mappers/workout_session_firestore_mapper.dart';

import '../replay/replay_fixture_io.dart';
import '../replay/replay_harness.dart';
import '../replay/synthetic_pose_fixture_builder.dart';
import 'golden_json_support.dart';

// Karakterizasyon kilitleri (`[2.1]`): SessionReport nesnesini ve Firestore'a
// yazılan oturum/tekrar map'lerini bilinmeyen/ölçülmemiş skorların `null`
// olarak temsil edildiği güncel sözleşmeyle korur.
void main() {
  const harness = ReplayHarness();
  const sessionMapper = WorkoutSessionFirestoreMapper();
  const repMapper = WorkoutRepFirestoreMapper();

  test(
    'locks plank hold SessionReport and Firestore document with null B-01 scores',
    () async {
      final plankFrames = parseLandmarksJsonlFile(
        File(
          'test/replay/fixtures/plank/synthetic_three_sec_hold.landmarks.jsonl',
        ),
      );
      final replayResult = await harness.run(
        exerciseType: ExerciseType.plank,
        frames: plankFrames,
      );
      final session = _withDeterministicAuditTimestamps(replayResult.session);
      final report = SessionReport.fromSession(session: session);
      final firestoreSessionDoc = sessionMapper.toDocument(session);

      // [2.1]: hold oturumlarında B-01 sıfırları yerine `null` skorlar korunur.
      expect(report.isHoldSession, isTrue);
      expect(report.hasScoreData, isFalse);
      expect(report.averageScore, isNull);
      expect(report.bestScore, isNull);
      expect(report.worstScore, isNull);
      expect(firestoreSessionDoc['averageScore'], isNull);
      expect(firestoreSessionDoc['bestScore'], isNull);
      expect(firestoreSessionDoc['worstScore'], isNull);

      final roundTrippedSession = sessionMapper.fromDocument(
        firestoreSessionDoc,
        fallbackId: session.id,
        fallbackOwnerId: session.ownerId,
      );

      expectMatchesGoldenJson(<String, Object?>{
        'sessionReport': _sessionReportToMap(report),
        'firestoreSessionDocument': firestoreSessionDoc,
        'roundTrippedSession': roundTrippedSession
            .copyWith(
              startedAt: roundTrippedSession.startedAt.toUtc(),
              endedAt: roundTrippedSession.endedAt.toUtc(),
              createdAt: roundTrippedSession.createdAt?.toUtc(),
              updatedAt: roundTrippedSession.updatedAt?.toUtc(),
            )
            .toMap(),
      }, goldenFileName: 'session_report_plank_hold.json');
    },
  );

  test(
    'locks squat two-rep full/summary SessionReport and Firestore session + rep documents',
    () async {
      final squatFrames = parseLandmarksJsonlFile(
        File('test/replay/fixtures/squat/synthetic_two_reps.landmarks.jsonl'),
      );
      final replayResult = await harness.run(
        exerciseType: ExerciseType.squat,
        frames: squatFrames,
      );
      final session = _withDeterministicAuditTimestamps(replayResult.session);
      final reps = session.reps ?? const <WorkoutRep>[];
      expect(reps, hasLength(2));

      final detailedReport = SessionReport.fromSession(
        session: session,
        reps: reps,
      );
      final summaryOnlyReport = SessionReport.fromSession(session: session);
      final firestoreSessionDoc = sessionMapper.toDocument(session);
      final firestoreRepDocs = reps
          .map(
            (rep) => <String, Object?>{
              'docId': repMapper.documentIdFor(rep),
              'payload': repMapper.toDocument(rep: rep, session: session),
            },
          )
          .toList(growable: false);

      expectMatchesGoldenJson(<String, Object?>{
        'detailedReport': _sessionReportToMap(detailedReport),
        'summaryOnlyReport': _sessionReportToMap(summaryOnlyReport),
        'firestoreSessionDocument': firestoreSessionDoc,
        'firestoreRepDocuments': firestoreRepDocs,
      }, goldenFileName: 'session_report_squat_two_reps.json');
    },
  );

  test(
    'locks unscored 0-rep squat SessionReport and Firestore document with null B-01 scores',
    () async {
      // Sadece stabil nötr kareler -> 0 tekrar / skorlanmamış oturum;
      // [2.1]: skorlanmamış oturumlarda skor alanları `null` olarak yazılır.
      final neutralFrames = buildSyntheticSquatFrames(
        reps: 1,
      ).take(5).toList(growable: false);
      final replayResult = await harness.run(
        exerciseType: ExerciseType.squat,
        frames: neutralFrames,
      );
      final session = _withDeterministicAuditTimestamps(replayResult.session);
      final report = SessionReport.fromSession(
        session: session,
        reps: session.reps ?? const <WorkoutRep>[],
      );
      final firestoreSessionDoc = sessionMapper.toDocument(session);

      expect(report.totalReps, 0);
      expect(report.hasScoreData, isFalse);
      expect(report.averageScore, isNull);
      expect(report.bestScore, isNull);
      expect(report.worstScore, isNull);
      expect(firestoreSessionDoc['averageScore'], isNull);
      expect(firestoreSessionDoc['bestScore'], isNull);
      expect(firestoreSessionDoc['worstScore'], isNull);

      expectMatchesGoldenJson(<String, Object?>{
        'sessionReport': _sessionReportToMap(report),
        'firestoreSessionDocument': firestoreSessionDoc,
      }, goldenFileName: 'session_report_squat_unscored_zero.json');
    },
  );

  test(
    'golden helper updates only when UPDATE_GOLDENS is enabled and fails on mismatch otherwise',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'char_golden_contract_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      const fileName = 'sample.json';
      expect(
        () => expectMatchesGoldenJson(
          <String, Object?>{'value': 1},
          goldenFileName: fileName,
          updateGoldensOverride: false,
          goldensDirectoryOverride: tempDir,
        ),
        throwsA(isA<TestFailure>()),
      );
      expect(File('${tempDir.path}/$fileName').existsSync(), isFalse);

      expectMatchesGoldenJson(
        <String, Object?>{'value': 1},
        goldenFileName: fileName,
        updateGoldensOverride: true,
        goldensDirectoryOverride: tempDir,
      );
      expect(File('${tempDir.path}/$fileName').existsSync(), isTrue);

      expectMatchesGoldenJson(
        <String, Object?>{'value': 1},
        goldenFileName: fileName,
        updateGoldensOverride: false,
        goldensDirectoryOverride: tempDir,
      );

      expect(
        () => expectMatchesGoldenJson(
          <String, Object?>{'value': 2},
          goldenFileName: fileName,
          updateGoldensOverride: false,
          goldensDirectoryOverride: tempDir,
        ),
        throwsA(isA<TestFailure>()),
      );
    },
  );
}

WorkoutSession _withDeterministicAuditTimestamps(WorkoutSession session) {
  return session.copyWith(
    createdAt: session.endedAt,
    updatedAt: session.endedAt,
  );
}

Map<String, Object?> _sessionReportToMap(SessionReport report) {
  return <String, Object?>{
    'isHoldSession': report.isHoldSession,
    'hasRepDetails': report.hasRepDetails,
    'hasScoreData': report.hasScoreData,
    'totalReps': report.totalReps,
    'validReps': report.validReps,
    'lowConfidenceReps': report.lowConfidenceReps,
    'invalidReps': report.invalidReps,
    'unknownReps': report.unknownReps,
    'averageScore': report.averageScore,
    'bestScore': report.bestScore,
    'worstScore': report.worstScore,
    'formWarningCount': report.formWarningCount,
    'formViolationCount': report.formViolationCount,
    'coverageDropCount': report.coverageDropCount,
    'sideSwitchCount': report.sideSwitchCount,
    'totalHoldSeconds': report.totalHoldSeconds,
    'bestHoldSeconds': report.bestHoldSeconds,
    'formBreakCount': report.formBreakCount,
    'topIssues': report.topIssues,
    'bestReps': report.bestReps
        .map((rep) => rep.toMap())
        .toList(growable: false),
    'weakestReps': report.weakestReps
        .map((rep) => rep.toMap())
        .toList(growable: false),
    'summaryMessage': report.summaryMessage,
    'recommendations': report.recommendations,
  };
}
