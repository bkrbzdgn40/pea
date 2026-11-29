import 'package:firebase_auth/firebase_auth.dart' as firebase_auth;

import '../../../../core/firebase/firebase_failures.dart';
import '../../application/repositories/auth_repository.dart';
import '../../domain/models/auth_user.dart';

DateTime _defaultClock() => DateTime.now().toUtc();

class FirebaseAuthRepository implements AuthRepository {
  const FirebaseAuthRepository(
    this._firebaseAuth, {
    DateTime Function() clock = _defaultClock,
  }) : _clock = clock;

  final firebase_auth.FirebaseAuth _firebaseAuth;
  final DateTime Function() _clock;

  @override
  Stream<AuthUser?> authStateChanges() {
    return _firebaseAuth.authStateChanges().map(_toAuthUser);
  }

  @override
  AuthUser? get currentUser {
    return _toAuthUser(_firebaseAuth.currentUser);
  }

  @override
  String? get currentUserId {
    return _firebaseAuth.currentUser?.uid;
  }

  @override
  Future<void> signInAnonymously() async {
    try {
      await _firebaseAuth.signInAnonymously();
    } on firebase_auth.FirebaseAuthException catch (error, stackTrace) {
      throw AuthFailure(
        message: 'Anonymous sign-in failed.',
        cause: error,
        stackTrace: stackTrace,
      );
    }
  }

  @override
  Future<void> signOut() async {
    try {
      await _firebaseAuth.signOut();
    } on firebase_auth.FirebaseAuthException catch (error, stackTrace) {
      throw AuthFailure(
        message: 'Sign-out failed.',
        cause: error,
        stackTrace: stackTrace,
      );
    }
  }

  @override
  Future<String> getIdToken({bool forceRefresh = false}) async {
    final user = _firebaseAuth.currentUser;
    if (user == null) {
      throw const AuthFailure(message: 'No authenticated user.');
    }

    try {
      final token = await user.getIdToken(forceRefresh);
      final trimmed = token?.trim();
      if (trimmed == null || trimmed.isEmpty) {
        throw const AuthFailure(
          message: 'Firebase ID token could not be loaded.',
        );
      }
      return trimmed;
    } on firebase_auth.FirebaseAuthException catch (error, stackTrace) {
      throw AuthFailure(
        message: 'Firebase ID token could not be loaded.',
        cause: error,
        stackTrace: stackTrace,
      );
    }
  }

  @override
  Future<void> ensureRecentLogin({
    Duration maxAuthAge = const Duration(minutes: 5),
  }) async {
    final user = _firebaseAuth.currentUser;
    if (user == null) {
      throw const AuthFailure(message: 'No authenticated user.');
    }

    if (user.isAnonymous) {
      await getIdToken(forceRefresh: true);
      return;
    }

    try {
      final tokenResult = await user.getIdTokenResult(true);
      final authTime = tokenResult.authTime;
      if (authTime == null ||
          _clock().toUtc().difference(authTime.toUtc()) >= maxAuthAge) {
        throw const RecentLoginRequiredAuthFailure();
      }
    } on RecentLoginRequiredAuthFailure {
      rethrow;
    } on firebase_auth.FirebaseAuthException catch (error, stackTrace) {
      throw AuthFailure(
        message: 'Recent login status could not be verified.',
        cause: error,
        stackTrace: stackTrace,
      );
    }
  }

  @override
  Future<void> reauthenticateWithPassword({
    required String password,
    String? email,
  }) async {
    // KARAR GEREKLİ: Anonim dışı OAuth sağlayıcıları (Google / Apple Sign-In)
    // uygulamaya eklendiğinde AuthRepository üzerinden sağlayıcıya özel reauth
    // akışı (reauthenticateWithProvider) desteklenmelidir.
    final user = _firebaseAuth.currentUser;
    if (user == null) {
      throw const AuthFailure(
        message: 'No authenticated user to reauthenticate.',
      );
    }

    final effectiveEmail = (email ?? user.email)?.trim();
    if (effectiveEmail == null || effectiveEmail.isEmpty || password.isEmpty) {
      throw const RecentLoginRequiredAuthFailure(
        message: 'Email and password are required for reauthentication.',
      );
    }

    try {
      await user.reauthenticateWithCredential(
        firebase_auth.EmailAuthProvider.credential(
          email: effectiveEmail,
          password: password,
        ),
      );
    } on firebase_auth.FirebaseAuthException catch (error, stackTrace) {
      throw AuthFailure(
        message: 'Reauthentication failed.',
        cause: error,
        stackTrace: stackTrace,
      );
    }
  }

  @override
  Future<void> deleteCurrentUser() async {
    final user = _firebaseAuth.currentUser;
    if (user == null) {
      throw const AuthFailure(message: 'No authenticated user to delete.');
    }

    try {
      await user.delete();
    } on firebase_auth.FirebaseAuthException catch (error, stackTrace) {
      if (error.code == 'requires-recent-login') {
        throw RecentLoginRequiredAuthFailure(
          cause: error,
          stackTrace: stackTrace,
        );
      }
      throw AuthFailure(
        message: 'User account could not be deleted.',
        cause: error,
        stackTrace: stackTrace,
      );
    }
  }

  AuthUser? _toAuthUser(firebase_auth.User? user) {
    if (user == null) {
      return null;
    }

    return AuthUser(
      uid: user.uid,
      email: user.email,
      displayName: user.displayName,
      isAnonymous: user.isAnonymous,
    );
  }
}
