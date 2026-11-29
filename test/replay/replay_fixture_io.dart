import 'dart:convert';
import 'dart:io';

import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/exercise_type.dart';

import 'replay_models.dart';

const Set<String> _allowedFrameKeys = <String>{
  'timestampMs',
  'landmarks',
  'poses',
};

const Set<String> _allowedExpectedKeys = <String>{
  'exercise',
  'repCount',
  'holdSeconds',
  'holdToleranceSeconds',
  'scoreRange',
  'qualityLabels',
  'knownFailure',
};

/// Discovered pair of `<id>.landmarks.jsonl` and `<id>.expected.json` files.
class ReplayFixtureCase {
  const ReplayFixtureCase({
    required this.exerciseType,
    required this.fixtureId,
    required this.landmarksFile,
    required this.expectedFile,
  });

  final ExerciseType exerciseType;
  final String fixtureId;
  final File landmarksFile;
  final File expectedFile;
}

/// Discovers all replay fixtures stored under `fixturesRoot/<exercise>/`.
List<ReplayFixtureCase> discoverReplayFixtures(Directory fixturesRoot) {
  if (!fixturesRoot.existsSync()) {
    throw ReplayFixtureFormatException(
      'Replay fixtures directory does not exist.',
      sourcePath: fixturesRoot.path,
    );
  }

  final cases = <ReplayFixtureCase>[];
  final exerciseDirs = fixturesRoot.listSync().whereType<Directory>().toList()
    ..sort((a, b) => a.path.compareTo(b.path));

  for (final exerciseDir in exerciseDirs) {
    final exerciseFolder = _basename(exerciseDir.path);
    final exerciseType = _parseExerciseType(
      exerciseFolder,
      sourcePath: exerciseDir.path,
    );

    final landmarkFiles =
        exerciseDir
            .listSync()
            .whereType<File>()
            .where((file) => file.path.endsWith('.landmarks.jsonl'))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));

    for (final landmarksFile in landmarkFiles) {
      final fileName = _basename(landmarksFile.path);
      final fixtureId = fileName.substring(
        0,
        fileName.length - '.landmarks.jsonl'.length,
      );
      final expectedFile = File(
        '${exerciseDir.path}${Platform.pathSeparator}$fixtureId.expected.json',
      );
      if (!expectedFile.existsSync()) {
        throw ReplayFixtureFormatException(
          'Missing matching expected file for fixture "$fixtureId".',
          sourcePath: expectedFile.path,
        );
      }
      cases.add(
        ReplayFixtureCase(
          exerciseType: exerciseType,
          fixtureId: fixtureId,
          landmarksFile: landmarksFile,
          expectedFile: expectedFile,
        ),
      );
    }
  }

  return List<ReplayFixtureCase>.unmodifiable(cases);
}

List<PoseFrame> parseLandmarksJsonlFile(File file) {
  if (!file.existsSync()) {
    throw ReplayFixtureFormatException(
      'Landmarks JSONL file does not exist.',
      sourcePath: file.path,
    );
  }
  return parseLandmarksJsonl(file.readAsStringSync(), sourcePath: file.path);
}

