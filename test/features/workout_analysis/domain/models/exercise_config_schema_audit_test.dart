import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/engine_kind.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/exercise_catalog.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/exercise_definition.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/generic_rep_engine.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/exercise_config.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/range_rep_contract.dart';

const String _exerciseConfigDirPath = 'assets/config/exercises';

/// Nine schema and consistency checks defined in `PEA_ANALIZ_2026-11-24.md` §3.2.2.
enum ExerciseConfigSchemaCheck {
  catalogAssetParity,
  fromMapParse,
  explicitRangeRepKeys,
  thresholdDirectionOrder,
  thresholdBandWidth,
  positiveTimingValues,
  genericRepEngineInit,
  noThresholdKeysInHold,
  minLessOrEqualMax,
}

const List<String> _requiredRangeRepExplicitKeys = <String>[
  'thresholdNeutral',
  'thresholdActive',
  'thresholdPeak',
  'idealDescentSeconds',
  'idealAscentSeconds',
  'tempoToleranceRatio',
  'formCheckEnabled',
  'targetMinAngleEnabled',
  'tempoPenaltyPerSecond',
  'rangeRepSignals',
  'rangeRepPhaseQuality',
  'rangeRepScoreWeights',
];

class _KnownConfigViolation {
  const _KnownConfigViolation({
    required this.assetPath,
    required this.checks,
    required this.reason,
  });

  final String assetPath;
  final Set<ExerciseConfigSchemaCheck> checks;
  final String reason;
}

/// Ratchet allowlist for pre-existing schema audit violations (read-only JSON phase).
///
/// Entries here must NEVER be expanded casually. When Faz 2 fixes a config, remove
/// its repaired check/entry here; leaving a resolved violation here fails the audit.
const List<_KnownConfigViolation> _knownViolations = <_KnownConfigViolation>[
  _KnownConfigViolation(
    assetPath: 'assets/config/exercises/calf_raise.json',
    checks: <ExerciseConfigSchemaCheck>{
      ExerciseConfigSchemaCheck.thresholdBandWidth,
      ExerciseConfigSchemaCheck.positiveTimingValues,
    },
    reason:
        'B-03: calf_raise dar eşik bandı (N=120, A=121, P=122; |N-A|=1° < 5°, '
        '|N-P|=2° < 10°) ve 0 ms faz kalite eşikleri; Faz 2 [2.3] ile çözülecek.',
  ),
  _KnownConfigViolation(
    assetPath: 'assets/config/exercises/standing_hip_extension.json',
    checks: <ExerciseConfigSchemaCheck>{
      ExerciseConfigSchemaCheck.thresholdBandWidth,
      ExerciseConfigSchemaCheck.positiveTimingValues,
    },
    reason:
        'B-03: standing_hip_extension dar eşik bandı (N=172, A=170, P=163; '
        '|N-A|=2° < 5°, |N-P|=9° < 10°) ve 0 ms faz kalite eşikleri; '
        'Faz 2 [2.3] ile çözülecek.',
  ),
  _KnownConfigViolation(
    assetPath: 'assets/config/exercises/lateral_raise.json',
    checks: <ExerciseConfigSchemaCheck>{
      ExerciseConfigSchemaCheck.thresholdBandWidth,
    },
    reason:
        'B-03: lateral_raise dar N-A eşik bandı (N=32, A=35; |N-A|=3° < 5°); '
        'Faz 2 [2.3] ile çözülecek.',
  ),
];

class _SchemaFinding {
  const _SchemaFinding({
    required this.assetPath,
    required this.check,
    required this.message,
  });

  final String assetPath;
  final ExerciseConfigSchemaCheck check;
  final String message;

  @override
  String toString() => '[$assetPath] ${check.name}: $message';
}

class _SchemaAuditReport {
  const _SchemaAuditReport({
    required this.findings,
    required this.parsedCount,
    required this.genericRepInitializedCount,
  });

  final List<_SchemaFinding> findings;
  final int parsedCount;
  final int genericRepInitializedCount;

  Map<String, Set<ExerciseConfigSchemaCheck>> get checksByAssetPath {
    final grouped = <String, Set<ExerciseConfigSchemaCheck>>{};
    for (final finding in findings) {
      grouped
          .putIfAbsent(finding.assetPath, () => <ExerciseConfigSchemaCheck>{})
          .add(finding.check);
    }
    return grouped;
  }
}

class _RatchetEvaluation {
  const _RatchetEvaluation({
    required this.unexpectedFindings,
    required this.staleViolations,
  });

  final List<_SchemaFinding> unexpectedFindings;
  final List<String> staleViolations;

