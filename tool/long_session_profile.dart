import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

const String defaultAndroidPackageId = 'com.bekir.pose_estimation_app';
const int defaultProfileDurationSeconds = 900;
const int defaultSampleIntervalSeconds = 60;
const String defaultFrameBackpressureLabel = 'live-analysis';

const Map<int, String> thermalStatusNames = <int, String>{
  0: 'NONE',
  1: 'LIGHT',
  2: 'MODERATE',
  3: 'SEVERE',
  4: 'CRITICAL',
  5: 'EMERGENCY',
  6: 'SHUTDOWN',
};

typedef ProfileCommandRunner =
    Future<ProfileCommandResult> Function(
      String executable,
      List<String> arguments,
    );

typedef ProfileLogcatStarter =
    Future<ProfileLogcatProcess> Function(
      String executable,
      List<String> arguments,
    );

typedef ProfileDelay = Future<void> Function(Duration duration);

typedef ProfileClock = DateTime Function();

class ProfileCommandResult {
  const ProfileCommandResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
  });

  final int exitCode;
  final String stdout;
  final String stderr;
}

abstract class ProfileLogcatProcess {
  Stream<String> get lines;
  Future<int> get exitCode;
  void kill();
}

class _SystemProfileLogcatProcess implements ProfileLogcatProcess {
  _SystemProfileLogcatProcess(this._process)
    : lines = _process.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter());

  final Process _process;

  @override
  final Stream<String> lines;

  @override
  Future<int> get exitCode => _process.exitCode;

  @override
  void kill() {
    _process.kill();
  }
}

class LongSessionProfileConfig {
  const LongSessionProfileConfig({
    this.packageId = defaultAndroidPackageId,
    this.durationSeconds = defaultProfileDurationSeconds,
    this.sampleIntervalSeconds = defaultSampleIntervalSeconds,
    this.serial,
    this.deviceClass = 'unspecified',
    this.exercise = 'squat',
    this.backpressureLabel = defaultFrameBackpressureLabel,
    this.outputPath,
    this.markdownOutputPath,
    this.adbBinary = 'adb',
    this.showHelp = false,
  });

  final String packageId;
  final int durationSeconds;
  final int sampleIntervalSeconds;
  final String? serial;
  final String deviceClass;
  final String exercise;
  final String backpressureLabel;
  final String? outputPath;
  final String? markdownOutputPath;
  final String adbBinary;
  final bool showHelp;

  List<String> adbArgs(List<String> args) {
    final activeSerial = serial?.trim();
    if (activeSerial != null && activeSerial.isNotEmpty) {
      return <String>['-s', activeSerial, ...args];
    }
    return args;
  }
}

LongSessionProfileConfig parseProfileArgs(List<String> args) {
  var packageId = defaultAndroidPackageId;
  var durationSeconds = defaultProfileDurationSeconds;
  var sampleIntervalSeconds = defaultSampleIntervalSeconds;
  String? serial;
  var deviceClass = 'unspecified';
  var exercise = 'squat';
  var backpressureLabel = defaultFrameBackpressureLabel;
  String? outputPath;
  String? markdownOutputPath;
  var adbBinary = 'adb';
  var showHelp = false;

  String readValue(int index, String flag) {
    if (index + 1 >= args.length) {
      throw ArgumentError('Missing value for $flag.');
    }
    return args[index + 1];
  }

  for (var i = 0; i < args.length; i += 1) {
    final arg = args[i];
    if (arg == '--help' || arg == '-h') {
      showHelp = true;
      continue;
    }

    String value;
    String flag;
    final equalsIndex = arg.indexOf('=');
    if (arg.startsWith('--') && equalsIndex != -1) {
      flag = arg.substring(0, equalsIndex);
      value = arg.substring(equalsIndex + 1);
    } else {
      flag = arg;
      value = '';
    }

    String consumeNextIfNeeded() {
      if (equalsIndex != -1) {
        return value;
      }
      final next = readValue(i, flag);
      i += 1;
      return next;
    }

    switch (flag) {
      case '--package':
        packageId = consumeNextIfNeeded().trim();
      case '--duration-seconds':
        durationSeconds = _parsePositiveInt(
          consumeNextIfNeeded(),
          '--duration-seconds',
        );
      case '--sample-interval-seconds':
        sampleIntervalSeconds = _parsePositiveInt(
          consumeNextIfNeeded(),
          '--sample-interval-seconds',
        );
      case '--serial':
        serial = consumeNextIfNeeded().trim();
      case '--device-class':
        deviceClass = consumeNextIfNeeded().trim().toLowerCase();
      case '--exercise':
        exercise = consumeNextIfNeeded().trim();
      case '--label':
        backpressureLabel = consumeNextIfNeeded().trim();
      case '--output':
        outputPath = consumeNextIfNeeded().trim();
      case '--markdown-output':
        markdownOutputPath = consumeNextIfNeeded().trim();
      case '--adb-bin':
        adbBinary = consumeNextIfNeeded().trim();
      default:
        throw ArgumentError('Unknown argument: $arg');
    }
  }

  const allowedClasses = <String>{'low', 'mid', 'high', 'unspecified'};
  if (!allowedClasses.contains(deviceClass)) {
    throw ArgumentError(
      'Invalid --device-class "$deviceClass". Expected low, mid, high, or unspecified.',
    );
  }
  if (packageId.isEmpty) {
    throw ArgumentError('--package must not be empty.');
  }
  if (exercise.isEmpty) {
    throw ArgumentError('--exercise must not be empty.');
  }
  if (backpressureLabel.isEmpty) {
    throw ArgumentError('--label must not be empty.');
  }
  if (adbBinary.isEmpty) {
    throw ArgumentError('--adb-bin must not be empty.');
  }

  return LongSessionProfileConfig(
    packageId: packageId,
    durationSeconds: durationSeconds,
    sampleIntervalSeconds: sampleIntervalSeconds,
    serial: serial == null || serial.isEmpty ? null : serial,
    deviceClass: deviceClass,
    exercise: exercise,
    backpressureLabel: backpressureLabel,
    outputPath: outputPath == null || outputPath.isEmpty ? null : outputPath,
    markdownOutputPath: markdownOutputPath == null || markdownOutputPath.isEmpty
        ? null
        : markdownOutputPath,
    adbBinary: adbBinary,
    showHelp: showHelp,
  );
}

