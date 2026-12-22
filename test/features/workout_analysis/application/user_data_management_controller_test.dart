import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pose_estimation_app/core/platform/daily_activity_channel.dart';
import 'package:pose_estimation_app/features/achievements/application/outbox/achievement_event_outbox.dart';
import 'package:pose_estimation_app/features/achievements/domain/models/achievement_event.dart';
import 'package:pose_estimation_app/features/achievements/infrastructure/local/shared_preferences_achievement_event_outbox.dart';
import 'package:pose_estimation_app/features/auth/application/repositories/auth_repository.dart';
import 'package:pose_estimation_app/features/auth/domain/models/auth_user.dart';
import 'package:pose_estimation_app/features/auth/presentation/providers/auth_providers.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/repositories/session_repository.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/user_data_management_controller.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/workout_rep.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/workout_session.dart';
import 'package:pose_estimation_app/features/workout_analysis/infrastructure/local/shared_preferences_workout_plan_repository.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/recent_exercises_provider.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/session_repository_provider.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/settings_provider.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/user_data_management_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('deleteAllHistory removes only sessions for the current user', () async {
    final order = <String>[];
    final auth = _RecordingAuthRepository('owner-1', order: order);
    final sessions = _RecordingSessionRepository(order: order);
    final outbox = _RecordingAchievementEventOutbox(order: order);
    final controller = UserDataManagementController(
      authRepository: auth,
      sessionRepository: sessions,
      deleteRemoteUserData: () async => order.add('remote'),
      achievementEventOutbox: outbox,
      clearLocalPreferences: () async => order.add('localPrefs'),
    );

    await controller.deleteAllHistory();

    expect(sessions.deletedOwners, ['owner-1']);
    expect(order, ['sessions']);
    expect(auth.deleteCalls, 0);
  });

  test(
    'deleteAccountAndData verifies recent login, deletes server data, clears outbox and local prefs, then deletes auth user',
    () async {
      final order = <String>[];
      final auth = _RecordingAuthRepository('owner-1', order: order);
      final sessions = _RecordingSessionRepository(order: order);
      final outbox = _RecordingAchievementEventOutbox(order: order);
      final controller = UserDataManagementController(
        authRepository: auth,
        sessionRepository: sessions,
        deleteRemoteUserData: () async => order.add('remote'),
        achievementEventOutbox: outbox,
        clearLocalPreferences: () async => order.add('localPrefs'),
      );

      await controller.deleteAccountAndData();

      expect(order, [
        'ensureRecentLogin',
        'remote',
        'outbox:owner-1',
        'localPrefs',
        'account',
      ]);
      expect(outbox.clearedOwners, ['owner-1']);
      expect(auth.deleteCalls, 1);
    },
  );

  test(
    'deleteAccountAndData reauthenticates upfront when recent login check requires reauth',
    () async {
      final order = <String>[];
      final auth = _RecordingAuthRepository(
        'owner-1',
        order: order,
        requireReauthOnEnsure: true,
      );
      final outbox = _RecordingAchievementEventOutbox(order: order);
      final controller = UserDataManagementController(
        authRepository: auth,
        sessionRepository: _RecordingSessionRepository(order: order),
        deleteRemoteUserData: () async => order.add('remote'),
        achievementEventOutbox: outbox,
        clearLocalPreferences: () async => order.add('localPrefs'),
      );

      await controller.deleteAccountAndData(
        promptPasswordForReauth: () async {
          order.add('promptPassword');
          return 'user-password';
        },
      );

      expect(order, [
        'ensureRecentLogin',
        'promptPassword',
        'reauth:user-password',
        'remote',
        'outbox:owner-1',
        'localPrefs',
        'account',
      ]);
    },
  );

  test(
    'deleteAccountAndData aborts before touching server or local data when reauth is cancelled',
    () async {
      final order = <String>[];
      final auth = _RecordingAuthRepository(
        'owner-1',
        order: order,
        requireReauthOnEnsure: true,
      );
      final outbox = _RecordingAchievementEventOutbox(order: order);
      final controller = UserDataManagementController(
        authRepository: auth,
        sessionRepository: _RecordingSessionRepository(order: order),
        deleteRemoteUserData: () async => order.add('remote'),
        achievementEventOutbox: outbox,
        clearLocalPreferences: () async => order.add('localPrefs'),
      );

      await expectLater(
        controller.deleteAccountAndData(
          promptPasswordForReauth: () async => null,
        ),
        throwsA(isA<RecentLoginRequiredAuthFailure>()),
      );

      expect(order, ['ensureRecentLogin']);
      expect(outbox.clearedOwners, isEmpty);
      expect(auth.deleteCalls, 0);
    },
  );

  test(
    'deleteAccountAndData retries deleteCurrentUser once after reauth on requires-recent-login',
    () async {
      final order = <String>[];
      final auth = _RecordingAuthRepository(
        'owner-1',
        order: order,
        requireReauthOnceOnDelete: true,
      );
      final outbox = _RecordingAchievementEventOutbox(order: order);
      final controller = UserDataManagementController(
        authRepository: auth,
        sessionRepository: _RecordingSessionRepository(order: order),
        deleteRemoteUserData: () async => order.add('remote'),
        achievementEventOutbox: outbox,
        clearLocalPreferences: () async => order.add('localPrefs'),
      );

      await controller.deleteAccountAndData(
        promptPasswordForReauth: () async => 'user-password',
      );

      expect(order, [
        'ensureRecentLogin',
        'remote',
        'outbox:owner-1',
        'localPrefs',
        'reauth:user-password',
        'account',
      ]);
      expect(auth.deleteCalls, 2);
    },
  );

  test(
    'local outbox, preferences, and auth account remain intact when deleteRemoteUserData fails',
    () async {
      final order = <String>[];
      final auth = _RecordingAuthRepository('owner-1', order: order);
      final outbox = _RecordingAchievementEventOutbox(order: order);
      final controller = UserDataManagementController(
        authRepository: auth,
        sessionRepository: _RecordingSessionRepository(order: order),
        deleteRemoteUserData: () async => throw StateError('network error'),
        achievementEventOutbox: outbox,
        clearLocalPreferences: () async => order.add('localPrefs'),
      );

      await expectLater(controller.deleteAccountAndData(), throwsStateError);

      expect(outbox.clearedOwners, isEmpty);
      expect(order, ['ensureRecentLogin']);
      expect(auth.deleteCalls, 0);
    },
  );

  test('auth account is preserved when outbox cleanup fails', () async {
    final order = <String>[];
    final auth = _RecordingAuthRepository('owner-1', order: order);
    final outbox = _RecordingAchievementEventOutbox(
      order: order,
      throwOnClear: true,
    );
    final controller = UserDataManagementController(
      authRepository: auth,
      sessionRepository: _RecordingSessionRepository(order: order),
      deleteRemoteUserData: () async => order.add('remote'),
      achievementEventOutbox: outbox,
      clearLocalPreferences: () async => order.add('localPrefs'),
    );

    await expectLater(controller.deleteAccountAndData(), throwsStateError);

    expect(order, ['ensureRecentLogin', 'remote']);
    expect(auth.deleteCalls, 0);
  });

  group('DeleteUserDataApiConfig & callable client', () {
    test(
      'parses https and localhost emulator URLs and rejects invalid ones',
      () {
        expect(DeleteUserDataApiConfig.tryParse(''), isNull);
        expect(
          DeleteUserDataApiConfig.tryParse(
            'https://europe-west1-pea.cloudfunctions.net/deleteUserData',
          )?.endpoint.toString(),
          'https://europe-west1-pea.cloudfunctions.net/deleteUserData',
        );
        expect(
          DeleteUserDataApiConfig.tryParse(
            'http://10.0.2.2:5001/demo-pea/europe-west1/deleteUserData',
          )?.endpoint.toString(),
          'http://10.0.2.2:5001/demo-pea/europe-west1/deleteUserData',
        );
        expect(
          DeleteUserDataApiConfig.tryParse(
            'http://evil.example/deleteUserData',
          ),
          isNull,
        );
        expect(
          DeleteUserDataApiConfig.tryParse(
            'https://user@europe-west1-pea.cloudfunctions.net/deleteUserData',
          ),
          isNull,
        );
      },
    );

    test(
      'invokeDeleteUserDataCallable posts callable body and refreshes once on 401',
      () async {
        final authTokens = <String?>[];
        final bodies = <String>[];
        var callCount = 0;

        final client = MockClient((request) async {
          authTokens.add(request.headers['Authorization']);
          bodies.add(request.body);
          callCount += 1;
          if (callCount == 1) {
            return http.Response(
              jsonEncode(<String, Object?>{
                'error': <String, Object?>{
                  'status': 'UNAUTHENTICATED',
                  'message': 'Expired token',
                },
              }),
              401,
            );
          }
          return http.Response(
            jsonEncode(<String, Object?>{
              'result': <String, Object?>{'status': 'deleted'},
            }),
            200,
          );
        });

        final refreshFlags = <bool>[];
        await invokeDeleteUserDataCallable(
          client: client,
          endpoint: Uri.parse(
            'https://europe-west1-pea.cloudfunctions.net/deleteUserData',
          ),
          loadIdToken: ({required bool forceRefresh}) async {
            refreshFlags.add(forceRefresh);
            return forceRefresh ? 'fresh-token' : 'stale-token';
          },
        );

        expect(refreshFlags, [false, true]);
        expect(authTokens, ['Bearer stale-token', 'Bearer fresh-token']);
        expect(bodies, ['{"data":{}}', '{"data":{}}']);
      },
    );

    test(
      'invokeDeleteUserDataCallable fails cleanly when unconfigured or rejected',
      () async {
        await expectLater(
          invokeDeleteUserDataCallable(
            client: MockClient((_) async => http.Response('{}', 500)),
            endpoint: null,
            loadIdToken: ({required bool forceRefresh}) async => 'token',
          ),
          throwsA(isA<UserDataManagementFailure>()),
        );

        await expectLater(
          invokeDeleteUserDataCallable(
            client: MockClient(
              (_) async => http.Response(
                jsonEncode(<String, Object?>{
                  'error': <String, Object?>{
                    'status': 'INTERNAL',
                    'message': 'Deletion failed',
                  },
                }),
                500,
              ),
            ),
            endpoint: Uri.parse(
              'https://europe-west1-pea.cloudfunctions.net/deleteUserData',
            ),
            loadIdToken: ({required bool forceRefresh}) async => 'token',
          ),
          throwsA(isA<UserDataManagementFailure>()),
        );
      },
    );
  });

  test(
    'SharedPreferences account cleanup removes local plans, recents, settings, and target outbox while isolating other users',
    () async {
      const outbox = SharedPreferencesAchievementEventOutbox();
      await outbox.enqueue(
        PendingAchievementEvent(
          ownerId: 'owner-1',
          event: AchievementEvent.guideStepOpened(
            stepId: '1',
            occurredAt: DateTime.utc(2026, 8, 7, 8),
          ),
          timezoneOffset: Duration.zero,
        ),
      );
      await outbox.enqueue(
        PendingAchievementEvent(
          ownerId: 'other-user',
          event: AchievementEvent.guideStepOpened(
            stepId: '2',
            occurredAt: DateTime.utc(2026, 8, 7, 9),
          ),
          timezoneOffset: Duration.zero,
        ),
      );

      final preferences = await SharedPreferences.getInstance();
      await preferences.setString(
        SharedPreferencesWorkoutPlanRepository.storageKey,
        '[]',
      );
      await preferences.setStringList(
        RecentExercisesController.preferenceKey,
        const <String>['squat'],
      );
      await preferences.setString('settings.language', 'en');

      await outbox.clearForOwner(ownerId: 'owner-1');
      await clearNonOtherOwnerSharedPreferences();

      expect(await outbox.listPending(ownerId: 'owner-1'), isEmpty);
      expect(await outbox.listPending(ownerId: 'other-user'), hasLength(1));
      expect(
        preferences.getString(
          SharedPreferencesWorkoutPlanRepository.storageKey,
        ),
        isNull,
      );
      expect(
        preferences.getStringList(RecentExercisesController.preferenceKey),
        isNull,
      );
      expect(preferences.getString('settings.language'), isNull);
    },
  );

  test(
    'userDataManagementControllerProvider deletes via callable, clears local stores, invalidates providers, and deletes auth user',
    () async {
      const outbox = SharedPreferencesAchievementEventOutbox();
      await outbox.enqueue(
        PendingAchievementEvent(
          ownerId: 'owner-1',
          event: AchievementEvent.guideStepOpened(
            stepId: '1',
            occurredAt: DateTime.utc(2026, 8, 7, 8),
          ),
          timezoneOffset: Duration.zero,
        ),
      );
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString(
        'settings.language',
        AppLanguage.english.name,
      );

      final auth = _RecordingAuthRepository('owner-1');
      final sessions = _RecordingSessionRepository();
      var remoteCalls = 0;
      final dailyActivityCalls = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(DailyActivityChannel.channel, (
        call,
      ) async {
        dailyActivityCalls.add(call.method);
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          DailyActivityChannel.channel,
          null,
        ),
      );

      final container = ProviderContainer(
        overrides: [
          authRepositoryProvider.overrideWithValue(auth),
          sessionRepositoryProvider.overrideWithValue(sessions),
          deleteUserDataApiConfigProvider.overrideWithValue(
            DeleteUserDataApiConfig(
              endpoint: Uri.parse(
                'https://europe-west1-pea.cloudfunctions.net/deleteUserData',
              ),
            ),
          ),
          deleteUserDataHttpClientFactoryProvider.overrideWithValue(
            () => MockClient((request) async {
              remoteCalls += 1;
              expect(request.headers['Authorization'], 'Bearer token');
              return http.Response('{"result":{"status":"deleted"}}', 200);
            }),
          ),
        ],
      );
      addTearDown(container.dispose);

      expect(
        (await container.read(settingsControllerProvider.future)).language,
        AppLanguage.english,
      );

      await container
          .read(userDataManagementControllerProvider)
          .deleteAccountAndData();

      expect(remoteCalls, 1);
      expect(auth.deleteCalls, 1);
      expect(dailyActivityCalls, ['clear']);
      expect(await outbox.listPending(ownerId: 'owner-1'), isEmpty);
      expect(preferences.getString('settings.language'), isNull);
      expect(
        (await container.read(settingsControllerProvider.future)).language,
        AppLanguage.turkish,
      );
    },
  );
}

