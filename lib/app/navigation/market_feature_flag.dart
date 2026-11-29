import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Compile-time gate for Market entry points and routes.
///
/// Controlled via `--dart-define=MARKET_ENABLED=false` (defaults to `false`).
const bool kMarketEnabled = bool.fromEnvironment(
  'MARKET_ENABLED',
  defaultValue: false,
);

/// Exposes the compile-time [kMarketEnabled] flag and allows widget tests
/// to override it via [ProviderScope.overrides].
final marketEnabledProvider = Provider<bool>((ref) => kMarketEnabled);