int _parsePositiveInt(String raw, String flag) {
  final parsed = int.tryParse(raw.trim());
  if (parsed == null || parsed <= 0) {
    throw ArgumentError('$flag must be a positive integer.');
  }
  return parsed;
}

class CameraFrameBackpressureSample {
  const CameraFrameBackpressureSample({
    required this.label,
    required this.callbackCount,
    required this.forwardedCount,
    required this.busyDropCount,
    required this.intervalDropCount,
    required this.inactiveDropCount,
    required this.handlerErrorCount,
    required this.cameraFps,
    required this.forwardedFps,
  });

  final String label;
  final int callbackCount;
  final int forwardedCount;
  final int busyDropCount;
  final int intervalDropCount;
  final int inactiveDropCount;
  final int handlerErrorCount;
  final double cameraFps;
  final double forwardedFps;
}

final RegExp _backpressureLinePattern = RegExp(
  r'CameraFrameBackpressure\[([^\]]+)\]:\s*'
  r'callback=(\d+)\s+'
  r'forwarded=(\d+)\s+'
  r'busyDrop=(\d+)\s+'
  r'intervalDrop=(\d+)\s+'
  r'inactiveDrop=(\d+)\s+'
  r'handlerError=(\d+)\s+'
  r'cameraFps=([0-9]+(?:\.[0-9]+)?)\s+'
  r'forwardedFps=([0-9]+(?:\.[0-9]+)?)',
);

CameraFrameBackpressureSample? parseCameraFrameBackpressureLine(
  String line, {
  String labelFilter = defaultFrameBackpressureLabel,
}) {
  final match = _backpressureLinePattern.firstMatch(line);
  if (match == null) {
    return null;
  }
  final label = match.group(1)!;
  if (labelFilter != 'all' && label != labelFilter) {
    return null;
  }
  return CameraFrameBackpressureSample(
    label: label,
    callbackCount: int.parse(match.group(2)!),
    forwardedCount: int.parse(match.group(3)!),
    busyDropCount: int.parse(match.group(4)!),
    intervalDropCount: int.parse(match.group(5)!),
    inactiveDropCount: int.parse(match.group(6)!),
    handlerErrorCount: int.parse(match.group(7)!),
    cameraFps: double.parse(match.group(8)!),
    forwardedFps: double.parse(match.group(9)!),
  );
}

class ArtGcSample {
  const ArtGcSample({
    this.losObjectsFreed,
    this.pauseDurationMs,
    this.totalDurationMs,
  });

  final int? losObjectsFreed;
  final double? pauseDurationMs;
  final double? totalDurationMs;
}

final RegExp _gcFreedPattern = RegExp(r'\bGC freed\b');
final RegExp _losObjectsPattern = RegExp(r'(\d+)\([^)]*\)\s+LOS objects');
final RegExp _gcPausedPattern = RegExp(
  r'\bpaused\s+([0-9]+(?:\.[0-9]+)?(?:us|ms|s))(?:\s*,\s*([0-9]+(?:\.[0-9]+)?(?:us|ms|s)))?',
);
final RegExp _gcTotalPattern = RegExp(
  r'\btotal\s+([0-9]+(?:\.[0-9]+)?(?:us|ms|s))\b',
);

ArtGcSample? parseArtGcLine(String line) {
  if (!_gcFreedPattern.hasMatch(line)) {
    return null;
  }

  final losMatch = _losObjectsPattern.firstMatch(line);
  final losObjectsFreed = losMatch == null
      ? null
      : int.tryParse(losMatch.group(1)!);

  double? pauseDurationMs;
  final pauseMatch = _gcPausedPattern.firstMatch(line);
  if (pauseMatch != null) {
    final firstPause = _parseDurationMs(pauseMatch.group(1)!);
    final secondRaw = pauseMatch.group(2);
    final secondPause = secondRaw == null ? 0.0 : _parseDurationMs(secondRaw);
    if (firstPause != null && secondPause != null) {
      pauseDurationMs = firstPause + secondPause;
    }
  }

  final totalMatch = _gcTotalPattern.firstMatch(line);
  final totalDurationMs = totalMatch == null
      ? null
      : _parseDurationMs(totalMatch.group(1)!);

  return ArtGcSample(
    losObjectsFreed: losObjectsFreed,
    pauseDurationMs: pauseDurationMs,
    totalDurationMs: totalDurationMs,
  );
}

double? _parseDurationMs(String raw) {
  final trimmed = raw.trim();
  if (trimmed.endsWith('us')) {
    final value = double.tryParse(trimmed.substring(0, trimmed.length - 2));
    return value == null ? null : value / 1000.0;
  }
  if (trimmed.endsWith('ms')) {
    return double.tryParse(trimmed.substring(0, trimmed.length - 2));
  }
  if (trimmed.endsWith('s')) {
    final value = double.tryParse(trimmed.substring(0, trimmed.length - 1));
    return value == null ? null : value * 1000.0;
  }
  return null;
}

class MeminfoSample {
  const MeminfoSample({
    this.totalPssKb,
    this.javaHeapKb,
    this.nativeHeapKb,
    this.graphicsKb,
  });

  final int? totalPssKb;
  final int? javaHeapKb;
  final int? nativeHeapKb;
  final int? graphicsKb;

  bool get hasAnyMetric =>
      totalPssKb != null ||
      javaHeapKb != null ||
      nativeHeapKb != null ||
      graphicsKb != null;
}

final RegExp _totalPssSummaryPattern = RegExp(r'TOTAL PSS:\s*(\d+)');
final RegExp _totalRowPattern = RegExp(r'^\s*TOTAL\s+(\d+)\b', multiLine: true);
final RegExp _javaHeapSummaryPattern = RegExp(r'Java Heap:\s*(\d+)');
final RegExp _dalvikRowPattern = RegExp(
  r'^\s*Dalvik Heap\s+(\d+)\b',
  multiLine: true,
);
final RegExp _nativeHeapSummaryPattern = RegExp(r'Native Heap:\s*(\d+)');
final RegExp _nativeRowPattern = RegExp(
  r'^\s*Native Heap\s+(\d+)\b',
  multiLine: true,
);
final RegExp _graphicsSummaryPattern = RegExp(r'Graphics:\s*(\d+)');