class _RecordingAuthRepository implements AuthRepository {
  _RecordingAuthRepository(
    this.currentUserId, {
    this.order,
    this.requireReauthOnEnsure = false,
    this.requireReauthOnceOnDelete = false,
  });

  @override
  final String? currentUserId;
  final List<String>? order;
  final bool requireReauthOnEnsure;
  final bool requireReauthOnceOnDelete;
  bool _reauthenticated = false;
  int deleteCalls = 0;

  @override
  AuthUser? get currentUser => currentUserId == null
      ? null
      : AuthUser(
          uid: currentUserId!,
          email: null,
          displayName: null,
          isAnonymous: true,
        );

  @override
  Stream<AuthUser?> authStateChanges() => Stream<AuthUser?>.value(currentUser);

  @override
  Future<void> signInAnonymously() async {}

  @override
  Future<void> signOut() async {}

  @override
  Future<String> getIdToken({bool forceRefresh = false}) async => 'token';

  @override
  Future<void> ensureRecentLogin({
    Duration maxAuthAge = const Duration(minutes: 5),
  }) async {
    order?.add('ensureRecentLogin');
    if (requireReauthOnEnsure && !_reauthenticated) {
      throw const RecentLoginRequiredAuthFailure();
    }
  }

  @override
  Future<void> reauthenticateWithPassword({
    required String password,
    String? email,
  }) async {
    _reauthenticated = true;
    order?.add('reauth:$password');
  }