  bool get isClean => unexpectedFindings.isEmpty && staleViolations.isEmpty;
}

Map<String, Object?> _loadRawJsonByAssetPath() {
  final directory = Directory(_exerciseConfigDirPath);
  if (!directory.existsSync()) {
    throw StateError('Missing directory: $_exerciseConfigDirPath');
  }

  final files =
      directory
          .listSync()
          .whereType<File>()
          .where((File file) => file.path.endsWith('.json'))
          .toList()
        ..sort((File a, File b) => a.path.compareTo(b.path));

  final loaded = <String, Object?>{};
  for (final file in files) {
    final normalizedPath = file.path.replaceAll('\\', '/');
    loaded[normalizedPath] = jsonDecode(file.readAsStringSync());
  }
  return loaded;
}

Map<String, Object?> _cloneJsonMapMap(Map<String, Object?> source) {
  final copy = <String, Object?>{};
  for (final entry in source.entries) {
    copy[entry.key] = _deepCloneJsonValue(entry.value);
  }
  return copy;
}

Object? _deepCloneJsonValue(Object? value) {
  if (value is Map) {
    final result = <String, Object?>{};
    for (final entry in value.entries) {
      result[entry.key.toString()] = _deepCloneJsonValue(entry.value);
    }
    return result;
  }
  if (value is List) {
    return value.map(_deepCloneJsonValue).toList();
  }
  return value;
}

