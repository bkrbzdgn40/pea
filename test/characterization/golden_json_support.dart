import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

const String defaultCharacterizationGoldensPath =
    'test/characterization/goldens';

bool get isUpdateGoldensEnabled =>
    Platform.environment['UPDATE_GOLDENS'] == '1';

/// Converts arbitrary Dart / Firestore objects into deterministic JSON-safe
/// structures suitable for character-for-character golden comparison.
Object? normalizeSnapshotJson(Object? value) {
  if (value == null || value is bool || value is String || value is int) {
    return value;
  }
  if (value is double) {
    if (!value.isFinite) {
      throw ArgumentError.value(
        value,
        'value',
        'Golden snapshots cannot contain non-finite doubles.',
      );
    }
    return double.parse(value.toStringAsFixed(6));
  }
  if (value is Timestamp) {
    return <String, Object?>{
      '_firestoreTimestamp': value.toDate().toUtc().toIso8601String(),
    };
  }
  if (value is DateTime) {
    return value.toUtc().toIso8601String();
  }
  if (value is Enum) {
    return value.name;
  }
  if (value is List) {
    return value.map(normalizeSnapshotJson).toList(growable: false);
  }
  if (value is Map) {
    final normalized = <String, Object?>{};
    for (final entry in value.entries) {
      normalized[entry.key.toString()] = normalizeSnapshotJson(entry.value);
    }
    return normalized;
  }
  throw ArgumentError.value(
    value,
    'value',
    'Unsupported type ${value.runtimeType} in golden snapshot.',
  );
}

/// Compares [actual] against `goldens/<goldenFileName>`.
///
/// Rewrites the golden file **only** when `UPDATE_GOLDENS=1` (or when
/// [updateGoldensOverride] is explicitly `true` in unit tests). Normal runs
/// assert strict equality without mutating disk.
void expectMatchesGoldenJson(
  Object? actual, {
  required String goldenFileName,
  bool? updateGoldensOverride,
  Directory? goldensDirectoryOverride,
}) {
  final dir =
      goldensDirectoryOverride ?? Directory(defaultCharacterizationGoldensPath);
  final file = File('${dir.path}${Platform.pathSeparator}$goldenFileName');
  final normalizedActual = normalizeSnapshotJson(actual);
  final shouldUpdate = updateGoldensOverride ?? isUpdateGoldensEnabled;

  if (shouldUpdate) {
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    final encoded = const JsonEncoder.withIndent(
      '  ',
    ).convert(normalizedActual);
    file.writeAsStringSync('$encoded\n');
    return;
  }

  expect(
    file.existsSync(),
    isTrue,
    reason:
        'Missing characterization golden ${file.path}. '
        'Run with UPDATE_GOLDENS=1 only for intentional behavior changes.',
  );

  final expectedDecoded = jsonDecode(file.readAsStringSync());
  expect(normalizedActual, equals(expectedDecoded));
}