MeminfoSample parseDumpsysMeminfo(String output) {
  if (output.trim().isEmpty || output.contains('No process found for:')) {
    return const MeminfoSample();
  }

  return MeminfoSample(
    totalPssKb: _matchInt(output, _totalPssSummaryPattern, _totalRowPattern),
    javaHeapKb: _matchInt(output, _javaHeapSummaryPattern, _dalvikRowPattern),
    nativeHeapKb: _matchInt(
      output,
      _nativeHeapSummaryPattern,
      _nativeRowPattern,
    ),
    graphicsKb: _matchInt(output, _graphicsSummaryPattern),
  );
}

int? _matchInt(String text, RegExp primary, [RegExp? fallback]) {
  final primaryMatch = primary.firstMatch(text);
  if (primaryMatch != null) {
    return int.tryParse(primaryMatch.group(1)!);
  }
  if (fallback != null) {
    final fallbackMatch = fallback.firstMatch(text);
    if (fallbackMatch != null) {
      return int.tryParse(fallbackMatch.group(1)!);
    }
  }
  return null;
}

class ThermalSample {
  const ThermalSample({this.statusCode, this.statusName, this.skinTempC});

  final int? statusCode;
  final String? statusName;
  final double? skinTempC;
}

final RegExp _currentThermalStatusPattern = RegExp(r'Current Status:\s*(\d+)');
final RegExp _fallbackThermalStatusPattern = RegExp(r'ThermalStatus:\s*(\d+)');
final RegExp _skinTemperaturePattern = RegExp(
  r'Temperature\{mValue=([-+]?\d+(?:\.\d+)?),\s*mType=3\b',
);

ThermalSample parseDumpsysThermalservice(String output) {
  if (output.trim().isEmpty) {
    return const ThermalSample();
  }

  final statusCode = _matchInt(
    output,
    _currentThermalStatusPattern,
    _fallbackThermalStatusPattern,
  );
  final statusName = statusCode == null
      ? null
      : (thermalStatusNames[statusCode] ?? 'UNKNOWN($statusCode)');

  final halMarkerIndex = output.indexOf('Current Temperatures from HAL:');
  final temperatureSection = halMarkerIndex == -1
      ? output
      : output.substring(halMarkerIndex);

  var tempMatches = _skinTemperaturePattern
      .allMatches(temperatureSection)
      .toList(growable: false);
  if (tempMatches.isEmpty && halMarkerIndex != -1) {
    tempMatches = _skinTemperaturePattern
        .allMatches(output)
        .toList(growable: false);
  }

  double? skinTempC;
  for (final match in tempMatches) {
    final parsed = double.tryParse(match.group(1)!);
    if (parsed == null) {
      continue;
    }
    if (skinTempC == null || parsed > skinTempC) {
      skinTempC = parsed;
    }
  }

  return ThermalSample(
    statusCode: statusCode,
    statusName: statusName,
    skinTempC: skinTempC,
  );
}

int? parsePidOutput(String output) {
  for (final token in output.trim().split(RegExp(r'\s+'))) {
    if (token.isEmpty) {
      continue;
    }
    final parsed = int.tryParse(token);
    if (parsed != null && parsed > 0) {
      return parsed;
    }
  }
  return null;
}

class LogcatMetricsAccumulator {
  LogcatMetricsAccumulator({this.labelFilter = defaultFrameBackpressureLabel});

  final String labelFilter;
  final Set<String> observedLabels = <String>{};

  int windowCount = 0;
  int callbackTotal = 0;
  int forwardedTotal = 0;
  int busyDropTotal = 0;
  int intervalDropTotal = 0;
  int inactiveDropTotal = 0;
  int handlerErrorTotal = 0;
  final List<double> cameraFpsSamples = <double>[];
  final List<double> forwardedFpsSamples = <double>[];

  int gcCount = 0;
  int losObjectsFreedTotal = 0;
  final List<double> gcPauseMsSamples = <double>[];
  final List<double> gcTotalMsSamples = <double>[];

  void ingestLine(String line) {
    final frameSample = parseCameraFrameBackpressureLine(
      line,
      labelFilter: labelFilter,
    );
    if (frameSample != null) {
      windowCount += 1;
      observedLabels.add(frameSample.label);
      callbackTotal += frameSample.callbackCount;
      forwardedTotal += frameSample.forwardedCount;
      busyDropTotal += frameSample.busyDropCount;
      intervalDropTotal += frameSample.intervalDropCount;
      inactiveDropTotal += frameSample.inactiveDropCount;
      handlerErrorTotal += frameSample.handlerErrorCount;
      cameraFpsSamples.add(frameSample.cameraFps);
      forwardedFpsSamples.add(frameSample.forwardedFps);
      return;
    }

    final gcSample = parseArtGcLine(line);
    if (gcSample != null) {
      gcCount += 1;
      if (gcSample.losObjectsFreed != null) {
        losObjectsFreedTotal += gcSample.losObjectsFreed!;
      }
      if (gcSample.pauseDurationMs != null) {
        gcPauseMsSamples.add(gcSample.pauseDurationMs!);
      }
      if (gcSample.totalDurationMs != null) {
        gcTotalMsSamples.add(gcSample.totalDurationMs!);
      }
    }
  }
}

double? percentile(List<double> values, double fraction) {
  if (values.isEmpty) {
    return null;
  }
  final sorted = List<double>.of(values)..sort();
  if (sorted.length == 1) {
    return sorted.first;
  }
  final rank = fraction.clamp(0.0, 1.0) * (sorted.length - 1);
  final lowerIndex = rank.floor();
  final upperIndex = rank.ceil();
  if (lowerIndex == upperIndex) {
    return sorted[lowerIndex];
  }
  final weight = rank - lowerIndex;
  return sorted[lowerIndex] * (1.0 - weight) + sorted[upperIndex] * weight;
}

double? _roundTo(double? value, int decimals) {
  if (value == null) {
    return null;
  }
  final scale = math.pow(10, decimals).toDouble();
  return (value * scale).roundToDouble() / scale;
}

