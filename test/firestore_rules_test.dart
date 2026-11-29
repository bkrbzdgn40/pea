import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pose_estimation_app/features/challenges/domain/challenge_catalog.dart';
import 'package:pose_estimation_app/features/challenges/domain/models/challenge_period.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/exercise_type.dart';

import '../tool/gen_reward_rules_table.dart';

final String? _firestoreHost = Platform.environment['FIRESTORE_EMULATOR_HOST'];
final String? _authHost = Platform.environment['FIREBASE_AUTH_EMULATOR_HOST'];
final bool _requireFirebaseEmulators =
    Platform.environment['REQUIRE_FIREBASE_EMULATORS'] == 'true';
final List<String> _missingEmulatorEnvironmentVariables = <String>[
  if (_firestoreHost == null) 'FIRESTORE_EMULATOR_HOST',
  if (_authHost == null) 'FIREBASE_AUTH_EMULATOR_HOST',
];
final String _projectId =
    Platform.environment['GCLOUD_PROJECT'] ?? 'pose-estimation-app-dd06c';
final Object _emulatorSkipReason =
    !_requireFirebaseEmulators &&
        _missingEmulatorEnvironmentVariables.isNotEmpty
    ? 'Run via firebase emulators:exec --project pose-estimation-app-dd06c '
          '--only auth,firestore "flutter test test/firestore_rules_test.dart".'
    : false;

