import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const String _packageName = 'pose_estimation_app';
const String _baselineRelativePath =
    'test/architecture/layer_rules_baseline.json';

void main() {
  group('Repository architecture ratchet (lib/)', () {
    late _LayerScanResult scanResult;
    late _LayerBaseline baseline;

    setUpAll(() {
      final libDir = Directory('lib');
      if (!libDir.existsSync()) {
        throw StateError('Expected lib/ directory under ${Directory.current}');
      }
      final baselineFile = File(_baselineRelativePath);
      if (!baselineFile.existsSync()) {
        throw StateError('Missing baseline file: $_baselineRelativePath');
      }

      final decoded = jsonDecode(baselineFile.readAsStringSync());
      if (decoded is! Map<Object?, Object?>) {
        throw StateError('Baseline JSON must decode to an object.');
      }
      baseline = _LayerBaseline.fromJson(decoded);
      scanResult = _LayerAnalyzer.scanDirectory(
        libDir,
        packageName: baseline.packageName,
      );
    });

    test(
      'domain layer has zero internal imports from application, presentation, or infrastructure',
      () {
        expect(
          scanResult.domainInternalViolations,
          isEmpty,
          reason: _formatMapDiff(
            'Forbidden domain -> non-domain internal import(s)',
            scanResult.domainInternalViolations,
          ),
        );
      },
    );

    test(
      'domain vendor imports match baseline (5 files, ratchet only allows reduction)',
      () {
        expect(baseline.domainVendorImports.length, 5);
        _expectRatchetMapMatches(
          ruleName: 'domain vendor import',
          actual: scanResult.domainVendorImports,
          baseline: baseline.domainVendorImports,
        );
      },
    );

    test(
      'application -> infrastructure imports match baseline (1 file, ratchet only allows reduction)',
      () {
        expect(baseline.applicationToInfrastructureImports.length, 1);
        _expectRatchetMapMatches(
          ruleName: 'application -> infrastructure import',
          actual: scanResult.applicationToInfrastructureImports,
          baseline: baseline.applicationToInfrastructureImports,
        );
      },
    );

    test(
      'presentation -> infrastructure imports match baseline (16 files, ratchet only allows reduction)',
      () {
        expect(baseline.presentationToInfrastructureImports.length, 16);
        _expectRatchetMapMatches(
          ruleName: 'presentation -> infrastructure import',
          actual: scanResult.presentationToInfrastructureImports,
          baseline: baseline.presentationToInfrastructureImports,
        );
      },
    );

    test(
      'application ML Kit imports match baseline (33 files, ratchet only allows reduction)',
      () {
        expect(baseline.applicationMlkitImports.length, 33);
        _expectRatchetMapMatches(
          ruleName: 'application google_mlkit* import',
          actual: scanResult.applicationMlkitImports,
          baseline: baseline.applicationMlkitImports,
        );
      },
    );

    test(
      'inter-feature dependency cycles match baseline (7 mutual pairs, 6 SCC features)',
      () {
        expect(baseline.mutualFeatureCyclePairs.length, 7);
        expect(baseline.cyclicSccsFeatures.length, 6);
        _expectRatchetSetMatches(
          ruleName: 'mutual feature cycle pair',
          actual: scanResult.mutualFeatureCyclePairs,
          baseline: baseline.mutualFeatureCyclePairs,
        );
        _expectRatchetSetMatches(
          ruleName: 'cyclic feature SCC member',
          actual: scanResult.cyclicSccsFeatures,
          baseline: baseline.cyclicSccsFeatures,
        );
        _expectRatchetSetMatches(
          ruleName: 'cyclic feature edge',
          actual: scanResult.cyclicFeatureEdges,
          baseline: baseline.cyclicFeatureEdges,
        );
      },
    );
  });

  group('LayerAnalyzer self-tests (synthetic lib/ fixtures)', () {
    test('rejects domain file importing package:camera/camera.dart', () {
      final tempLib = _createTempLib({
        'features/workout_analysis/domain/models/sample.dart':
            "import 'package:camera/camera.dart';\nclass Sample {}\n",
      });
      addTearDown(() => tempLib.deleteSync(recursive: true));

      final scan = _LayerAnalyzer.scanDirectory(
        tempLib,
        packageName: _packageName,
      );
      final evaluation = _evaluateRatchet(
        actual: scan,
        baseline: _LayerBaseline.empty(),
      );

      expect(evaluation.passed, isFalse);
      expect(
        scan.domainVendorImports['features/workout_analysis/domain/models/sample.dart'],
        {'package:camera/camera.dart'},
      );
      expect(
        evaluation.failures.join('\n'),
        contains('package:camera/camera.dart'),
      );
    });

    test(
      'rejects domain internal imports into application, presentation, or infrastructure',
      () {
        final tempLib = _createTempLib({
          'features/sample/domain/models/entity.dart':
              "import '../../application/service.dart';\n"
              "import 'package:$_packageName/features/sample/infrastructure/repo.dart';\n"
              "export 'package:$_packageName/features/other/presentation/screen.dart';\n",
        });
        addTearDown(() => tempLib.deleteSync(recursive: true));

        final scan = _LayerAnalyzer.scanDirectory(
          tempLib,
          packageName: _packageName,
        );
        final evaluation = _evaluateRatchet(
          actual: scan,
          baseline: _LayerBaseline.empty(),
        );

        expect(evaluation.passed, isFalse);
        expect(
          scan.domainInternalViolations['features/sample/domain/models/entity.dart'],
          {
            'features/sample/application/service.dart',
            'features/sample/infrastructure/repo.dart',
            'features/other/presentation/screen.dart',
          },
        );
      },
    );

    test(
      'detects application -> infrastructure, presentation -> infrastructure, and application ML Kit leaks',
      () {
        final tempLib = _createTempLib({
          'features/alpha/application/use_case.dart':
              "import '../infrastructure/alpha_repo.dart';\n"
              "import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';\n",
          'features/alpha/presentation/alpha_provider.dart':
              "import 'package:$_packageName/features/alpha/infrastructure/alpha_repo.dart';\n",
        });
        addTearDown(() => tempLib.deleteSync(recursive: true));

        final scan = _LayerAnalyzer.scanDirectory(
          tempLib,
          packageName: _packageName,
        );
        final evaluation = _evaluateRatchet(
          actual: scan,
          baseline: _LayerBaseline.empty(),
        );

        expect(evaluation.passed, isFalse);
        expect(
          scan.applicationToInfrastructureImports['features/alpha/application/use_case.dart'],
          {'features/alpha/infrastructure/alpha_repo.dart'},
        );
        expect(
          scan.applicationMlkitImports['features/alpha/application/use_case.dart'],
          {
            'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart',
          },
        );
        expect(
          scan.presentationToInfrastructureImports['features/alpha/presentation/alpha_provider.dart'],
          {'features/alpha/infrastructure/alpha_repo.dart'},
        );
      },
    );

    test(
      'detects 2-node mutual cycles and 3-node transitive feature cycles while allowing acyclic DAGs',
      () {
        final cyclicTempLib = _createTempLib({
          'features/a/application/a.dart': "import '../../b/domain/b.dart';\n",
          'features/b/application/b.dart': "import '../../c/domain/c.dart';\n",
          'features/c/application/c.dart': "import '../../a/domain/a.dart';\n",
        });
        addTearDown(() => cyclicTempLib.deleteSync(recursive: true));

        final cyclicScan = _LayerAnalyzer.scanDirectory(
          cyclicTempLib,
          packageName: _packageName,
        );
        expect(cyclicScan.mutualFeatureCyclePairs, isEmpty);
        expect(cyclicScan.cyclicSccsFeatures, {'a', 'b', 'c'});
        expect(cyclicScan.cyclicFeatureEdges, {'a -> b', 'b -> c', 'c -> a'});

        final cyclicEval = _evaluateRatchet(
          actual: cyclicScan,
          baseline: _LayerBaseline.empty(),
        );
        expect(cyclicEval.passed, isFalse);

        final dagTempLib = _createTempLib({
          'features/a/application/a.dart': "import '../../b/domain/b.dart';\n",
          'features/b/application/b.dart': "import '../../c/domain/c.dart';\n",
          'features/c/domain/c.dart': 'class C {}\n',
        });
        addTearDown(() => dagTempLib.deleteSync(recursive: true));

        final dagScan = _LayerAnalyzer.scanDirectory(
          dagTempLib,
          packageName: _packageName,
        );
        final dagEval = _evaluateRatchet(
          actual: dagScan,
          baseline: _LayerBaseline.empty(),
        );
        expect(dagEval.passed, isTrue);
        expect(dagScan.cyclicSccsFeatures, isEmpty);
      },
    );

    test(
      'fails when a resolved violation remains in baseline so the ratchet stays tight',
      () {
        final cleanTempLib = _createTempLib({
          'features/market/domain/models/money.dart': 'class Money {}\n',
        });
        addTearDown(() => cleanTempLib.deleteSync(recursive: true));

        final cleanScan = _LayerAnalyzer.scanDirectory(
          cleanTempLib,
          packageName: _packageName,
        );
        final staleBaseline = _LayerBaseline(
          packageName: _packageName,
          domainVendorImports: {
            'features/market/domain/models/money.dart': {
              'package:flutter/foundation.dart',
            },
          },
          applicationToInfrastructureImports: const <String, Set<String>>{},
          presentationToInfrastructureImports: const <String, Set<String>>{},
          applicationMlkitImports: const <String, Set<String>>{},
          mutualFeatureCyclePairs: const <String>{},
          cyclicSccsFeatures: const <String>{},
          cyclicFeatureEdges: const <String>{},
        );

        final evaluation = _evaluateRatchet(
          actual: cleanScan,
          baseline: staleBaseline,
        );
        expect(evaluation.passed, isFalse);
        expect(evaluation.failures.join('\n'), contains('resolved'));
      },
    );

    test(
      'ignores imports hidden in comments, nested block comments, and raw/multiline strings',
      () {
        final tempLib = _createTempLib({
          'features/workout_analysis/domain/models/clean.dart': '''
// import 'package:camera/camera.dart';
/*
  import 'package:camera/camera.dart';
  /* nested import 'package:flutter/material.dart'; */
*/
const String fake1 = "import 'package:camera/camera.dart';";
const String fake2 = r'\\import "package:camera/camera.dart";';
const String fake3 = \'\'\'
import 'package:camera/camera.dart';
\'\'\';
class Clean {}
''',
        });
        addTearDown(() => tempLib.deleteSync(recursive: true));

        final scan = _LayerAnalyzer.scanDirectory(
          tempLib,
          packageName: _packageName,
        );
        final evaluation = _evaluateRatchet(
          actual: scan,
          baseline: _LayerBaseline.empty(),
        );
        expect(evaluation.passed, isTrue);
        expect(scan.domainVendorImports, isEmpty);
      },
    );
  });
}