final List<RegExp> _redactionPatterns = <RegExp>[
  RegExp(r'\beyJ[A-Za-z0-9_-]{12,}(?:\.[A-Za-z0-9_-]{4,})*'),
  RegExp(r'AIza[0-9A-Za-z\-_]{20,}'),
  RegExp(r'[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}'),
  RegExp(r'''[A-Za-z]:\\[^\s"'`,;{}()]+'''),
  RegExp(
    r'''/(?:Users|home|data|storage|sdcard|mnt|proc|sys|vendor|system|var|tmp|private)/[^\s"'`,;{}()]*''',
  ),
  RegExp(r'\b(?:\d{1,3}\.){3}\d{1,3}\b'),
];

final RegExp _keyTokenPairPattern = RegExp(
  r'''\b(refresh_token|temporary_token|access_token|id_token|token|secret|api_?key|authorization|bearer|fid|installation_id|android_id|account|email|uid|owner|serial|device_id|imei)\s*([:=])\s*['"]?([^\s'",;}]+)''',
  caseSensitive: false,
);

final RegExp _coordinatesPattern = RegExp(
  r'''\b(lat(?:itude)?|lon(?:gitude)?|lng)\s*([:=])\s*-?\d+(?:\.\d+)?''',
  caseSensitive: false,
);

String redactSensitiveText(
  String input, {
  Iterable<String> extraSecrets = const <String>[],
  Map<String, String>? environment,
}) {
  var result = input;
  final env = environment ?? Platform.environment;

  final literalSecrets = <String>{
    for (final secret in extraSecrets)
      if (secret.trim().length >= 3) secret.trim(),
    for (final key in const <String>[
      'ANDROID_SERIAL',
      'USERNAME',
      'USER',
      'USERPROFILE',
      'HOME',
    ])
      if ((env[key]?.trim().length ?? 0) >= 3) env[key]!.trim(),
  }.toList()..sort((a, b) => b.length.compareTo(a.length));

  for (final secret in literalSecrets) {
    result = result.replaceAll(secret, '[REDACTED]');
  }

  result = result.replaceAllMapped(
    _keyTokenPairPattern,
    (match) => '${match.group(1)}${match.group(2)}[REDACTED]',
  );
  result = result.replaceAllMapped(
    _coordinatesPattern,
    (match) => '${match.group(1)}${match.group(2)}[REDACTED]',
  );
  for (final pattern in _redactionPatterns) {
    result = result.replaceAll(pattern, '[REDACTED]');
  }
  return result;
}

String sanitizePathForConsole(String rawPath) {
  final normalized = rawPath.replaceAll('\\', '/');
  final isAbsolute =
      normalized.startsWith('/') || RegExp(r'^[A-Za-z]:/').hasMatch(normalized);
  if (!isAbsolute) {
    return normalized;
  }
  final segments = normalized
      .split('/')
      .where((segment) => segment.isNotEmpty)
      .toList();
  return segments.isEmpty ? '[REDACTED]' : segments.last;
}

class MetricRangeSummary {
  const MetricRangeSummary({
    required this.initial,
    required this.peak,
    required this.finalValue,
    required this.delta,
  });

  factory MetricRangeSummary.fromSamples(List<int?> samples) {
    final present = samples.whereType<int>().toList(growable: false);
    if (present.isEmpty) {
      return const MetricRangeSummary(
        initial: null,
        peak: null,
        finalValue: null,
        delta: null,
      );
    }
    final first = present.first;
    final last = present.last;
    var peakValue = present.first;
    for (final value in present.skip(1)) {
      if (value > peakValue) {
        peakValue = value;
      }
    }
    return MetricRangeSummary(
      initial: first,
      peak: peakValue,
      finalValue: last,
      delta: last - first,
    );
  }

  final int? initial;
  final int? peak;
  final int? finalValue;
  final int? delta;

  Map<String, Object?> toJson() => <String, Object?>{
    'initialKb': initial,
    'peakKb': peak,
    'finalKb': finalValue,
    'deltaKb': delta,
  };
}

class LongSessionProfileSummary {
  const LongSessionProfileSummary({
    required this.capturedAtUtc,
    required this.gitCommitSha,
    required this.gitDirty,
    required this.packageId,
    required this.exercise,
    required this.deviceClass,
    required this.deviceManufacturer,
    required this.deviceModel,
    required this.androidRelease,
    required this.androidSdkInt,
    required this.plannedDurationSeconds,
    required this.actualDurationSeconds,
    required this.sampleIntervalSeconds,
    required this.sampleCount,
    required this.processRestartOrCrashDetected,
    required this.backpressureLabelFilter,
    required this.observedBackpressureLabels,
    required this.backpressureWindowCount,
    required this.callbackTotal,
    required this.forwardedTotal,
    required this.busyDropTotal,
    required this.intervalDropTotal,
    required this.inactiveDropTotal,
    required this.handlerErrorTotal,
    required this.cameraFpsMin,
    required this.cameraFpsP50,
    required this.cameraFpsP95,
    required this.cameraFpsMax,
    required this.forwardedFpsMin,
    required this.forwardedFpsP50,
    required this.forwardedFpsP95,
    required this.forwardedFpsMax,
    required this.gcCount,
    required this.gcPerMinute,
    required this.losObjectsFreedTotal,
    required this.gcMaxPauseMs,
    required this.gcP95TotalMs,
    required this.gcMaxTotalMs,
    required this.totalPssKb,
    required this.javaHeapKb,
    required this.nativeHeapKb,
    required this.graphicsKb,
    required this.thermalInitialStatusCode,
    required this.thermalMaxStatusCode,
    required this.thermalMaxStatusName,
    required this.thermalThrottleDetected,
    required this.skinTempStartC,
    required this.skinTempMaxC,
    required this.skinTempEndC,
    required this.warnings,
  });