void main() {
  setUpAll(() {
    if (_requireFirebaseEmulators &&
        _missingEmulatorEnvironmentVariables.isNotEmpty) {
      fail(
        'REQUIRE_FIREBASE_EMULATORS=true but required emulator environment '
        'variables are missing: '
        '${_missingEmulatorEnvironmentVariables.join(', ')}.',
      );
    }
  });

  group('Firestore session security rules', skip: _emulatorSkipReason, () {
    late _RulesClient unauthenticatedClient;
    late _RulesClient ownerClient;
    late _RulesClient otherClient;

    setUp(() async {
      await _clearEmulators();
      unauthenticatedClient = const _RulesClient();
      ownerClient = await _RulesClient.signUp();
      otherClient = await _RulesClient.signUp();
    });

    test('unauthenticated user cannot read session', () async {
      await _createSession(ownerClient);

      final response = await unauthenticatedClient.getDocument(
        _sessionPath(ownerClient.uid!, 'session_a'),
      );

      expect(response.statusCode, 403, reason: response.body);
    });

    test('owner can create session', () async {
      final response = await ownerClient.setDocument(
        _sessionPath(ownerClient.uid!, 'session_a'),
        _validSessionData(ownerId: ownerClient.uid!, id: 'session_a'),
      );

      expect(
        response.statusCode,
        inInclusiveRange(200, 299),
        reason: response.body,
      );
    });

    test('current client can persist captured timezone offset', () async {
      final data = _validSessionData(
        ownerId: ownerClient.uid!,
        id: 'session_a',
      );

      final response = await ownerClient.setDocument(
        _sessionPath(ownerClient.uid!, 'session_a'),
        data,
      );

      expect(
        response.statusCode,
        inInclusiveRange(200, 299),
        reason: response.body,
      );
    });

    test('legacy client may omit captured timezone offset', () async {
      final data = _validSessionData(ownerId: ownerClient.uid!, id: 'session_a')
        ..remove('timezoneOffsetMinutes');

      final response = await ownerClient.setDocument(
        _sessionPath(ownerClient.uid!, 'session_a'),
        data,
      );

      expect(
        response.statusCode,
        inInclusiveRange(200, 299),
        reason: response.body,
      );
    });

    test('invalid timezone offset is rejected', () async {
      final data = _validSessionData(ownerId: ownerClient.uid!, id: 'session_a')
        ..['timezoneOffsetMinutes'] = 841;

      final response = await ownerClient.setDocument(
        _sessionPath(ownerClient.uid!, 'session_a'),
        data,
      );

      expect(response.statusCode, 403, reason: response.body);
    });

    test('legacy client can still create a session during rollout', () async {
      final data = _validSessionData(ownerId: ownerClient.uid!, id: 'session_a')
        ..remove('preparationOutcome')
        ..remove('measurementQuality')
        ..remove('averageMeasurementConfidence')
        ..remove('measurementSampleCount')
        ..remove('timezoneOffsetMinutes');

      final response = await ownerClient.setDocument(
        _sessionPath(ownerClient.uid!, 'session_a'),
        data,
      );

      expect(
        response.statusCode,
        inInclusiveRange(200, 299),
        reason: response.body,
      );
    });

    test('partial measurement evidence rollout shape is rejected', () async {
      final data = _validSessionData(ownerId: ownerClient.uid!, id: 'session_a')
        ..remove('measurementQuality');

      final response = await ownerClient.setDocument(
        _sessionPath(ownerClient.uid!, 'session_a'),
        data,
      );

      expect(response.statusCode, 403, reason: response.body);
    });

    test('owner can read session', () async {
      await _createSession(ownerClient);

      final response = await ownerClient.getDocument(
        _sessionPath(ownerClient.uid!, 'session_a'),
      );

      expect(response.statusCode, 200, reason: response.body);
    });

    test('other user cannot read session', () async {
      await _createSession(ownerClient);

      final response = await otherClient.getDocument(
        _sessionPath(ownerClient.uid!, 'session_a'),
      );

      expect(response.statusCode, 403, reason: response.body);
    });

    test('owner cannot create session with mismatched ownerId', () async {
      final response = await ownerClient.setDocument(
        _sessionPath(ownerClient.uid!, 'session_a'),
        _validSessionData(ownerId: otherClient.uid!, id: 'session_a'),
      );

      expect(response.statusCode, 403, reason: response.body);
    });

    test('owner cannot create session with mismatched document id', () async {
      final response = await ownerClient.setDocument(
        _sessionPath(ownerClient.uid!, 'session_a'),
        _validSessionData(ownerId: ownerClient.uid!, id: 'session_b'),
      );

      expect(response.statusCode, 403, reason: response.body);
    });

    test('accepted validation counts cannot exceed total reps', () async {
      final data = _validSessionData(ownerId: ownerClient.uid!, id: 'session_a')
        ..['validReps'] = 12
        ..['lowConfidenceReps'] = 1;

      final response = await ownerClient.setDocument(
        _sessionPath(ownerClient.uid!, 'session_a'),
        data,
      );

      expect(response.statusCode, 403, reason: response.body);
    });

    test('negative low-confidence count is rejected', () async {
      final data = _validSessionData(ownerId: ownerClient.uid!, id: 'session_a')
        ..['lowConfidenceReps'] = -1;

      final response = await ownerClient.setDocument(
        _sessionPath(ownerClient.uid!, 'session_a'),
        data,
      );

      expect(response.statusCode, 403, reason: response.body);
    });

    test('unknown preparation outcome is rejected', () async {
      final data = _validSessionData(ownerId: ownerClient.uid!, id: 'session_a')
        ..['preparationOutcome'] = 'forced';

      final response = await ownerClient.setDocument(
        _sessionPath(ownerClient.uid!, 'session_a'),
        data,
      );

      expect(response.statusCode, 403, reason: response.body);
    });

    test('unknown session measurement quality is rejected', () async {
      final data = _validSessionData(ownerId: ownerClient.uid!, id: 'session_a')
        ..['measurementQuality'] = 'excellent';

      final response = await ownerClient.setDocument(
        _sessionPath(ownerClient.uid!, 'session_a'),
        data,
      );

      expect(response.statusCode, 403, reason: response.body);
    });

    test('overridden preparation cannot claim high quality', () async {
      final data = _validSessionData(ownerId: ownerClient.uid!, id: 'session_a')
        ..['preparationOutcome'] = 'overridden'
        ..['measurementQuality'] = 'high';

      final response = await ownerClient.setDocument(
        _sessionPath(ownerClient.uid!, 'session_a'),
        data,
      );

      expect(response.statusCode, 403, reason: response.body);
    });

    test('measurement evidence count must match confidence presence', () async {
      final data = _validSessionData(ownerId: ownerClient.uid!, id: 'session_a')
        ..['averageMeasurementConfidence'] = null
        ..['measurementSampleCount'] = 3;

      final response = await ownerClient.setDocument(
        _sessionPath(ownerClient.uid!, 'session_a'),
        data,
      );

      expect(response.statusCode, 403, reason: response.body);
    });

    test('unknown extra session field is rejected', () async {
      final response = await ownerClient.setDocument(
        _sessionPath(ownerClient.uid!, 'session_a'),
        <String, Object?>{
          ..._validSessionData(ownerId: ownerClient.uid!, id: 'session_a'),
          'unexpectedField': true,
        },
      );

      expect(response.statusCode, 403, reason: response.body);
    });

    test(
      'owner can create hold and unscored rangeRep sessions with null scores',
      () async {
        final holdData =
            _validSessionData(ownerId: ownerClient.uid!, id: 'hold_a')
              ..['exerciseType'] = 'plank'
              ..['analysisKind'] = 'hold'
              ..['totalReps'] = 0
              ..['validReps'] = 0
              ..['lowConfidenceReps'] = 0
              ..['invalidReps'] = 0
              ..['averageScore'] = null
              ..['bestScore'] = null
              ..['worstScore'] = null
              ..['holdDurationSeconds'] = 30.0
              ..['bestHoldSeconds'] = 20.0;

        final holdResponse = await ownerClient.setDocument(
          _sessionPath(ownerClient.uid!, 'hold_a'),
          holdData,
        );
        expect(
          holdResponse.statusCode,
          inInclusiveRange(200, 299),
          reason: holdResponse.body,
        );

        final rangeData =
            _validSessionData(ownerId: ownerClient.uid!, id: 'range_unscored')
              ..['totalReps'] = 0
              ..['validReps'] = 0
              ..['lowConfidenceReps'] = 0
              ..['invalidReps'] = 0
              ..['averageScore'] = null
              ..['bestScore'] = null
              ..['worstScore'] = null;

        final rangeResponse = await ownerClient.setDocument(
          _sessionPath(ownerClient.uid!, 'range_unscored'),
          rangeData,
        );
        expect(
          rangeResponse.statusCode,
          inInclusiveRange(200, 299),
          reason: rangeResponse.body,
        );
      },
    );

    test('owner can update existing session with null scores', () async {
      await _createSession(ownerClient);
      final updated =
          _validSessionData(ownerId: ownerClient.uid!, id: 'session_a')
            ..['averageScore'] = null
            ..['bestScore'] = null
            ..['worstScore'] = null;

      final response = await ownerClient.setDocument(
        _sessionPath(ownerClient.uid!, 'session_a'),
        updated,
      );

      expect(
        response.statusCode,
        inInclusiveRange(200, 299),
        reason: response.body,
      );
    });

    test(
      'out-of-range and non-numeric session scores remain rejected',
      () async {
        final tooHigh = _validSessionData(
          ownerId: ownerClient.uid!,
          id: 'score_high',
        )..['averageScore'] = 101;
        final negativeBest = _validSessionData(
          ownerId: ownerClient.uid!,
          id: 'score_neg',
        )..['bestScore'] = -1;
        final stringWorst = <String, Object?>{
          ..._validSessionData(ownerId: ownerClient.uid!, id: 'score_str'),
          'worstScore': '80',
        };

        final highResponse = await ownerClient.setDocument(
          _sessionPath(ownerClient.uid!, 'score_high'),
          tooHigh,
        );
        final negResponse = await ownerClient.setDocument(
          _sessionPath(ownerClient.uid!, 'score_neg'),
          negativeBest,
        );
        final strResponse = await ownerClient.setDocument(
          _sessionPath(ownerClient.uid!, 'score_str'),
          stringWorst,
        );

        expect(highResponse.statusCode, 403, reason: highResponse.body);
        expect(negResponse.statusCode, 403, reason: negResponse.body);
        expect(strResponse.statusCode, 403, reason: strResponse.body);
      },
    );

    test(
      'production-shaped session and reps succeed as separate writes',
      () async {
        const sessionId = 'session_production_shape';
        final ownerId = ownerClient.uid!;
        final writes = <({String path, Map<String, Object?> data})>[
          (
            path: _repPath(ownerId, sessionId, 'rep_0001'),
            data: _productionRepData(
              ownerId: ownerId,
              sessionId: sessionId,
              id: 'rep_0001',
              repIndex: 1,
              score: 76.93333333333334,
              durationSeconds: 5.945,
              descentMillis: 793,
              ascentMillis: 3753,
              tempoQuality: 'tooSlow',
              tempoReasons: const <String>['concentricTooSlow', 'totalTooSlow'],
              confidence: 0.9847243962512868,
            ),
          ),
          (
            path: _repPath(ownerId, sessionId, 'rep_0002'),
            data: _productionRepData(
              ownerId: ownerId,
              sessionId: sessionId,
              id: 'rep_0002',
              repIndex: 2,
              score: 90.8,
              durationSeconds: 2.7,
              descentMillis: 610,
              ascentMillis: 510,
              tempoQuality: 'tooFast',
              tempoReasons: const <String>['eccentricTooFast'],
              confidence: 0.9831849188658616,
            ),
          ),
          (
            path: _sessionPath(ownerId, sessionId),
            data: _productionSessionData(ownerId: ownerId, id: sessionId),
          ),
        ];

        for (final write in writes) {
          final response = await ownerClient.setDocument(
            write.path,
            write.data,
          );
          expect(
            response.statusCode,
            inInclusiveRange(200, 299),
            reason: '${write.path}: ${response.body}',
          );
        }
      },
    );

    test(
      'accepts boundary string lengths, offline-history, and skew timestamps on sessions',
      () async {
        final ownerId = ownerClient.uid!;
        final maxId = 's' * 128;
        final skewTime = DateTime.now().toUtc().add(const Duration(minutes: 4));
        final historicalStart = DateTime.utc(2020, 1, 1);

        final boundarySession = _validSessionData(ownerId: ownerId, id: maxId)
          ..['exerciseType'] = 'e' * 64
          ..['analysisKind'] = 'k' * 32
          ..['startedAt'] = historicalStart
          ..['endedAt'] = skewTime
          ..['createdAt'] = historicalStart
          ..['updatedAt'] = skewTime;

        final createResponse = await ownerClient.setDocument(
          _sessionPath(ownerId, maxId),
          boundarySession,
        );
        expect(
          createResponse.statusCode,
          inInclusiveRange(200, 299),
          reason: createResponse.body,
        );

        final updated = Map<String, Object?>.from(boundarySession)
          ..['exerciseType'] = 'standing_straight_leg_raise'
          ..['analysisKind'] = 'alternatingRep'
          ..['totalReps'] = 15
          ..['validReps'] = 13
          ..['updatedAt'] = skewTime.add(const Duration(seconds: 5));
        final updateResponse = await ownerClient.setDocument(
          _sessionPath(ownerId, maxId),
          updated,
        );
        expect(
          updateResponse.statusCode,
          inInclusiveRange(200, 299),
          reason: updateResponse.body,
        );
      },
    );

    test(
      'rejects oversized strings, empty strings, 10k lists, random update fields, and out-of-range timestamps on sessions',
      () async {
        final ownerId = ownerClient.uid!;
        final path = _sessionPath(ownerId, 'session_a');
        final future = DateTime.now().toUtc().add(const Duration(minutes: 10));
        final pre2020 = DateTime.utc(2019, 12, 31, 23, 59);

        final badCases = <String, ({String path, Map<String, Object?> data})>{
          'idOver128': (
            path: _sessionPath(ownerId, 's' * 129),
            data: _validSessionData(ownerId: ownerId, id: 's' * 129),
          ),
          'exerciseOver64': (
            path: path,
            data: _validSessionData(ownerId: ownerId, id: 'session_a')
              ..['exerciseType'] = 'e' * 65,
          ),
          'exerciseLong1000': (
            path: path,
            data: _validSessionData(ownerId: ownerId, id: 'session_a')
              ..['exerciseType'] = 'e' * 1000,
          ),
          'exerciseEmpty': (
            path: path,
            data: _validSessionData(ownerId: ownerId, id: 'session_a')
              ..['exerciseType'] = '',
          ),
          'analysisKindOver32': (
            path: path,
            data: _validSessionData(ownerId: ownerId, id: 'session_a')
              ..['analysisKind'] = 'k' * 33,
          ),
          'tenThousandList': (
            path: path,
            data: _validSessionData(ownerId: ownerId, id: 'session_a')
              ..['randomList'] = List<String>.filled(10000, 'squat'),
          ),
          'futureStartedAt': (
            path: path,
            data: _validSessionData(ownerId: ownerId, id: 'session_a')
              ..['startedAt'] = future
              ..['endedAt'] = future.add(const Duration(minutes: 1)),
          ),
          'futureCreatedAt': (
            path: path,
            data: _validSessionData(ownerId: ownerId, id: 'session_a')
              ..['createdAt'] = future
              ..['updatedAt'] = future,
          ),
          'pre2020StartedAt': (
            path: path,
            data: _validSessionData(ownerId: ownerId, id: 'session_a')
              ..['startedAt'] = pre2020,
          ),
          'pre2020CreatedAt': (
            path: path,
            data: _validSessionData(ownerId: ownerId, id: 'session_a')
              ..['createdAt'] = pre2020,
          ),
          'updatedBeforeCreated': (
            path: path,
            data: _validSessionData(ownerId: ownerId, id: 'session_a')
              ..['createdAt'] = DateTime.utc(2026, 1, 2)
              ..['updatedAt'] = DateTime.utc(2026, 1, 1),
          ),
        };

        for (final entry in badCases.entries) {
          final response = await ownerClient.setDocument(
            entry.value.path,
            entry.value.data,
          );
          expect(
            response.statusCode,
            403,
            reason: 'Expected session ${entry.key} to be rejected.',
          );
        }

        await _createSession(ownerClient);
        expect(
          (await ownerClient.setDocument(path, <String, Object?>{
            ..._validSessionData(ownerId: ownerId, id: 'session_a'),
            'randomField': 'unexpected',
          })).statusCode,
          403,
        );
      },
    );
  });

  group('Firestore goal security rules', skip: _emulatorSkipReason, () {
    late _RulesClient unauthenticatedClient;
    late _RulesClient ownerClient;
    late _RulesClient otherClient;

    setUp(() async {
      await _clearEmulators();
      unauthenticatedClient = const _RulesClient();
      ownerClient = await _RulesClient.signUp();
      otherClient = await _RulesClient.signUp();
    });

    test('owner can create and read a valid goal', () async {
      final path = _goalPath(ownerClient.uid!, 'weeklySessions');
      final write = await ownerClient.setDocument(
        path,
        _validGoalData(
          ownerId: ownerClient.uid!,
          type: 'weeklySessions',
          period: 'weekly',
          targetValue: 5,
        ),
      );
      final read = await ownerClient.getDocument(path);

      expect(write.statusCode, inInclusiveRange(200, 299), reason: write.body);
      expect(read.statusCode, 200, reason: read.body);
    });

    test('other and unauthenticated users cannot read a goal', () async {
      final path = _goalPath(ownerClient.uid!, 'weeklySessions');
      final write = await ownerClient.setDocument(
        path,
        _validGoalData(
          ownerId: ownerClient.uid!,
          type: 'weeklySessions',
          period: 'weekly',
          targetValue: 5,
        ),
      );
      expect(write.statusCode, inInclusiveRange(200, 299), reason: write.body);

      final otherRead = await otherClient.getDocument(path);
      final unauthenticatedRead = await unauthenticatedClient.getDocument(path);

      expect(otherRead.statusCode, 403, reason: otherRead.body);
      expect(
        unauthenticatedRead.statusCode,
        403,
        reason: unauthenticatedRead.body,
      );
    });

    test('goal document id and type must match', () async {
      final response = await ownerClient.setDocument(
        _goalPath(ownerClient.uid!, 'weeklySessions'),
        _validGoalData(
          ownerId: ownerClient.uid!,
          type: 'weeklyReps',
          period: 'weekly',
          targetValue: 100,
        ),
      );

      expect(response.statusCode, 403, reason: response.body);
    });

    test('goal period must match its type', () async {
      final response = await ownerClient.setDocument(
        _goalPath(ownerClient.uid!, 'averageScore'),
        _validGoalData(
          ownerId: ownerClient.uid!,
          type: 'averageScore',
          period: 'weekly',
          targetValue: 85,
        ),
      );

      expect(response.statusCode, 403, reason: response.body);
    });

    test('goal target must stay within the supported range', () async {
      final response = await ownerClient.setDocument(
        _goalPath(ownerClient.uid!, 'weeklySessions'),
        _validGoalData(
          ownerId: ownerClient.uid!,
          type: 'weeklySessions',
          period: 'weekly',
          targetValue: 50,
        ),
      );

      expect(response.statusCode, 403, reason: response.body);
    });

    test('weekly goals reject fractional targets', () async {
      final response = await ownerClient.setDocument(
        _goalPath(ownerClient.uid!, 'weeklySessions'),
        _validGoalData(
          ownerId: ownerClient.uid!,
          type: 'weeklySessions',
          period: 'weekly',
          targetValue: 2.5,
        ),
      );

      expect(response.statusCode, 403, reason: response.body);
    });

    test('goal updatedAt cannot move backwards', () async {
      final path = _goalPath(ownerClient.uid!, 'weeklySessions');
      final createdAt = DateTime.utc(2026, 8, 5, 10);
      final firstWrite = await ownerClient.setDocument(path, <String, Object?>{
        ..._validGoalData(
          ownerId: ownerClient.uid!,
          type: 'weeklySessions',
          period: 'weekly',
          targetValue: 5,
        ),
        'createdAt': createdAt,
        'updatedAt': DateTime.utc(2026, 8, 5, 12),
      });
      expect(
        firstWrite.statusCode,
        inInclusiveRange(200, 299),
        reason: firstWrite.body,
      );

      final rollback = await ownerClient.setDocument(path, <String, Object?>{
        ..._validGoalData(
          ownerId: ownerClient.uid!,
          type: 'weeklySessions',
          period: 'weekly',
          targetValue: 6,
        ),
        'createdAt': createdAt,
        'updatedAt': DateTime.utc(2026, 8, 5, 11),
      });

      expect(rollback.statusCode, 403, reason: rollback.body);
    });

    test('goal owner cannot be changed by another user', () async {
      final response = await ownerClient.setDocument(
        _goalPath(ownerClient.uid!, 'weeklySessions'),
        _validGoalData(
          ownerId: otherClient.uid!,
          type: 'weeklySessions',
          period: 'weekly',
          targetValue: 5,
        ),
      );

      expect(response.statusCode, 403, reason: response.body);
    });
  });

  group('Firestore rep security rules', skip: _emulatorSkipReason, () {
    late _RulesClient ownerClient;
    late _RulesClient otherClient;

    setUp(() async {
      await _clearEmulators();
      ownerClient = await _RulesClient.signUp();
      otherClient = await _RulesClient.signUp();
      await _createSession(ownerClient);
    });

    test('owner can create rep under own session', () async {
      final response = await ownerClient.setDocument(
        _repPath(ownerClient.uid!, 'session_a', 'rep_0001'),
        _validRepData(
          ownerId: ownerClient.uid!,
          sessionId: 'session_a',
          id: 'rep_0001',
        ),
      );

      expect(
        response.statusCode,
        inInclusiveRange(200, 299),
        reason: response.body,
      );
    });

    test('owner can create rep with tempo coaching fields', () async {
      final data =
          _validRepData(
            ownerId: ownerClient.uid!,
            sessionId: 'session_a',
            id: 'rep_0001',
          )..addAll(<String, Object?>{
            'tempoMeasurementStatus': 'eligible',
            'tempoMeasurementIssues': const <String>[],
            'tempoQuality': 'tooFast',
            'tempoSeverity': 'mild',
            'tempoReasons': const <String>['eccentricTooFast'],
            'tempoIncludedInScore': true,
            'tempoTotalMillis': 1160,
          });

      final response = await ownerClient.setDocument(
        _repPath(ownerClient.uid!, 'session_a', 'rep_0001'),
        data,
      );

      expect(
        response.statusCode,
        inInclusiveRange(200, 299),
        reason: response.body,
      );
    });

    test(
      'owner can create rep with measurement confidence breakdown',
      () async {
        final data =
            _validRepData(
              ownerId: ownerClient.uid!,
              sessionId: 'session_a',
              id: 'rep_0001',
            )..addAll(<String, Object?>{
              'measurementConfidence': _validMeasurementConfidenceData(),
              'confidence': 0.89,
            });

        final response = await ownerClient.setDocument(
          _repPath(ownerClient.uid!, 'session_a', 'rep_0001'),
          data,
        );

        expect(
          response.statusCode,
          inInclusiveRange(200, 299),
          reason: response.body,
        );
      },
    );

    test('unknown measurement confidence remains writable', () async {
      final data =
          _validRepData(
            ownerId: ownerClient.uid!,
            sessionId: 'session_a',
            id: 'rep_0001',
          )..addAll(<String, Object?>{
            'measurementConfidence': <String, Object?>{
              'landmarkLikelihood': 0.99,
              'signalAvailability': 1.0,
              'geometryPlausibility': 1.0,
              'temporalContinuity': null,
              'combined': null,
              'issues': const <String>['temporal_history_unavailable'],
            },
            'confidence': null,
          });

      final response = await ownerClient.setDocument(
        _repPath(ownerClient.uid!, 'session_a', 'rep_0001'),
        data,
      );

      expect(
        response.statusCode,
        inInclusiveRange(200, 299),
        reason: response.body,
      );
    });

    test('measurement confidence scalar mismatch is rejected', () async {
      final data =
          _validRepData(
            ownerId: ownerClient.uid!,
            sessionId: 'session_a',
            id: 'rep_0001',
          )..addAll(<String, Object?>{
            'measurementConfidence': _validMeasurementConfidenceData(),
            'confidence': 0.5,
          });

      final response = await ownerClient.setDocument(
        _repPath(ownerClient.uid!, 'session_a', 'rep_0001'),
        data,
      );

      expect(response.statusCode, 403, reason: response.body);
    });

    test('out-of-range measurement confidence component is rejected', () async {
      final breakdown = _validMeasurementConfidenceData()
        ..['temporalContinuity'] = 1.2;
      final data =
          _validRepData(
            ownerId: ownerClient.uid!,
            sessionId: 'session_a',
            id: 'rep_0001',
          )..addAll(<String, Object?>{
            'measurementConfidence': breakdown,
            'confidence': 0.89,
          });

      final response = await ownerClient.setDocument(
        _repPath(ownerClient.uid!, 'session_a', 'rep_0001'),
        data,
      );

      expect(response.statusCode, 403, reason: response.body);
    });

    test('unknown measurement confidence field is rejected', () async {
      final breakdown = _validMeasurementConfidenceData()
        ..['unexpected'] = true;
      final data =
          _validRepData(
            ownerId: ownerClient.uid!,
            sessionId: 'session_a',
            id: 'rep_0001',
          )..addAll(<String, Object?>{
            'measurementConfidence': breakdown,
            'confidence': 0.89,
          });

      final response = await ownerClient.setDocument(
        _repPath(ownerClient.uid!, 'session_a', 'rep_0001'),
        data,
      );

      expect(response.statusCode, 403, reason: response.body);
    });

    test('unknown measurement confidence issue is rejected', () async {
      final breakdown = _validMeasurementConfidenceData()
        ..['issues'] = const <String>['made_up_issue'];
      final data =
          _validRepData(
            ownerId: ownerClient.uid!,
            sessionId: 'session_a',
            id: 'rep_0001',
          )..addAll(<String, Object?>{
            'measurementConfidence': breakdown,
            'confidence': 0.89,
          });

      final response = await ownerClient.setDocument(
        _repPath(ownerClient.uid!, 'session_a', 'rep_0001'),
        data,
      );

      expect(response.statusCode, 403, reason: response.body);
    });

    test('invalid tempo enum value is rejected', () async {
      final data = _validRepData(
        ownerId: ownerClient.uid!,
        sessionId: 'session_a',
        id: 'rep_0001',
      )..['tempoQuality'] = 'warpSpeed';

      final response = await ownerClient.setDocument(
        _repPath(ownerClient.uid!, 'session_a', 'rep_0001'),
        data,
      );

      expect(response.statusCode, 403, reason: response.body);
    });

    test('owner can read own rep', () async {
      await _createRep(ownerClient);

      final response = await ownerClient.getDocument(
        _repPath(ownerClient.uid!, 'session_a', 'rep_0001'),
      );

      expect(response.statusCode, 200, reason: response.body);
    });

    test('other user cannot read rep', () async {
      await _createRep(ownerClient);

      final response = await otherClient.getDocument(
        _repPath(ownerClient.uid!, 'session_a', 'rep_0001'),
      );

      expect(response.statusCode, 403, reason: response.body);
    });

    test('owner cannot create rep with mismatched ownerId', () async {
      final response = await ownerClient.setDocument(
        _repPath(ownerClient.uid!, 'session_a', 'rep_0001'),
        _validRepData(
          ownerId: otherClient.uid!,
          sessionId: 'session_a',
          id: 'rep_0001',
        ),
      );

      expect(response.statusCode, 403, reason: response.body);
    });

    test('owner cannot create rep with mismatched sessionId', () async {
      final response = await ownerClient.setDocument(
        _repPath(ownerClient.uid!, 'session_a', 'rep_0001'),
        _validRepData(
          ownerId: ownerClient.uid!,
          sessionId: 'session_b',
          id: 'rep_0001',
        ),
      );

      expect(response.statusCode, 403, reason: response.body);
    });

    test('owner cannot create rep with mismatched id', () async {
      final response = await ownerClient.setDocument(
        _repPath(ownerClient.uid!, 'session_a', 'rep_0001'),
        _validRepData(
          ownerId: ownerClient.uid!,
          sessionId: 'session_a',
          id: 'rep_9999',
        ),
      );

      expect(response.statusCode, 403, reason: response.body);
    });

    test('unknown extra rep field is rejected', () async {
      final response = await ownerClient.setDocument(
        _repPath(ownerClient.uid!, 'session_a', 'rep_0001'),
        <String, Object?>{
          ..._validRepData(
            ownerId: ownerClient.uid!,
            sessionId: 'session_a',
            id: 'rep_0001',
          ),
          'unexpectedField': 'nope',
        },
      );

      expect(response.statusCode, 403, reason: response.body);
    });

    test('negative repIndex is rejected', () async {
      final response = await ownerClient.setDocument(
        _repPath(ownerClient.uid!, 'session_a', 'rep_0001'),
        _validRepData(
          ownerId: ownerClient.uid!,
          sessionId: 'session_a',
          id: 'rep_0001',
          repIndex: -1,
        ),
      );

      expect(response.statusCode, 403, reason: response.body);
    });

    test('negative durationSeconds is rejected', () async {
      final response = await ownerClient.setDocument(
        _repPath(ownerClient.uid!, 'session_a', 'rep_0001'),
        _validRepData(
          ownerId: ownerClient.uid!,
          sessionId: 'session_a',
          id: 'rep_0001',
          durationSeconds: -1.0,
        ),
      );

      expect(response.statusCode, 403, reason: response.body);
    });

    test('score below 0 or above 100 is rejected', () async {
      final belowRangeResponse = await ownerClient.setDocument(
        _repPath(ownerClient.uid!, 'session_a', 'rep_0001'),
        _validRepData(
          ownerId: ownerClient.uid!,
          sessionId: 'session_a',
          id: 'rep_0001',
          score: -0.1,
        ),
      );
      final aboveRangeResponse = await ownerClient.setDocument(
        _repPath(ownerClient.uid!, 'session_a', 'rep_0002'),
        _validRepData(
          ownerId: ownerClient.uid!,
          sessionId: 'session_a',
          id: 'rep_0002',
          repIndex: 2,
          score: 101.0,
        ),
      );

      expect(
        belowRangeResponse.statusCode,
        403,
        reason: belowRangeResponse.body,
      );
      expect(
        aboveRangeResponse.statusCode,
        403,
        reason: aboveRangeResponse.body,
      );
    });

    test(
      'accepts exact boundary list sizes, string lengths, and timestamps on reps',
      () async {
        final ownerId = ownerClient.uid!;
        final maxSessionId = 's' * 128;
        final sessionResponse = await ownerClient.setDocument(
          _sessionPath(ownerId, maxSessionId),
          _validSessionData(ownerId: ownerId, id: maxSessionId),
        );
        expect(
          sessionResponse.statusCode,
          inInclusiveRange(200, 299),
          reason: sessionResponse.body,
        );

        final maxRepId = 'r' * 64;
        final skewTime = DateTime.now().toUtc().add(const Duration(minutes: 4));
        final maxObservations = List<Map<String, Object?>>.generate(
          50,
          (_) => const <String, Object?>{
            'code': 'squat_torso_drift_observed',
            'type': 'torsoDrift',
            'severity': 'info',
          },
        );
        final boundaryRep =
            _validRepData(
              ownerId: ownerId,
              sessionId: maxSessionId,
              id: maxRepId,
            )..addAll(<String, Object?>{
              'exerciseType': 'e' * 64,
              'analysisKind': 'k' * 32,
              'validationStatus': 'v' * 32,
              'invalidReason': 'i' * 64,
              'selectedSide': 's' * 32,
              'feedback': 'f' * 500,
              'validationReasons': List<String>.filled(32, 'insufficientRom'),
              'tempoMeasurementIssues': List<String>.filled(
                32,
                'visibilityInterrupted',
              ),
              'tempoReasons': List<String>.filled(32, 'eccentricTooFast'),
              'techniqueObservations': maxObservations,
              'measurementConfidence': <String, Object?>{
                'landmarkLikelihood': 0.98,
                'signalAvailability': 1.0,
                'geometryPlausibility': 1.0,
                'temporalContinuity': 0.9,
                'combined': 0.9,
                'issues': List<String>.filled(32, 'temporal_discontinuity'),
              },
              'confidence': 0.9,
              'endedAt': skewTime,
              'createdAt': skewTime,
            });

        final response = await ownerClient.setDocument(
          _repPath(ownerId, maxSessionId, maxRepId),
          boundaryRep,
        );
        expect(
          response.statusCode,
          inInclusiveRange(200, 299),
          reason: response.body,
        );
      },
    );

    test(
      'rejects 10k lists, over-limit arrays, oversized strings, invalid timestamps, and random update fields on reps',
      () async {
        final ownerId = ownerClient.uid!;
        final path = _repPath(ownerId, 'session_a', 'rep_0001');
        final future = DateTime.now().toUtc().add(const Duration(minutes: 10));
        final pre2020 = DateTime.utc(2019, 12, 31, 23, 59);

        final badReps = <String, ({String path, Map<String, Object?> data})>{
          'tenKValidationReasons': (
            path: path,
            data: _validRepData(
              ownerId: ownerId,
              sessionId: 'session_a',
              id: 'rep_0001',
            )..['validationReasons'] = List<String>.filled(10000, 'r'),
          ),
          'over32ValidationReasons': (
            path: path,
            data: _validRepData(
              ownerId: ownerId,
              sessionId: 'session_a',
              id: 'rep_0001',
            )..['validationReasons'] = List<String>.filled(33, 'r'),
          ),
          'tenKTempoMeasurementIssues': (
            path: path,
            data: _validRepData(
              ownerId: ownerId,
              sessionId: 'session_a',
              id: 'rep_0001',
            )..['tempoMeasurementIssues'] = List<String>.filled(10000, 'i'),
          ),
          'over32TempoMeasurementIssues': (
            path: path,
            data: _validRepData(
              ownerId: ownerId,
              sessionId: 'session_a',
              id: 'rep_0001',
            )..['tempoMeasurementIssues'] = List<String>.filled(33, 'i'),
          ),
          'tenKTempoReasons': (
            path: path,
            data: _validRepData(
              ownerId: ownerId,
              sessionId: 'session_a',
              id: 'rep_0001',
            )..['tempoReasons'] = List<String>.filled(10000, 'r'),
          ),
          'over32TempoReasons': (
            path: path,
            data: _validRepData(
              ownerId: ownerId,
              sessionId: 'session_a',
              id: 'rep_0001',
            )..['tempoReasons'] = List<String>.filled(33, 'r'),
          ),
          'tenKTechniqueObservations': (
            path: path,
            data:
                _validRepData(
                    ownerId: ownerId,
                    sessionId: 'session_a',
                    id: 'rep_0001',
                  )
                  ..['techniqueObservations'] =
                      List<Map<String, Object?>>.filled(
                        10000,
                        const <String, Object?>{'code': 'x'},
                      ),
          ),
          'over50TechniqueObservations': (
            path: path,
            data:
                _validRepData(
                    ownerId: ownerId,
                    sessionId: 'session_a',
                    id: 'rep_0001',
                  )
                  ..['techniqueObservations'] =
                      List<Map<String, Object?>>.filled(
                        51,
                        const <String, Object?>{'code': 'x'},
                      ),
          ),
          'tenKMeasurementIssues': (
            path: path,
            data:
                _validRepData(
                  ownerId: ownerId,
                  sessionId: 'session_a',
                  id: 'rep_0001',
                )..addAll(<String, Object?>{
                  'measurementConfidence': <String, Object?>{
                    'landmarkLikelihood': 0.98,
                    'signalAvailability': 1.0,
                    'geometryPlausibility': 1.0,
                    'temporalContinuity': 0.76,
                    'combined': 0.89,
                    'issues': List<String>.filled(
                      10000,
                      'temporal_discontinuity',
                    ),
                  },
                  'confidence': 0.89,
                }),
          ),
          'over32MeasurementIssues': (
            path: path,
            data:
                _validRepData(
                  ownerId: ownerId,
                  sessionId: 'session_a',
                  id: 'rep_0001',
                )..addAll(<String, Object?>{
                  'measurementConfidence': <String, Object?>{
                    'landmarkLikelihood': 0.98,
                    'signalAvailability': 1.0,
                    'geometryPlausibility': 1.0,
                    'temporalContinuity': 0.76,
                    'combined': 0.89,
                    'issues': List<String>.filled(33, 'temporal_discontinuity'),
                  },
                  'confidence': 0.89,
                }),
          ),
          'repIdOver64': (
            path: _repPath(ownerId, 'session_a', 'r' * 65),
            data: _validRepData(
              ownerId: ownerId,
              sessionId: 'session_a',
              id: 'r' * 65,
            ),
          ),
          'exerciseOver64': (
            path: path,
            data: _validRepData(
              ownerId: ownerId,
              sessionId: 'session_a',
              id: 'rep_0001',
            )..['exerciseType'] = 'e' * 65,
          ),
          'analysisKindOver32': (
            path: path,
            data: _validRepData(
              ownerId: ownerId,
              sessionId: 'session_a',
              id: 'rep_0001',
            )..['analysisKind'] = 'k' * 33,
          ),
          'validationStatusOver32': (
            path: path,
            data: _validRepData(
              ownerId: ownerId,
              sessionId: 'session_a',
              id: 'rep_0001',
            )..['validationStatus'] = 'v' * 33,
          ),
          'invalidReasonOver64': (
            path: path,
            data: _validRepData(
              ownerId: ownerId,
              sessionId: 'session_a',
              id: 'rep_0001',
            )..['invalidReason'] = 'i' * 65,
          ),
          'selectedSideOver32': (
            path: path,
            data: _validRepData(
              ownerId: ownerId,
              sessionId: 'session_a',
              id: 'rep_0001',
            )..['selectedSide'] = 's' * 33,
          ),
          'feedbackOver500': (
            path: path,
            data: _validRepData(
              ownerId: ownerId,
              sessionId: 'session_a',
              id: 'rep_0001',
            )..['feedback'] = 'f' * 501,
          ),
          'feedbackLong2000': (
            path: path,
            data: _validRepData(
              ownerId: ownerId,
              sessionId: 'session_a',
              id: 'rep_0001',
            )..['feedback'] = 'f' * 2000,
          ),
          'futureCreatedAt': (
            path: path,
            data: _validRepData(
              ownerId: ownerId,
              sessionId: 'session_a',
              id: 'rep_0001',
            )..['createdAt'] = future,
          ),
          'futureEndedAt': (
            path: path,
            data:
                _validRepData(
                    ownerId: ownerId,
                    sessionId: 'session_a',
                    id: 'rep_0001',
                  )
                  ..['endedAt'] = future
                  ..['createdAt'] = future,
          ),
          'pre2020CreatedAt': (
            path: path,
            data:
                _validRepData(
                    ownerId: ownerId,
                    sessionId: 'session_a',
                    id: 'rep_0001',
                  )
                  ..['endedAt'] = pre2020
                  ..['createdAt'] = pre2020,
          ),
          'createdBeforeEndedAt': (
            path: path,
            data:
                _validRepData(
                    ownerId: ownerId,
                    sessionId: 'session_a',
                    id: 'rep_0001',
                  )
                  ..['endedAt'] = DateTime.utc(2026, 1, 2)
                  ..['createdAt'] = DateTime.utc(2026, 1, 1),
          ),
        };

        for (final entry in badReps.entries) {
          final response = await ownerClient.setDocument(
            entry.value.path,
            entry.value.data,
          );
          expect(
            response.statusCode,
            403,
            reason: 'Expected rep ${entry.key} to be rejected.',
          );
        }

        await _createRep(ownerClient);
        expect(
          (await ownerClient.setDocument(path, <String, Object?>{
            ..._validRepData(
              ownerId: ownerId,
              sessionId: 'session_a',
              id: 'rep_0001',
            ),
            'randomExtraField': true,
          })).statusCode,
          403,
        );
      },
    );
  });

  group('Firestore challenge progress security rules', skip: _emulatorSkipReason, () {
    late _RulesClient unauthenticatedClient;
    late _RulesClient ownerClient;
    late _RulesClient otherClient;

    setUp(() async {
      await _clearEmulators();
      unauthenticatedClient = const _RulesClient();
      ownerClient = await _RulesClient.signUp();
      otherClient = await _RulesClient.signUp();
    });

    test('owner can write and read contribution and activity day', () async {
      final ownerId = ownerClient.uid!;
      final contributionResponse = await ownerClient.setDocument(
        _progressContributionPath(ownerId, 'session_a'),
        _validProgressContributionData(
          ownerId: ownerId,
          sessionId: 'session_a',
        ),
      );
      final activityDayResponse = await ownerClient.setDocument(
        _activityDayPath(ownerId, '2026-08-07'),
        _validActivityDayData(ownerId: ownerId),
      );

      expect(
        contributionResponse.statusCode,
        inInclusiveRange(200, 299),
        reason: contributionResponse.body,
      );
      expect(
        activityDayResponse.statusCode,
        inInclusiveRange(200, 299),
        reason: activityDayResponse.body,
      );
      expect(
        (await ownerClient.getDocument(
          _progressContributionPath(ownerId, 'session_a'),
        )).statusCode,
        200,
      );
      expect(
        (await ownerClient.getDocument(
          _activityDayPath(ownerId, '2026-08-07'),
        )).statusCode,
        200,
      );
    });

    test('other and unauthenticated users cannot read progress', () async {
      final ownerId = ownerClient.uid!;
      await ownerClient.setDocument(
        _progressContributionPath(ownerId, 'session_a'),
        _validProgressContributionData(
          ownerId: ownerId,
          sessionId: 'session_a',
        ),
      );

      expect(
        (await otherClient.getDocument(
          _progressContributionPath(ownerId, 'session_a'),
        )).statusCode,
        403,
      );
      expect(
        (await unauthenticatedClient.getDocument(
          _progressContributionPath(ownerId, 'session_a'),
        )).statusCode,
        403,
      );
    });

    test('contribution owner and document id must match the path', () async {
      final ownerId = ownerClient.uid!;
      final wrongOwner = await ownerClient.setDocument(
        _progressContributionPath(ownerId, 'session_a'),
        _validProgressContributionData(
          ownerId: otherClient.uid!,
          sessionId: 'session_a',
        ),
      );
      final wrongId = await ownerClient.setDocument(
        _progressContributionPath(ownerId, 'session_a'),
        _validProgressContributionData(
          ownerId: ownerId,
          sessionId: 'session_b',
        ),
      );

      expect(wrongOwner.statusCode, 403, reason: wrongOwner.body);
      expect(wrongId.statusCode, 403, reason: wrongId.body);
    });

    test(
      'rep contributions reject fractional values and hold exercises',
      () async {
        final ownerId = ownerClient.uid!;
        final fractional = _validProgressContributionData(
          ownerId: ownerId,
          sessionId: 'session_a',
        )..['value'] = 10.5;
        final wrongMetric =
            _validProgressContributionData(
                ownerId: ownerId,
                sessionId: 'session_b',
              )
              ..['exerciseType'] = 'plank'
              ..['challengeId'] = 'plank_volume';

        expect(
          (await ownerClient.setDocument(
            _progressContributionPath(ownerId, 'session_a'),
            fractional,
          )).statusCode,
          403,
        );
        expect(
          (await ownerClient.setDocument(
            _progressContributionPath(ownerId, 'session_b'),
            wrongMetric,
          )).statusCode,
          403,
        );
      },
    );

    test('activity day rejects malformed aggregates', () async {
      final ownerId = ownerClient.uid!;
      final negative = _validActivityDayData(ownerId: ownerId)
        ..['validRepsByExercise'] = <String, Object?>{'push_up': -1};
      final unknownExercise = _validActivityDayData(ownerId: ownerId)
        ..['validRepsByExercise'] = <String, Object?>{'burpee': 10}
        ..['exerciseTypes'] = <String>['burpee'];

      expect(
        (await ownerClient.setDocument(
          _activityDayPath(ownerId, '2026-08-07'),
          negative,
        )).statusCode,
        403,
      );
      expect(
        (await ownerClient.setDocument(
          _activityDayPath(ownerId, '2026-08-07'),
          unknownExercise,
        )).statusCode,
        403,
      );
    });

    test(
      'accepts boundary sizes, 34-exercise activity day, skew timestamps, and monotonic updates',
      () async {
        final ownerId = ownerClient.uid!;
        final maxSessionId = 'c' * 128;
        final skewCreated = DateTime.now().toUtc().add(
          const Duration(minutes: 4),
        );
        final skewUpdated = skewCreated.add(const Duration(seconds: 5));
        final contributionPath = _progressContributionPath(
          ownerId,
          maxSessionId,
        );
        final boundaryContribution = <String, Object?>{
          'id': maxSessionId,
          'ownerId': ownerId,
          'challengeId': 'standing_straight_leg_raise_volume',
          'catalogVersion': 1,
          'exerciseType': 'standing_straight_leg_raise',
          'metric': 'validRepetitions',
          'evidenceQuality': 'high',
          'value': 18,
          'endedAt': DateTime.utc(2020, 1, 1),
          'timezoneOffsetMinutes': 180,
          'localDate': '2020-01-01',
          'createdAt': skewCreated,
          'updatedAt': skewCreated,
        };

        final contributionCreate = await ownerClient.setDocument(
          contributionPath,
          boundaryContribution,
        );
        expect(
          contributionCreate.statusCode,
          inInclusiveRange(200, 299),
          reason: contributionCreate.body,
        );
        final contributionUpdate = await ownerClient.setDocument(
          contributionPath,
          <String, Object?>{
            ...boundaryContribution,
            'value': 24,
            'updatedAt': skewUpdated,
          },
        );
        expect(
          contributionUpdate.statusCode,
          inInclusiveRange(200, 299),
          reason: contributionUpdate.body,
        );

        final fullActivityDay = _fullCatalogActivityDayData(
          ownerId: ownerId,
          localDate: '2026-08-07',
          createdAt: skewCreated,
          updatedAt: skewCreated,
        );
        final dayPath = _activityDayPath(ownerId, '2026-08-07');
        final dayCreate = await ownerClient.setDocument(
          dayPath,
          fullActivityDay,
        );
        expect(
          dayCreate.statusCode,
          inInclusiveRange(200, 299),
          reason: dayCreate.body,
        );

        final dayUpdate = await ownerClient.setDocument(
          dayPath,
          <String, Object?>{
            ...fullActivityDay,
            'trustedSessionCount': 35,
            'updatedAt': skewUpdated,
          },
        );
        expect(
          dayUpdate.statusCode,
          inInclusiveRange(200, 299),
          reason: dayUpdate.body,
        );
      },
    );

    test(
      'rejects 10k lists, oversized strings, random fields, and invalid timestamps on progressContributions',
      () async {
        final ownerId = ownerClient.uid!;
        final path = _progressContributionPath(ownerId, 'session_a');
        final future = DateTime.now().toUtc().add(const Duration(minutes: 10));
        final pre2020 = DateTime.utc(2019, 12, 31, 23, 59);

        final badContributions =
            <String, ({String path, Map<String, Object?> data})>{
              'tenKList': (
                path: path,
                data: _validProgressContributionData(
                  ownerId: ownerId,
                  sessionId: 'session_a',
                )..['items'] = List<String>.filled(10000, 'push_up'),
              ),
              'idOver128': (
                path: _progressContributionPath(ownerId, 'p' * 129),
                data: _validProgressContributionData(
                  ownerId: ownerId,
                  sessionId: 'p' * 129,
                ),
              ),
              'longChallengeId': (
                path: path,
                data: _validProgressContributionData(
                  ownerId: ownerId,
                  sessionId: 'session_a',
                )..['challengeId'] = 'c' * 1000,
              ),
              'longLocalDate': (
                path: path,
                data: _validProgressContributionData(
                  ownerId: ownerId,
                  sessionId: 'session_a',
                )..['localDate'] = '2026-08-07' * 20,
              ),
              'futureEndedAt': (
                path: path,
                data: _validProgressContributionData(
                  ownerId: ownerId,
                  sessionId: 'session_a',
                )..['endedAt'] = future,
              ),
              'futureCreatedAt': (
                path: path,
                data:
                    _validProgressContributionData(
                        ownerId: ownerId,
                        sessionId: 'session_a',
                      )
                      ..['createdAt'] = future
                      ..['updatedAt'] = future,
              ),
              'pre2020EndedAt': (
                path: path,
                data: _validProgressContributionData(
                  ownerId: ownerId,
                  sessionId: 'session_a',
                )..['endedAt'] = pre2020,
              ),
              'pre2020CreatedAt': (
                path: path,
                data: _validProgressContributionData(
                  ownerId: ownerId,
                  sessionId: 'session_a',
                )..['createdAt'] = pre2020,
              ),
              'randomFieldCreate': (
                path: path,
                data: _validProgressContributionData(
                  ownerId: ownerId,
                  sessionId: 'session_a',
                )..['randomField'] = 'unexpected',
              ),
            };

        for (final entry in badContributions.entries) {
          final response = await ownerClient.setDocument(
            entry.value.path,
            entry.value.data,
          );
          expect(
            response.statusCode,
            403,
            reason: 'Expected contribution ${entry.key} to be rejected.',
          );
        }

        final valid = _validProgressContributionData(
          ownerId: ownerId,
          sessionId: 'session_a',
        );
        expect(
          (await ownerClient.setDocument(path, valid)).statusCode,
          inInclusiveRange(200, 299),
        );
        expect(
          (await ownerClient.setDocument(path, <String, Object?>{
            ...valid,
            'updatedAt': DateTime.utc(2026, 8, 6, 20),
          })).statusCode,
          403,
        );
        expect(
          (await ownerClient.setDocument(path, <String, Object?>{
            ...valid,
            'randomField': 'unexpected',
          })).statusCode,
          403,
        );
      },
    );

    test(
      'rejects 10k lists, >34 exercises, oversized strings, random fields, and invalid timestamps on activityDays',
      () async {
        final ownerId = ownerClient.uid!;
        final path = _activityDayPath(ownerId, '2026-08-07');
        final future = DateTime.now().toUtc().add(const Duration(minutes: 10));
        final pre2020 = DateTime.utc(2019, 12, 31, 23, 59);

        final badDays = <String, ({String path, Map<String, Object?> data})>{
          'tenKExerciseList': (
            path: path,
            data: _validActivityDayData(ownerId: ownerId)
              ..['trustedSessionCount'] = 10000
              ..['exerciseTypes'] = List<String>.filled(10000, 'push_up'),
          ),
          'over34ExerciseList': (
            path: path,
            data: _validActivityDayData(ownerId: ownerId)
              ..['trustedSessionCount'] = 35
              ..['exerciseTypes'] = List<String>.filled(35, 'push_up'),
          ),
          'longLocalDate': (
            path: _activityDayPath(ownerId, '2026-08-07${'0' * 200}'),
            data: _validActivityDayData(ownerId: ownerId)
              ..['id'] = '2026-08-07${'0' * 200}'
              ..['localDate'] = '2026-08-07${'0' * 200}',
          ),
          'futureCreatedAt': (
            path: path,
            data: _validActivityDayData(ownerId: ownerId)
              ..['createdAt'] = future
              ..['updatedAt'] = future,
          ),
          'futureUpdatedAt': (
            path: path,
            data: _validActivityDayData(ownerId: ownerId)
              ..['updatedAt'] = future,
          ),
          'pre2020CreatedAt': (
            path: path,
            data: _validActivityDayData(ownerId: ownerId)
              ..['createdAt'] = pre2020,
          ),
          'randomFieldCreate': (
            path: path,
            data: _validActivityDayData(ownerId: ownerId)
              ..['randomField'] = 'unexpected',
          ),
        };

        for (final entry in badDays.entries) {
          final response = await ownerClient.setDocument(
            entry.value.path,
            entry.value.data,
          );
          expect(
            response.statusCode,
            403,
            reason: 'Expected activityDay ${entry.key} to be rejected.',
          );
        }

        final valid = _validActivityDayData(ownerId: ownerId);
        expect(
          (await ownerClient.setDocument(path, valid)).statusCode,
          inInclusiveRange(200, 299),
        );
        expect(
          (await ownerClient.setDocument(path, <String, Object?>{
            ...valid,
            'updatedAt': DateTime.utc(2026, 8, 6, 20),
          })).statusCode,
          403,
        );
        expect(
          (await ownerClient.setDocument(path, <String, Object?>{
            ...valid,
            'randomField': 'unexpected',
          })).statusCode,
          403,
        );
      },
    );
  });

  group(
    'Firestore achievement event security rules',
    skip: _emulatorSkipReason,
    () {
      late _RulesClient unauthenticatedClient;
      late _RulesClient ownerClient;
      late _RulesClient otherClient;

      setUp(() async {
        await _clearEmulators();
        unauthenticatedClient = const _RulesClient();
        ownerClient = await _RulesClient.signUp();
        otherClient = await _RulesClient.signUp();
      });

      test('owner can create and read deterministic guide event', () async {
        final ownerId = ownerClient.uid!;
        final eventId = 'guide-step:1';
        final path = _achievementEventPath(ownerId, eventId);
        final data = _validAchievementEventData(
          ownerId: ownerId,
          eventId: eventId,
          type: 'guideStepOpened',
          subjectId: '1',
        );

        final create = await ownerClient.setDocument(path, data);
        final read = await ownerClient.getDocument(path);

        expect(
          create.statusCode,
          inInclusiveRange(200, 299),
          reason: create.body,
        );
        expect(read.statusCode, 200, reason: read.body);
      });

      test('other and unauthenticated users cannot access events', () async {
        final ownerId = ownerClient.uid!;
        final eventId = 'guide-step:1';
        final path = _achievementEventPath(ownerId, eventId);
        final data = _validAchievementEventData(
          ownerId: ownerId,
          eventId: eventId,
          type: 'guideStepOpened',
          subjectId: '1',
        );
        await ownerClient.setDocument(path, data);

        expect((await otherClient.getDocument(path)).statusCode, 403);
        expect((await unauthenticatedClient.getDocument(path)).statusCode, 403);
        expect((await otherClient.setDocument(path, data)).statusCode, 403);
      });

      test(
        'event id and type must match their deterministic subject',
        () async {
          final ownerId = ownerClient.uid!;
          final wrongGuide = _validAchievementEventData(
            ownerId: ownerId,
            eventId: 'guide-step:1',
            type: 'guideStepOpened',
            subjectId: '2',
          );
          final wrongPlan = _validAchievementEventData(
            ownerId: ownerId,
            eventId: 'planned-workout:run-a',
            type: 'controlledTempoSession',
            subjectId: 'run-a',
          );

          expect(
            (await ownerClient.setDocument(
              _achievementEventPath(ownerId, 'guide-step:1'),
              wrongGuide,
            )).statusCode,
            403,
          );
          expect(
            (await ownerClient.setDocument(
              _achievementEventPath(ownerId, 'planned-workout:run-a'),
              wrongPlan,
            )).statusCode,
            403,
          );
        },
      );

      test('event timezone and local date shape are validated', () async {
        final ownerId = ownerClient.uid!;
        final eventId = 'controlled-tempo:session-a';
        final badOffset = _validAchievementEventData(
          ownerId: ownerId,
          eventId: eventId,
          type: 'controlledTempoSession',
          subjectId: 'session-a',
        )..['timezoneOffsetMinutes'] = -841;
        final badDate = _validAchievementEventData(
          ownerId: ownerId,
          eventId: 'controlled-tempo:session-b',
          type: 'controlledTempoSession',
          subjectId: 'session-b',
        )..['localDate'] = '07-08-2026';

        expect(
          (await ownerClient.setDocument(
            _achievementEventPath(ownerId, eventId),
            badOffset,
          )).statusCode,
          403,
        );
        expect(
          (await ownerClient.setDocument(
            _achievementEventPath(ownerId, 'controlled-tempo:session-b'),
            badDate,
          )).statusCode,
          403,
        );
      });

      test('achievement events are immutable once written', () async {
        final ownerId = ownerClient.uid!;
        final eventId = 'planned-workout:run-a';
        final path = _achievementEventPath(ownerId, eventId);
        final data = _validAchievementEventData(
          ownerId: ownerId,
          eventId: eventId,
          type: 'plannedWorkoutCompleted',
          subjectId: 'run-a',
        );
        expect(
          (await ownerClient.setDocument(path, data)).statusCode,
          inInclusiveRange(200, 299),
        );

        final changed = Map<String, Object?>.from(data)
          ..['createdAt'] = DateTime.utc(2026, 8, 7, 9);
        expect((await ownerClient.setDocument(path, changed)).statusCode, 403);
        expect((await ownerClient.deleteDocument(path)).statusCode, 403);
      });
    },
  );

  group('Firestore reward ledger security rules', skip: _emulatorSkipReason, () {
    late _RulesClient unauthenticatedClient;
    late _RulesClient ownerClient;
    late _RulesClient otherClient;

    setUp(() async {
      await _clearEmulators();
      unauthenticatedClient = const _RulesClient();
      ownerClient = await _RulesClient.signUp();
      otherClient = await _RulesClient.signUp();
    });

    test('owner can create and read one deterministic medal reward', () async {
      final ownerId = ownerClient.uid!;
      final rewardId = _dailyPushUpRewardId;
      final create = await ownerClient.setDocument(
        _rewardPath(ownerId, rewardId),
        _validChallengeMedalRewardData(ownerId: ownerId),
      );
      final read = await ownerClient.getDocument(
        _rewardPath(ownerId, rewardId),
      );

      expect(
        create.statusCode,
        inInclusiveRange(200, 299),
        reason: create.body,
      );
      expect(read.statusCode, 200, reason: read.body);
    });

    test('other and unauthenticated users cannot access rewards', () async {
      final ownerId = ownerClient.uid!;
      final path = _rewardPath(ownerId, _dailyPushUpRewardId);
      final data = _validChallengeMedalRewardData(ownerId: ownerId);
      await ownerClient.setDocument(path, data);

      expect((await otherClient.getDocument(path)).statusCode, 403);
      expect((await unauthenticatedClient.getDocument(path)).statusCode, 403);
      expect((await otherClient.setDocument(path, data)).statusCode, 403);
      expect(
        (await unauthenticatedClient.setDocument(path, data)).statusCode,
        403,
      );
    });

    test('reward owner, id, and backfill policy are enforced', () async {
      final ownerId = ownerClient.uid!;
      final wrongOwner = _validChallengeMedalRewardData(
        ownerId: otherClient.uid!,
      );
      final wrongId = _validChallengeMedalRewardData(ownerId: ownerId)
        ..['id'] = 'medal:push_up_volume:daily:2026-08-08';
      final backfilled = _validChallengeMedalRewardData(ownerId: ownerId)
        ..['isBackfilled'] = true;

      expect(
        (await ownerClient.setDocument(
          _rewardPath(ownerId, _dailyPushUpRewardId),
          wrongOwner,
        )).statusCode,
        403,
      );
      expect(
        (await ownerClient.setDocument(
          _rewardPath(ownerId, _dailyPushUpRewardId),
          wrongId,
        )).statusCode,
        403,
      );
      expect(
        (await ownerClient.setDocument(
          _rewardPath(ownerId, _dailyPushUpRewardId),
          backfilled,
        )).statusCode,
        403,
      );
    });

    test('tier timestamps must exactly match the highest medal', () async {
      final ownerId = ownerClient.uid!;
      final malformed = _validChallengeMedalRewardData(ownerId: ownerId)
        ..['highestTier'] = 'silver'
        ..['progressValueAtHighestTier'] = 20;
      final inconsistentProgress = _validChallengeMedalRewardData(
        ownerId: ownerId,
      )..['progressValueAtHighestTier'] = 5;

      final response = await ownerClient.setDocument(
        _rewardPath(ownerId, _dailyPushUpRewardId),
        malformed,
      );

      expect(response.statusCode, 403, reason: response.body);
      expect(
        (await ownerClient.setDocument(
          _rewardPath(ownerId, _dailyPushUpRewardId),
          inconsistentProgress,
        )).statusCode,
        403,
      );
    });

    test('a reward can only upgrade and keeps prior tier timestamps', () async {
      final ownerId = ownerClient.uid!;
      final bronze = _validChallengeMedalRewardData(ownerId: ownerId);
      expect(
        (await ownerClient.setDocument(
          _rewardPath(ownerId, _dailyPushUpRewardId),
          bronze,
        )).statusCode,
        inInclusiveRange(200, 299),
      );

      final silverAt = DateTime.utc(2026, 8, 7, 10);
      final silver = Map<String, Object?>.from(bronze)
        ..['highestTier'] = 'silver'
        ..['progressValueAtHighestTier'] = 20
        ..['tierEarnedAt'] = <String, Object?>{
          'bronze': DateTime.utc(2026, 8, 7, 8),
          'silver': silverAt,
        }
        ..['highestTierEarnedAt'] = silverAt
        ..['historyAt'] = silverAt
        ..['qualifyingEventId'] = 'session_b'
        ..['updatedAt'] = silverAt;
      final upgraded = await ownerClient.setDocument(
        _rewardPath(ownerId, _dailyPushUpRewardId),
        silver,
      );
      expect(
        upgraded.statusCode,
        inInclusiveRange(200, 299),
        reason: upgraded.body,
      );

      final sameTier = Map<String, Object?>.from(silver)
        ..['updatedAt'] = silverAt.add(const Duration(minutes: 1));
      expect(
        (await ownerClient.setDocument(
          _rewardPath(ownerId, _dailyPushUpRewardId),
          sameTier,
        )).statusCode,
        403,
      );

      final changedBronzeTimestamp = Map<String, Object?>.from(silver)
        ..['highestTier'] = 'gold'
        ..['progressValueAtHighestTier'] = 30
        ..['tierEarnedAt'] = <String, Object?>{
          'bronze': DateTime.utc(2026, 8, 7, 9),
          'silver': silverAt,
          'gold': silverAt.add(const Duration(hours: 1)),
        }
        ..['highestTierEarnedAt'] = silverAt.add(const Duration(hours: 1))
        ..['historyAt'] = silverAt.add(const Duration(hours: 1))
        ..['updatedAt'] = silverAt.add(const Duration(hours: 1));
      expect(
        (await ownerClient.setDocument(
          _rewardPath(ownerId, _dailyPushUpRewardId),
          changedBronzeTimestamp,
        )).statusCode,
        403,
      );

      final goldAt = silverAt.add(const Duration(hours: 1));
      final gold = Map<String, Object?>.from(silver)
        ..['highestTier'] = 'gold'
        ..['progressValueAtHighestTier'] = 30
        ..['tierEarnedAt'] = <String, Object?>{
          'bronze': DateTime.utc(2026, 8, 7, 8),
          'silver': silverAt,
          'gold': goldAt,
        }
        ..['highestTierEarnedAt'] = goldAt
        ..['historyAt'] = goldAt
        ..['qualifyingEventId'] = 'session_c'
        ..['updatedAt'] = goldAt;
      final goldUpgrade = await ownerClient.setDocument(
        _rewardPath(ownerId, _dailyPushUpRewardId),
        gold,
      );
      expect(
        goldUpgrade.statusCode,
        inInclusiveRange(200, 299),
        reason: goldUpgrade.body,
      );
    });

    test('owner can create an immutable achievement reward', () async {
      final ownerId = ownerClient.uid!;
      final rewardId = 'achievement:first_reliable_analysis';
      final data = _validAchievementRewardData(ownerId: ownerId);

      final create = await ownerClient.setDocument(
        _rewardPath(ownerId, rewardId),
        data,
      );
      expect(
        create.statusCode,
        inInclusiveRange(200, 299),
        reason: create.body,
      );

      final changed = Map<String, Object?>.from(data)
        ..['updatedAt'] = DateTime.utc(2026, 8, 7, 9);
      expect(
        (await ownerClient.setDocument(
          _rewardPath(ownerId, rewardId),
          changed,
        )).statusCode,
        403,
      );
    });

    test(
      'achievement backfill is restricted to the approved catalog subset',
      () async {
        final ownerId = ownerClient.uid!;
        final allowed = _validAchievementRewardData(ownerId: ownerId)
          ..['isBackfilled'] = true;
        expect(
          (await ownerClient.setDocument(
            _rewardPath(ownerId, 'achievement:first_reliable_analysis'),
            allowed,
          )).statusCode,
          inInclusiveRange(200, 299),
        );

        final denied = _validAchievementRewardData(
          ownerId: ownerId,
          achievementId: 'guide_completed',
          qualifyingEventId: 'guide-complete',
        )..['isBackfilled'] = true;
        expect(
          (await ownerClient.setDocument(
            _rewardPath(ownerId, 'achievement:guide_completed'),
            denied,
          )).statusCode,
          403,
        );
      },
    );

    test('earned rewards cannot be deleted by the client', () async {
      final ownerId = ownerClient.uid!;
      await ownerClient.setDocument(
        _rewardPath(ownerId, _dailyPushUpRewardId),
        _validChallengeMedalRewardData(ownerId: ownerId),
      );

      final response = await ownerClient.deleteDocument(
        _rewardPath(ownerId, _dailyPushUpRewardId),
      );

      expect(response.statusCode, 403, reason: response.body);
    });

    test(
      'rejects forged lowered thresholds on medal creation and upgrade',
      () async {
        final ownerId = ownerClient.uid!;
        final forgedGold = _challengeMedalRewardData(
          ownerId: ownerId,
          highestTier: 'gold',
          progressValueAtHighestTier: 3,
          thresholdsAtAward: <String, Object?>{
            'bronze': 1,
            'silver': 2,
            'gold': 3,
          },
        );
        final forgedGoldResponse = await ownerClient.setDocument(
          _rewardPath(ownerId, _dailyPushUpRewardId),
          forgedGold,
        );
        expect(
          forgedGoldResponse.statusCode,
          403,
          reason: forgedGoldResponse.body,
        );
        expect(forgedGoldResponse.body, contains('PERMISSION_DENIED'));

        final slightlyLowered = _challengeMedalRewardData(
          ownerId: ownerId,
          highestTier: 'gold',
          progressValueAtHighestTier: 29,
          thresholdsAtAward: <String, Object?>{
            'bronze': 10,
            'silver': 20,
            'gold': 29,
          },
        );
        expect(
          (await ownerClient.setDocument(
            _rewardPath(ownerId, _dailyPushUpRewardId),
            slightlyLowered,
          )).statusCode,
          403,
        );

        final forgedHold = _challengeMedalRewardData(
          ownerId: ownerId,
          exerciseType: 'plank',
          metric: 'trustedHoldSeconds',
          period: 'weekly',
          periodKey: '2026-08-03',
          highestTier: 'gold',
          progressValueAtHighestTier: 15.0,
          thresholdsAtAward: <String, Object?>{
            'bronze': 5,
            'silver': 10,
            'gold': 15,
          },
        );
        expect(
          (await ownerClient.setDocument(
            _rewardPath(ownerId, forgedHold['id'] as String),
            forgedHold,
          )).statusCode,
          403,
        );

        final floatThresholds = _challengeMedalRewardData(
          ownerId: ownerId,
          highestTier: 'bronze',
          progressValueAtHighestTier: 10,
          thresholdsAtAward: <String, Object?>{
            'bronze': 10.0,
            'silver': 20.0,
            'gold': 30.0,
          },
        );
        expect(
          (await ownerClient.setDocument(
            _rewardPath(ownerId, _dailyPushUpRewardId),
            floatThresholds,
          )).statusCode,
          403,
        );

        expect(
          (await ownerClient.setDocument(
            _rewardPath(ownerId, _dailyPushUpRewardId),
            _validChallengeMedalRewardData(ownerId: ownerId),
          )).statusCode,
          inInclusiveRange(200, 299),
        );
        final loweredUpgrade = _challengeMedalRewardData(
          ownerId: ownerId,
          highestTier: 'silver',
          progressValueAtHighestTier: 15,
          thresholdsAtAward: <String, Object?>{
            'bronze': 10,
            'silver': 15,
            'gold': 30,
          },
          qualifyingEventId: 'session_b',
          updatedAt: DateTime.utc(2026, 8, 7, 10),
        );
        expect(
          (await ownerClient.setDocument(
            _rewardPath(ownerId, _dailyPushUpRewardId),
            loweredUpgrade,
          )).statusCode,
          403,
        );
      },
    );

    test(
      'rejects unknown challenge, period, reward prefix, and catalogVersion ids',
      () async {
        final ownerId = ownerClient.uid!;
        final unknownExercise = _challengeMedalRewardData(
          ownerId: ownerId,
          exerciseType: 'unknown_exercise',
          highestTier: 'bronze',
          progressValueAtHighestTier: 10,
          thresholdsAtAward: <String, Object?>{
            'bronze': 10,
            'silver': 20,
            'gold': 30,
          },
        );
        expect(
          (await ownerClient.setDocument(
            _rewardPath(ownerId, unknownExercise['id'] as String),
            unknownExercise,
          )).statusCode,
          403,
        );

        final unknownPeriod = _challengeMedalRewardData(
          ownerId: ownerId,
          period: 'yearly',
          periodKey: '2026-08-07',
          highestTier: 'bronze',
          progressValueAtHighestTier: 10,
          thresholdsAtAward: <String, Object?>{
            'bronze': 10,
            'silver': 20,
            'gold': 30,
          },
        );
        expect(
          (await ownerClient.setDocument(
            _rewardPath(ownerId, unknownPeriod['id'] as String),
            unknownPeriod,
          )).statusCode,
          403,
        );

        const customPrefixId = 'custom:push_up_volume:daily:2026-08-07';
        final wrongPrefix = _validChallengeMedalRewardData(ownerId: ownerId)
          ..['id'] = customPrefixId;
        expect(
          (await ownerClient.setDocument(
            _rewardPath(ownerId, customPrefixId),
            wrongPrefix,
          )).statusCode,
          403,
        );

        final unknownCatalogVersion = _validChallengeMedalRewardData(
          ownerId: ownerId,
        )..['catalogVersion'] = 2;
        expect(
          (await ownerClient.setDocument(
            _rewardPath(ownerId, _dailyPushUpRewardId),
            unknownCatalogVersion,
          )).statusCode,
          403,
        );
      },
    );

    test(
      'rejects below-threshold progress for bronze, silver, gold, and upgrades',
      () async {
        final ownerId = ownerClient.uid!;
        final belowBronze = _challengeMedalRewardData(
          ownerId: ownerId,
          highestTier: 'bronze',
          progressValueAtHighestTier: 9,
          thresholdsAtAward: <String, Object?>{
            'bronze': 10,
            'silver': 20,
            'gold': 30,
          },
        );
        expect(
          (await ownerClient.setDocument(
            _rewardPath(ownerId, _dailyPushUpRewardId),
            belowBronze,
          )).statusCode,
          403,
        );

        final belowSilver = _challengeMedalRewardData(
          ownerId: ownerId,
          highestTier: 'silver',
          progressValueAtHighestTier: 19,
          thresholdsAtAward: <String, Object?>{
            'bronze': 10,
            'silver': 20,
            'gold': 30,
          },
        );
        expect(
          (await ownerClient.setDocument(
            _rewardPath(ownerId, _dailyPushUpRewardId),
            belowSilver,
          )).statusCode,
          403,
        );

        final belowGold = _challengeMedalRewardData(
          ownerId: ownerId,
          highestTier: 'gold',
          progressValueAtHighestTier: 29,
          thresholdsAtAward: <String, Object?>{
            'bronze': 10,
            'silver': 20,
            'gold': 30,
          },
        );
        expect(
          (await ownerClient.setDocument(
            _rewardPath(ownerId, _dailyPushUpRewardId),
            belowGold,
          )).statusCode,
          403,
        );

        final belowHoldBronze = _challengeMedalRewardData(
          ownerId: ownerId,
          exerciseType: 'plank',
          metric: 'trustedHoldSeconds',
          period: 'weekly',
          periodKey: '2026-08-03',
          highestTier: 'bronze',
          progressValueAtHighestTier: 179.9,
          thresholdsAtAward: <String, Object?>{
            'bronze': 180,
            'silver': 360,
            'gold': 540,
          },
        );
        expect(
          (await ownerClient.setDocument(
            _rewardPath(ownerId, belowHoldBronze['id'] as String),
            belowHoldBronze,
          )).statusCode,
          403,
        );

        expect(
          (await ownerClient.setDocument(
            _rewardPath(ownerId, _dailyPushUpRewardId),
            _validChallengeMedalRewardData(ownerId: ownerId),
          )).statusCode,
          inInclusiveRange(200, 299),
        );
        final belowSilverUpgrade = _challengeMedalRewardData(
          ownerId: ownerId,
          highestTier: 'silver',
          progressValueAtHighestTier: 19,
          thresholdsAtAward: <String, Object?>{
            'bronze': 10,
            'silver': 20,
            'gold': 30,
          },
          qualifyingEventId: 'session_b',
          updatedAt: DateTime.utc(2026, 8, 7, 10),
        );
        expect(
          (await ownerClient.setDocument(
            _rewardPath(ownerId, _dailyPushUpRewardId),
            belowSilverUpgrade,
          )).statusCode,
          403,
        );
      },
    );

    test(
      'allows canonical hold and worst-case exercise upgrades within rules budget',
      () async {
        final ownerId = ownerClient.uid!;
        final holdBronze = _challengeMedalRewardData(
          ownerId: ownerId,
          exerciseType: 'plank',
          metric: 'trustedHoldSeconds',
          period: 'weekly',
          periodKey: '2026-08-03',
          highestTier: 'bronze',
          progressValueAtHighestTier: 180.5,
          thresholdsAtAward: <String, Object?>{
            'bronze': 180,
            'silver': 360,
            'gold': 540,
          },
        );
        final holdResponse = await ownerClient.setDocument(
          _rewardPath(ownerId, holdBronze['id'] as String),
          holdBronze,
        );
        expect(
          holdResponse.statusCode,
          inInclusiveRange(200, 299),
          reason: holdResponse.body,
        );

        final yRaiseThresholds = <String, Object?>{
          'bronze': 200,
          'silver': 400,
          'gold': 600,
        };
        for (final step in <({String tier, num progress, String eventId})>[
          (tier: 'bronze', progress: 200, eventId: 'session_y_1'),
          (tier: 'silver', progress: 400, eventId: 'session_y_2'),
          (tier: 'gold', progress: 600, eventId: 'session_y_3'),
        ]) {
          final doc = _challengeMedalRewardData(
            ownerId: ownerId,
            exerciseType: 'y_raise',
            period: 'monthly',
            periodKey: '2026-08',
            highestTier: step.tier,
            progressValueAtHighestTier: step.progress,
            thresholdsAtAward: yRaiseThresholds,
            qualifyingEventId: step.eventId,
          );
          final response = await ownerClient.setDocument(
            _rewardPath(ownerId, doc['id'] as String),
            doc,
          );
          expect(
            response.statusCode,
            inInclusiveRange(200, 299),
            reason: 'y_raise ${step.tier}: ${response.body}',
          );
        }

        final sidePlankThresholds = <String, Object?>{
          'bronze': 400,
          'silver': 800,
          'gold': 1200,
        };
        for (final step in <({String tier, num progress, String eventId})>[
          (tier: 'bronze', progress: 400.0, eventId: 'session_sp_1'),
          (tier: 'silver', progress: 800.5, eventId: 'session_sp_2'),
          (tier: 'gold', progress: 1200.5, eventId: 'session_sp_3'),
        ]) {
          final doc = _challengeMedalRewardData(
            ownerId: ownerId,
            exerciseType: 'side_plank',
            metric: 'trustedHoldSeconds',
            period: 'monthly',
            periodKey: '2026-08',
            highestTier: step.tier,
            progressValueAtHighestTier: step.progress,
            thresholdsAtAward: sidePlankThresholds,
            qualifyingEventId: step.eventId,
          );
          final response = await ownerClient.setDocument(
            _rewardPath(ownerId, doc['id'] as String),
            doc,
          );
          expect(
            response.statusCode,
            inInclusiveRange(200, 299),
            reason: 'side_plank ${step.tier}: ${response.body}',
          );
        }
      },
    );
  });

  group(
    'Firestore reward full-flow release contract',
    skip: _emulatorSkipReason,
    () {
      late _RulesClient ownerClient;

      setUp(() async {
        await _clearEmulators();
        ownerClient = await _RulesClient.signUp();
      });

      test(
        'trusted workout can persist session, progress, event, medal and achievement',
        () async {
          final ownerId = ownerClient.uid!;
          const sessionId = 'session_release_flow';
          final startedAt = DateTime.utc(2026, 8, 6, 20, 58);
          final endedAt = DateTime.utc(2026, 8, 6, 21);
          final sessionData = _validSessionData(ownerId: ownerId, id: sessionId)
            ..['exerciseType'] = 'push_up'
            ..['startedAt'] = startedAt
            ..['endedAt'] = endedAt
            ..['durationSeconds'] = 120
            ..['totalReps'] = 12
            ..['validReps'] = 12
            ..['lowConfidenceReps'] = 0
            ..['invalidReps'] = 0
            ..['measurementQuality'] = 'high'
            ..['averageMeasurementConfidence'] = 0.94
            ..['measurementSampleCount'] = 12
            ..['createdAt'] = startedAt
            ..['updatedAt'] = endedAt;
          final contribution = _validProgressContributionData(
            ownerId: ownerId,
            sessionId: sessionId,
          );
          final eventId = 'controlled-tempo:$sessionId';
          final event = _validAchievementEventData(
            ownerId: ownerId,
            eventId: eventId,
            type: 'controlledTempoSession',
            subjectId: sessionId,
          );
          final medal = _validChallengeMedalRewardData(ownerId: ownerId)
            ..['timezoneOffsetMinutes'] = 180
            ..['progressValueAtHighestTier'] = 12
            ..['qualifyingEventId'] = sessionId;
          final achievement = _validAchievementRewardData(
            ownerId: ownerId,
            achievementId: 'controlled_tempo',
            qualifyingEventId: eventId,
          );

          final writes = <({String path, Map<String, Object?> data})>[
            (path: _sessionPath(ownerId, sessionId), data: sessionData),
            (
              path: _progressContributionPath(ownerId, sessionId),
              data: contribution,
            ),
            (
              path: _activityDayPath(ownerId, '2026-08-07'),
              data: _validActivityDayData(ownerId: ownerId),
            ),
            (path: _achievementEventPath(ownerId, eventId), data: event),
            (path: _rewardPath(ownerId, _dailyPushUpRewardId), data: medal),
            (
              path: _rewardPath(ownerId, 'achievement:controlled_tempo'),
              data: achievement,
            ),
          ];

          for (final write in writes) {
            final response = await ownerClient.setDocument(
              write.path,
              write.data,
            );
            expect(
              response.statusCode,
              inInclusiveRange(200, 299),
              reason: '${write.path}: ${response.body}',
            );
          }

          for (final write in writes) {
            final response = await ownerClient.getDocument(write.path);
            expect(response.statusCode, 200, reason: write.path);
          }
        },
      );
    },
  );

  group('Reward catalog <-> firestore.rules threshold parity', () {
    test(
      'generated rewardThresholdsFor block matches tool/gen_reward_rules_table.dart output',
      () {
        final rulesContent = File('firestore.rules').readAsStringSync();
        final extracted = extractRewardThresholdsRulesBlock(rulesContent);

        expect(
          extracted,
          isNotNull,
          reason:
              'Expected generated reward threshold markers in firestore.rules.',
        );
        expect(extracted, generateRewardThresholdsRulesBlock());
      },
    );

    test(
      'every ChallengeCatalog exercise and period matches firestore.rules thresholds with null fallback for unknown ids',
      () {
        final rulesContent = File(
          'firestore.rules',
        ).readAsStringSync().replaceAll('\r\n', '\n');

        final versionMatch = RegExp(
          r'function rewardCatalogVersion\(\)\s*\{\s*return (\d+);\s*\}',
        ).firstMatch(rulesContent);
        expect(versionMatch, isNotNull);
        expect(int.parse(versionMatch!.group(1)!), ChallengeCatalog.version);

        final challengeProfileFnMatch = RegExp(
          r"function rewardChallengeProfile\(challengeId\)\s*\{\s*return \{([\s\S]*?)\}\.get\(challengeId, ''\);\s*\}",
        ).firstMatch(rulesContent);
        expect(
          challengeProfileFnMatch,
          isNotNull,
          reason:
              'Expected rewardChallengeProfile with empty unmapped profile sentinel.',
        );

        final challengeProfiles = <String, String>{};
        for (final entry in RegExp(
          r"'([a-z0-9_]+)':\s*'([A-Z0-9_]+)',",
        ).allMatches(challengeProfileFnMatch!.group(1)!)) {
          challengeProfiles[entry.group(1)!] = entry.group(2)!;
        }
        expect(challengeProfiles, hasLength(ExerciseType.values.length));

        final profileThresholdsFnMatch = RegExp(
          r'function rewardProfileThresholds\(profilePeriodKey\)\s*\{\s*return \{([\s\S]*?)\}\.get\(profilePeriodKey, null\);\s*\}',
        ).firstMatch(rulesContent);
        expect(
          profileThresholdsFnMatch,
          isNotNull,
          reason:
              'Expected rewardProfileThresholds with explicit null fallback.',
        );

        final profileThresholds =
            <String, ({int bronze, int silver, int gold})>{};
        for (final entry in RegExp(
          r"'([A-Z0-9_]+:(?:daily|weekly|monthly))':\s*\{\s*'bronze':\s*(\d+),\s*'silver':\s*(\d+),\s*'gold':\s*(\d+)\s*\},",
        ).allMatches(profileThresholdsFnMatch!.group(1)!)) {
          profileThresholds[entry.group(1)!] = (
            bronze: int.parse(entry.group(2)!),
            silver: int.parse(entry.group(3)!),
            gold: int.parse(entry.group(4)!),
          );
        }

        final lookupFnMatch = RegExp(
          r'function rewardThresholdsFor\(id\)\s*\{([\s\S]*?)\n    \}',
        ).firstMatch(rulesContent);
        expect(lookupFnMatch, isNotNull);
        final lookupBody = lookupFnMatch!.group(1)!;
        expect(lookupBody, contains(': null;'));

        const catalog = ChallengeCatalog();
        var checkedPairs = 0;
        for (final definition in catalog.definitions) {
          final profile = challengeProfiles[definition.id];
          expect(
            profile,
            definition.profile.storageValue,
            reason: 'Missing or mismatched profile for ${definition.id}.',
          );
          for (final period in ChallengePeriod.values) {
            final expected = definition.thresholdsFor(period);
            final actual = profileThresholds['$profile:${period.storageValue}'];
            expect(
              actual,
              isNotNull,
              reason:
                  'Missing threshold entry for $profile:${period.storageValue}.',
            );
            expect(actual!.bronze, expected.bronze);
            expect(actual.silver, expected.silver);
            expect(actual.gold, expected.gold);
            checkedPairs++;
          }
        }
        expect(
          checkedPairs,
          ExerciseType.values.length * ChallengePeriod.values.length,
        );
      },
    );
  });

  group('Firestore user document security rules', skip: _emulatorSkipReason, () {
    late _RulesClient unauthenticatedClient;
    late _RulesClient ownerClient;
    late _RulesClient otherClient;
    const _RulesClient adminClient = _RulesClient.admin();

    setUp(() async {
      await _clearEmulators();
      unauthenticatedClient = const _RulesClient();
      ownerClient = await _RulesClient.signUp();
      otherClient = await _RulesClient.signUp();
    });

    test(
      'owner can read and delete an existing user document while others cannot',
      () async {
        final ownerId = ownerClient.uid!;
        final path = _userPath(ownerId);
        final seeded = await adminClient.commitDocument(
          path,
          _adminSeededUserData(id: ownerId),
          exists: false,
        );
        expect(
          seeded.statusCode,
          inInclusiveRange(200, 299),
          reason: seeded.body,
        );

        final ownerRead = await ownerClient.getDocument(path);
        expect(ownerRead.statusCode, 200, reason: ownerRead.body);
        expect((await otherClient.getDocument(path)).statusCode, 403);
        expect((await unauthenticatedClient.getDocument(path)).statusCode, 403);

        expect((await otherClient.deleteDocument(path)).statusCode, 403);
        expect(
          (await unauthenticatedClient.deleteDocument(path)).statusCode,
          403,
        );

        final ownerDelete = await ownerClient.deleteDocument(path);
        expect(
          ownerDelete.statusCode,
          inInclusiveRange(200, 299),
          reason: ownerDelete.body,
        );
        expect((await ownerClient.getDocument(path)).statusCode, 404);
      },
    );

    test(
      'owner cannot create user document even with empty or valid-looking payloads',
      () async {
        final ownerId = ownerClient.uid!;
        final path = _userPath(ownerId);
        final now = DateTime.now().toUtc();

        expect(
          (await ownerClient.setDocument(
            path,
            const <String, Object?>{},
          )).statusCode,
          403,
        );
        expect(
          (await ownerClient.commitDocument(
            path,
            const <String, Object?>{},
            exists: false,
          )).statusCode,
          403,
        );
        expect(
          (await ownerClient.commitDocument(path, <String, Object?>{
            'id': ownerId,
            'createdAt': _serverTimestamp,
            'updatedAt': _serverTimestamp,
          }, exists: false)).statusCode,
          403,
        );
        expect(
          (await ownerClient.setDocument(path, <String, Object?>{
            'id': ownerId,
            'createdAt': now,
            'updatedAt': now,
          })).statusCode,
          403,
        );
      },
    );

    test(
      'unauthenticated and other users cannot create user document',
      () async {
        final ownerId = ownerClient.uid!;
        final ownerPath = _userPath(ownerId);
        final otherPath = _userPath(otherClient.uid!);

        expect(
          (await unauthenticatedClient.setDocument(ownerPath, <String, Object?>{
            'id': ownerId,
          })).statusCode,
          403,
        );
        expect(
          (await unauthenticatedClient.commitDocument(
            ownerPath,
            const <String, Object?>{},
            exists: false,
          )).statusCode,
          403,
        );
        expect(
          (await otherClient.setDocument(ownerPath, <String, Object?>{
            'id': ownerId,
          })).statusCode,
          403,
        );
        expect(
          (await otherClient.commitDocument(ownerPath, <String, Object?>{
            'id': otherClient.uid!,
          }, exists: false)).statusCode,
          403,
        );
        expect(
          (await otherClient.commitDocument(otherPath, <String, Object?>{
            'id': otherClient.uid!,
          }, exists: false)).statusCode,
          403,
        );
      },
    );

    test(
      'client create and update reject random fields, 10k lists, long strings, and future createdAt',
      () async {
        final ownerId = ownerClient.uid!;
        final path = _userPath(ownerId);
        final futureCreatedAt = DateTime.now().toUtc().add(
          const Duration(hours: 1),
        );

        final rejectedPayloads = <String, Map<String, Object?>>{
          'randomField': <String, Object?>{'randomField': 'unexpected'},
          'tenThousandList': <String, Object?>{
            'items': List<String>.filled(10000, 'squat'),
          },
          'longString': <String, Object?>{'bio': 'a' * 1000},
          'futureCreatedAt': <String, Object?>{'createdAt': futureCreatedAt},
        };

        for (final entry in rejectedPayloads.entries) {
          final createResponse = await ownerClient.commitDocument(
            path,
            entry.value,
            exists: false,
          );
          expect(
            createResponse.statusCode,
            403,
            reason: 'Expected ${entry.key} create to be denied.',
          );
        }

        expect(
          (await ownerClient.setDocument(
            path,
            rejectedPayloads['randomField']!,
          )).statusCode,
          403,
        );

        expect(
          (await adminClient.commitDocument(
            path,
            _adminSeededUserData(id: ownerId),
            exists: false,
          )).statusCode,
          inInclusiveRange(200, 299),
        );

        for (final entry in rejectedPayloads.entries) {
          final updatePayload = Map<String, Object?>.from(entry.value)
            ..['updatedAt'] = _serverTimestamp;
          final updateResponse = await ownerClient.commitDocument(
            path,
            updatePayload,
            merge: true,
            exists: true,
          );
          expect(
            updateResponse.statusCode,
            403,
            reason: 'Expected ${entry.key} update to be denied.',
          );
        }
      },
    );

    test(
      'client update cannot modify role, isPremium, or any field on existing user doc',
      () async {
        final ownerId = ownerClient.uid!;
        final path = _userPath(ownerId);
        expect(
          (await adminClient.commitDocument(
            path,
            _adminSeededUserData(id: ownerId),
            exists: false,
          )).statusCode,
          inInclusiveRange(200, 299),
        );

        final forbiddenUpdates = <String, Map<String, Object?>>{
          'role': <String, Object?>{
            'role': 'admin',
            'updatedAt': _serverTimestamp,
          },
          'isPremium': <String, Object?>{
            'isPremium': true,
            'updatedAt': _serverTimestamp,
          },
          'premiumUntil': <String, Object?>{
            'premiumUntil': DateTime.utc(2099, 1, 1),
            'updatedAt': _serverTimestamp,
          },
          'entitlements': <String, Object?>{
            'entitlements': const <String>['vip'],
            'updatedAt': _serverTimestamp,
          },
          'rewardSummary': <String, Object?>{
            'rewardSummary': const <String, Object?>{'gold': 999},
            'updatedAt': _serverTimestamp,
          },
          'updatedAt': <String, Object?>{'updatedAt': _serverTimestamp},
        };

        for (final entry in forbiddenUpdates.entries) {
          final response = await ownerClient.commitDocument(
            path,
            entry.value,
            merge: true,
            exists: true,
          );
          expect(
            response.statusCode,
            403,
            reason: 'Expected ${entry.key} update to be denied.',
          );
        }

        expect(
          (await ownerClient.setDocument(path, <String, Object?>{
            'id': ownerId,
            'role': 'admin',
            'isPremium': true,
          })).statusCode,
          403,
        );
        expect(
          (await otherClient.commitDocument(
            path,
            <String, Object?>{'role': 'admin'},
            merge: true,
            exists: true,
          )).statusCode,
          403,
        );
        expect(
          (await unauthenticatedClient.commitDocument(
            path,
            <String, Object?>{'isPremium': true},
            merge: true,
            exists: true,
          )).statusCode,
          403,
        );
      },
    );
  });
}