Directory _createTempLib(Map<String, String> files) {
  final root = Directory.systemTemp.createTempSync('layer_rules_test_');
  for (final entry in files.entries) {
    final file = File('${root.path}/${entry.key}');
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(entry.value);
  }
  return root;
}

void _expectRatchetMapMatches({
  required String ruleName,
  required Map<String, Set<String>> actual,
  required Map<String, Set<String>> baseline,
}) {
  final failures = _diffRatchetMap(ruleName, actual, baseline);
  expect(failures, isEmpty, reason: failures.join('\n'));
}

void _expectRatchetSetMatches({
  required String ruleName,
  required Set<String> actual,
  required Set<String> baseline,
}) {
  final failures = _diffRatchetSet(ruleName, actual, baseline);
  expect(failures, isEmpty, reason: failures.join('\n'));
}

_RatchetEvaluation _evaluateRatchet({
  required _LayerScanResult actual,
  required _LayerBaseline baseline,
}) {
  final failures = <String>[
    if (actual.domainInternalViolations.isNotEmpty)
      _formatMapDiff(
        'Forbidden domain internal import(s)',
        actual.domainInternalViolations,
      ),
    ..._diffRatchetMap(
      'domain vendor import',
      actual.domainVendorImports,
      baseline.domainVendorImports,
    ),
    ..._diffRatchetMap(
      'application -> infrastructure import',
      actual.applicationToInfrastructureImports,
      baseline.applicationToInfrastructureImports,
    ),
    ..._diffRatchetMap(
      'presentation -> infrastructure import',
      actual.presentationToInfrastructureImports,
      baseline.presentationToInfrastructureImports,
    ),
    ..._diffRatchetMap(
      'application google_mlkit* import',
      actual.applicationMlkitImports,
      baseline.applicationMlkitImports,
    ),
    ..._diffRatchetSet(
      'mutual feature cycle pair',
      actual.mutualFeatureCyclePairs,
      baseline.mutualFeatureCyclePairs,
    ),
    ..._diffRatchetSet(
      'cyclic feature SCC member',
      actual.cyclicSccsFeatures,
      baseline.cyclicSccsFeatures,
    ),
    ..._diffRatchetSet(
      'cyclic feature edge',
      actual.cyclicFeatureEdges,
      baseline.cyclicFeatureEdges,
    ),
  ];
  return _RatchetEvaluation(passed: failures.isEmpty, failures: failures);
}

