import '../../achievements/application/outbox/achievement_event_outbox.dart';
import '../../auth/application/repositories/auth_repository.dart';
import 'repositories/session_repository.dart';

typedef RemoteUserDataDeleter = Future<void> Function();
typedef LocalPreferencesCleaner = Future<void> Function();
typedef ReauthenticationPasswordPrompt = Future<String?> Function();

class UserDataManagementController {
  const UserDataManagementController({
    required AuthRepository authRepository,
    required SessionRepository sessionRepository,
    required RemoteUserDataDeleter deleteRemoteUserData,
    required AchievementEventOutbox achievementEventOutbox,
    required LocalPreferencesCleaner clearLocalPreferences,
  }) : _authRepository = authRepository,
       _sessionRepository = sessionRepository,
       _deleteRemoteUserData = deleteRemoteUserData,
       _achievementEventOutbox = achievementEventOutbox,
       _clearLocalPreferences = clearLocalPreferences;

  final AuthRepository _authRepository;
  final SessionRepository _sessionRepository;
  final RemoteUserDataDeleter _deleteRemoteUserData;
  final AchievementEventOutbox _achievementEventOutbox;
  final LocalPreferencesCleaner _clearLocalPreferences;

  Future<void> deleteAllHistory() async {
    final ownerId = _requireCurrentUserId();
    await _sessionRepository.deleteAllSessions(ownerId: ownerId);
  }

  Future<void> deleteAccountAndData({
    ReauthenticationPasswordPrompt? promptPasswordForReauth,
  }) async {
    final ownerId = _requireCurrentUserId();
    await _ensureRecentLogin(promptPasswordForReauth);
    await _deleteRemoteUserData();
    await _achievementEventOutbox.clearForOwner(ownerId: ownerId);
    await _clearLocalPreferences();
    await _deleteCurrentUserWithReauthRetry(promptPasswordForReauth);
  }

  Future<void> _ensureRecentLogin(
    ReauthenticationPasswordPrompt? promptPasswordForReauth,
  ) async {
    try {
      await _authRepository.ensureRecentLogin();
    } on RecentLoginRequiredAuthFailure {
      await _reauthenticateOrThrow(promptPasswordForReauth);
    }
  }

  Future<void> _deleteCurrentUserWithReauthRetry(
    ReauthenticationPasswordPrompt? promptPasswordForReauth,
  ) async {
    try {
      await _authRepository.deleteCurrentUser();
    } on RecentLoginRequiredAuthFailure {
      await _reauthenticateOrThrow(promptPasswordForReauth);
      await _authRepository.deleteCurrentUser();
    }
  }

  Future<void> _reauthenticateOrThrow(
    ReauthenticationPasswordPrompt? promptPasswordForReauth,
  ) async {
    if (promptPasswordForReauth == null) {
      throw const RecentLoginRequiredAuthFailure();
    }
    final password = await promptPasswordForReauth();
    if (password == null || password.isEmpty) {
      throw const RecentLoginRequiredAuthFailure();
    }
    await _authRepository.reauthenticateWithPassword(password: password);
  }

  String _requireCurrentUserId() {
    final ownerId = _authRepository.currentUserId;
    if (ownerId == null) {
      throw const UserDataManagementFailure('No authenticated user.');
    }
    return ownerId;
  }
}

class UserDataManagementFailure implements Exception {
  const UserDataManagementFailure(this.message);

  final String message;

  @override
  String toString() => 'UserDataManagementFailure: $message';
}