_SchemaAuditReport _runSchemaAudit({
  required List<ExerciseDefinition> definitions,
  required Map<String, Object?> rawJsonByAssetPath,
}) {
  final findings = <_SchemaFinding>[];
  var parsedCount = 0;
  var genericRepInitializedCount = 0;

  // Check 1: two-way parity between ExerciseCatalog configAssetPath and assets/config/exercises/*.json.
  final definitionsByAssetPath = <String, ExerciseDefinition>{};
  for (final definition in definitions) {
    if (!definition.isAnalysisSupported) {
      findings.add(
        _SchemaFinding(
          assetPath: definition.id,
          check: ExerciseConfigSchemaCheck.catalogAssetParity,
          message: 'Definition does not declare supported analysis.',
        ),
      );
      continue;
    }

    final assetPath = definition.analysisConfigAssetPath;
    if (definitionsByAssetPath.containsKey(assetPath)) {
      findings.add(
        _SchemaFinding(
          assetPath: assetPath,
          check: ExerciseConfigSchemaCheck.catalogAssetParity,
          message:
              'Duplicate configAssetPath registered in ExerciseCatalog for ${definition.id}.',
        ),
      );
      continue;
    }
    definitionsByAssetPath[assetPath] = definition;

    if (!rawJsonByAssetPath.containsKey(assetPath)) {
      findings.add(
        _SchemaFinding(
          assetPath: assetPath,
          check: ExerciseConfigSchemaCheck.catalogAssetParity,
          message:
              'Missing JSON asset referenced by catalog entry ${definition.id}.',
        ),
      );
    }
  }

  for (final diskAssetPath in rawJsonByAssetPath.keys) {
    if (!definitionsByAssetPath.containsKey(diskAssetPath)) {
      findings.add(
        _SchemaFinding(
          assetPath: diskAssetPath,
          check: ExerciseConfigSchemaCheck.catalogAssetParity,
          message:
              'Orphan JSON asset not referenced by any ExerciseCatalog definition.',
        ),
      );
    }
  }

  // Checks 2-9 across all catalog-linked assets.
  final sortedAssetPaths = definitionsByAssetPath.keys.toList()..sort();
  for (final assetPath in sortedAssetPaths) {
    final definition = definitionsByAssetPath[assetPath]!;
    if (!rawJsonByAssetPath.containsKey(assetPath)) {
      continue;
    }

    final rawValue = rawJsonByAssetPath[assetPath];
    if (rawValue is! Map<String, dynamic>) {
      findings.add(
        _SchemaFinding(
          assetPath: assetPath,
          check: ExerciseConfigSchemaCheck.fromMapParse,
          message: 'Root JSON value must be a JSON object.',
        ),
      );
      continue;
    }

    // Check 2: ExerciseConfig.fromMap parses without throwing.
    ExerciseConfig? parsedConfig;
    try {
      parsedConfig = ExerciseConfig.fromMap(rawValue);
      parsedCount += 1;
    } catch (error) {
      findings.add(
        _SchemaFinding(
          assetPath: assetPath,
          check: ExerciseConfigSchemaCheck.fromMapParse,
          message: 'ExerciseConfig.fromMap threw: $error',
        ),
      );
    }

    final engineKind = definition.analysisEngineKind;
    switch (engineKind) {
      case EngineKind.rangeRep:
      case EngineKind.alternatingRep:
        final contract = definition.analysisRangeRepContract;

        // Check 3: explicit required range-rep keys and flag/threshold invariants.
        final missingOrNullKeys = _requiredRangeRepExplicitKeys
            .where(
              (String key) =>
                  !rawValue.containsKey(key) || rawValue[key] == null,
            )
            .toList(growable: false);
        if (missingOrNullKeys.isNotEmpty) {
          findings.add(
            _SchemaFinding(
              assetPath: assetPath,
              check: ExerciseConfigSchemaCheck.explicitRangeRepKeys,
              message:
                  'Missing or null required range-rep keys: ${missingOrNullKeys.join(', ')}',
            ),
          );
        }

        final explicitFlagIssues = <String>[];
        final formCheckEnabled = rawValue['formCheckEnabled'];
        if (formCheckEnabled != null && formCheckEnabled is! bool) {
          explicitFlagIssues.add('formCheckEnabled must be a bool');
        } else if (formCheckEnabled == true) {
          final formThreshold = rawValue['formThreshold'];
          if (formThreshold is! num || formThreshold <= 0) {
            explicitFlagIssues.add(
              'formThreshold must be > 0 when formCheckEnabled is true',
            );
          }
        } else if (formCheckEnabled == false) {
          if (rawValue.containsKey('formThreshold')) {
            explicitFlagIssues.add(
              'formThreshold must be omitted (no 0 sentinel) when formCheckEnabled is false',
            );
          }
        }

        final targetMinAngleEnabled = rawValue['targetMinAngleEnabled'];
        if (targetMinAngleEnabled != null && targetMinAngleEnabled is! bool) {
          explicitFlagIssues.add('targetMinAngleEnabled must be a bool');
        } else if (targetMinAngleEnabled == true) {
          final targetMinAngle = rawValue['targetMinAngle'];
          if (targetMinAngle is! num || targetMinAngle <= 0) {
            explicitFlagIssues.add(
              'targetMinAngle must be > 0 when targetMinAngleEnabled is true',
            );
          }
        } else if (targetMinAngleEnabled == false) {
          final targetMaxAngle = rawValue['targetMaxAngle'];
          if (targetMaxAngle is! num || targetMaxAngle <= 0) {
            explicitFlagIssues.add(
              'targetMaxAngle must be > 0 when targetMinAngleEnabled is false',
            );
          }
          if (rawValue.containsKey('targetMinAngle')) {
            explicitFlagIssues.add(
              'targetMinAngle must be omitted (no 0 sentinel) when targetMinAngleEnabled is false',
            );
          }
        }

        if (explicitFlagIssues.isNotEmpty) {
          findings.add(
            _SchemaFinding(
              assetPath: assetPath,
              check: ExerciseConfigSchemaCheck.explicitRangeRepKeys,
              message: explicitFlagIssues.join('; '),
            ),
          );
        }

        if (parsedConfig != null) {
          // Check 4: threshold ordering matches RangeRepContract direction.
          final isOrdered = switch (contract.primaryMetricDirection) {
            RangeRepPrimaryMetricDirection.decreasingToPeak =>
              parsedConfig.thresholdNeutral > parsedConfig.thresholdActive &&
                  parsedConfig.thresholdActive > parsedConfig.thresholdPeak,
            RangeRepPrimaryMetricDirection.increasingToPeak =>
              parsedConfig.thresholdNeutral < parsedConfig.thresholdActive &&
                  parsedConfig.thresholdActive < parsedConfig.thresholdPeak,
          };
          if (!isOrdered) {
            findings.add(
              _SchemaFinding(
                assetPath: assetPath,
                check: ExerciseConfigSchemaCheck.thresholdDirectionOrder,
                message:
                    'Expected ${contract.primaryMetricDirection.name} ordering '
                    'for N=${parsedConfig.thresholdNeutral}, '
                    'A=${parsedConfig.thresholdActive}, '
                    'P=${parsedConfig.thresholdPeak}.',
              ),
            );
          }

          // Check 5: |N - A| >= 5 and |N - P| >= 10.
          final neutralToActive =
              (parsedConfig.thresholdNeutral - parsedConfig.thresholdActive)
                  .abs();
          final neutralToPeak =
              (parsedConfig.thresholdNeutral - parsedConfig.thresholdPeak)
                  .abs();
          if (neutralToActive < 5.0 || neutralToPeak < 10.0) {
            findings.add(
              _SchemaFinding(
                assetPath: assetPath,
                check: ExerciseConfigSchemaCheck.thresholdBandWidth,
                message:
                    'Threshold band too narrow: |N-A|=$neutralToActive (<5.0) '
                    'or |N-P|=$neutralToPeak (<10.0).',
              ),
            );
          }

          // Check 6 (parsed tempo & phase quality values > 0).
          final timingIssues = <String>[];
          if (parsedConfig.idealDescentSeconds <= 0) {
            timingIssues.add(
              'idealDescentSeconds=${parsedConfig.idealDescentSeconds} <= 0',
            );
          }
          if (parsedConfig.idealAscentSeconds <= 0) {
            timingIssues.add(
              'idealAscentSeconds=${parsedConfig.idealAscentSeconds} <= 0',
            );
          }
          final phaseQuality = parsedConfig.rangeRepPhaseQuality;
          if (phaseQuality == null) {
            timingIssues.add('rangeRepPhaseQuality is null');
          } else {
            if ((phaseQuality.minDescendingMillis ?? 0) <= 0) {
              timingIssues.add(
                'rangeRepPhaseQuality.minDescendingMillis=${phaseQuality.minDescendingMillis} <= 0',
              );
            }
            if ((phaseQuality.minAscendingMillis ?? 0) <= 0) {
              timingIssues.add(
                'rangeRepPhaseQuality.minAscendingMillis=${phaseQuality.minAscendingMillis} <= 0',
              );
            }
          }
          if (timingIssues.isNotEmpty) {
            findings.add(
              _SchemaFinding(
                assetPath: assetPath,
                check: ExerciseConfigSchemaCheck.positiveTimingValues,
                message: timingIssues.join('; '),
              ),
            );
          }

          // Check 7: GenericRepEngine instantiation succeeds without _validateConfig throwing.
          try {
            GenericRepEngine(
              config: GenericRepEngineConfig(
                neutralThreshold: parsedConfig.thresholdNeutral,
                activeThreshold: parsedConfig.thresholdActive,
                peakThreshold: parsedConfig.thresholdPeak,
                completionThreshold: contract.completionThreshold,
                direction: switch (contract.primaryMetricDirection) {
                  RangeRepPrimaryMetricDirection.decreasingToPeak =>
                    GenericRepMetricDirection.decreasingToPeak,
                  RangeRepPrimaryMetricDirection.increasingToPeak =>
                    GenericRepMetricDirection.increasingToPeak,
                },
                activeEntryMargin: contract.activeEntryMargin,
                peakEntryMargin: contract.peakEntryMargin,
                peakExitMargin: contract.peakExitMargin,
                retainPeakEvidenceAcrossActiveTransition:
                    contract.retainPeakEvidenceAcrossActiveTransition,
                allowSparseCycleRecovery: contract.allowSparseCycleRecovery,
                initialNeutralConfirmationDuration:
                    contract.initialNeutralConfirmationDuration,
                returnConfirmationDuration: contract.returnConfirmationDuration,
                neutralConfirmationDuration:
                    contract.neutralConfirmationDuration,
                neutralBaselineWindow: contract.neutralBaselineWindow,
                neutralBaselineThresholdMargin:
                    contract.neutralBaselineThresholdMargin,
              ),
            );
            genericRepInitializedCount += 1;
          } catch (error) {
            findings.add(
              _SchemaFinding(
                assetPath: assetPath,
                check: ExerciseConfigSchemaCheck.genericRepEngineInit,
                message: 'GenericRepEngine threw during initialization: $error',
              ),
            );
          }
        }
      case EngineKind.hold:
        // Check 8: Hold configs must not contain any threshold* field.
        final thresholdPaths = <String>[];
        _collectThresholdKeyPaths(
          value: rawValue,
          path: r'$',
          out: thresholdPaths,
        );
        if (thresholdPaths.isNotEmpty) {
          findings.add(
            _SchemaFinding(
              assetPath: assetPath,
              check: ExerciseConfigSchemaCheck.noThresholdKeysInHold,
              message:
                  'Hold config contains threshold* keys: ${thresholdPaths.join(', ')}',
            ),
          );
        }
    }

    // Check 6 (recursive min*Millis > 0 & ideal*Seconds > 0 across all configs).
    final recursiveTimingIssues = <String>[];
    _collectNonPositiveTimingPaths(
      value: rawValue,
      path: r'$',
      out: recursiveTimingIssues,
    );
    final alreadyReportedTiming = findings.any(
      (_SchemaFinding finding) =>
          finding.assetPath == assetPath &&
          finding.check == ExerciseConfigSchemaCheck.positiveTimingValues,
    );
    if (recursiveTimingIssues.isNotEmpty && !alreadyReportedTiming) {
      findings.add(
        _SchemaFinding(
          assetPath: assetPath,
          check: ExerciseConfigSchemaCheck.positiveTimingValues,
          message: recursiveTimingIssues.join('; '),
        ),
      );
    }

    // Check 9: recursively ensure min <= max for every *Min*/*Max* pair in raw JSON.
    final minMaxIssues = <String>[];
    _collectMinMaxViolations(value: rawValue, path: r'$', out: minMaxIssues);
    if (minMaxIssues.isNotEmpty) {
      findings.add(
        _SchemaFinding(
          assetPath: assetPath,
          check: ExerciseConfigSchemaCheck.minLessOrEqualMax,
          message: minMaxIssues.join('; '),
        ),
      );
    }
  }

  return _SchemaAuditReport(
    findings: List<_SchemaFinding>.unmodifiable(findings),
    parsedCount: parsedCount,
    genericRepInitializedCount: genericRepInitializedCount,
  );
}

