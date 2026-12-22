import 'package:flutter/services.dart';

abstract final class DailyActivityChannel {
  static const MethodChannel channel = MethodChannel('pea/daily_activity');

  static Future<Map<Object?, Object?>> load({required int days}) async {
    return await channel.invokeMapMethod<Object?, Object?>('load', days) ??
        const <Object?, Object?>{};
  }

  static Future<void> setEnabled({required bool enabled}) =>
      channel.invokeMethod<void>('setEnabled', enabled);

  static Future<void> setLimit(String packageName, int? minutes) =>
      channel.invokeMethod<void>('setLimit', <String, Object?>{
        'package': packageName,
        'minutes': minutes,
      });

  static Future<void> openUsageAccess() =>
      channel.invokeMethod<void>('openUsageAccess');

  static Future<void> openOverlayAccess() =>
      channel.invokeMethod<void>('openOverlayAccess');

  static Future<void> recordPushUps({
    required String sessionId,
    required int reps,
  }) => _invokeIfAvailable('recordPushUps', <String, Object?>{
    'sessionId': sessionId,
    'reps': reps,
  });

  static Future<void> clear() => _invokeIfAvailable('clear');

  static Future<void> _invokeIfAvailable(
    String method, [
    Object? arguments,
  ]) async {
    try {
      await channel.invokeMethod<void>(method, arguments);
    } on MissingPluginException {
      return;
    }
  }
}
