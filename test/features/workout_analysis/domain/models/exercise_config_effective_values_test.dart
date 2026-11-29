import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/engine_kind.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/exercise_catalog.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/analysis_signal_role.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/exercise_config.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/range_rep_contract.dart';

class _ExpectedRangeRepGates {
  const _ExpectedRangeRepGates({
    required this.formCheckEnabled,
    required this.formThreshold,
    required this.targetMinAngleEnabled,
    required this.targetMinAngle,
    this.targetMaxAngle,
  });

  final bool formCheckEnabled;
  final double? formThreshold;
  final bool targetMinAngleEnabled;
  final double? targetMinAngle;
  final double? targetMaxAngle;
}

const Map<String, _ExpectedRangeRepGates> _expectedRangeRepGatesById =
    <String, _ExpectedRangeRepGates>{
      'bent_knee_leg_raise': _ExpectedRangeRepGates(
        formCheckEnabled: false,
        formThreshold: null,
        targetMinAngleEnabled: true,
        targetMinAngle: 72.0,
      ),
      'biceps_curl': _ExpectedRangeRepGates(
        formCheckEnabled: true,
        formThreshold: 150.0,
        targetMinAngleEnabled: true,
        targetMinAngle: 75.0,
      ),
      'calf_raise': _ExpectedRangeRepGates(
        formCheckEnabled: true,
        formThreshold: 160.0,
        targetMinAngleEnabled: false,
        targetMinAngle: null,
        targetMaxAngle: 125.0,
      ),
      'crunch': _ExpectedRangeRepGates(
        formCheckEnabled: false,
        formThreshold: null,
        targetMinAngleEnabled: true,
        targetMinAngle: 105.0,
      ),
      'floor_chest_press': _ExpectedRangeRepGates(
        formCheckEnabled: false,
        formThreshold: null,
        targetMinAngleEnabled: false,
        targetMinAngle: null,
        targetMaxAngle: 170.0,
      ),
      'frog_pump': _ExpectedRangeRepGates(
        formCheckEnabled: false,
        formThreshold: null,
        targetMinAngleEnabled: false,
        targetMinAngle: null,
        targetMaxAngle: 165.0,
      ),
      'front_raise': _ExpectedRangeRepGates(
        formCheckEnabled: true,
        formThreshold: 145.0,
        targetMinAngleEnabled: false,
        targetMinAngle: null,
        targetMaxAngle: 95.0,
      ),
      'glute_bridge': _ExpectedRangeRepGates(
        formCheckEnabled: false,
        formThreshold: null,
        targetMinAngleEnabled: false,
        targetMinAngle: null,
        targetMaxAngle: 170.0,
      ),
      'good_morning': _ExpectedRangeRepGates(
        formCheckEnabled: true,
        formThreshold: 140.0,
        targetMinAngleEnabled: true,
        targetMinAngle: 100.0,
      ),
      'jumping_jack': _ExpectedRangeRepGates(
        formCheckEnabled: true,
        formThreshold: 95.0,
        targetMinAngleEnabled: false,
        targetMinAngle: null,
        targetMaxAngle: 130.0,
      ),
      'lateral_raise': _ExpectedRangeRepGates(
        formCheckEnabled: true,
        formThreshold: 145.0,
        targetMinAngleEnabled: false,
        targetMinAngle: null,
        targetMaxAngle: 90.0,
      ),
      'lying_leg_raise': _ExpectedRangeRepGates(
        formCheckEnabled: true,
        formThreshold: 155.0,
        targetMinAngleEnabled: true,
        targetMinAngle: 90.0,
      ),
      'lying_triceps_extension': _ExpectedRangeRepGates(
        formCheckEnabled: false,
        formThreshold: null,
        targetMinAngleEnabled: false,
        targetMinAngle: null,
        targetMaxAngle: 170.0,
      ),
      'overhead_triceps_extension': _ExpectedRangeRepGates(
        formCheckEnabled: true,
        formThreshold: 140.0,
        targetMinAngleEnabled: false,
        targetMinAngle: null,
        targetMaxAngle: 170.0,
      ),
      'push_up': _ExpectedRangeRepGates(
        formCheckEnabled: true,
        formThreshold: 150.0,
        targetMinAngleEnabled: true,
        targetMinAngle: 85.0,
      ),
      'reverse_crunch': _ExpectedRangeRepGates(
        formCheckEnabled: false,
        formThreshold: null,
        targetMinAngleEnabled: true,
        targetMinAngle: 62.0,
      ),
      'romanian_deadlift': _ExpectedRangeRepGates(
        formCheckEnabled: true,
        formThreshold: 140.0,
        targetMinAngleEnabled: true,
        targetMinAngle: 100.0,
      ),
      'shoulder_press': _ExpectedRangeRepGates(
        formCheckEnabled: false,
        formThreshold: null,
        targetMinAngleEnabled: false,
        targetMinAngle: null,
        targetMaxAngle: 170.0,
      ),
      'sit_up': _ExpectedRangeRepGates(
        formCheckEnabled: true,
        formThreshold: 60.0,
        targetMinAngleEnabled: true,
        targetMinAngle: 70.0,
      ),
      'squat': _ExpectedRangeRepGates(
        formCheckEnabled: true,
        formThreshold: 45.0,
        targetMinAngleEnabled: true,
        targetMinAngle: 70.0,
      ),
      'standing_hamstring_curl': _ExpectedRangeRepGates(
        formCheckEnabled: false,
        formThreshold: null,
        targetMinAngleEnabled: true,
        targetMinAngle: 85.0,
      ),
      'standing_hip_abduction': _ExpectedRangeRepGates(
        formCheckEnabled: true,
        formThreshold: 150.0,
        targetMinAngleEnabled: true,
        targetMinAngle: 120.0,
      ),
      'standing_hip_extension': _ExpectedRangeRepGates(
        formCheckEnabled: true,
        formThreshold: 150.0,
        targetMinAngleEnabled: true,
        targetMinAngle: 160.0,
      ),
      'standing_knee_raise': _ExpectedRangeRepGates(
        formCheckEnabled: true,
        formThreshold: 55.0,
        targetMinAngleEnabled: true,
        targetMinAngle: 85.0,
      ),
      'standing_straight_leg_raise': _ExpectedRangeRepGates(
        formCheckEnabled: true,
        formThreshold: 155.0,
        targetMinAngleEnabled: true,
        targetMinAngle: 95.0,
      ),
      'lunge': _ExpectedRangeRepGates(
        formCheckEnabled: false,
        formThreshold: null,
        targetMinAngleEnabled: true,
        targetMinAngle: 100.0,
      ),
      'triceps_dip': _ExpectedRangeRepGates(
        formCheckEnabled: true,
        formThreshold: 100.0,
        targetMinAngleEnabled: true,
        targetMinAngle: 90.0,
      ),
      'upright_row': _ExpectedRangeRepGates(
        formCheckEnabled: false,
        formThreshold: null,
        targetMinAngleEnabled: false,
        targetMinAngle: null,
        targetMaxAngle: 90.0,
      ),
      'v_up': _ExpectedRangeRepGates(
        formCheckEnabled: false,
        formThreshold: null,
        targetMinAngleEnabled: true,
        targetMinAngle: 75.0,
      ),
      'y_raise': _ExpectedRangeRepGates(
        formCheckEnabled: true,
        formThreshold: 145.0,
        targetMinAngleEnabled: false,
        targetMinAngle: null,
        targetMaxAngle: 135.0,
      ),
    };

