import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pose_estimation_app/core/platform/daily_activity_channel.dart';
import 'package:pose_estimation_app/features/daily_activity/presentation/daily_activity_screen.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/session_measurement_evidence.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/workout_session.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/workout_session_lifecycle_controller_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/presentation_test_harness.dart';
import '../../support/presentation_test_support.dart';

const int _minute = 60000;

Map<String, Object?> _payload({
  bool usageAccess = true,
  Map<String, int> limits = const {},
}) => {
  'usageAccess': usageAccess,
  'overlayAccess': true,
  'enabled': true,
  'steps': 5000,
  'pushUps': 10,
  'extraMinutes': 10,
  'spentMinutes': 0,
  'limits': limits,
  'days': [
    {
      'date': '2026-12-21',
      'apps': {'video': 80 * _minute},
    },
    {
      'date': '2026-12-22',
      'apps': {'video': 10 * _minute},
    },
  ],
  'apps': {
    'video': {'label': 'Video', 'canLimit': true},
  },
};

WorkoutSession _session({
  String exerciseType = 'push_up',
  SessionMeasurementQuality quality = SessionMeasurementQuality.high,
}) => WorkoutSession(
  id: 'session-1',
  ownerId: 'owner-1',
  exerciseType: exerciseType,
  startedAt: DateTime(2026, 12, 22, 9),
  endedAt: DateTime(2026, 12, 22, 9, 5),
  durationSec: 300,
  totalReps: 12,
  validReps: 10,
  formWarningCount: 0,
  preparationOutcome: PreparationOutcome.passed,
  measurementQuality: quality,
  averageMeasurementConfidence: 0.9,
  measurementSampleCount: 10,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final calls = <MethodCall>[];
  var payload = _payload();

  setUp(() {
    calls.clear();
    payload = _payload();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(DailyActivityChannel.channel, (call) async {
          calls.add(call);
          return call.method == 'load' ? payload : null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(DailyActivityChannel.channel, null);
  });

  testWidgets('asks for usage access before showing screen time', (
    tester,
  ) async {
    payload = _payload(usageAccess: false);
    await pumpTestApp(
      tester,
      home: const DailyActivityScreen(),
      configuration: const PresentationTestConfiguration(),
    );
    await tester.pumpAndSettle();

    expect(find.text('5000 / 7000 adım'), findsOneWidget);
    expect(find.text('Uygulama limitleri'), findsNothing);

    final button = find.text('İzin ver');
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    expect(calls.last.method, 'openUsageAccess');
    expectNoPresentationExceptions(tester);
  });

  testWidgets('applies the suggested limit when an app is selected', (
    tester,
  ) async {
    await pumpTestApp(
      tester,
      home: const DailyActivityScreen(),
      configuration: const PresentationTestConfiguration(),
    );
    await tester.pumpAndSettle();

    final app = find.widgetWithText(SwitchListTile, 'Video');
    await tester.scrollUntilVisible(
      app,
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(app);
    await tester.pumpAndSettle();
    await tester.tap(app);
    await tester.pumpAndSettle();

    final call = calls.firstWhere((call) => call.method == 'setLimit');
    expect(call.arguments, {'package': 'video', 'minutes': 60});
    expectNoPresentationExceptions(tester);
  });

  testWidgets('asks before loosening a limit when time is up', (tester) async {
    payload = _payload(limits: {'video': 10});
    await pumpTestApp(
      tester,
      home: const DailyActivityScreen(),
      configuration: const PresentationTestConfiguration(),
    );
    await tester.pumpAndSettle();

    final increase = find.byTooltip('Limiti 5 dakika artır');
    await tester.scrollUntilVisible(
      increase,
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(increase);
    await tester.pumpAndSettle();
    await tester.tap(increase);
    await tester.pumpAndSettle();
    expect(find.text('Yine de değiştirmek istiyor musun?'), findsOneWidget);
    expect(calls.where((call) => call.method == 'setLimit'), isEmpty);

    await tester.tap(find.text('Değiştir'));
    await tester.pumpAndSettle();
    final call = calls.firstWhere((call) => call.method == 'setLimit');
    expect(call.arguments, {'package': 'video', 'minutes': 15});
  });

  test('records only push-ups with trusted measurement', () async {
    await recordDailyActivityPushUps(_session(exerciseType: 'squat'));
    await recordDailyActivityPushUps(
      _session(quality: SessionMeasurementQuality.limited),
    );
    expect(calls, isEmpty);

    await recordDailyActivityPushUps(_session());
    expect(calls.single.method, 'recordPushUps');
    expect(calls.single.arguments, {'sessionId': 'session-1', 'reps': 10});
  });
}