  final String capturedAtUtc;
  final String gitCommitSha;
  final bool? gitDirty;
  final String packageId;
  final String exercise;
  final String deviceClass;
  final String? deviceManufacturer;
  final String? deviceModel;
  final String? androidRelease;
  final int? androidSdkInt;
  final int plannedDurationSeconds;
  final double actualDurationSeconds;
  final int sampleIntervalSeconds;
  final int sampleCount;
  final bool processRestartOrCrashDetected;
  final String backpressureLabelFilter;
  final List<String> observedBackpressureLabels;
  final int backpressureWindowCount;
  final int? callbackTotal;
  final int? forwardedTotal;
  final int? busyDropTotal;
  final int? intervalDropTotal;
  final int? inactiveDropTotal;
  final int? handlerErrorTotal;
  final double? cameraFpsMin;
  final double? cameraFpsP50;
  final double? cameraFpsP95;
  final double? cameraFpsMax;
  final double? forwardedFpsMin;
  final double? forwardedFpsP50;
  final double? forwardedFpsP95;
  final double? forwardedFpsMax;
  final int gcCount;
  final double? gcPerMinute;
  final int? losObjectsFreedTotal;
  final double? gcMaxPauseMs;
  final double? gcP95TotalMs;
  final double? gcMaxTotalMs;
  final MetricRangeSummary totalPssKb;
  final MetricRangeSummary javaHeapKb;
  final MetricRangeSummary nativeHeapKb;
  final MetricRangeSummary graphicsKb;
  final int? thermalInitialStatusCode;
  final int? thermalMaxStatusCode;
  final String? thermalMaxStatusName;
  final bool? thermalThrottleDetected;
  final double? skinTempStartC;
  final double? skinTempMaxC;
  final double? skinTempEndC;
  final List<String> warnings;

  Map<String, Object?> toJson() => <String, Object?>{
    'redacted': true,
    'capturedAtUtc': capturedAtUtc,
    'build': <String, Object?>{
      'gitCommitSha': gitCommitSha,
      'gitDirty': gitDirty,
      'packageId': packageId,
    },
    'session': <String, Object?>{
      'exercise': exercise,
      'plannedDurationSeconds': plannedDurationSeconds,
      'actualDurationSeconds': _roundTo(actualDurationSeconds, 1),
      'sampleIntervalSeconds': sampleIntervalSeconds,
      'sampleCount': sampleCount,
      'processRestartOrCrashDetected': processRestartOrCrashDetected,
    },
    'device': <String, Object?>{
      'deviceClass': deviceClass,
      'manufacturer': deviceManufacturer,
      'model': deviceModel,
      'androidRelease': androidRelease,
      'androidSdkInt': androidSdkInt,
    },
    'cameraFrameBackpressure': <String, Object?>{
      'labelFilter': backpressureLabelFilter,
      'observedLabels': observedBackpressureLabels,
      'windowCount': backpressureWindowCount,
      'callbackTotal': callbackTotal,
      'forwardedTotal': forwardedTotal,
      'busyDropTotal': busyDropTotal,
      'intervalDropTotal': intervalDropTotal,
      'inactiveDropTotal': inactiveDropTotal,
      'handlerErrorTotal': handlerErrorTotal,
      'cameraFps': <String, Object?>{
        'min': cameraFpsMin,
        'p50': cameraFpsP50,
        'p95': cameraFpsP95,
        'max': cameraFpsMax,
      },
      'forwardedFps': <String, Object?>{
        'min': forwardedFpsMin,
        'p50': forwardedFpsP50,
        'p95': forwardedFpsP95,
        'max': forwardedFpsMax,
      },
    },
    'artGc': <String, Object?>{
      'gcCount': gcCount,
      'gcPerMinute': gcPerMinute,
      'losObjectsFreedTotal': losObjectsFreedTotal,
      'maxPauseMs': gcMaxPauseMs,
      'p95TotalMs': gcP95TotalMs,
      'maxTotalMs': gcMaxTotalMs,
    },
    'meminfo': <String, Object?>{
      'totalPss': totalPssKb.toJson(),
      'javaHeap': javaHeapKb.toJson(),
      'nativeHeap': nativeHeapKb.toJson(),
      'graphics': graphicsKb.toJson(),
    },
    'thermal': <String, Object?>{
      'initialStatusCode': thermalInitialStatusCode,
      'maxStatusCode': thermalMaxStatusCode,
      'maxStatusName': thermalMaxStatusName,
      'thermalThrottleDetected': thermalThrottleDetected,
      'skinTempC': <String, Object?>{
        'start': skinTempStartC,
        'max': skinTempMaxC,
        'end': skinTempEndC,
      },
    },
    'warnings': warnings,
  };