Future<void> _createSession(_RulesClient client) async {
  final response = await client.setDocument(
    _sessionPath(client.uid!, 'session_a'),
    _validSessionData(ownerId: client.uid!, id: 'session_a'),
  );

  expect(
    response.statusCode,
    inInclusiveRange(200, 299),
    reason: response.body,
  );
}

Future<void> _createRep(_RulesClient client) async {
  final response = await client.setDocument(
    _repPath(client.uid!, 'session_a', 'rep_0001'),
    _validRepData(ownerId: client.uid!, sessionId: 'session_a', id: 'rep_0001'),
  );

  expect(
    response.statusCode,
    inInclusiveRange(200, 299),
    reason: response.body,
  );
}

Future<void> _clearEmulators() async {
  final firestoreResponse = await _sendRequest(
    method: 'DELETE',
    uri: Uri.parse(
      'http://$_firestoreHost/emulator/v1/projects/$_projectId/databases/(default)/documents',
    ),
  );
  final authResponse = await _sendRequest(
    method: 'DELETE',
    uri: Uri.parse(
      'http://$_authHost/emulator/v1/projects/$_projectId/accounts',
    ),
  );

  expect(
    firestoreResponse.statusCode,
    inInclusiveRange(200, 299),
    reason: firestoreResponse.body,
  );
  expect(
    authResponse.statusCode,
    inInclusiveRange(200, 299),
    reason: authResponse.body,
  );
}

