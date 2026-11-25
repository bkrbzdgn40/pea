import 'package:flutter_test/flutter_test.dart';
import 'package:pose_estimation_app/app/navigation/app_destination.dart';
import 'package:pose_estimation_app/app/navigation/app_routes.dart';
import 'package:pose_estimation_app/app/navigation/market_feature_flag.dart';

const bool expectedMarketEnabled = bool.fromEnvironment(
  'EXPECT_MARKET_ENABLED',
  defaultValue: false,
);

void main() {
  test('market feature flag follows the explicit compile-time define', () {
    expect(kMarketEnabled, expectedMarketEnabled);
  });

  test('AppDestination.visibleValues hides market only when disabled', () {
    final disabled = AppDestination.visibleValues(marketEnabled: false);
    final enabled = AppDestination.visibleValues(marketEnabled: true);

    expect(disabled, isNot(contains(AppDestination.market)));
    expect(disabled.length, AppDestination.values.length - 1);
    expect(enabled, AppDestination.values);
  });

  test('AppRoutes.buildersFor registers /market only when enabled', () {
    final disabledRoutes = AppRoutes.buildersFor(marketEnabled: false);
    final enabledRoutes = AppRoutes.buildersFor(marketEnabled: true);

    expect(disabledRoutes.containsKey('/market'), isFalse);
    expect(enabledRoutes.containsKey('/market'), isTrue);
  });
}
