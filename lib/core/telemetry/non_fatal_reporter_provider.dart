import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'non_fatal_reporter.dart';

/// Application-wide [NonFatalReporter] binding.
///
/// Pre-[1.1] default logs redacted structured events in debug builds. Once
/// roadmap [1.1] adds `firebase_crashlytics`, plug in a
/// `CrashlyticsNonFatalReporter` here (forwarding `event.code`,
/// `event.category`, and primitive `event.metadata` as custom keys before
/// calling `FirebaseCrashlytics.instance.recordError(..., fatal: false)`).
final nonFatalReporterProvider = Provider<NonFatalReporter>((ref) {
  return const DebugLogNonFatalReporter();
});
