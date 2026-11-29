import 'dart:io';

/// Default path to the generated LCOV tracefile produced by
/// `flutter test --coverage`.
const String defaultLcovPath = 'coverage/lcov.info';

/// Minimum overall line coverage percentage across `coverage/lcov.info`.
///
/// Set ~1.4 percentage points below the 2026-11 baseline (~86.4%) so routine
/// work does not flake while coverage regressions fail CI immediately.
/// Thresholds should only ever be ratcheted upward.
const double minTotalCoveragePercent = 85.0;

/// Minimum line coverage percentage for `lib/features/workout_analysis/domain/`.
///
/// Protects core rep/hold/pose domain invariants (~2.6 points below the
/// 2026-11 baseline of ~92.6%). Thresholds should only ever be ratcheted upward.
const double minWorkoutAnalysisDomainCoveragePercent = 90.0;

/// Minimum line coverage percentage for
/// `lib/features/workout_analysis/application/`.
///
/// Protects frame processing, diagnostics, and analysis orchestration
/// (~3.1 points below the 2026-11 baseline of ~93.1%). Thresholds should only
/// ever be ratcheted upward.
const double minWorkoutAnalysisApplicationCoveragePercent = 90.0;

const List<_CoverageRule> _coverageRules = <_CoverageRule>[
  _CoverageRule(label: 'total', minPercent: minTotalCoveragePercent),
  _CoverageRule(
    label: 'lib/features/workout_analysis/domain',
    pathPrefix: 'lib/features/workout_analysis/domain/',
    minPercent: minWorkoutAnalysisDomainCoveragePercent,
  ),
  _CoverageRule(
    label: 'lib/features/workout_analysis/application',
    pathPrefix: 'lib/features/workout_analysis/application/',
    minPercent: minWorkoutAnalysisApplicationCoveragePercent,
  ),
];

Future<void> main(List<String> args) async {
  exitCode = await runCoverageGate(args);
}

/// Evaluates an LCOV file against the fixed repository coverage thresholds.
///
/// Returns `0` when all scopes meet their minimum percentages, or `1` when any
/// scope falls short, has zero instrumentable lines, or the file cannot be read.
Future<int> runCoverageGate(
  List<String> args, {
  StringSink? out,
  StringSink? err,
}) async {
  final output = out ?? stdout;
  final errorOutput = err ?? stderr;

  if (args.length > 1) {
    errorOutput.writeln('Usage: dart run tool/coverage_gate.dart [lcov_path]');
    return 1;
  }

  final lcovPath = args.isEmpty ? defaultLcovPath : args.first;
  final lcovFile = File(lcovPath);
  if (!lcovFile.existsSync()) {
    errorOutput.writeln('Coverage file not found: $lcovPath');
    return 1;
  }

  final List<String> lines;
  try {
    lines = await lcovFile.readAsLines();
  } on FileSystemException catch (error) {
    errorOutput.writeln('Failed to read coverage file $lcovPath: $error');
    return 1;
  }

  final files = _parseLcovRecords(lines);
  var allPassed = true;

  for (final rule in _coverageRules) {
    final stats = _aggregateCoverage(files, pathPrefix: rule.pathPrefix);
    final passed = stats.meetsPercent(rule.minPercent);
    final formattedPercent = stats.percent.toStringAsFixed(2);
    final formattedThreshold = rule.minPercent.toStringAsFixed(2);

    if (passed) {
      output.writeln(
        '${rule.label}: $formattedPercent% (${stats.linesHit}/${stats.linesFound}) '
        '>= $formattedThreshold% PASS',
      );
    } else {
      allPassed = false;
      final line =
          '${rule.label}: $formattedPercent% (${stats.linesHit}/${stats.linesFound}) '
          '< $formattedThreshold% FAIL';
      output.writeln(line);
      errorOutput.writeln(
        stats.linesFound == 0
            ? '${rule.label}: 0.00% (0/0) — no covered lines found; failing closed '
                  '(threshold $formattedThreshold%)'
            : line,
      );
    }
  }

  return allPassed ? 0 : 1;
}