void _collectThresholdKeyPaths({
  required Object? value,
  required String path,
  required List<String> out,
}) {
  if (value is Map) {
    for (final entry in value.entries) {
      final key = entry.key.toString();
      final childPath = '$path.$key';
      if (key.startsWith('threshold')) {
        out.add(childPath);
      }
      _collectThresholdKeyPaths(value: entry.value, path: childPath, out: out);
    }
    return;
  }
  if (value is List) {
    for (var i = 0; i < value.length; i += 1) {
      _collectThresholdKeyPaths(value: value[i], path: '$path[$i]', out: out);
    }
  }
}

final RegExp _minMillisKeyPattern = RegExp(r'^min.*Millis$');
final RegExp _idealSecondsKeyPattern = RegExp(r'^ideal.*Seconds$');
final RegExp _leadingMinCamelPattern = RegExp(r'^min([A-Z0-9_].*)$');

void _collectNonPositiveTimingPaths({
  required Object? value,
  required String path,
  required List<String> out,
}) {
  if (value is Map) {
    for (final entry in value.entries) {
      final key = entry.key.toString();
      final childPath = '$path.$key';
      if (_minMillisKeyPattern.hasMatch(key) ||
          _idealSecondsKeyPattern.hasMatch(key)) {
        final rawNumber = entry.value;
        if (rawNumber is! num || rawNumber <= 0) {
          out.add('$childPath=$rawNumber (expected > 0)');
        }
      }
      _collectNonPositiveTimingPaths(
        value: entry.value,
        path: childPath,
        out: out,
      );
    }
    return;
  }
  if (value is List) {
    for (var i = 0; i < value.length; i += 1) {
      _collectNonPositiveTimingPaths(
        value: value[i],
        path: '$path[$i]',
        out: out,
      );
    }
  }
}