  @override
  Future<void> deleteCurrentUser() async {
    deleteCalls++;
    if (requireReauthOnceOnDelete && !_reauthenticated) {
      throw const RecentLoginRequiredAuthFailure();
    }
    order?.add('account');
  }
}

class _RecordingAchievementEventOutbox implements AchievementEventOutbox {
  _RecordingAchievementEventOutbox({this.order, this.throwOnClear = false});

  final List<String>? order;
  final bool throwOnClear;
  final List<String> clearedOwners = <String>[];

  @override
  Future<void> enqueue(PendingAchievementEvent pendingEvent) async {}

  @override
  Future<List<PendingAchievementEvent>> listPending({
    required String ownerId,
  }) async => const <PendingAchievementEvent>[];

  @override
  Future<void> remove({
    required String ownerId,
    required String eventId,
  }) async {}

  @override
  Future<void> clearForOwner({required String ownerId}) async {
    if (throwOnClear) throw StateError('storage unavailable');
    clearedOwners.add(ownerId);
    order?.add('outbox:$ownerId');
  }
}

class _RecordingSessionRepository implements SessionRepository {
  _RecordingSessionRepository({this.order});

  final List<String>? order;
  final List<String> deletedOwners = <String>[];

  @override
  Future<void> deleteAllSessions({required String ownerId}) async {
    deletedOwners.add(ownerId);
    order?.add('sessions');
  }

  @override
  Future<void> deleteSession({
    required String ownerId,
    required String sessionId,
  }) async {}

  @override
  Future<WorkoutSession?> getSessionById({
    required String ownerId,
    required String sessionId,
  }) async => null;

  @override
  Future<List<WorkoutRep>> listSessionReps({
    required String ownerId,
    required String sessionId,
  }) async => const <WorkoutRep>[];

  @override
  Future<List<WorkoutSession>> listSessions({
    required String ownerId,
    int limit = 20,
    String? exerciseType,
    WorkoutSession? startAfter,
  }) async => const <WorkoutSession>[];

  @override
  Future<void> saveSession(WorkoutSession session) async {}
}