  String toMarkdown() {
    String fmtNum(num? value, [int decimals = 1]) =>
        value == null ? '—' : value.toStringAsFixed(decimals);
    String fmtInt(int? value) => value == null ? '—' : value.toString();
    String fmtBool(bool? value) => value == null ? '—' : (value ? 'yes' : 'no');

    final buffer = StringBuffer()
      ..writeln('### Redacted Long-Session Profile Summary')
      ..writeln()
      ..writeln('| Field | Value |')
      ..writeln('| --- | --- |')
      ..writeln('| Captured At (UTC) | `$capturedAtUtc` |')
      ..writeln('| Git Commit SHA | `$gitCommitSha` |')
      ..writeln('| Git Dirty | `${fmtBool(gitDirty)}` |')
      ..writeln('| Device Class | `$deviceClass` |')
      ..writeln(
        '| Device | `${deviceManufacturer ?? '—'} ${deviceModel ?? ''}` |',
      )
      ..writeln(
        '| Android | `${androidRelease ?? '—'}` (API `${fmtInt(androidSdkInt)}`) |',
      )
      ..writeln('| Exercise | `$exercise` |')
      ..writeln(
        '| Duration (actual / planned s) | `${actualDurationSeconds.toStringAsFixed(1)}` / `$plannedDurationSeconds` |',
      )
      ..writeln(
        '| Crash / PID Restart | `${processRestartOrCrashDetected ? 'DETECTED' : 'no'}` |',
      )
      ..writeln(
        '| Backpressure Windows | `$backpressureWindowCount` (`$backpressureLabelFilter`) |',
      )
      ..writeln(
        '| Camera FPS (p50 / p95) | `${fmtNum(cameraFpsP50)}` / `${fmtNum(cameraFpsP95)}` |',
      )
      ..writeln(
        '| Forwarded FPS (p50 / p95) | `${fmtNum(forwardedFpsP50)}` / `${fmtNum(forwardedFpsP95)}` |',
      )
      ..writeln(
        '| Drops (busy / interval / inactive / error) | `${fmtInt(busyDropTotal)}` / `${fmtInt(intervalDropTotal)}` / `${fmtInt(inactiveDropTotal)}` / `${fmtInt(handlerErrorTotal)}` |',
      )
      ..writeln(
        '| ART GC (count / per min / LOS) | `$gcCount` / `${fmtNum(gcPerMinute, 2)}` / `${fmtInt(losObjectsFreedTotal)}` |',
      )
      ..writeln(
        '| ART GC Duration (max pause / p95 total ms) | `${fmtNum(gcMaxPauseMs, 2)}` / `${fmtNum(gcP95TotalMs, 2)}` |',
      )
      ..writeln(
        '| Total PSS KB (start / peak / end / delta) | `${fmtInt(totalPssKb.initial)}` / `${fmtInt(totalPssKb.peak)}` / `${fmtInt(totalPssKb.finalValue)}` / `${fmtInt(totalPssKb.delta)}` |',
      )
      ..writeln(
        '| Java Heap KB (start / peak / end) | `${fmtInt(javaHeapKb.initial)}` / `${fmtInt(javaHeapKb.peak)}` / `${fmtInt(javaHeapKb.finalValue)}` |',
      )
      ..writeln(
        '| Native Heap KB (start / peak / end) | `${fmtInt(nativeHeapKb.initial)}` / `${fmtInt(nativeHeapKb.peak)}` / `${fmtInt(nativeHeapKb.finalValue)}` |',
      )
      ..writeln(
        '| Graphics KB (start / peak / end) | `${fmtInt(graphicsKb.initial)}` / `${fmtInt(graphicsKb.peak)}` / `${fmtInt(graphicsKb.finalValue)}` |',
      )
      ..writeln(
        '| Thermal Max Status | `${thermalMaxStatusName ?? '—'}` (`${fmtInt(thermalMaxStatusCode)}`) |',
      )
      ..writeln(
        '| Thermal Throttle Detected | `${fmtBool(thermalThrottleDetected)}` |',
      )
      ..writeln(
        '| Skin Temp C (start / max / end) | `${fmtNum(skinTempStartC)}` / `${fmtNum(skinTempMaxC)}` / `${fmtNum(skinTempEndC)}` |',
      );
    if (warnings.isNotEmpty) {
      buffer
        ..writeln()
        ..writeln('Warnings:')
        ..writelnAll(warnings.map((warning) => '- $warning'));
    }
    return buffer.toString();
  }
}

extension _StringBufferLines on StringBuffer {
  void writelnAll(Iterable<String> lines) {
    for (final line in lines) {
      writeln(line);
    }
  }
}