List<PoseFrame> parseLandmarksJsonl(String rawContent, {String? sourcePath}) {
  final normalizedContent = rawContent.replaceAll('\r\n', '\n');
  final rawLines = normalizedContent.split('\n');
  if (rawLines.isNotEmpty && rawLines.last.isEmpty) {
    rawLines.removeLast();
  }

  if (rawLines.isEmpty) {
    throw ReplayFixtureFormatException(
      'Landmarks JSONL is empty; at least 1 frame is required.',
      sourcePath: sourcePath,
    );
  }

  final frames = <PoseFrame>[];
  int? previousTimestampMs;

  for (var index = 0; index < rawLines.length; index++) {
    final lineNumber = index + 1;
    final trimmed = rawLines[index].trim();
    if (trimmed.isEmpty) {
      throw ReplayFixtureFormatException(
        'Unexpected blank line in landmarks JSONL.',
        sourcePath: sourcePath,
        lineNumber: lineNumber,
      );
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } on FormatException catch (error) {
      throw ReplayFixtureFormatException(
        'Invalid JSON: ${error.message}',
        sourcePath: sourcePath,
        lineNumber: lineNumber,
        source: error.source,
        offset: error.offset,
      );
    }

    if (decoded is! Map<String, Object?>) {
      throw ReplayFixtureFormatException(
        'Each JSONL line must decode to a JSON object.',
        sourcePath: sourcePath,
        lineNumber: lineNumber,
      );
    }

    final keys = decoded.keys.toSet();
    final unexpectedKeys = keys.difference(_allowedFrameKeys).toList()..sort();
    if (unexpectedKeys.isNotEmpty) {
      throw ReplayFixtureFormatException(
        'Unexpected frame key(s) ${unexpectedKeys.join(', ')}; '
        'only timestampMs and 33 landmarks are permitted (no image bytes).',
        sourcePath: sourcePath,
        lineNumber: lineNumber,
      );
    }
    if (!decoded.containsKey('timestampMs')) {
      throw ReplayFixtureFormatException(
        'Frame object must include "timestampMs".',
        sourcePath: sourcePath,
        lineNumber: lineNumber,
      );
    }
    final hasLandmarks = decoded.containsKey('landmarks');
    final hasPoses = decoded.containsKey('poses');
    if (hasLandmarks == hasPoses) {
      throw ReplayFixtureFormatException(
        'Frame object must include exactly one of "landmarks" or "poses".',
        sourcePath: sourcePath,
        lineNumber: lineNumber,
      );
    }

    final rawTimestamp = decoded['timestampMs'];
    if (rawTimestamp is! int || rawTimestamp < 0) {
      throw ReplayFixtureFormatException(
        '"timestampMs" must be a non-negative integer.',
        sourcePath: sourcePath,
        lineNumber: lineNumber,
      );
    }
    if (previousTimestampMs != null && rawTimestamp < previousTimestampMs) {
      throw ReplayFixtureFormatException(
        '"timestampMs" ($rawTimestamp) must be monotonically non-decreasing '
        '(previous was $previousTimestampMs).',
        sourcePath: sourcePath,
        lineNumber: lineNumber,
      );
    }
    previousTimestampMs = rawTimestamp;

    if (hasLandmarks) {
      final samples = _parsePoseLandmarks(
        decoded['landmarks'],
        sourcePath: sourcePath,
        lineNumber: lineNumber,
      );
      frames.add(PoseFrame(timestampMs: rawTimestamp, landmarks: samples));
      continue;
    }

    final rawPoses = decoded['poses'];
    if (rawPoses is! List<Object?> || rawPoses.isEmpty) {
      throw ReplayFixtureFormatException(
        '"poses" must be a non-empty JSON array of $kBlazePoseLandmarkCount-point lists.',
        sourcePath: sourcePath,
        lineNumber: lineNumber,
      );
    }
    final parsedPoses = <List<LandmarkSample>>[
      for (final rawPose in rawPoses)
        _parsePoseLandmarks(
          rawPose,
          sourcePath: sourcePath,
          lineNumber: lineNumber,
        ),
    ];
    frames.add(
      PoseFrame.multiPose(timestampMs: rawTimestamp, poses: parsedPoses),
    );
  }

  return List<PoseFrame>.unmodifiable(frames);
}

List<LandmarkSample> _parsePoseLandmarks(
  Object? rawLandmarks, {
  required String? sourcePath,
  required int lineNumber,
}) {
  if (rawLandmarks is! List<Object?>) {
    throw ReplayFixtureFormatException(
      '"landmarks" must be a JSON array of $kBlazePoseLandmarkCount points.',
      sourcePath: sourcePath,
      lineNumber: lineNumber,
    );
  }
  if (rawLandmarks.length != kBlazePoseLandmarkCount) {
    throw ReplayFixtureFormatException(
      'Expected $kBlazePoseLandmarkCount landmarks, got ${rawLandmarks.length}.',
      sourcePath: sourcePath,
      lineNumber: lineNumber,
    );
  }

  final samples = <LandmarkSample>[];
  for (var lmIndex = 0; lmIndex < kBlazePoseLandmarkCount; lmIndex++) {
    final rawPoint = rawLandmarks[lmIndex];
    final landmarkName = PoseLandmarkType.values[lmIndex].name;
    if (rawPoint is! List<Object?> || rawPoint.length != 4) {
      throw ReplayFixtureFormatException(
        'Landmark #$lmIndex ($landmarkName) must be [x, y, z, likelihood].',
        sourcePath: sourcePath,
        lineNumber: lineNumber,
      );
    }
    final x = _readFiniteDouble(
      rawPoint[0],
      field: 'x',
      landmarkIndex: lmIndex,
      landmarkName: landmarkName,
      sourcePath: sourcePath,
      lineNumber: lineNumber,
    );
    final y = _readFiniteDouble(
      rawPoint[1],
      field: 'y',
      landmarkIndex: lmIndex,
      landmarkName: landmarkName,
      sourcePath: sourcePath,
      lineNumber: lineNumber,
    );
    final z = _readFiniteDouble(
      rawPoint[2],
      field: 'z',
      landmarkIndex: lmIndex,
      landmarkName: landmarkName,
      sourcePath: sourcePath,
      lineNumber: lineNumber,
    );
    final likelihood = _readFiniteDouble(
      rawPoint[3],
      field: 'likelihood',
      landmarkIndex: lmIndex,
      landmarkName: landmarkName,
      sourcePath: sourcePath,
      lineNumber: lineNumber,
    );
    if (likelihood < 0.0 || likelihood > 1.0) {
      throw ReplayFixtureFormatException(
        'Landmark #$lmIndex ($landmarkName) likelihood $likelihood is outside [0.0, 1.0].',
        sourcePath: sourcePath,
        lineNumber: lineNumber,
      );
    }
    samples.add(LandmarkSample(x: x, y: y, z: z, likelihood: likelihood));
  }
  return samples;
}

