const int dailyStepTarget = 7000;

class DailyActivityDay {
  const DailyActivityDay({required this.date, required this.appMinutes});

  final DateTime date;
  final Map<String, double> appMinutes;

  double get totalMinutes =>
      appMinutes.values.fold(0, (total, minutes) => total + minutes);
}

class DailyActivityApp {
  const DailyActivityApp({
    required this.packageName,
    required this.label,
    required this.canLimit,
    required this.averageMinutes,
    required this.todayMinutes,
    required this.limitMinutes,
  });

  final String packageName;
  final String label;
  final bool canLimit;
  final int averageMinutes;
  final int todayMinutes;
  final int? limitMinutes;

  int get suggestedLimitMinutes {
    final target = (averageMinutes * 0.8 / 5).floor() * 5;
    return target < 5 ? 5 : target;
  }

  bool get isLockedToday {
    final limit = limitMinutes;
    return limit != null && todayMinutes >= limit;
  }
}

class DailyActivityReport {
  const DailyActivityReport({
    required this.hasUsageAccess,
    required this.hasOverlayAccess,
    required this.isEnabled,
    required this.steps,
    required this.pushUps,
    required this.earnedMinutes,
    required this.spentMinutes,
    required this.days,
    required this.apps,
  });

  factory DailyActivityReport.fromMap(Map<Object?, Object?> map) {
    final days = <DailyActivityDay>[
      for (final day in (map['days'] as List<Object?>? ?? const []))
        _dayFromMap(day! as Map<Object?, Object?>),
    ];
    final limits = (map['limits'] as Map<Object?, Object?>? ?? const {})
        .cast<String, int>();
    final measured = _measuredDays(days);
    final apps = <DailyActivityApp>[
      for (final entry
          in (map['apps'] as Map<Object?, Object?>? ?? const {}).entries)
        _appFromMap(
          entry.key! as String,
          entry.value! as Map<Object?, Object?>,
          days: days,
          measured: measured,
          limits: limits,
        ),
    ]..sort((a, b) => b.averageMinutes.compareTo(a.averageMinutes));

    return DailyActivityReport(
      hasUsageAccess: map['usageAccess'] as bool? ?? false,
      hasOverlayAccess: map['overlayAccess'] as bool? ?? false,
      isEnabled: map['enabled'] as bool? ?? false,
      steps: map['steps'] as int? ?? 0,
      pushUps: map['pushUps'] as int? ?? 0,
      earnedMinutes: map['earnedMinutes'] as int? ?? 0,
      spentMinutes: map['spentMinutes'] as int? ?? 0,
      days: days,
      apps: apps,
    );
  }

  final bool hasUsageAccess;
  final bool hasOverlayAccess;
  final bool isEnabled;
  final int steps;
  final int pushUps;
  final int earnedMinutes;
  final int spentMinutes;
  final List<DailyActivityDay> days;
  final List<DailyActivityApp> apps;

  int get measuredDayCount => _measuredDays(days).length;

  int get averageScreenMinutes {
    final measured = _measuredDays(days);
    if (measured.isEmpty) return 0;
    final total = measured.fold<double>(
      0,
      (sum, day) => sum + day.totalMinutes,
    );
    return (total / measured.length).round();
  }

  int get targetScreenMinutes => (averageScreenMinutes * 0.8).round();

  int get todayScreenMinutes =>
      days.isEmpty ? 0 : days.last.totalMinutes.round();

  int get remainingEarnedMinutes =>
      earnedMinutes > spentMinutes ? earnedMinutes - spentMinutes : 0;

  bool get hasLockedApp => apps.any((app) => app.isLockedToday);

  List<DailyActivityApp> get limitCandidates => apps
      .where((app) => app.canLimit && app.averageMinutes >= 5)
      .take(8)
      .followedBy(
        apps.where((app) => app.canLimit && app.limitMinutes != null),
      )
      .toSet()
      .toList(growable: false);
}

int walkingCalories({required int steps, required double weightKg}) =>
    (3 * weightKg * steps / 6000).round();

List<DailyActivityDay> _measuredDays(List<DailyActivityDay> days) => days
    .take(days.isEmpty ? 0 : days.length - 1)
    .where((day) => day.totalMinutes >= 1)
    .toList(growable: false);

DailyActivityDay _dayFromMap(Map<Object?, Object?> map) {
  return DailyActivityDay(
    date: DateTime.parse(map['date']! as String),
    appMinutes: <String, double>{
      for (final entry in (map['apps']! as Map<Object?, Object?>).entries)
        entry.key! as String: (entry.value! as int) / 60000,
    },
  );
}

DailyActivityApp _appFromMap(
  String packageName,
  Map<Object?, Object?> map, {
  required List<DailyActivityDay> days,
  required List<DailyActivityDay> measured,
  required Map<String, int> limits,
}) {
  final total = measured.fold<double>(
    0,
    (sum, day) => sum + (day.appMinutes[packageName] ?? 0),
  );
  return DailyActivityApp(
    packageName: packageName,
    label: map['label']! as String,
    canLimit: map['canLimit']! as bool,
    averageMinutes: measured.isEmpty ? 0 : (total / measured.length).round(),
    todayMinutes: days.isEmpty
        ? 0
        : (days.last.appMinutes[packageName] ?? 0).floor(),
    limitMinutes: limits[packageName],
  );
}
