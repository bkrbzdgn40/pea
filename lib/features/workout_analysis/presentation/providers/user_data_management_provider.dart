import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../core/platform/daily_activity_channel.dart';
import '../../../achievements/infrastructure/local/shared_preferences_achievement_event_outbox.dart';
import '../../../achievements/presentation/providers/achievement_event_providers.dart';
import '../../../auth/presentation/providers/auth_providers.dart';
import '../../application/user_data_management_controller.dart';
import 'recent_exercises_provider.dart';
import 'saved_workout_plans_provider.dart';
import 'session_repository_provider.dart';
import 'settings_provider.dart';

class DeleteUserDataApiConfig {
  const DeleteUserDataApiConfig({required this.endpoint});

  // KARAR GEREKLİ: Staging/prod deploy sırasında PEA_FUNCTIONS_REGION ve
  // --dart-define=DELETE_USER_DATA_URL=... ortam yapılandırması tanımlanmalıdır.
  static const String _rawUrl = String.fromEnvironment('DELETE_USER_DATA_URL');

  final Uri endpoint;

  static DeleteUserDataApiConfig? fromEnvironment() {
    return tryParse(_rawUrl);
  }

  static DeleteUserDataApiConfig? tryParse(String rawUrl) {
    final value = rawUrl.trim();
    if (value.isEmpty) {
      return null;
    }

    final parsed = Uri.tryParse(value);
    if (parsed == null || !parsed.hasScheme || parsed.host.isEmpty) {
      return null;
    }
    if (parsed.userInfo.isNotEmpty ||
        parsed.hasQuery ||
        parsed.hasFragment ||
        !_isAllowedScheme(parsed)) {
      return null;
    }

    return DeleteUserDataApiConfig(endpoint: parsed);
  }

  static bool _isAllowedScheme(Uri uri) {
    if (uri.scheme == 'https') {
      return true;
    }
    if (uri.scheme != 'http') {
      return false;
    }

    return switch (uri.host.toLowerCase()) {
      'localhost' || '127.0.0.1' || '::1' || '10.0.2.2' => true,
      _ => false,
    };
  }
}

final deleteUserDataApiConfigProvider = Provider<DeleteUserDataApiConfig?>((
  ref,
) {
  return DeleteUserDataApiConfig.fromEnvironment();
});

final deleteUserDataHttpClientFactoryProvider =
    Provider<http.Client Function()>((ref) {
      return http.Client.new;
    });

final userDataManagementControllerProvider =
    Provider<UserDataManagementController>((ref) {
      final authRepository = ref.watch(authRepositoryProvider);
      final apiConfig = ref.watch(deleteUserDataApiConfigProvider);
      final createHttpClient = ref.watch(
        deleteUserDataHttpClientFactoryProvider,
      );

      return UserDataManagementController(
        authRepository: authRepository,
        sessionRepository: ref.watch(sessionRepositoryProvider),
        deleteRemoteUserData: () async {
          final client = createHttpClient();
          try {
            await invokeDeleteUserDataCallable(
              client: client,
              endpoint: apiConfig?.endpoint,
              loadIdToken: ({required bool forceRefresh}) =>
                  authRepository.getIdToken(forceRefresh: forceRefresh),
            );
          } finally {
            client.close();
          }
        },
        achievementEventOutbox: ref.watch(achievementEventOutboxProvider),
        clearLocalPreferences: () async {
          await clearNonOtherOwnerSharedPreferences();
          await DailyActivityChannel.clear();
          ref.invalidate(savedWorkoutPlansProvider);
          ref.invalidate(recentExercisesProvider);
          ref.invalidate(settingsControllerProvider);
        },
      );
    });

Future<void> invokeDeleteUserDataCallable({
  required http.Client client,
  required Uri? endpoint,
  required Future<String> Function({required bool forceRefresh}) loadIdToken,
  Duration requestTimeout = const Duration(seconds: 30),
}) async {
  if (endpoint == null) {
    throw const UserDataManagementFailure(
      'DELETE_USER_DATA_URL is not configured.',
    );
  }

  try {
    var token = await loadIdToken(forceRefresh: false);
    var response = await _postCallable(
      client: client,
      endpoint: endpoint,
      idToken: token,
      requestTimeout: requestTimeout,
    );
    if (response.statusCode == 401) {
      token = await loadIdToken(forceRefresh: true);
      response = await _postCallable(
        client: client,
        endpoint: endpoint,
        idToken: token,
        requestTimeout: requestTimeout,
      );
    }

    if (response.statusCode != 200) {
      throw UserDataManagementFailure(_readCallableErrorMessage(response));
    }

    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map<String, dynamic> ||
        decoded['result'] is! Map<String, dynamic> ||
        (decoded['result'] as Map<String, dynamic>)['status'] != 'deleted') {
      throw const UserDataManagementFailure(
        'deleteUserData returned an invalid response.',
      );
    }
  } on UserDataManagementFailure {
    rethrow;
  } on TimeoutException {
    throw const UserDataManagementFailure('deleteUserData request timed out.');
  } on http.ClientException {
    throw const UserDataManagementFailure(
      'deleteUserData service could not be reached.',
    );
  } on FormatException {
    throw const UserDataManagementFailure(
      'deleteUserData returned an invalid response.',
    );
  }
}

Future<void> clearNonOtherOwnerSharedPreferences() async {
  final preferences = await SharedPreferences.getInstance();
  final keys = preferences.getKeys().toList(growable: false);
  for (final key in keys) {
    if (SharedPreferencesAchievementEventOutbox.isOutboxStorageKey(key)) {
      continue;
    }
    await preferences.remove(key);
  }
}

Future<http.Response> _postCallable({
  required http.Client client,
  required Uri endpoint,
  required String idToken,
  required Duration requestTimeout,
}) {
  return client
      .post(
        endpoint,
        headers: <String, String>{
          'Accept': 'application/json',
          'Authorization': 'Bearer $idToken',
          'Content-Type': 'application/json',
        },
        body: '{"data":{}}',
      )
      .timeout(requestTimeout);
}

String _readCallableErrorMessage(http.Response response) {
  try {
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is Map<String, dynamic>) {
      final error = decoded['error'];
      if (error is Map<String, dynamic> && error['message'] is String) {
        final message = (error['message'] as String).trim();
        if (message.isNotEmpty) {
          return 'deleteUserData failed (${response.statusCode}): $message';
        }
      }
    }
  } on FormatException {
    // Preserve status fallback when error body is not JSON.
  }
  return 'deleteUserData failed with status ${response.statusCode}.';
}