void _collectMinMaxViolations({
  required Object? value,
  required String path,
  required List<String> out,
}) {
  if (value is Map) {
    final stringKeyMap = <String, Object?>{
      for (final entry in value.entries) entry.key.toString(): entry.value,
    };

    for (final entry in stringKeyMap.entries) {
      final minKey = entry.key;
      final candidateMaxKeys = <String>{
        if (minKey.contains('Min')) minKey.replaceFirst('Min', 'Max'),
        if (_leadingMinCamelPattern.hasMatch(minKey))
          'max${_leadingMinCamelPattern.firstMatch(minKey)!.group(1)!}',
      };

      for (final maxKey in candidateMaxKeys) {
        if (!stringKeyMap.containsKey(maxKey)) {
          continue;
        }
        final minVal = entry.value;
        final maxVal = stringKeyMap[maxKey];
        if (minVal == null || maxVal == null) {
          continue;
        }
        if (minVal is! num || maxVal is! num) {
          out.add('$path.($minKey=$minVal, $maxKey=$maxVal) non-numeric pair');
          continue;
        }
        if (minVal > maxVal) {
          out.add('$path.$minKey ($minVal) > $path.$maxKey ($maxVal)');
        }
      }

      _collectMinMaxViolations(
        value: entry.value,
        path: '$path.$minKey',
        out: out,
      );
    }
    return;
  }
  if (value is List) {
    for (var i = 0; i < value.length; i += 1) {
      _collectMinMaxViolations(value: value[i], path: '$path[$i]', out: out);
    }
  }
}