Future<int> runLongSessionProfile(
  List<String> args, {
  StringSink? out,
  StringSink? err,
  ProfileCommandRunner? runCommand,
  ProfileLogcatStarter? startLogcat,
  ProfileDelay? delay,
  ProfileClock? nowUtc,
  Map<String, String>? environment,
}) async {
  final outSink = out ?? stdout;
  final errSink = err ?? stderr;
  final execCommand = runCommand ?? _defaultCommandRunner;
  final execLogcat = startLogcat ?? _defaultLogcatStarter;
  final waitDelay = delay ?? Future<void>.delayed;
  final readNowUtc = nowUtc ?? () => DateTime.now().toUtc();

  final LongSessionProfileConfig config;
  try {
    config = parseProfileArgs(args);
  } on ArgumentError catch (error) {
    errSink.writeln(error.message ?? error.toString());
    _writeUsage(errSink);
    return 2;
  }

  if (config.showHelp) {
    _writeUsage(outSink);
    return 0;
  }

  final extraSecrets = <String>[if (config.serial != null) config.serial!];

  String redact(String text) => redactSensitiveText(
    text,
    extraSecrets: extraSecrets,
    environment: environment,
  );

  final warnings = <String>[];

  final initialPidResult = await execCommand(
    config.adbBinary,
    config.adbArgs(<String>['shell', 'pidof', config.packageId]),
  );
  final initialPid = initialPidResult.exitCode == 0
      ? parsePidOutput(initialPidResult.stdout)
      : null;
  if (initialPid == null) {
    errSink.writeln(
      redact(
        'Target app process (${config.packageId}) is not running. '
        'Launch the profile build on the device before starting the session.',
      ),
    );
    return 2;
  }

  Future<String?> readSafeProp(String propName) async {
    final result = await execCommand(
      config.adbBinary,
      config.adbArgs(<String>['shell', 'getprop', propName]),
    );
    if (result.exitCode != 0) {
      return null;
    }
    final cleaned = redact(result.stdout.trim());
    return cleaned.isEmpty ? null : cleaned;
  }

  final manufacturer = await readSafeProp('ro.product.manufacturer');
  final model = await readSafeProp('ro.product.model');
  final androidRelease = await readSafeProp('ro.build.version.release');
  final androidSdkRaw = await readSafeProp('ro.build.version.sdk');
  final androidSdkInt = androidSdkRaw == null
      ? null
      : int.tryParse(androidSdkRaw);

  final gitCommitResult = await execCommand('git', const <String>[
    'rev-parse',
    'HEAD',
  ]);
  final gitShaCandidate = gitCommitResult.exitCode == 0
      ? gitCommitResult.stdout.trim()
      : '';
  final gitCommitSha = RegExp(r'^[0-9a-fA-F]{7,40}$').hasMatch(gitShaCandidate)
      ? gitShaCandidate
      : 'unavailable';

  final gitStatusResult = await execCommand('git', const <String>[
    'status',
    '--porcelain',
  ]);
  final bool? gitDirty = gitStatusResult.exitCode == 0
      ? gitStatusResult.stdout.trim().isNotEmpty
      : null;

  final clearResult = await execCommand(
    config.adbBinary,
    config.adbArgs(<String>['logcat', '-c']),
  );
  if (clearResult.exitCode != 0) {
    warnings.add('adb logcat -c exited with code ${clearResult.exitCode}.');
  }

  final accumulator = LogcatMetricsAccumulator(
    labelFilter: config.backpressureLabel,
  );

  final logcatProcess = await execLogcat(
    config.adbBinary,
    config.adbArgs(<String>['logcat', '-v', 'time', '--pid=$initialPid']),
  );
  final logcatSubscription = logcatProcess.lines.listen(
    accumulator.ingestLine,
    onError: (_) {
      warnings.add('Logcat stream emitted a read error.');
    },
  );

  final meminfoSamples = <MeminfoSample>[];
  final thermalSamples = <ThermalSample>[];
  var processRestartOrCrashDetected = false;

  final sessionStartUtc = readNowUtc();

  Future<void> capturePeriodicSample({required int elapsedSeconds}) async {
    final pidCheck = await execCommand(
      config.adbBinary,
      config.adbArgs(<String>['shell', 'pidof', config.packageId]),
    );
    final currentPid = pidCheck.exitCode == 0
        ? parsePidOutput(pidCheck.stdout)
        : null;
    if (currentPid == null || currentPid != initialPid) {
      processRestartOrCrashDetected = true;
    }

    final memResult = await execCommand(
      config.adbBinary,
      config.adbArgs(<String>['shell', 'dumpsys', 'meminfo', config.packageId]),
    );
    final memSample = memResult.exitCode == 0
        ? parseDumpsysMeminfo(memResult.stdout)
        : const MeminfoSample();
    meminfoSamples.add(memSample);

    final thermalResult = await execCommand(
      config.adbBinary,
      config.adbArgs(<String>['shell', 'dumpsys', 'thermalservice']),
    );
    final thermalSample = thermalResult.exitCode == 0
        ? parseDumpsysThermalservice(thermalResult.stdout)
        : const ThermalSample();
    thermalSamples.add(thermalSample);

    if (config.outputPath != null) {
      outSink.writeln(
        '[${elapsedSeconds}s/${config.durationSeconds}s] '
        'samples=${meminfoSamples.length} '
        'backpressureWindows=${accumulator.windowCount} '
        'gc=${accumulator.gcCount} '
        'pssKb=${memSample.totalPssKb ?? "n/a"} '
        'thermal=${thermalSample.statusName ?? "n/a"}',
      );
    }
  }

  var elapsedSeconds = 0;
  try {
    await capturePeriodicSample(elapsedSeconds: 0);

    while (elapsedSeconds < config.durationSeconds &&
        !processRestartOrCrashDetected) {
      final stepSeconds = math.min(
        config.sampleIntervalSeconds,
        config.durationSeconds - elapsedSeconds,
      );
      await waitDelay(Duration(seconds: stepSeconds));
      elapsedSeconds += stepSeconds;
      await capturePeriodicSample(elapsedSeconds: elapsedSeconds);
    }
    await Future<void>.microtask(() {});
  } finally {
    logcatProcess.kill();
    await logcatSubscription.cancel();
  }

  final sessionEndUtc = readNowUtc();
  final wallSeconds =
      sessionEndUtc.difference(sessionStartUtc).inMilliseconds / 1000.0;
  final actualDurationSeconds = wallSeconds > 0
      ? wallSeconds
      : elapsedSeconds.toDouble();

  if (processRestartOrCrashDetected) {
    warnings.add('Target process stopped or restarted during sampling.');
  }
  if (accumulator.windowCount == 0) {
    warnings.add(
      'No CameraFrameBackpressure[${config.backpressureLabel}] logs were observed. '
      'Ensure a profile/debug build is running and live analysis is active.',
    );
  }

  final thermalCodes = thermalSamples
      .map((sample) => sample.statusCode)
      .whereType<int>()
      .toList(growable: false);
  final int? thermalInitialStatusCode = thermalCodes.isEmpty
      ? null
      : thermalCodes.first;
  int? thermalMaxStatusCode;
  for (final code in thermalCodes) {
    if (thermalMaxStatusCode == null || code > thermalMaxStatusCode) {
      thermalMaxStatusCode = code;
    }
  }
  final String? thermalMaxStatusName = thermalMaxStatusCode == null
      ? null
      : (thermalStatusNames[thermalMaxStatusCode] ??
            'UNKNOWN($thermalMaxStatusCode)');
  final bool? thermalThrottleDetected = thermalMaxStatusCode == null
      ? null
      : thermalMaxStatusCode >= 2;

  final skinTemps = thermalSamples
      .map((sample) => sample.skinTempC)
      .whereType<double>()
      .toList(growable: false);
  final double? skinTempStartC = skinTemps.isEmpty ? null : skinTemps.first;
  final double? skinTempEndC = skinTemps.isEmpty ? null : skinTemps.last;
  double? skinTempMaxC;
  for (final temp in skinTemps) {
    if (skinTempMaxC == null || temp > skinTempMaxC) {
      skinTempMaxC = temp;
    }
  }

  final durationMinutes = actualDurationSeconds > 0
      ? actualDurationSeconds / 60.0
      : null;

  final summary = LongSessionProfileSummary(
    capturedAtUtc: sessionEndUtc.toIso8601String(),
    gitCommitSha: gitCommitSha,
    gitDirty: gitDirty,
    packageId: redact(config.packageId),
    exercise: redact(config.exercise),
    deviceClass: config.deviceClass,
    deviceManufacturer: manufacturer == null ? null : redact(manufacturer),
    deviceModel: model == null ? null : redact(model),
    androidRelease: androidRelease == null ? null : redact(androidRelease),
    androidSdkInt: androidSdkInt,
    plannedDurationSeconds: config.durationSeconds,
    actualDurationSeconds: actualDurationSeconds,
    sampleIntervalSeconds: config.sampleIntervalSeconds,
    sampleCount: meminfoSamples.length,
    processRestartOrCrashDetected: processRestartOrCrashDetected,
    backpressureLabelFilter: redact(config.backpressureLabel),
    observedBackpressureLabels:
        accumulator.observedLabels.map(redact).toList(growable: false)..sort(),
    backpressureWindowCount: accumulator.windowCount,
    callbackTotal: accumulator.windowCount == 0
        ? null
        : accumulator.callbackTotal,
    forwardedTotal: accumulator.windowCount == 0
        ? null
        : accumulator.forwardedTotal,
    busyDropTotal: accumulator.windowCount == 0
        ? null
        : accumulator.busyDropTotal,
    intervalDropTotal: accumulator.windowCount == 0
        ? null
        : accumulator.intervalDropTotal,
    inactiveDropTotal: accumulator.windowCount == 0
        ? null
        : accumulator.inactiveDropTotal,
    handlerErrorTotal: accumulator.windowCount == 0
        ? null
        : accumulator.handlerErrorTotal,
    cameraFpsMin: _roundTo(percentile(accumulator.cameraFpsSamples, 0.0), 1),
    cameraFpsP50: _roundTo(percentile(accumulator.cameraFpsSamples, 0.50), 1),
    cameraFpsP95: _roundTo(percentile(accumulator.cameraFpsSamples, 0.95), 1),
    cameraFpsMax: _roundTo(percentile(accumulator.cameraFpsSamples, 1.0), 1),
    forwardedFpsMin: _roundTo(
      percentile(accumulator.forwardedFpsSamples, 0.0),
      1,
    ),
    forwardedFpsP50: _roundTo(
      percentile(accumulator.forwardedFpsSamples, 0.50),
      1,
    ),
    forwardedFpsP95: _roundTo(
      percentile(accumulator.forwardedFpsSamples, 0.95),
      1,
    ),
    forwardedFpsMax: _roundTo(
      percentile(accumulator.forwardedFpsSamples, 1.0),
      1,
    ),
    gcCount: accumulator.gcCount,
    gcPerMinute: durationMinutes == null
        ? null
        : _roundTo(accumulator.gcCount / durationMinutes, 2),
    losObjectsFreedTotal: accumulator.gcCount == 0
        ? null
        : accumulator.losObjectsFreedTotal,
    gcMaxPauseMs: _roundTo(percentile(accumulator.gcPauseMsSamples, 1.0), 2),
    gcP95TotalMs: _roundTo(percentile(accumulator.gcTotalMsSamples, 0.95), 2),
    gcMaxTotalMs: _roundTo(percentile(accumulator.gcTotalMsSamples, 1.0), 2),
    totalPssKb: MetricRangeSummary.fromSamples(
      meminfoSamples.map((sample) => sample.totalPssKb).toList(),
    ),
    javaHeapKb: MetricRangeSummary.fromSamples(
      meminfoSamples.map((sample) => sample.javaHeapKb).toList(),
    ),
    nativeHeapKb: MetricRangeSummary.fromSamples(
      meminfoSamples.map((sample) => sample.nativeHeapKb).toList(),
    ),
    graphicsKb: MetricRangeSummary.fromSamples(
      meminfoSamples.map((sample) => sample.graphicsKb).toList(),
    ),
    thermalInitialStatusCode: thermalInitialStatusCode,
    thermalMaxStatusCode: thermalMaxStatusCode,
    thermalMaxStatusName: thermalMaxStatusName,
    thermalThrottleDetected: thermalThrottleDetected,
    skinTempStartC: _roundTo(skinTempStartC, 1),
    skinTempMaxC: _roundTo(skinTempMaxC, 1),
    skinTempEndC: _roundTo(skinTempEndC, 1),
    warnings: warnings.map(redact).toList(growable: false),
  );

  final jsonText = redact(
    const JsonEncoder.withIndent('  ').convert(summary.toJson()),
  );
  final markdownText = redact(summary.toMarkdown());

  if (config.outputPath != null) {
    final outputFile = File(config.outputPath!);
    await outputFile.parent.create(recursive: true);
    await outputFile.writeAsString('$jsonText\n');
    outSink.writeln(
      'Wrote redacted profile JSON summary to '
      '${sanitizePathForConsole(config.outputPath!)}.',
    );
  } else {
    outSink.writeln(jsonText);
  }

  if (config.markdownOutputPath != null) {
    final markdownFile = File(config.markdownOutputPath!);
    await markdownFile.parent.create(recursive: true);
    await markdownFile.writeAsString(markdownText);
    outSink.writeln(
      'Wrote redacted profile Markdown summary to '
      '${sanitizePathForConsole(config.markdownOutputPath!)}.',
    );
  }

  return processRestartOrCrashDetected ? 1 : 0;
}