String _userPath(String ownerId) {
  return 'users/$ownerId';
}

Map<String, Object?> _adminSeededUserData({required String id}) {
  return <String, Object?>{
    'id': id,
    'role': 'member',
    'isPremium': false,
    'premiumUntil': null,
    'entitlements': const <String>[],
    'rewardSummary': const <String, Object?>{'gold': 0},
    'createdAt': _serverTimestamp,
    'updatedAt': _serverTimestamp,
  };
}

String _goalPath(String ownerId, String goalId) {
  return 'users/$ownerId/goals/$goalId';
}

Map<String, Object?> _validGoalData({
  required String ownerId,
  required String type,
  required String period,
  required num targetValue,
  String status = 'active',
}) {
  final now = DateTime.utc(2026, 8, 5, 12);

  return <String, Object?>{
    'id': type,
    'ownerId': ownerId,
    'type': type,
    'period': period,
    'targetValue': targetValue,
    'status': status,
    'createdAt': now,
    'updatedAt': now,
  };
}

String _progressContributionPath(String ownerId, String sessionId) {
  return 'users/$ownerId/progressContributions/$sessionId';
}

String _activityDayPath(String ownerId, String localDate) {
  return 'users/$ownerId/activityDays/$localDate';
}

String _achievementEventPath(String ownerId, String eventId) {
  return 'users/$ownerId/achievementEvents/$eventId';
}