_RatchetEvaluation _evaluateKnownViolationsRatchet({
  required _SchemaAuditReport report,
  required List<_KnownConfigViolation> knownViolations,
}) {
  final expectedByAsset = <String, Set<ExerciseConfigSchemaCheck>>{};
  for (final known in knownViolations) {
    if (known.reason.trim().isEmpty) {
      throw StateError(
        'Known violation reason must be non-empty: ${known.assetPath}',
      );
    }
    if (known.checks.isEmpty) {
      throw StateError(
        'Known violation checks must be non-empty: ${known.assetPath}',
      );
    }
    if (expectedByAsset.containsKey(known.assetPath)) {
      throw StateError('Duplicate _knownViolations entry: ${known.assetPath}');
    }
    expectedByAsset[known.assetPath] = Set<ExerciseConfigSchemaCheck>.of(
      known.checks,
    );
  }

  final unexpectedFindings = <_SchemaFinding>[];
  for (final finding in report.findings) {
    final allowedChecks = expectedByAsset[finding.assetPath];
    if (allowedChecks == null || !allowedChecks.contains(finding.check)) {
      unexpectedFindings.add(finding);
    }
  }

  final actualByAsset = report.checksByAssetPath;
  final staleViolations = <String>[];
  for (final known in knownViolations) {
    final actualChecks =
        actualByAsset[known.assetPath] ?? const <ExerciseConfigSchemaCheck>{};
    final resolvedChecks = known.checks.difference(actualChecks);
    if (resolvedChecks.isNotEmpty) {
      staleViolations.add(
        '${known.assetPath}: resolved checks '
        '${resolvedChecks.map((ExerciseConfigSchemaCheck c) => c.name).join(', ')} '
        'must be removed from _knownViolations (list can only shrink).',
      );
    }
  }

  return _RatchetEvaluation(
    unexpectedFindings: List<_SchemaFinding>.unmodifiable(unexpectedFindings),
    staleViolations: List<String>.unmodifiable(staleViolations),
  );
}

void _assertMatchesKnownViolations({
  required _SchemaAuditReport report,
  required List<_KnownConfigViolation> knownViolations,
}) {
  final ratchet = _evaluateKnownViolationsRatchet(
    report: report,
    knownViolations: knownViolations,
  );

  if (ratchet.unexpectedFindings.isNotEmpty) {
    fail(
      'Unexpected exercise config schema violations detected:\n'
      '${ratchet.unexpectedFindings.map((_SchemaFinding f) => ' - $f').join('\n')}',
    );
  }

  if (ratchet.staleViolations.isNotEmpty) {
    fail(
      'Stale _knownViolations entries detected (config fixed; update ratchet list):\n'
      '${ratchet.staleViolations.map((String s) => ' - $s').join('\n')}',
    );
  }
}