List<String> _diffRatchetMap(
  String ruleName,
  Map<String, Set<String>> actual,
  Map<String, Set<String>> baseline,
) {
  final failures = <String>[];
  final newViolations = SplayTreeMap<String, SplayTreeSet<String>>();
  final staleBaseline = SplayTreeMap<String, SplayTreeSet<String>>();

  for (final entry in actual.entries) {
    final allowedTargets = baseline[entry.key] ?? const <String>{};
    for (final target in entry.value) {
      if (!allowedTargets.contains(target)) {
        newViolations
            .putIfAbsent(entry.key, () => SplayTreeSet<String>())
            .add(target);
      }
    }
  }

  for (final entry in baseline.entries) {
    final actualTargets = actual[entry.key] ?? const <String>{};
    for (final target in entry.value) {
      if (!actualTargets.contains(target)) {
        staleBaseline
            .putIfAbsent(entry.key, () => SplayTreeSet<String>())
            .add(target);
      }
    }
  }

  if (newViolations.isNotEmpty) {
    failures.add(
      _formatMapDiff(
        'New $ruleName violation(s) exceed baseline',
        newViolations,
      ),
    );
  }
  if (staleBaseline.isNotEmpty) {
    failures.add(
      _formatMapDiff(
        'Baseline contains resolved $ruleName entry/entries (remove from $_baselineRelativePath to tighten ratchet)',
        staleBaseline,
      ),
    );
  }
  return failures;
}

