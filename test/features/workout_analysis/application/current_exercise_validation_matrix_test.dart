import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/exercise_catalog.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/exercise_definition.dart';

class _MatrixRow {
  const _MatrixRow({
    required this.id,
    required this.r5R6Status,
    required this.maturity,
  });

  final String id;
  final String r5R6Status;
  final String maturity;
}

List<_MatrixRow> _parseMatrixRows(String contents) {
  final rows = <_MatrixRow>[];
  final rowPattern = RegExp(
    r'^\| `([^`]+)` \| ([^|]+) \| ([^|]+) \| ([^|]+) \| ([^|]+) \| ([^|]+) \| `([^`]+)` \| ([^|]+) \|$',
    multiLine: true,
  );
  for (final match in rowPattern.allMatches(contents)) {
    rows.add(
      _MatrixRow(
        id: match.group(1)!.trim(),
        r5R6Status: match.group(5)!.trim(),
        maturity: match.group(7)!.trim(),
      ),
    );
  }
  return rows;
}

void main() {
  test(
    'current exercise validation matrix matches the runtime catalog ids and maturity tiers',
    () {
      final matrix = File('docs/current_exercise_validation_matrix.md');

      expect(matrix.existsSync(), isTrue);

      final contents = matrix.readAsStringSync();
      final documentedIds = RegExp(
        r'^\| `([^`]+)` \|',
        multiLine: true,
      ).allMatches(contents).map((match) => match.group(1)!).toList();
      final rows = _parseMatrixRows(contents);
      const catalog = ExerciseCatalog();
      final supportedDefinitions = catalog.definitions
          .where((definition) => definition.isAnalysisSupported)
          .toList(growable: false);
      final runtimeIds = supportedDefinitions
          .map((definition) => definition.id)
          .toList(growable: false);

      expect(documentedIds, hasLength(runtimeIds.length));
      expect(documentedIds.toSet(), hasLength(documentedIds.length));
      expect(documentedIds, unorderedEquals(runtimeIds));
      expect(rows, hasLength(runtimeIds.length));

      final validMaturityNames = ExerciseMaturity.values
          .map((maturity) => maturity.name)
          .toSet();
      final catalogById = <String, ExerciseDefinition>{
        for (final definition in supportedDefinitions)
          definition.id: definition,
      };

      for (final row in rows) {
        final definition = catalogById[row.id]!;
        expect(row.r5R6Status, isNotEmpty, reason: row.id);
        expect(
          validMaturityNames,
          contains(row.maturity),
          reason: 'Unsupported maturity "${row.maturity}" for ${row.id}',
        );
        expect(
          row.r5R6Status.contains('Blocked / Deferred') &&
              row.maturity == ExerciseMaturity.validated.name,
          isFalse,
          reason: '${row.id} is Blocked/Deferred in R6 so cannot be validated.',
        );
        expect(
          row.maturity,
          definition.maturity.name,
          reason:
              'Matrix maturity mismatch for ${row.id}: '
              'docs=${row.maturity}, catalog=${definition.maturity.name}',
        );
      }

      expect(contents, contains('Canonical hareket sayısı: **34**'));
      expect(contents, contains('Range-rep hareket: **30**'));
      expect(contents, contains('Hold hareket: **4**'));
    },
  );
}