Map<String, _FileCoverage> _parseLcovRecords(List<String> lines) {
  final files = <String, _FileCoverage>{};

  String? currentPath;
  var recordLineHits = <int, int>{};
  var recordLinesFound = 0;
  var recordLinesHit = 0;

  void flushRecord() {
    final sourcePath = currentPath;
    if (sourcePath == null || sourcePath.isEmpty) {
      currentPath = null;
      recordLineHits = <int, int>{};
      recordLinesFound = 0;
      recordLinesHit = 0;
      return;
    }

    final fileCoverage = files.putIfAbsent(sourcePath, _FileCoverage.new);
    if (recordLineHits.isNotEmpty) {
      fileCoverage.mergeDaLines(recordLineHits);
    } else if (recordLinesFound > 0) {
      fileCoverage.mergeSummaryCounts(
        found: recordLinesFound,
        hit: recordLinesHit,
      );
    }

    currentPath = null;
    recordLineHits = <int, int>{};
    recordLinesFound = 0;
    recordLinesHit = 0;
  }

  for (final rawLine in lines) {
    final line = rawLine.trim();
    if (line.isEmpty) {
      continue;
    }

    if (line.startsWith('SF:')) {
      if (currentPath != null) {
        flushRecord();
      }
      currentPath = _normalizeLcovSourcePath(line.substring(3));
      continue;
    }

    if (line == 'end_of_record') {
      flushRecord();
      continue;
    }

    if (currentPath == null) {
      continue;
    }

    if (line.startsWith('DA:')) {
      final parts = line.substring(3).split(',');
      if (parts.length >= 2) {
        final lineNumber = int.tryParse(parts[0]);
        final hitCount = int.tryParse(parts[1]);
        if (lineNumber != null && hitCount != null) {
          recordLineHits[lineNumber] =
              (recordLineHits[lineNumber] ?? 0) + (hitCount > 0 ? hitCount : 0);
        }
      }
      continue;
    }

    if (line.startsWith('LF:')) {
      recordLinesFound = int.tryParse(line.substring(3)) ?? recordLinesFound;
      continue;
    }

    if (line.startsWith('LH:')) {
      recordLinesHit = int.tryParse(line.substring(3)) ?? recordLinesHit;
      continue;
    }
  }

  flushRecord();
  return files;
}

String _normalizeLcovSourcePath(String rawPath) {
  var normalized = rawPath.trim().replaceAll(r'\', '/');
  while (normalized.startsWith('./')) {
    normalized = normalized.substring(2);
  }
  if (!normalized.startsWith('lib/')) {
    final libIndex = normalized.indexOf('/lib/');
    if (libIndex != -1) {
      normalized = normalized.substring(libIndex + 1);
    }
  }
  return normalized;
}

_CoverageStats _aggregateCoverage(
  Map<String, _FileCoverage> files, {
  String? pathPrefix,
}) {
  var linesFound = 0;
  var linesHit = 0;

  for (final entry in files.entries) {
    if (pathPrefix != null && !entry.key.startsWith(pathPrefix)) {
      continue;
    }
    linesFound += entry.value.linesFound;
    linesHit += entry.value.linesHit;
  }

  return _CoverageStats(linesFound: linesFound, linesHit: linesHit);
}

class _CoverageRule {
  const _CoverageRule({
    required this.label,
    required this.minPercent,
    this.pathPrefix,
  });

  final String label;
  final String? pathPrefix;
  final double minPercent;
}

class _FileCoverage {
  final Map<int, int> _lineHits = <int, int>{};
  int _fallbackFound = 0;
  int _fallbackHit = 0;

  void mergeDaLines(Map<int, int> recordLines) {
    for (final entry in recordLines.entries) {
      _lineHits[entry.key] = (_lineHits[entry.key] ?? 0) + entry.value;
    }
  }

  void mergeSummaryCounts({required int found, required int hit}) {
    _fallbackFound += found;
    _fallbackHit += hit;
  }

  int get linesFound =>
      _lineHits.isNotEmpty ? _lineHits.length : _fallbackFound;

  int get linesHit => _lineHits.isNotEmpty
      ? _lineHits.values.where((count) => count > 0).length
      : _fallbackHit;
}

class _CoverageStats {
  const _CoverageStats({required this.linesFound, required this.linesHit});

  final int linesFound;
  final int linesHit;

  double get percent => linesFound == 0 ? 0.0 : (linesHit * 100.0) / linesFound;

  bool meetsPercent(double minPercent) =>
      linesFound > 0 && (linesHit * 100.0) >= (minPercent * linesFound);
}