List<String> _diffRatchetSet(
  String ruleName,
  Set<String> actual,
  Set<String> baseline,
) {
  final failures = <String>[];
  final added = actual.difference(baseline).toList()..sort();
  final resolved = baseline.difference(actual).toList()..sort();

  if (added.isNotEmpty) {
    failures.add(
      'New $ruleName violation(s) exceed baseline:\n'
      '${added.map((item) => '  - $item').join('\n')}',
    );
  }
  if (resolved.isNotEmpty) {
    failures.add(
      'Baseline contains resolved $ruleName entry/entries '
      '(remove from $_baselineRelativePath to tighten ratchet):\n'
      '${resolved.map((item) => '  - $item').join('\n')}',
    );
  }
  return failures;
}

String _formatMapDiff(String header, Map<String, Set<String>> map) {
  final buffer = StringBuffer(header);
  final sortedFiles = map.keys.toList()..sort();
  for (final file in sortedFiles) {
    final targets = map[file]!.toList()..sort();
    for (final target in targets) {
      buffer.write('\n  - $file -> $target');
    }
  }
  return buffer.toString();
}

class _RatchetEvaluation {
  const _RatchetEvaluation({required this.passed, required this.failures});

  final bool passed;
  final List<String> failures;
}

class _LayerBaseline {
  const _LayerBaseline({
    required this.packageName,
    required this.domainVendorImports,
    required this.applicationToInfrastructureImports,
    required this.presentationToInfrastructureImports,
    required this.applicationMlkitImports,
    required this.mutualFeatureCyclePairs,
    required this.cyclicSccsFeatures,
    required this.cyclicFeatureEdges,
  });

  factory _LayerBaseline.empty() {
    return const _LayerBaseline(
      packageName: _packageName,
      domainVendorImports: <String, Set<String>>{},
      applicationToInfrastructureImports: <String, Set<String>>{},
      presentationToInfrastructureImports: <String, Set<String>>{},
      applicationMlkitImports: <String, Set<String>>{},
      mutualFeatureCyclePairs: <String>{},
      cyclicSccsFeatures: <String>{},
      cyclicFeatureEdges: <String>{},
    );
  }

