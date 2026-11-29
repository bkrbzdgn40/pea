import 'package:flutter/foundation.dart';

/// Default cooldown per deduplication key for non-fatal telemetry events.
const Duration defaultNonFatalReportCooldown = Duration(seconds: 60);

/// Structured, PII-free payload describing a non-fatal runtime failure.
///
/// Only primitive metadata values (`bool`, `int`, `double`, `String`) are
/// accepted so raw image buffers (`Uint8List`), pose landmarks, or user data
/// cannot accidentally cross into crash/error telemetry.
class NonFatalEvent {
  NonFatalEvent({
    required this.code,
    required this.category,
    this.deduplicationKey,
    Map<String, Object> metadata = const <String, Object>{},
  }) : metadata = Map<String, Object>.unmodifiable(
         _validateMetadata(metadata),
       ) {
    if (code.trim().isEmpty) {
      throw ArgumentError.value(code, 'code', 'Must not be empty.');
    }
    if (category.trim().isEmpty) {
      throw ArgumentError.value(category, 'category', 'Must not be empty.');
    }
  }

  final String code;
  final String category;
  final String? deduplicationKey;
  final Map<String, Object> metadata;

  String get effectiveDeduplicationKey => deduplicationKey ?? '$category:$code';

  static Map<String, Object> _validateMetadata(Map<String, Object> metadata) {
    for (final entry in metadata.entries) {
      final value = entry.value;
      final isAllowedPrimitive =
          value is bool || value is int || value is double || value is String;
      if (!isAllowedPrimitive) {
        throw ArgumentError.value(
          value.runtimeType,
          'metadata[${entry.key}]',
          'Non-fatal metadata accepts only bool, int, double, or String values.',
        );
      }
    }
    return metadata;
  }
}

/// Sink for non-fatal error reporting (implemented via Crashlytics in [1.1]).
abstract interface class NonFatalReporter {
  void recordNonFatal(
    NonFatalEvent event, {
    Object? error,
    StackTrace? stackTrace,
  });
}

/// No-op reporter for scenarios where non-fatal logging is explicitly disabled.
class NoopNonFatalReporter implements NonFatalReporter {
  const NoopNonFatalReporter();

  @override
  void recordNonFatal(
    NonFatalEvent event, {
    Object? error,
    StackTrace? stackTrace,
  }) {}
}

/// Default pre-[1.1] reporter that emits redacted single-line debug logs.
///
/// Only exception runtime types and sanitized primitive metadata are logged;
/// raw exception messages, stack traces, user identifiers, and image bytes
/// are never written to console output.
class DebugLogNonFatalReporter implements NonFatalReporter {
  const DebugLogNonFatalReporter({void Function(String message)? printer})
    : _printer = printer;

  final void Function(String message)? _printer;

  @override
  void recordNonFatal(
    NonFatalEvent event, {
    Object? error,
    StackTrace? stackTrace,
  }) {
    if (!kDebugMode && _printer == null) {
      return;
    }

    final buffer = StringBuffer('[NonFatal][${event.category}] ${event.code}');
    if (error != null) {
      buffer.write(' errorType=${error.runtimeType}');
    }
    if (event.metadata.isNotEmpty) {
      final sortedKeys = event.metadata.keys.toList(growable: false)..sort();
      final formattedPairs = sortedKeys
          .map((key) => '$key=${event.metadata[key]}')
          .join(', ');
      buffer.write(' {$formattedPairs}');
    }
    (_printer ?? debugPrint)(buffer.toString());
  }
}

/// Decorates a [NonFatalReporter] with per-key rate limiting so per-frame errors
/// do not spam telemetry or console logs during a workout session.
class RateLimitedNonFatalReporter implements NonFatalReporter {
  RateLimitedNonFatalReporter({
    required NonFatalReporter delegate,
    DateTime Function()? clock,
    this.cooldown = defaultNonFatalReportCooldown,
  }) : _delegate = delegate,
       _clock = clock ?? DateTime.now {
    if (cooldown <= Duration.zero) {
      throw ArgumentError.value(
        cooldown,
        'cooldown',
        'Must be greater than zero.',
      );
    }
  }

  final NonFatalReporter _delegate;
  final DateTime Function() _clock;
  final Duration cooldown;

  final Map<String, DateTime> _lastReportedAtByKey = <String, DateTime>{};

  @override
  void recordNonFatal(
    NonFatalEvent event, {
    Object? error,
    StackTrace? stackTrace,
  }) {
    final now = _clock();
    final key = event.effectiveDeduplicationKey;
    final previous = _lastReportedAtByKey[key];
    if (previous != null &&
        !now.isBefore(previous) &&
        now.difference(previous) < cooldown) {
      return;
    }

    _lastReportedAtByKey[key] = now;
    _delegate.recordNonFatal(event, error: error, stackTrace: stackTrace);
  }

  void reset() {
    _lastReportedAtByKey.clear();
  }
}
