import '../../../../core/firebase/firebase_failures.dart';
import '../../domain/models/auth_user.dart';

class RecentLoginRequiredAuthFailure extends AuthFailure {
  const RecentLoginRequiredAuthFailure({
    super.message = 'Recent authentication is required to delete this account.',
    super.cause,
    super.stackTrace,
  });
}

abstract interface class AuthRepository {
  Stream<AuthUser?> authStateChanges();

  AuthUser? get currentUser;

  String? get currentUserId;

  Future<void> signInAnonymously();

  Future<void> signOut();

  Future<String> getIdToken({bool forceRefresh = false});

  Future<void> ensureRecentLogin({
    Duration maxAuthAge = const Duration(minutes: 5),
  });

  Future<void> reauthenticateWithPassword({
    required String password,
    String? email,
  });

  Future<void> deleteCurrentUser();
}