Map<String, Object?> _validAchievementEventData({
  required String ownerId,
  required String eventId,
  required String type,
  required String subjectId,
}) {
  final occurredAt = DateTime.utc(2026, 8, 7, 8);
  return <String, Object?>{
    'id': eventId,
    'ownerId': ownerId,
    'type': type,
    'subjectId': subjectId,
    'occurredAt': occurredAt,
    'localDate': '2026-08-07',
    'timezoneOffsetMinutes': 180,
    'createdAt': occurredAt.add(const Duration(minutes: 1)),
  };
}

const String _dailyPushUpRewardId = 'medal:push_up_volume:daily:2026-08-07';

String _rewardPath(String ownerId, String rewardId) {
  return 'users/$ownerId/rewards/$rewardId';
}

Map<String, Object?> _validChallengeMedalRewardData({required String ownerId}) {
  return _challengeMedalRewardData(
    ownerId: ownerId,
    highestTier: 'bronze',
    progressValueAtHighestTier: 10,
    thresholdsAtAward: <String, Object?>{
      'bronze': 10,
      'silver': 20,
      'gold': 30,
    },
  );
}

Map<String, Object?> _challengeMedalRewardData({
  required String ownerId,
  String exerciseType = 'push_up',
  String metric = 'validRepetitions',
  String period = 'daily',
  String periodKey = '2026-08-07',
  required String highestTier,
  required num progressValueAtHighestTier,
  required Map<String, Object?> thresholdsAtAward,
  int catalogVersion = 1,
  String qualifyingEventId = 'session_a',
  DateTime? updatedAt,
}) {
  final bronzeAt = DateTime.utc(2026, 8, 7, 8);
  final silverAt = DateTime.utc(2026, 8, 7, 9);
  final goldAt = DateTime.utc(2026, 8, 7, 10);
  final tierEarnedAt = <String, Object?>{'bronze': bronzeAt};
  var highestTierEarnedAt = bronzeAt;
  if (highestTier == 'silver' || highestTier == 'gold') {
    tierEarnedAt['silver'] = silverAt;
    highestTierEarnedAt = silverAt;
  }
  if (highestTier == 'gold') {
    tierEarnedAt['gold'] = goldAt;
    highestTierEarnedAt = goldAt;
  }
  final effectiveUpdatedAt = updatedAt ?? highestTierEarnedAt;
  final challengeId = '${exerciseType}_volume';
  final rewardId = 'medal:$challengeId:$period:$periodKey';
  return <String, Object?>{
    'schemaVersion': 1,
    'id': rewardId,
    'ownerId': ownerId,
    'kind': 'challengeMedal',
    'challengeId': challengeId,
    'catalogVersion': catalogVersion,
    'exerciseType': exerciseType,
    'metric': metric,
    'period': period,
    'periodKey': periodKey,
    'timezoneOffsetMinutes': 0,
    'highestTier': highestTier,
    'progressValueAtHighestTier': progressValueAtHighestTier,
    'thresholdsAtAward': thresholdsAtAward,
    'tierEarnedAt': tierEarnedAt,
    'firstEarnedAt': bronzeAt,
    'highestTierEarnedAt': highestTierEarnedAt,
    'historyAt': highestTierEarnedAt,
    'qualifyingEventId': qualifyingEventId,
    'isBackfilled': false,
    'createdAt': bronzeAt,
    'updatedAt': effectiveUpdatedAt,
  };
}