  factory _LayerBaseline.fromJson(Map<Object?, Object?> json) {
    return _LayerBaseline(
      packageName: json['packageName'] as String? ?? _packageName,
      domainVendorImports: _parseStringSetMap(json['domainVendorImports']),
      applicationToInfrastructureImports: _parseStringSetMap(
        json['applicationToInfrastructureImports'],
      ),
      presentationToInfrastructureImports: _parseStringSetMap(
        json['presentationToInfrastructureImports'],
      ),
      applicationMlkitImports: _parseStringSetMap(
        json['applicationMlkitImports'],
      ),
      mutualFeatureCyclePairs: _parseStringSet(json['mutualFeatureCyclePairs']),
      cyclicSccsFeatures: _parseStringSet(json['cyclicSccsFeatures']),
      cyclicFeatureEdges: _parseStringSet(json['cyclicFeatureEdges']),
    );
  }

  final String packageName;
  final Map<String, Set<String>> domainVendorImports;
  final Map<String, Set<String>> applicationToInfrastructureImports;
  final Map<String, Set<String>> presentationToInfrastructureImports;
  final Map<String, Set<String>> applicationMlkitImports;
  final Set<String> mutualFeatureCyclePairs;
  final Set<String> cyclicSccsFeatures;
  final Set<String> cyclicFeatureEdges;

  static Map<String, Set<String>> _parseStringSetMap(Object? raw) {
    if (raw == null) {
      return const <String, Set<String>>{};
    }
    final map = raw as Map<Object?, Object?>;
    final result = SplayTreeMap<String, SplayTreeSet<String>>();
    for (final entry in map.entries) {
      final key = entry.key as String;
      final values = _parseStringSet(entry.value);
      result[key] = SplayTreeSet<String>.from(values);
    }
    return result;
  }

  static Set<String> _parseStringSet(Object? raw) {
    if (raw == null) {
      return const <String>{};
    }
    final list = raw as List<Object?>;
    return SplayTreeSet<String>.from(list.cast<String>());
  }
}

class _LayerScanResult {
  const _LayerScanResult({
    required this.domainInternalViolations,
    required this.domainVendorImports,
    required this.applicationToInfrastructureImports,
    required this.presentationToInfrastructureImports,
    required this.applicationMlkitImports,
    required this.mutualFeatureCyclePairs,
    required this.cyclicSccsFeatures,
    required this.cyclicFeatureEdges,
  });

  final Map<String, Set<String>> domainInternalViolations;
  final Map<String, Set<String>> domainVendorImports;
  final Map<String, Set<String>> applicationToInfrastructureImports;
  final Map<String, Set<String>> presentationToInfrastructureImports;
  final Map<String, Set<String>> applicationMlkitImports;
  final Set<String> mutualFeatureCyclePairs;
  final Set<String> cyclicSccsFeatures;
  final Set<String> cyclicFeatureEdges;
}

class _ClassifiedPath {
  const _ClassifiedPath({required this.feature, required this.layer});

  final String? feature;
  final String layer;
}

class _ResolvedUri {
  const _ResolvedUri._({required this.isVendor, required this.target});

  factory _ResolvedUri.vendor(String packageUri) =>
      _ResolvedUri._(isVendor: true, target: packageUri);

  factory _ResolvedUri.internal(String libRelativePath) =>
      _ResolvedUri._(isVendor: false, target: libRelativePath);

  final bool isVendor;
  final String target;
}

