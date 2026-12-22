import 'package:flutter_test/flutter_test.dart';
import 'package:pose_estimation_app/features/daily_activity/domain/daily_activity_report.dart';

const int _minute = 60000;

Map<Object?, Object?> _payload({Map<String, int> limits = const {}}) {
  return {
    'usageAccess': true,
    'overlayAccess': true,
    'enabled': true,
    'steps': 6000,
    'pushUps': 20,
    'earnedMinutes': 20,
    'spentMinutes': 5,
    'limits': limits,
    'days': [
      {'date': '2026-12-19', 'apps': <String, int>{}},
      {
        'date': '2026-12-20',
        'apps': {'video': 100 * _minute, 'phone': 20 * _minute},
      },
      {
        'date': '2026-12-21',
        'apps': {'video': 60 * _minute, 'chat': 20 * _minute},
      },
      {
        'date': '2026-12-22',
        'apps': {'video': 30 * _minute},
      },
    ],
    'apps': {
      'chat': {'label': 'Sohbet', 'canLimit': true},
      'phone': {'label': 'Telefon', 'canLimit': false},
      'video': {'label': 'Video', 'canLimit': true},
    },
  };
}

void main() {
  test('averages only completed days that have usage data', () {
    final report = DailyActivityReport.fromMap(_payload());

    expect(report.measuredDayCount, 2);
    expect(report.averageScreenMinutes, 100);
    expect(report.targetScreenMinutes, 80);
    expect(report.todayScreenMinutes, 30);
    expect(report.remainingEarnedMinutes, 15);
  });

  test('suggests limits from the user average and skips essential apps', () {
    final report = DailyActivityReport.fromMap(_payload());

    expect(report.limitCandidates.map((app) => app.packageName), [
      'video',
      'chat',
    ]);
    expect(report.apps.first.averageMinutes, 80);
    expect(report.apps.first.suggestedLimitMinutes, 60);
    expect(report.hasLockedApp, isFalse);
  });

  test('locks a limit for today once it is reached', () {
    final report = DailyActivityReport.fromMap(
      _payload(limits: {'video': 30, 'chat': 5}),
    );

    expect(report.apps.first.isLockedToday, isTrue);
    expect(report.apps.last.isLockedToday, isFalse);
    expect(report.hasLockedApp, isTrue);
  });

  test('reads an empty device response as no access', () {
    final report = DailyActivityReport.fromMap(const {});

    expect(report.hasUsageAccess, isFalse);
    expect(report.measuredDayCount, 0);
    expect(report.averageScreenMinutes, 0);
  });

  test('estimates walking calories from steps and weight', () {
    expect(walkingCalories(steps: 6000, weightKg: 70), 210);
    expect(walkingCalories(steps: 0, weightKg: 70), 0);
  });
}
