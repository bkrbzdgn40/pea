import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/coverage_gate.dart';

void main() {
  test('passes when total, domain, and application meet thresholds', () async {
    final lcov = StringBuffer()
      ..writeln(_lcovRecord('lib/app/app.dart', found: 100, hit: 80))
      ..writeln(
        _lcovRecord(
          'lib/features/workout_analysis/domain/engine.dart',
          found: 100,
          hit: 92,
        ),
      )
      ..writeln(
        _lcovRecord(
          'lib/features/workout_analysis/application/controller.dart',
          found: 100,
          hit: 91,
        ),
      );
    final file = await _writeTempLcov(lcov.toString());
    final out = StringBuffer();
    final err = StringBuffer();

    final code = await runCoverageGate(<String>[file.path], out: out, err: err);

    expect(code, 0);
    expect(err.toString(), isEmpty);
    expect(out.toString(), contains('total: 87.67% (263/300) >= 85.00% PASS'));
    expect(
      out.toString(),
      contains(
        'lib/features/workout_analysis/domain: 92.00% (92/100) >= 90.00% PASS',
      ),
    );
    expect(
      out.toString(),
      contains(
        'lib/features/workout_analysis/application: 91.00% (91/100) >= 90.00% PASS',
      ),
    );
  });

  test(
    'passes at exact threshold boundaries and normalizes Windows/absolute SF paths',
    () async {
      final lcov = StringBuffer()
        ..writeln(_lcovRecord(r'.\lib\other\sample.dart', found: 100, hit: 75))
        ..writeln(
          _lcovRecord(
            r'C:\repo\lib\features\workout_analysis\domain\model.dart',
            found: 100,
            hit: 90,
          ),
        )
        ..writeln(
          _lcovRecord(
            '/home/runner/work/app/app/lib/features/workout_analysis/application/service.dart',
            found: 100,
            hit: 90,
          ),
        );
      final file = await _writeTempLcov(lcov.toString());
      final out = StringBuffer();
      final err = StringBuffer();

      final code = await runCoverageGate(
        <String>[file.path],
        out: out,
        err: err,
      );

      expect(code, 0);
      expect(err.toString(), isEmpty);
      expect(out.toString(), contains('85.00% (255/300) >= 85.00% PASS'));
      expect(out.toString(), contains('90.00% (90/100) >= 90.00% PASS'));
    },
  );

  test('fails with exit code 1 when total coverage is below 85%', () async {
    final lcov = StringBuffer()
      ..writeln(_lcovRecord('lib/other/large.dart', found: 300, hit: 240))
      ..writeln(
        _lcovRecord(
          'lib/features/workout_analysis/domain/engine.dart',
          found: 100,
          hit: 90,
        ),
      )
      ..writeln(
        _lcovRecord(
          'lib/features/workout_analysis/application/controller.dart',
          found: 100,
          hit: 90,
        ),
      );
    final file = await _writeTempLcov(lcov.toString());
    final out = StringBuffer();
    final err = StringBuffer();

    final code = await runCoverageGate(<String>[file.path], out: out, err: err);

    expect(code, 1);
    expect(err.toString(), contains('total: 84.00% (420/500) < 85.00%'));
  });

  test(
    'fails with exit code 1 when workout_analysis/domain coverage is below 90%',
    () async {
      final lcov = StringBuffer()
        ..writeln(_lcovRecord('lib/other/large.dart', found: 200, hit: 190))
        ..writeln(
          _lcovRecord(
            'lib/features/workout_analysis/domain/engine.dart',
            found: 100,
            hit: 89,
          ),
        )
        ..writeln(
          _lcovRecord(
            'lib/features/workout_analysis/application/controller.dart',
            found: 100,
            hit: 92,
          ),
        );
      final file = await _writeTempLcov(lcov.toString());
      final out = StringBuffer();
      final err = StringBuffer();

      final code = await runCoverageGate(
        <String>[file.path],
        out: out,
        err: err,
      );

      expect(code, 1);
      expect(
        err.toString(),
        contains(
          'lib/features/workout_analysis/domain: 89.00% (89/100) < 90.00%',
        ),
      );
    },
  );

  test(
    'fails with exit code 1 when workout_analysis/application coverage is below 90%',
    () async {
      final lcov = StringBuffer()
        ..writeln(_lcovRecord('lib/other/large.dart', found: 200, hit: 190))
        ..writeln(
          _lcovRecord(
            'lib/features/workout_analysis/domain/engine.dart',
            found: 100,
            hit: 92,
          ),
        )
        ..writeln(
          _lcovRecord(
            'lib/features/workout_analysis/application/controller.dart',
            found: 100,
            hit: 89,
          ),
        );
      final file = await _writeTempLcov(lcov.toString());
      final out = StringBuffer();
      final err = StringBuffer();

      final code = await runCoverageGate(
        <String>[file.path],
        out: out,
        err: err,
      );

      expect(code, 1);
      expect(
        err.toString(),
        contains(
          'lib/features/workout_analysis/application: 89.00% (89/100) < 90.00%',
        ),
      );
    },
  );

  test(
    'fails closed when lcov file is missing, empty, or lacks a required scope',
    () async {
      final missingOut = StringBuffer();
      final missingErr = StringBuffer();
      final missingCode = await runCoverageGate(
        <String>['nonexistent_coverage_file.info'],
        out: missingOut,
        err: missingErr,
      );
      expect(missingCode, 1);
      expect(missingErr.toString(), contains('not found'));

      final emptyFile = await _writeTempLcov('');
      final emptyOut = StringBuffer();
      final emptyErr = StringBuffer();
      final emptyCode = await runCoverageGate(
        <String>[emptyFile.path],
        out: emptyOut,
        err: emptyErr,
      );
      expect(emptyCode, 1);
      expect(emptyErr.toString(), contains('0/0'));
    },
  );

  test('CLI entrypoint returns OS exit code 0 on pass and 1 on fail', () async {
    final dartExe = _resolveDartExecutable();
    final passFile = await _writeTempLcov(
      <String>[
        _lcovRecord(
          'lib/features/workout_analysis/domain/engine.dart',
          found: 10,
          hit: 9,
        ),
        _lcovRecord(
          'lib/features/workout_analysis/application/controller.dart',
          found: 10,
          hit: 9,
        ),
      ].join('\n'),
    );
    final failFile = await _writeTempLcov(
      <String>[
        _lcovRecord(
          'lib/features/workout_analysis/domain/engine.dart',
          found: 10,
          hit: 8,
        ),
        _lcovRecord(
          'lib/features/workout_analysis/application/controller.dart',
          found: 10,
          hit: 9,
        ),
      ].join('\n'),
    );

    final passResult = await Process.run(dartExe, <String>[
      'tool/coverage_gate.dart',
      passFile.path,
    ], runInShell: Platform.isWindows && dartExe == 'dart');
    expect(passResult.exitCode, 0);

    final failResult = await Process.run(dartExe, <String>[
      'tool/coverage_gate.dart',
      failFile.path,
    ], runInShell: Platform.isWindows && dartExe == 'dart');
    expect(failResult.exitCode, 1);
  });
}