void main() {
  const catalog = ExerciseCatalog();

  group('Exercise config JSON schema audit', () {
    test(
      'catalog configAssetPath values and assets/config/exercises/*.json match 1-to-1 (34/34)',
      () {
        final rawJsonByAssetPath = _loadRawJsonByAssetPath();
        final definitions = catalog.definitions;

        expect(definitions, hasLength(34));
        expect(rawJsonByAssetPath.keys, hasLength(34));

        final catalogPaths = definitions
            .map((ExerciseDefinition d) => d.analysisConfigAssetPath)
            .toSet();
        final diskPaths = rawJsonByAssetPath.keys.toSet();

        expect(catalogPaths, hasLength(34));
        expect(catalogPaths.difference(diskPaths), isEmpty);
        expect(diskPaths.difference(catalogPaths), isEmpty);
        expect(
          definitions
              .firstWhere((ExerciseDefinition d) => d.id == 'lunge')
              .analysisConfigAssetPath,
          'assets/config/exercises/stationary_lunge.json',
        );
      },
    );

    test(
      'all 34 exercise JSON configs parse via ExerciseConfig.fromMap without throwing',
      () {
        final rawJsonByAssetPath = _loadRawJsonByAssetPath();
        final report = _runSchemaAudit(
          definitions: catalog.definitions,
          rawJsonByAssetPath: rawJsonByAssetPath,
        );

        expect(report.parsedCount, 34);
        expect(
          report.findings.where(
            (_SchemaFinding f) =>
                f.check == ExerciseConfigSchemaCheck.fromMapParse,
          ),
          isEmpty,
        );
      },
    );

    test(
      'full 9-check schema audit matches _knownViolations ratchet with 3 known violating configs',
      () {
        final rawJsonByAssetPath = _loadRawJsonByAssetPath();
        final report = _runSchemaAudit(
          definitions: catalog.definitions,
          rawJsonByAssetPath: rawJsonByAssetPath,
        );

        expect(report.parsedCount, 34);
        expect(report.genericRepInitializedCount, 30);
        expect(_knownViolations, hasLength(3));
        expect(
          _knownViolations
              .map((_KnownConfigViolation v) => v.assetPath)
              .toSet(),
          const <String>{
            'assets/config/exercises/calf_raise.json',
            'assets/config/exercises/standing_hip_extension.json',
            'assets/config/exercises/lateral_raise.json',
          },
        );
        expect(report.checksByAssetPath.keys.toSet(), hasLength(3));

        _assertMatchesKnownViolations(
          report: report,
          knownViolations: _knownViolations,
        );
      },
    );

    test(
      'negative: removing thresholdPeak on a temporary copy fails the schema audit',
      () {
        final clonedAssets = _cloneJsonMapMap(_loadRawJsonByAssetPath());
        final squatMap =
            clonedAssets['assets/config/exercises/squat.json']!
                as Map<String, dynamic>;
        expect(squatMap.remove('thresholdPeak'), isNotNull);

        // Both strict ExerciseConfig.fromMap and the schema audit catch missing
        // required range-rep keys instead of silently falling back to 0.0.
        expect(
          () => ExerciseConfig.fromMap(squatMap),
          throwsA(
            isA<FormatException>().having(
              (FormatException e) => e.message.toString(),
              'message',
              contains('ExerciseConfig.thresholdPeak'),
            ),
          ),
        );

        final report = _runSchemaAudit(
          definitions: catalog.definitions,
          rawJsonByAssetPath: clonedAssets,
        );

        expect(
          report.findings.any(
            (_SchemaFinding f) =>
                f.assetPath == 'assets/config/exercises/squat.json' &&
                f.check == ExerciseConfigSchemaCheck.fromMapParse,
          ),
          isTrue,
        );
        expect(
          report.findings.any(
            (_SchemaFinding f) =>
                f.assetPath == 'assets/config/exercises/squat.json' &&
                f.check == ExerciseConfigSchemaCheck.explicitRangeRepKeys &&
                f.message.contains('thresholdPeak'),
          ),
          isTrue,
        );
        expect(
          () => _assertMatchesKnownViolations(
            report: report,
            knownViolations: _knownViolations,
          ),
          throwsA(isA<TestFailure>()),
        );
      },
    );

    test(
      'ratchet: fixing a listed config on a temporary copy without updating _knownViolations fails',
      () {
        final clonedAssets = _cloneJsonMapMap(_loadRawJsonByAssetPath());
        final lateralRaiseMap =
            clonedAssets['assets/config/exercises/lateral_raise.json']!
                as Map<String, dynamic>;
        lateralRaiseMap['thresholdActive'] = 40.0;

        final report = _runSchemaAudit(
          definitions: catalog.definitions,
          rawJsonByAssetPath: clonedAssets,
        );

        final evaluation = _evaluateKnownViolationsRatchet(
          report: report,
          knownViolations: _knownViolations,
        );
        expect(evaluation.unexpectedFindings, isEmpty);
        expect(
          evaluation.staleViolations.any(
            (String s) => s.contains('lateral_raise.json'),
          ),
          isTrue,
        );
        expect(
          () => _assertMatchesKnownViolations(
            report: report,
            knownViolations: _knownViolations,
          ),
          throwsA(isA<TestFailure>()),
        );
      },
    );

    test('negative: in-memory mutations verify the remaining schema audit checks', () {
      // 1. Orphan JSON asset triggers catalogAssetParity.
      final withOrphan = _cloneJsonMapMap(_loadRawJsonByAssetPath());
      withOrphan['assets/config/exercises/orphan.json'] = <String, dynamic>{
        'name': 'Orphan',
      };
      final orphanReport = _runSchemaAudit(
        definitions: catalog.definitions,
        rawJsonByAssetPath: withOrphan,
      );
      expect(
        orphanReport.findings.any(
          (_SchemaFinding f) =>
              f.assetPath == 'assets/config/exercises/orphan.json' &&
              f.check == ExerciseConfigSchemaCheck.catalogAssetParity,
        ),
        isTrue,
      );

      // 2. Inverted thresholds trigger thresholdDirectionOrder and genericRepEngineInit.
      final withInvertedThresholds = _cloneJsonMapMap(
        _loadRawJsonByAssetPath(),
      );
      final squatInverted =
          withInvertedThresholds['assets/config/exercises/squat.json']!
              as Map<String, dynamic>;
      squatInverted['thresholdNeutral'] = 90.0;
      squatInverted['thresholdActive'] = 120.0;
      squatInverted['thresholdPeak'] = 150.0;
      final invertedReport = _runSchemaAudit(
        definitions: catalog.definitions,
        rawJsonByAssetPath: withInvertedThresholds,
      );
      expect(
        invertedReport.checksByAssetPath['assets/config/exercises/squat.json'],
        containsAll(<ExerciseConfigSchemaCheck>{
          ExerciseConfigSchemaCheck.thresholdDirectionOrder,
          ExerciseConfigSchemaCheck.genericRepEngineInit,
        }),
      );

      // 3. Narrowed band + zero timing values trigger thresholdBandWidth and positiveTimingValues.
      final withNarrowAndZeroTiming = _cloneJsonMapMap(
        _loadRawJsonByAssetPath(),
      );
      final squatNarrow =
          withNarrowAndZeroTiming['assets/config/exercises/squat.json']!
              as Map<String, dynamic>;
      squatNarrow['thresholdActive'] = 157.0;
      (squatNarrow['rangeRepPhaseQuality']
              as Map<String, dynamic>)['minDescendingMillis'] =
          0;
      final narrowReport = _runSchemaAudit(
        definitions: catalog.definitions,
        rawJsonByAssetPath: withNarrowAndZeroTiming,
      );
      expect(
        narrowReport.checksByAssetPath['assets/config/exercises/squat.json'],
        containsAll(<ExerciseConfigSchemaCheck>{
          ExerciseConfigSchemaCheck.thresholdBandWidth,
          ExerciseConfigSchemaCheck.positiveTimingValues,
        }),
      );

      // 4. threshold* on hold config triggers noThresholdKeysInHold, and kneeMinAngle > kneeMaxAngle triggers minLessOrEqualMax.
      final withHoldAndMinMaxErrors = _cloneJsonMapMap(
        _loadRawJsonByAssetPath(),
      );
      final plankMap =
          withHoldAndMinMaxErrors['assets/config/exercises/plank.json']!
              as Map<String, dynamic>;
      plankMap['thresholdPeak'] = 0.0;
      final wallSitMap =
          withHoldAndMinMaxErrors['assets/config/exercises/wall_sit.json']!
              as Map<String, dynamic>;
      (wallSitMap['wallSitPosture'] as Map<String, dynamic>)['kneeMinAngle'] =
          140.0;
      final holdMinMaxReport = _runSchemaAudit(
        definitions: catalog.definitions,
        rawJsonByAssetPath: withHoldAndMinMaxErrors,
      );
      expect(
        holdMinMaxReport
            .checksByAssetPath['assets/config/exercises/plank.json'],
        contains(ExerciseConfigSchemaCheck.noThresholdKeysInHold),
      );
      expect(
        holdMinMaxReport
            .checksByAssetPath['assets/config/exercises/wall_sit.json'],
        contains(ExerciseConfigSchemaCheck.minLessOrEqualMax),
      );

      // 5. Invalid landmark fails ExerciseConfig.fromMap -> fromMapParse.
      final withBadLandmark = _cloneJsonMapMap(_loadRawJsonByAssetPath());
      final squatBad =
          withBadLandmark['assets/config/exercises/squat.json']!
              as Map<String, dynamic>;
      squatBad['primaryJoint'] = 'nonExistentLandmark';
      final badParseReport = _runSchemaAudit(
        definitions: catalog.definitions,
        rawJsonByAssetPath: withBadLandmark,
      );
      expect(
        badParseReport.checksByAssetPath['assets/config/exercises/squat.json'],
        contains(ExerciseConfigSchemaCheck.fromMapParse),
      );

      // 6. Missing explicit flags or re-introduced 0 sentinels fail explicitRangeRepKeys.
      final withSentinelRegressions = _cloneJsonMapMap(
        _loadRawJsonByAssetPath(),
      );
      final squatNoFlag =
          withSentinelRegressions['assets/config/exercises/squat.json']!
              as Map<String, dynamic>;
      squatNoFlag.remove('formCheckEnabled');
      final crunchZeroForm =
          withSentinelRegressions['assets/config/exercises/crunch.json']!
              as Map<String, dynamic>;
      crunchZeroForm['formThreshold'] = 0.0;
      final lateralZeroTarget =
          withSentinelRegressions['assets/config/exercises/lateral_raise.json']!
              as Map<String, dynamic>;
      lateralZeroTarget['targetMinAngle'] = 0.0;
      final sentinelReport = _runSchemaAudit(
        definitions: catalog.definitions,
        rawJsonByAssetPath: withSentinelRegressions,
      );
      expect(
        sentinelReport.checksByAssetPath['assets/config/exercises/squat.json'],
        contains(ExerciseConfigSchemaCheck.explicitRangeRepKeys),
      );
      expect(
        sentinelReport.checksByAssetPath['assets/config/exercises/crunch.json'],
        contains(ExerciseConfigSchemaCheck.explicitRangeRepKeys),
      );
      expect(
        sentinelReport
            .checksByAssetPath['assets/config/exercises/lateral_raise.json'],
        contains(ExerciseConfigSchemaCheck.explicitRangeRepKeys),
      );
    });
  });
}
