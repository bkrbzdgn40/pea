import 'dart:async';

import 'package:flutter/material.dart';

import 'app_destination.dart';
import 'market_feature_flag.dart';

abstract final class AppDestinationNavigator {
  static void open(
    BuildContext context, {
    required AppDestination destination,
    required AppDestination? currentDestination,
    bool marketEnabled = kMarketEnabled,
  }) {
    final navigator = Navigator.of(context);
    navigator.pop();

    if (!marketEnabled && destination == AppDestination.market) {
      return;
    }

    if (destination == currentDestination) {
      return;
    }

    if (destination == AppDestination.home) {
      unawaited(
        navigator.pushNamedAndRemoveUntil<void>(
          destination.routeName,
          (_) => false,
        ),
      );
      return;
    }

    if (currentDestination == AppDestination.home) {
      unawaited(navigator.pushNamed<void>(destination.routeName));
      return;
    }

    unawaited(
      navigator.pushReplacementNamed<void, void>(destination.routeName),
    );
  }
}