String encodeLandmarksJsonl(Iterable<PoseFrame> frames) {
  final buffer = StringBuffer();
  for (final frame in frames) {
    if (frame.poses.length == 1) {
      buffer.writeln(
        jsonEncode(<String, Object?>{
          'timestampMs': frame.timestampMs,
          'landmarks': frame.landmarks
              .map((sample) => sample.toJsonList())
              .toList(growable: false),
        }),
      );
    } else {
      buffer.writeln(
        jsonEncode(<String, Object?>{
          'timestampMs': frame.timestampMs,
          'poses': frame.poses
              .map(
                (pose) => pose
                    .map((sample) => sample.toJsonList())
                    .toList(growable: false),
              )
              .toList(growable: false),
        }),
      );
    }
  }
  return buffer.toString();
}

ReplayExpectedOutcome parseExpectedJsonFile(
  File file, {
  String? expectedExerciseId,
}) {
  if (!file.existsSync()) {
    throw ReplayFixtureFormatException(
      'Expected outcome JSON file does not exist.',
      sourcePath: file.path,
    );
  }
  return parseExpectedJson(
    file.readAsStringSync(),
    sourcePath: file.path,
    expectedExerciseId: expectedExerciseId,
  );
}

ReplayExpectedOutcome parseExpectedJson(
  String rawContent, {
  String? sourcePath,
  String? expectedExerciseId,
}) {
  final Object? decoded;
  try {
    decoded = jsonDecode(rawContent);
  } on FormatException catch (error) {
    throw ReplayFixtureFormatException(
      'Invalid expected JSON: ${error.message}',
      sourcePath: sourcePath,
      source: error.source,
      offset: error.offset,
    );
  }

  if (decoded is! Map<String, Object?>) {
    throw ReplayFixtureFormatException(
      'Expected JSON root must be an object.',
      sourcePath: sourcePath,
    );
  }

  final unknownKeys =
      decoded.keys.toSet().difference(_allowedExpectedKeys).toList()..sort();
  if (unknownKeys.isNotEmpty) {
    throw ReplayFixtureFormatException(
      'Unknown expected JSON key(s): ${unknownKeys.join(', ')}.',
      sourcePath: sourcePath,
    );
  }

  final rawExercise = decoded['exercise'];
  if (rawExercise != null && (rawExercise is! String || rawExercise.isEmpty)) {
    throw ReplayFixtureFormatException(
      '"exercise" must be a non-empty string or null.',
      sourcePath: sourcePath,
    );
  }
  final exercise = rawExercise as String?;
  if (expectedExerciseId != null &&
      exercise != null &&
      exercise != expectedExerciseId) {
    throw ReplayFixtureFormatException(
      'Fixture exercise "$exercise" does not match directory "$expectedExerciseId".',
      sourcePath: sourcePath,
    );
  }

  final rawRepCount = decoded['repCount'];
  if (rawRepCount != null && (rawRepCount is! int || rawRepCount < 0)) {
    throw ReplayFixtureFormatException(
      '"repCount" must be a non-negative integer or null.',
      sourcePath: sourcePath,
    );
  }

  final rawHoldSeconds = decoded['holdSeconds'];
  if (rawHoldSeconds != null &&
      (rawHoldSeconds is! num ||
          !rawHoldSeconds.isFinite ||
          rawHoldSeconds < 0)) {
    throw ReplayFixtureFormatException(
      '"holdSeconds" must be a finite non-negative number or null.',
      sourcePath: sourcePath,
    );
  }

  final rawHoldTolerance = decoded['holdToleranceSeconds'];
  if (rawHoldTolerance != null &&
      (rawHoldTolerance is! num ||
          !rawHoldTolerance.isFinite ||
          rawHoldTolerance < 0)) {
    throw ReplayFixtureFormatException(
      '"holdToleranceSeconds" must be a finite non-negative number or null.',
      sourcePath: sourcePath,
    );
  }

  ReplayScoreRange? scoreRange;
  final rawScoreRange = decoded['scoreRange'];
  if (rawScoreRange != null) {
    if (rawScoreRange is! Map<String, Object?>) {
      throw ReplayFixtureFormatException(
        '"scoreRange" must be an object {"min": <num>, "max": <num>} or null.',
        sourcePath: sourcePath,
      );
    }
    final minVal = rawScoreRange['min'];
    final maxVal = rawScoreRange['max'];
    if (minVal is! num ||
        maxVal is! num ||
        !minVal.isFinite ||
        !maxVal.isFinite ||
        minVal < 0 ||
        maxVal > 100 ||
        minVal > maxVal) {
      throw ReplayFixtureFormatException(
        '"scoreRange" must satisfy 0 <= min <= max <= 100.',
        sourcePath: sourcePath,
      );
    }
    scoreRange = ReplayScoreRange(
      min: minVal.toDouble(),
      max: maxVal.toDouble(),
    );
  }

  List<String>? qualityLabels;
  final rawQualityLabels = decoded['qualityLabels'];
  if (rawQualityLabels != null) {
    if (rawQualityLabels is! List<Object?>) {
      throw ReplayFixtureFormatException(
        '"qualityLabels" must be an array of non-empty strings or null.',
        sourcePath: sourcePath,
      );
    }
    qualityLabels = <String>[];
    for (final item in rawQualityLabels) {
      if (item is! String || item.trim().isEmpty) {
        throw ReplayFixtureFormatException(
          'Every element of "qualityLabels" must be a non-empty string.',
          sourcePath: sourcePath,
        );
      }
      qualityLabels.add(item);
    }
  }

  final rawKnownFailure = decoded['knownFailure'];
  if (rawKnownFailure != null &&
      (rawKnownFailure is! String || rawKnownFailure.trim().isEmpty)) {
    throw ReplayFixtureFormatException(
      '"knownFailure" must be a non-empty string or null.',
      sourcePath: sourcePath,
    );
  }

  return ReplayExpectedOutcome(
    exercise: exercise,
    repCount: rawRepCount as int?,
    holdSeconds: (rawHoldSeconds as num?)?.toDouble(),
    holdToleranceSeconds: (rawHoldTolerance as num?)?.toDouble() ?? 0.3,
    scoreRange: scoreRange,
    qualityLabels: qualityLabels,
    knownFailure: rawKnownFailure as String?,
  );
}

String encodeExpectedJson(ReplayExpectedOutcome expected) {
  final encoded = const JsonEncoder.withIndent(
    '  ',
  ).convert(expected.toJsonMap());
  return '$encoded\n';
}

double _readFiniteDouble(
  Object? rawValue, {
  required String field,
  required int landmarkIndex,
  required String landmarkName,
  required String? sourcePath,
  required int lineNumber,
}) {
  if (rawValue is! num || !rawValue.isFinite) {
    throw ReplayFixtureFormatException(
      'Landmark #$landmarkIndex ($landmarkName) has non-finite $field value.',
      sourcePath: sourcePath,
      lineNumber: lineNumber,
    );
  }
  return rawValue.toDouble();
}

ExerciseType _parseExerciseType(
  String exerciseId, {
  required String sourcePath,
}) {
  for (final value in ExerciseType.values) {
    if (value.id == exerciseId) {
      return value;
    }
  }
  throw ReplayFixtureFormatException(
    'Unknown exercise directory "$exerciseId".',
    sourcePath: sourcePath,
  );
}

String _basename(String path) {
  final parts = path
      .split(RegExp(r'[/\\]'))
      .where((p) => p.isNotEmpty)
      .toList();
  return parts.isEmpty ? path : parts.last;
}