abstract final class _LayerAnalyzer {
  static _LayerScanResult scanDirectory(
    Directory libDir, {
    required String packageName,
  }) {
    final domainInternalViolations =
        SplayTreeMap<String, SplayTreeSet<String>>();
    final domainVendorImports = SplayTreeMap<String, SplayTreeSet<String>>();
    final applicationToInfrastructureImports =
        SplayTreeMap<String, SplayTreeSet<String>>();
    final presentationToInfrastructureImports =
        SplayTreeMap<String, SplayTreeSet<String>>();
    final applicationMlkitImports =
        SplayTreeMap<String, SplayTreeSet<String>>();
    final featureGraph = SplayTreeMap<String, SplayTreeSet<String>>();

    final rootPath = _normalizeSlashes(libDir.absolute.path);
    final files =
        libDir
            .listSync(recursive: true)
            .whereType<File>()
            .where((file) => file.path.endsWith('.dart'))
            .toList(growable: false)
          ..sort((a, b) => a.path.compareTo(b.path));

    for (final file in files) {
      final fullPath = _normalizeSlashes(file.absolute.path);
      final relPath = _relativeFrom(rootPath, fullPath);
      final sourceInfo = _classifyPath(relPath);
      if (sourceInfo.feature != null) {
        featureGraph.putIfAbsent(
          sourceInfo.feature!,
          () => SplayTreeSet<String>(),
        );
      }

      final uris = _extractImportExportUris(file.readAsStringSync());
      for (final uri in uris) {
        final resolved = _resolveUri(relPath, uri, packageName);
        if (resolved == null) {
          continue;
        }

        if (resolved.isVendor) {
          if (sourceInfo.layer == 'domain') {
            domainVendorImports
                .putIfAbsent(relPath, () => SplayTreeSet<String>())
                .add(resolved.target);
          }
          if (sourceInfo.layer == 'application' &&
              resolved.target.contains('google_mlkit')) {
            applicationMlkitImports
                .putIfAbsent(relPath, () => SplayTreeSet<String>())
                .add(resolved.target);
          }
          continue;
        }

        final targetInfo = _classifyPath(resolved.target);
        if (sourceInfo.layer == 'domain' &&
            (targetInfo.layer == 'application' ||
                targetInfo.layer == 'presentation' ||
                targetInfo.layer == 'infrastructure')) {
          domainInternalViolations
              .putIfAbsent(relPath, () => SplayTreeSet<String>())
              .add(resolved.target);
        }
        if (sourceInfo.layer == 'application' &&
            targetInfo.layer == 'infrastructure') {
          applicationToInfrastructureImports
              .putIfAbsent(relPath, () => SplayTreeSet<String>())
              .add(resolved.target);
        }
        if (sourceInfo.layer == 'presentation' &&
            targetInfo.layer == 'infrastructure') {
          presentationToInfrastructureImports
              .putIfAbsent(relPath, () => SplayTreeSet<String>())
              .add(resolved.target);
        }

        if (sourceInfo.feature != null &&
            targetInfo.feature != null &&
            sourceInfo.feature != targetInfo.feature) {
          featureGraph
              .putIfAbsent(sourceInfo.feature!, () => SplayTreeSet<String>())
              .add(targetInfo.feature!);
        }
      }
    }

    final cycleSummary = _analyzeFeatureCycles(featureGraph);

    return _LayerScanResult(
      domainInternalViolations: domainInternalViolations,
      domainVendorImports: domainVendorImports,
      applicationToInfrastructureImports: applicationToInfrastructureImports,
      presentationToInfrastructureImports: presentationToInfrastructureImports,
      applicationMlkitImports: applicationMlkitImports,
      mutualFeatureCyclePairs: cycleSummary.mutualPairs,
      cyclicSccsFeatures: cycleSummary.sccFeatures,
      cyclicFeatureEdges: cycleSummary.cyclicEdges,
    );
  }

  static _ClassifiedPath _classifyPath(String relPath) {
    final segments = relPath.split('/');
    if (segments.length >= 3 && segments[0] == 'features') {
      return _ClassifiedPath(feature: segments[1], layer: segments[2]);
    }
    if (segments.length >= 2 && segments[0] == 'core') {
      if (segments[1] == 'domain') {
        return const _ClassifiedPath(feature: null, layer: 'domain');
      }
      return _ClassifiedPath(feature: null, layer: 'core/${segments[1]}');
    }
    return _ClassifiedPath(feature: null, layer: segments.first);
  }

  static _ResolvedUri? _resolveUri(
    String relSourceFile,
    String uri,
    String packageName,
  ) {
    if (uri.startsWith('dart:')) {
      return null;
    }
    final selfPrefix = 'package:$packageName/';
    if (uri.startsWith(selfPrefix)) {
      return _ResolvedUri.internal(
        _normalizePosix(uri.substring(selfPrefix.length)),
      );
    }
    if (uri.startsWith('package:')) {
      return _ResolvedUri.vendor(uri);
    }

    final lastSlash = relSourceFile.lastIndexOf('/');
    final baseDir = lastSlash == -1
        ? ''
        : relSourceFile.substring(0, lastSlash);
    final combined = baseDir.isEmpty ? uri : '$baseDir/$uri';
    return _ResolvedUri.internal(_normalizePosix(combined));
  }

  static String _normalizeSlashes(String path) {
    final normalized = path.replaceAll('\\', '/');
    return normalized.endsWith('/')
        ? normalized.substring(0, normalized.length - 1)
        : normalized;
  }

  static String _relativeFrom(String root, String fullPath) {
    final prefix = '$root/';
    if (fullPath.startsWith(prefix)) {
      return fullPath.substring(prefix.length);
    }
    return fullPath;
  }

