import 'package:pose_estimation_app/core/telemetry/non_fatal_reporter.dart';

class RecordedNonFatalCall {
  const RecordedNonFatalCall({
    required this.event,
    this.error,
    this.stackTrace,
  });

  final NonFatalEvent event;
  final Object? error;
  final StackTrace? stackTrace;
}

class FakeNonFatalReporter implements NonFatalReporter {
  final List<RecordedNonFatalCall> records = <RecordedNonFatalCall>[];

  List<String> get codes =>
      records.map((record) => record.event.code).toList(growable: false);

  @override
  void recordNonFatal(
    NonFatalEvent event, {
    Object? error,
    StackTrace? stackTrace,
  }) {
    records.add(
      RecordedNonFatalCall(event: event, error: error, stackTrace: stackTrace),
    );
  }

  void clear() {
    records.clear();
  }
}