Future<File> _writeTempLcov(String content) async {
  final dir = await Directory.systemTemp.createTemp('coverage_gate_test_');
  addTearDown(() async {
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });
  final file = File('${dir.path}${Platform.pathSeparator}lcov.info');
  await file.writeAsString(content);
  return file;
}

String _lcovRecord(String sourcePath, {required int found, required int hit}) {
  final buffer = StringBuffer()..writeln('SF:$sourcePath');
  for (var line = 1; line <= found; line++) {
    final count = line <= hit ? 1 : 0;
    buffer.writeln('DA:$line,$count');
  }
  buffer
    ..writeln('LF:$found')
    ..writeln('LH:$hit')
    ..writeln('end_of_record');
  return buffer.toString();
}

String _resolveDartExecutable() {
  final resolved = File(Platform.resolvedExecutable);
  final fileName = resolved.uri.pathSegments.isEmpty
      ? ''
      : resolved.uri.pathSegments.last.toLowerCase();
  if (fileName == 'dart' || fileName == 'dart.exe') {
    return resolved.path;
  }

  final binaryName = Platform.isWindows ? 'dart.exe' : 'dart';
  final flutterRoot = Platform.environment['FLUTTER_ROOT'];
  if (flutterRoot != null && flutterRoot.isNotEmpty) {
    final candidate = File(
      '$flutterRoot${Platform.pathSeparator}bin${Platform.pathSeparator}cache${Platform.pathSeparator}dart-sdk${Platform.pathSeparator}bin${Platform.pathSeparator}$binaryName',
    );
    if (candidate.existsSync()) {
      return candidate.path;
    }
  }

  // flutter_tester resides under <flutter>/bin/cache/artifacts/engine/<platform>/
  final engineCandidate = File(
    '${resolved.parent.parent.parent.parent.path}${Platform.pathSeparator}dart-sdk${Platform.pathSeparator}bin${Platform.pathSeparator}$binaryName',
  );
  if (engineCandidate.existsSync()) {
    return engineCandidate.path;
  }

  return 'dart';
}