Map<String, Object?> _validAchievementRewardData({
  required String ownerId,
  String achievementId = 'first_reliable_analysis',
  String qualifyingEventId = 'session_a',
}) {
  final unlockedAt = DateTime.utc(2026, 8, 7, 8);
  return <String, Object?>{
    'schemaVersion': 1,
    'id': 'achievement:$achievementId',
    'ownerId': ownerId,
    'kind': 'achievement',
    'achievementId': achievementId,
    'definitionVersion': 1,
    'unlockedAt': unlockedAt,
    'historyAt': unlockedAt,
    'qualifyingEventId': qualifyingEventId,
    'isBackfilled': false,
    'createdAt': unlockedAt,
    'updatedAt': unlockedAt,
  };
}

Map<String, Object?> _validProgressContributionData({
  required String ownerId,
  required String sessionId,
}) {
  final endedAt = DateTime.utc(2026, 8, 6, 21);
  final createdAt = endedAt.add(const Duration(minutes: 1));
  return <String, Object?>{
    'id': sessionId,
    'ownerId': ownerId,
    'challengeId': 'push_up_volume',
    'catalogVersion': 1,
    'exerciseType': 'push_up',
    'metric': 'validRepetitions',
    'evidenceQuality': 'high',
    'value': 12,
    'endedAt': endedAt,
    'timezoneOffsetMinutes': 180,
    'localDate': '2026-08-07',
    'createdAt': createdAt,
    'updatedAt': createdAt,
  };
}