Future<ProfileCommandResult> _defaultCommandRunner(
  String executable,
  List<String> arguments,
) async {
  final result = await Process.run(
    executable,
    arguments,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  return ProfileCommandResult(
    exitCode: result.exitCode,
    stdout: (result.stdout as String?) ?? '',
    stderr: (result.stderr as String?) ?? '',
  );
}

Future<ProfileLogcatProcess> _defaultLogcatStarter(
  String executable,
  List<String> arguments,
) async {
  final process = await Process.start(executable, arguments);
  unawaited(process.stderr.drain<void>());
  return _SystemProfileLogcatProcess(process);
}

void _writeUsage(StringSink sink) {
  sink.writeln('Usage: dart run tool/long_session_profile.dart [options]');
  sink.writeln(
    '  --package <id>                 Android applicationId (default: $defaultAndroidPackageId)',
  );
  sink.writeln(
    '  --duration-seconds <int>       Sampling duration in seconds (default: $defaultProfileDurationSeconds)',
  );
  sink.writeln(
    '  --sample-interval-seconds <n>  dumpsys sampling cadence (default: $defaultSampleIntervalSeconds)',
  );
  sink.writeln(
    '  --serial <id>                  Optional adb -s target (redacted from output)',
  );
  sink.writeln(
    '  --device-class <tier>          low | mid | high | unspecified (default: unspecified)',
  );
  sink.writeln(
    '  --exercise <slug>              Exercise identifier (default: squat)',
  );
  sink.writeln(
    '  --label <debugLabel>           CameraFrameBackpressure label or "all" (default: $defaultFrameBackpressureLabel)',
  );
  sink.writeln(
    '  --output <path>                Optional JSON summary output path',
  );
  sink.writeln(
    '  --markdown-output <path>       Optional Markdown summary output path',
  );
}

Future<void> main(List<String> args) async {
  exitCode = await runLongSessionProfile(args);
}
