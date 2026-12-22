import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/platform/daily_activity_channel.dart';
import '../domain/daily_activity_report.dart';

const String _weightKey = 'daily_activity.weight_kg';

final dailyActivityPeriodProvider = StateProvider.autoDispose<int>((ref) => 7);

final dailyActivityReportProvider =
    FutureProvider.autoDispose<DailyActivityReport>((ref) async {
      final days = ref.watch(dailyActivityPeriodProvider);
      return DailyActivityReport.fromMap(
        await DailyActivityChannel.load(days: days),
      );
    });

final dailyActivityWeightProvider = FutureProvider.autoDispose<double?>((
  ref,
) async {
  final preferences = await SharedPreferences.getInstance();
  return preferences.getDouble(_weightKey);
});

Future<void> saveDailyActivityWeight(double weightKg) async {
  final preferences = await SharedPreferences.getInstance();
  await preferences.setDouble(_weightKey, weightKg);
}