Map<String, Object?> _validActivityDayData({required String ownerId}) {
  final createdAt = DateTime.utc(2026, 8, 6, 21, 1);
  return <String, Object?>{
    'id': '2026-08-07',
    'ownerId': ownerId,
    'localDate': '2026-08-07',
    'trustedSessionCount': 1,
    'highReliabilitySessionCount': 1,
    'validRepsByExercise': <String, Object?>{'push_up': 12},
    'holdSecondsByExercise': <String, Object?>{},
    'exerciseTypes': <String>['push_up'],
    'createdAt': createdAt,
    'updatedAt': createdAt,
  };
}

Map<String, Object?> _fullCatalogActivityDayData({
  required String ownerId,
  required String localDate,
  required DateTime createdAt,
  required DateTime updatedAt,
}) {
  const holdExerciseIds = <String>{
    'plank',
    'hollow_hold',
    'wall_sit',
    'side_plank',
  };
  final validRepsByExercise = <String, Object?>{};
  final holdSecondsByExercise = <String, Object?>{};
  final exerciseTypes = <String>[];
  for (final exercise in ExerciseType.values) {
    exerciseTypes.add(exercise.id);
    if (holdExerciseIds.contains(exercise.id)) {
      holdSecondsByExercise[exercise.id] = 30.0;
    } else {
      validRepsByExercise[exercise.id] = 10;
    }
  }
  return <String, Object?>{
    'id': localDate,
    'ownerId': ownerId,
    'localDate': localDate,
    'trustedSessionCount': exerciseTypes.length,
    'highReliabilitySessionCount': exerciseTypes.length,
    'validRepsByExercise': validRepsByExercise,
    'holdSecondsByExercise': holdSecondsByExercise,
    'exerciseTypes': exerciseTypes,
    'createdAt': createdAt,
    'updatedAt': updatedAt,
  };
}