  static String _normalizePosix(String path) {
    final stack = <String>[];
    for (final segment in path.split('/')) {
      if (segment.isEmpty || segment == '.') {
        continue;
      }
      if (segment == '..') {
        if (stack.isEmpty) {
          throw StateError('Relative URI escapes lib/: $path');
        }
        stack.removeLast();
        continue;
      }
      stack.add(segment);
    }
    return stack.join('/');
  }

  /// Extracts import/export URIs while skipping comments and string contents.
  static List<String> _extractImportExportUris(String source) {
    final tokens = _tokenizeNonCommentTokens(source);
    final uris = <String>[];
    var i = 0;

    while (i < tokens.length) {
      final token = tokens[i];
      if (!token.isString &&
          (token.text == 'import' || token.text == 'export') &&
          i + 1 < tokens.length &&
          tokens[i + 1].isString) {
        uris.add(tokens[i + 1].text);
        i += 2;

        // Collect any conditional URI strings (`if (...) 'alt_uri'`) before ';'.
        while (i < tokens.length && tokens[i].text != ';') {
          if (!tokens[i].isString && tokens[i].text == 'if') {
            i++;
            if (i < tokens.length && tokens[i].text == '(') {
              var depth = 1;
              i++;
              while (i < tokens.length && depth > 0) {
                if (!tokens[i].isString) {
                  if (tokens[i].text == '(') depth++;
                  if (tokens[i].text == ')') depth--;
                }
                i++;
              }
            }
            if (i < tokens.length && tokens[i].isString) {
              uris.add(tokens[i].text);
              i++;
            }
            continue;
          }
          i++;
        }
      }
      i++;
    }

    return uris;
  }

  static List<_Token> _tokenizeNonCommentTokens(String source) {
    final tokens = <_Token>[];
    var i = 0;
    final length = source.length;

    while (i < length) {
      final unit = source.codeUnitAt(i);
      final next = i + 1 < length ? source.codeUnitAt(i + 1) : -1;

      if (_isWhitespace(unit)) {
        i++;
        continue;
      }

      // Single-line comment
      if (unit == 0x2F /* / */ && next == 0x2F /* / */ ) {
        while (i < length && source.codeUnitAt(i) != 0x0A /* \n */ ) {
          i++;
        }
        continue;
      }

      // Nested block comment
      if (unit == 0x2F /* / */ && next == 0x2A /* * */ ) {
        i += 2;
        var depth = 1;
        while (i < length && depth > 0) {
          final c = source.codeUnitAt(i);
          final n = i + 1 < length ? source.codeUnitAt(i + 1) : -1;
          if (c == 0x2F && n == 0x2A) {
            depth++;
            i += 2;
          } else if (c == 0x2A && n == 0x2F) {
            depth--;
            i += 2;
          } else {
            i++;
          }
        }
        continue;
      }

      // Raw string literal: r'...' / r"..." / r'''...''' / r"""..."""
      if ((unit == 0x72 /* r */ || unit == 0x52 /* R */ ) &&
          (next == 0x27 /* ' */ || next == 0x22 /* " */ )) {
        final parsed = _readStringLiteral(source, i + 1, isRaw: true);
        tokens.add(_Token(parsed.content, isString: true));
        i = parsed.nextIndex;
        continue;
      }

      // Regular string literal
      if (unit == 0x27 /* ' */ || unit == 0x22 /* " */ ) {
        final parsed = _readStringLiteral(source, i, isRaw: false);
        tokens.add(_Token(parsed.content, isString: true));
        i = parsed.nextIndex;
        continue;
      }

      if (_isIdentStart(unit)) {
        final start = i;
        i++;
        while (i < length && _isIdentPart(source.codeUnitAt(i))) {
          i++;
        }
        tokens.add(_Token(source.substring(start, i), isString: false));
        continue;
      }

      tokens.add(_Token(source[i], isString: false));
      i++;
    }

    return tokens;
  }

