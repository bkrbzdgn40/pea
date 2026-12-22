import 'package:flutter/material.dart';

import '../../features/achievements/presentation/screens/achievements_screen.dart';
import '../../features/daily_activity/presentation/daily_activity_screen.dart';
import '../../features/food_analysis/presentation/screens/food_analysis_screen.dart';
import '../../features/goals/presentation/screens/goals_screen.dart';
import '../../features/market/presentation/screens/market_screen.dart';
import '../../features/workout_analysis/presentation/screens/analytics_screen.dart';
import '../../features/workout_analysis/presentation/screens/exercise_selection_screen.dart';
import '../../features/workout_analysis/presentation/screens/guide_screen.dart';
import '../../features/workout_analysis/presentation/screens/home_screen.dart';
import '../../features/workout_analysis/presentation/screens/how_to_use_screen.dart';
import '../../features/workout_analysis/presentation/screens/session_history_screen.dart';
import '../../features/workout_analysis/presentation/screens/settings_screen.dart';
import 'app_destination.dart';
import 'market_feature_flag.dart';

abstract final class AppRoutes {
  static final Map<String, WidgetBuilder> builders = buildersFor(
    marketEnabled: kMarketEnabled,
  );

  static Map<String, WidgetBuilder> buildersFor({required bool marketEnabled}) {
    return Map<String, WidgetBuilder>.unmodifiable(<String, WidgetBuilder>{
      AppDestination.home.routeName: (_) => const HomeScreen(),
      AppDestination.howToUse.routeName: (_) => const HowToUseScreen(),
      AppDestination.exerciseSelection.routeName: (_) =>
          const ExerciseSelectionScreen(),
      AppDestination.sessionHistory.routeName: (_) =>
          const SessionHistoryScreen(),
      AppDestination.analytics.routeName: (_) => const AnalyticsScreen(),
      AppDestination.achievements.routeName: (_) => const AchievementsScreen(),
      AppDestination.goals.routeName: (_) => const GoalsScreen(),
      AppDestination.guide.routeName: (_) => const GuideScreen(),
      AppDestination.foodAnalysis.routeName: (_) => const FoodAnalysisScreen(),
      AppDestination.dailyActivity.routeName: (_) =>
          const DailyActivityScreen(),
      if (marketEnabled)
        AppDestination.market.routeName: (_) => const MarketScreen(),
      AppDestination.settings.routeName: (_) => const SettingsScreen(),
    });
  }
}