String _sessionPath(String ownerId, String sessionId) {
  return 'users/$ownerId/sessions/$sessionId';
}

String _repPath(String ownerId, String sessionId, String repId) {
  return 'users/$ownerId/sessions/$sessionId/reps/$repId';
}

Map<String, Object?> _validSessionData({
  required String ownerId,
  required String id,
}) {
  final now = DateTime.utc(2026, 1, 1, 12);

  return <String, Object?>{
    'id': id,
    'ownerId': ownerId,
    'exerciseType': 'squat',
    'analysisKind': 'rangeRep',
    'startedAt': now,
    'endedAt': now.add(const Duration(minutes: 10)),
    'durationSeconds': 600,
    'totalReps': 12,
    'validReps': 10,
    'lowConfidenceReps': 1,
    'invalidReps': 1,
    'averageScore': 82.5,
    'bestScore': 95.0,
    'worstScore': 70.0,
    'formWarningCount': 2,
    'holdDurationSeconds': 0.0,
    'bestHoldSeconds': 0.0,
    'holdFormBreakCount': 0,
    'preparationOutcome': 'passed',
    'measurementQuality': 'moderate',
    'averageMeasurementConfidence': 0.86,
    'measurementSampleCount': 11,
    'timezoneOffsetMinutes': 180,
    'createdAt': now,
    'updatedAt': now.add(const Duration(minutes: 10)),
  };
}

Map<String, Object?> _productionSessionData({
  required String ownerId,
  required String id,
}) {
  final startedAt = DateTime.utc(2026, 8, 2, 11, 16, 16, 688, 252);
  final endedAt = DateTime.utc(2026, 8, 2, 11, 16, 34, 899, 764);
  final createdAt = DateTime.utc(2026, 8, 2, 11, 16, 34, 909, 724);

  return <String, Object?>{
    'id': id,
    'ownerId': ownerId,
    'exerciseType': 'squat',
    'analysisKind': 'rangeRep',
    'startedAt': startedAt,
    'endedAt': endedAt,
    'durationSeconds': 18,
    'totalReps': 2,
    'validReps': 2,
    'lowConfidenceReps': 0,
    'invalidReps': 0,
    'averageScore': 83.86666666666667,
    'bestScore': 90.8,
    'worstScore': 76.93333333333334,
    'formWarningCount': 0,
    'holdDurationSeconds': 0.0,
    'bestHoldSeconds': 0.0,
    'holdFormBreakCount': 0,
    'preparationOutcome': 'passed',
    'measurementQuality': 'high',
    'averageMeasurementConfidence': 0.94,
    'measurementSampleCount': 2,
    'timezoneOffsetMinutes': 180,
    'createdAt': createdAt,
    'updatedAt': createdAt,
  };
}

Map<String, Object?> _productionRepData({
  required String ownerId,
  required String sessionId,
  required String id,
  required int repIndex,
  required double score,
  required double durationSeconds,
  required int descentMillis,
  required int ascentMillis,
  required String tempoQuality,
  required List<String> tempoReasons,
  required double confidence,
}) {
  final endedAt = DateTime.utc(2026, 8, 2, 11, 16, 26 + repIndex * 4);

  return <String, Object?>{
    'id': id,
    'ownerId': ownerId,
    'sessionId': sessionId,
    'exerciseType': 'squat',
    'analysisKind': 'rangeRep',
    'repIndex': repIndex,
    'score': score,
    'isValid': true,
    'validationStatus': 'valid',
    'invalidReason': null,
    'validationReasons': const <String>[],
    'endedAt': endedAt,
    'durationSeconds': durationSeconds,
    'minPrimaryMetric': 56.296195603296475,
    'worstFormMetric': 65.87748853136596,
    'descentMillis': descentMillis,
    'ascentMillis': ascentMillis,
    'hadFormViolation': false,
    'hadCoverageDrop': false,
    'switchedSideDuringRep': false,
    'completedPhaseSequence': true,
    'selectedSide': 'left',
    'measurementConfidence': <String, Object?>{
      'landmarkLikelihood': 0.9953839961363344,
      'signalAvailability': 1.0,
      'geometryPlausibility': 1.0,
      'temporalContinuity': 0.9165476994411055,
      'combined': confidence,
      'issues': const <String>[],
    },
    'confidence': confidence,
    'primaryRom': 85.68277770450246,
    'eccentricMillis': descentMillis,
    'concentricMillis': ascentMillis,
    'tempoMeasurementStatus': 'eligible',
    'tempoMeasurementIssues': const <String>[],
    'tempoQuality': tempoQuality,
    'tempoSeverity': 'mild',
    'tempoReasons': tempoReasons,
    'tempoIncludedInScore': true,
    'tempoTotalMillis': (durationSeconds * 1000).round(),
    'techniqueObservations': const <Map<String, Object?>>[
      <String, Object?>{
        'code': 'squat_torso_drift_observed',
        'type': 'torsoDrift',
        'severity': 'info',
        'phase': 'peak',
        'referencePhase': 'descending',
        'measuredValue': 18.0,
        'referenceValue': 14.0,
      },
      <String, Object?>{
        'code': 'squat_torso_drift_observed',
        'type': 'torsoDrift',
        'severity': 'info',
        'phase': 'ascending',
        'referencePhase': 'peak',
        'measuredValue': 1.0,
        'referenceValue': 18.0,
      },
    ],
    'coverageQuality': 1.0,
    'feedback': 'Rep completed!',
    'createdAt': endedAt,
  };
}

Map<String, Object?> _validMeasurementConfidenceData() {
  return <String, Object?>{
    'landmarkLikelihood': 0.98,
    'signalAvailability': 1.0,
    'geometryPlausibility': 1.0,
    'temporalContinuity': 0.76,
    'combined': 0.89,
    'issues': const <String>['temporal_discontinuity'],
  };
}

Map<String, Object?> _validRepData({
  required String ownerId,
  required String sessionId,
  required String id,
  int repIndex = 1,
  double? score = 87.5,
  double? durationSeconds = 1.4,
}) {
  final endedAt = DateTime.utc(2026, 1, 1, 12, 0, 3);

  return <String, Object?>{
    'id': id,
    'ownerId': ownerId,
    'sessionId': sessionId,
    'exerciseType': 'squat',
    'analysisKind': 'rangeRep',
    'repIndex': repIndex,
    'score': score,
    'isValid': true,
    'validationStatus': 'valid',
    'validationReasons': const <String>[],
    'endedAt': endedAt,
    'durationSeconds': durationSeconds,
    'minPrimaryMetric': 94.0,
    'worstFormMetric': 42.0,
    'descentMillis': 620,
    'ascentMillis': 540,
    'hadFormViolation': false,
    'hadCoverageDrop': false,
    'switchedSideDuringRep': false,
    'completedPhaseSequence': true,
    'selectedSide': 'right',
    'feedback': 'Kontrol iyi',
    'createdAt': endedAt,
  };
}

class _ServerTimestamp {
  const _ServerTimestamp();
}

const Object _serverTimestamp = _ServerTimestamp();

class _RulesClient {
  const _RulesClient({this.idToken, this.uid});

  const _RulesClient.admin() : idToken = 'owner', uid = 'admin';

  final String? idToken;
  final String? uid;

  static Future<_RulesClient> signUp() async {
    final response = await _sendRequest(
      method: 'POST',
      uri: Uri.parse(
        'http://$_authHost/identitytoolkit.googleapis.com/v1/accounts:signUp?key=fake-api-key',
      ),
      body: <String, Object?>{'returnSecureToken': true},
    );

    expect(response.statusCode, 200, reason: response.body);

    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    return _RulesClient(
      idToken: decoded['idToken'] as String,
      uid: decoded['localId'] as String,
    );
  }

  Future<_RestResponse> getDocument(String path) {
    return _sendRequest(
      method: 'GET',
      uri: Uri.parse(
        'http://$_firestoreHost/v1/projects/$_projectId/databases/(default)/documents/$path',
      ),
      idToken: idToken,
    );
  }

  Future<_RestResponse> setDocument(String path, Map<String, Object?> data) {
    return _sendRequest(
      method: 'PATCH',
      uri: Uri.parse(
        'http://$_firestoreHost/v1/projects/$_projectId/databases/(default)/documents/$path',
      ),
      idToken: idToken,
      body: <String, Object?>{'fields': _encodeFields(data)},
    );
  }

  Future<_RestResponse> commitDocument(
    String path,
    Map<String, Object?> data, {
    bool merge = false,
    bool? exists,
  }) {
    final plainFields = <String, Object?>{};
    final transforms = <Map<String, Object?>>[];
    for (final entry in data.entries) {
      if (entry.value is _ServerTimestamp) {
        transforms.add(<String, Object?>{
          'fieldPath': entry.key,
          'setToServerValue': 'REQUEST_TIME',
        });
      } else {
        plainFields[entry.key] = entry.value;
      }
    }

    final write = <String, Object?>{
      'update': <String, Object?>{
        'name': 'projects/$_projectId/databases/(default)/documents/$path',
        'fields': _encodeFields(plainFields),
      },
      if (merge)
        'updateMask': <String, Object?>{
          'fieldPaths': plainFields.keys.toList(growable: false),
        },
      if (transforms.isNotEmpty) 'updateTransforms': transforms,
      if (exists != null)
        'currentDocument': <String, Object?>{'exists': exists},
    };

    return _sendRequest(
      method: 'POST',
      uri: Uri.parse(
        'http://$_firestoreHost/v1/projects/$_projectId/databases/(default)/documents:commit',
      ),
      idToken: idToken,
      body: <String, Object?>{
        'writes': <Object?>[write],
      },
    );
  }

  Future<_RestResponse> deleteDocument(String path) {
    return _sendRequest(
      method: 'DELETE',
      uri: Uri.parse(
        'http://$_firestoreHost/v1/projects/$_projectId/databases/(default)/documents/$path',
      ),
      idToken: idToken,
    );
  }
}

Future<_RestResponse> _sendRequest({
  required String method,
  required Uri uri,
  String? idToken,
  Object? body,
}) async {
  final client = HttpClient();

  try {
    final request = await client.openUrl(method, uri);
    request.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
    if (idToken != null) {
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $idToken');
    }
    if (body != null) {
      request.add(utf8.encode(jsonEncode(body)));
    }

    final response = await request.close();
    final responseBody = await utf8.decodeStream(response);
    return _RestResponse(response.statusCode, responseBody);
  } finally {
    client.close(force: true);
  }
}

Map<String, Object?> _encodeFields(Map<String, Object?> data) {
  return data.map(
    (key, value) => MapEntry<String, Object?>(key, _encodeValue(value)),
  );
}

Map<String, Object?> _encodeValue(Object? value) {
  if (value == null) {
    return <String, Object?>{'nullValue': null};
  }
  if (value is bool) {
    return <String, Object?>{'booleanValue': value};
  }
  if (value is int) {
    return <String, Object?>{'integerValue': value.toString()};
  }
  if (value is double) {
    return <String, Object?>{'doubleValue': value};
  }
  if (value is String) {
    return <String, Object?>{'stringValue': value};
  }
  if (value is DateTime) {
    return <String, Object?>{'timestampValue': value.toUtc().toIso8601String()};
  }
  if (value is Map) {
    final fields = <String, Object?>{};
    for (final entry in value.entries) {
      final key = entry.key;
      if (key is! String) {
        throw UnsupportedError('Unsupported Firestore map key: $key');
      }
      fields[key] = entry.value;
    }
    return <String, Object?>{
      'mapValue': <String, Object?>{'fields': _encodeFields(fields)},
    };
  }
  if (value is List) {
    return <String, Object?>{
      'arrayValue': <String, Object?>{
        'values': value.map(_encodeValue).toList(growable: false),
      },
    };
  }

  throw UnsupportedError('Unsupported Firestore test value: $value');
}

class _RestResponse {
  const _RestResponse(this.statusCode, this.body);

  final int statusCode;
  final String body;
}