  static _ParsedString _readStringLiteral(
    String source,
    int quoteIndex, {
    required bool isRaw,
  }) {
    final quoteChar = source.codeUnitAt(quoteIndex);
    final length = source.length;
    final isTriple =
        quoteIndex + 2 < length &&
        source.codeUnitAt(quoteIndex + 1) == quoteChar &&
        source.codeUnitAt(quoteIndex + 2) == quoteChar;

    final delimiterLen = isTriple ? 3 : 1;
    var i = quoteIndex + delimiterLen;
    final content = StringBuffer();

    while (i < length) {
      final c = source.codeUnitAt(i);
      if (isTriple) {
        if (i + 2 < length &&
            c == quoteChar &&
            source.codeUnitAt(i + 1) == quoteChar &&
            source.codeUnitAt(i + 2) == quoteChar) {
          return _ParsedString(content.toString(), i + 3);
        }
      } else if (c == quoteChar) {
        return _ParsedString(content.toString(), i + 1);
      }

      if (!isRaw && c == 0x5C /* \ */ && i + 1 < length) {
        content.writeCharCode(source.codeUnitAt(i + 1));
        i += 2;
        continue;
      }

      content.writeCharCode(c);
      i++;
    }

    return _ParsedString(content.toString(), i);
  }

  static bool _isWhitespace(int unit) =>
      unit == 0x20 || unit == 0x0A || unit == 0x0D || unit == 0x09;

  static bool _isIdentStart(int unit) =>
      (unit >= 0x41 && unit <= 0x5A) ||
      (unit >= 0x61 && unit <= 0x7A) ||
      unit == 0x5F ||
      unit == 0x24;

  static bool _isIdentPart(int unit) =>
      _isIdentStart(unit) || (unit >= 0x30 && unit <= 0x39);

  static _CycleSummary _analyzeFeatureCycles(Map<String, Set<String>> graph) {
    final mutualPairs = SplayTreeSet<String>();
    for (final srcEntry in graph.entries) {
      final a = srcEntry.key;
      for (final b in srcEntry.value) {
        if (a.compareTo(b) < 0 && (graph[b]?.contains(a) ?? false)) {
          mutualPairs.add('$a <-> $b');
        }
      }
    }

    // Tarjan's strongly connected components algorithm to catch n-node cycles.
    var nextIndex = 0;
    final indices = <String, int>{};
    final lowLink = <String, int>{};
    final stack = <String>[];
    final onStack = <String>{};
    final nodeToSccId = <String, int>{};
    var nextSccId = 0;

    void strongConnect(String v) {
      indices[v] = nextIndex;
      lowLink[v] = nextIndex;
      nextIndex++;
      stack.add(v);
      onStack.add(v);

      for (final w in graph[v] ?? const <String>{}) {
        if (!indices.containsKey(w)) {
          strongConnect(w);
          if (lowLink[w]! < lowLink[v]!) {
            lowLink[v] = lowLink[w]!;
          }
        } else if (onStack.contains(w)) {
          if (indices[w]! < lowLink[v]!) {
            lowLink[v] = indices[w]!;
          }
        }
      }

      if (lowLink[v] == indices[v]) {
        final component = <String>[];
        while (true) {
          final w = stack.removeLast();
          onStack.remove(w);
          component.add(w);
          if (w == v) {
            break;
          }
        }
        if (component.length > 1) {
          final sccId = nextSccId++;
          for (final member in component) {
            nodeToSccId[member] = sccId;
          }
        }
      }
    }

    for (final node in graph.keys) {
      if (!indices.containsKey(node)) {
        strongConnect(node);
      }
    }

    final sccFeatures = SplayTreeSet<String>.from(nodeToSccId.keys);
    final cyclicEdges = SplayTreeSet<String>();
    for (final srcEntry in graph.entries) {
      final srcScc = nodeToSccId[srcEntry.key];
      if (srcScc == null) continue;
      for (final dst in srcEntry.value) {
        if (nodeToSccId[dst] == srcScc) {
          cyclicEdges.add('${srcEntry.key} -> $dst');
        }
      }
    }

    return _CycleSummary(
      mutualPairs: mutualPairs,
      sccFeatures: sccFeatures,
      cyclicEdges: cyclicEdges,
    );
  }
}

class _Token {
  const _Token(this.text, {required this.isString});

  final String text;
  final bool isString;
}

class _ParsedString {
  const _ParsedString(this.content, this.nextIndex);

  final String content;
  final int nextIndex;
}

class _CycleSummary {
  const _CycleSummary({
    required this.mutualPairs,
    required this.sccFeatures,
    required this.cyclicEdges,
  });

  final Set<String> mutualPairs;
  final Set<String> sccFeatures;
  final Set<String> cyclicEdges;
}