void main() {
  const catalog = ExerciseCatalog();

  test(
    'every catalog exercise parses and preserves expected form/angle gates',
    () {
      expect(catalog.definitions, hasLength(34));
      expect(_expectedRangeRepGatesById, hasLength(30));

      var rangeRepCount = 0;
      var holdCount = 0;

      for (final definition in catalog.definitions) {
        final rawJson =
            jsonDecode(
                  File(definition.analysisConfigAssetPath).readAsStringSync(),
                )
                as Map<String, dynamic>;
        final config = ExerciseConfig.fromMap(rawJson);

        switch (definition.analysisEngineKind) {
          case EngineKind.rangeRep:
          case EngineKind.alternatingRep:
            rangeRepCount += 1;
            final expected = _expectedRangeRepGatesById[definition.id];
            expect(
              expected,
              isNotNull,
              reason: 'Missing expected gates for ${definition.id}',
            );

            final contract = definition.analysisRangeRepContract;
            expect(config.formCheckEnabled, expected!.formCheckEnabled);
            expect(config.activeFormThreshold, expected.formThreshold);
            expect(
              config.formThreshold,
              expected.formThreshold ?? 0.0,
              reason: definition.id,
            );
            expect(
              config.resolveFormThreshold(offset: 5.0),
              expected.formCheckEnabled
                  ? (expected.formThreshold! + 5.0).clamp(0.0, 180.0)
                  : 0.0,
              reason: definition.id,
            );

            if (!expected.formCheckEnabled) {
              expect(
                contract.signalHasRole(
                  RangeRepSignal.formMetric,
                  AnalysisSignalRole.technique,
                ),
                isFalse,
                reason:
                    '${definition.id} disables form check and must not treat formMetric as technique',
              );
            }

            final expectsMinAngle =
                contract.primaryMetricDirection ==
                RangeRepPrimaryMetricDirection.decreasingToPeak;
            expect(
              config.targetMinAngleEnabled,
              expectsMinAngle,
              reason: definition.id,
            );
            expect(
              config.targetMinAngleEnabled,
              expected.targetMinAngleEnabled,
              reason: definition.id,
            );
            expect(
              config.activeTargetMinAngle,
              expected.targetMinAngle,
              reason: definition.id,
            );
            expect(
              config.effectiveTargetMinAngle,
              expected.targetMinAngle ?? 0.0,
              reason: definition.id,
            );
            expect(
              config.targetMaxAngle,
              expected.targetMaxAngle,
              reason: definition.id,
            );
          case EngineKind.hold:
            holdCount += 1;
            expect(config.formCheckEnabled, isFalse, reason: definition.id);
            expect(config.activeFormThreshold, isNull, reason: definition.id);
            expect(
              config.targetMinAngleEnabled,
              isFalse,
              reason: definition.id,
            );
            expect(config.activeTargetMinAngle, isNull, reason: definition.id);
            expect(config.holdSignals, isNotNull, reason: definition.id);
        }
      }

      expect(rangeRepCount, 30);
      expect(holdCount, 4);
    },
  );
}
