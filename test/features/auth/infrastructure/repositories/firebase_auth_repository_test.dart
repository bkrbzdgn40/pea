import 'package:firebase_auth/firebase_auth.dart' as firebase_auth;
import 'package:flutter_test/flutter_test.dart';
import 'package:pose_estimation_app/core/firebase/firebase_failures.dart';
import 'package:pose_estimation_app/features/auth/application/repositories/auth_repository.dart';
import 'package:pose_estimation_app/features/auth/infrastructure/repositories/firebase_auth_repository.dart';

void main() {
  group('FirebaseAuthRepository', () {
    test('getIdToken forces refresh when requested and trims token', () async {
      final user = _FakeFirebaseUser(
        uid: 'user-1',
        isAnonymous: true,
        token: 'token-123',
      );
      final repository = FirebaseAuthRepository(_FakeFirebaseAuth(user));

      final token = await repository.getIdToken(forceRefresh: true);

      expect(token, 'token-123');
      expect(user.forceRefreshCalls, [true]);
    });

    test(
      'ensureRecentLogin refreshes token for anonymous users without throwing',
      () async {
        final user = _FakeFirebaseUser(
          uid: 'anon-1',
          isAnonymous: true,
          token: 'fresh-anon-token',
        );
        final repository = FirebaseAuthRepository(_FakeFirebaseAuth(user));

        await repository.ensureRecentLogin();

        expect(user.forceRefreshCalls, [true]);
        expect(user.idTokenResultCalls, 0);
      },
    );

    test(
      'ensureRecentLogin allows recent non-anonymous sessions and rejects stale ones',
      () async {
        final now = DateTime.utc(2026, 8, 7, 12, 0);
        final freshUser = _FakeFirebaseUser(
          uid: 'user-fresh',
          isAnonymous: false,
          authTime: DateTime.utc(2026, 8, 7, 11, 57),
        );
        final freshRepo = FirebaseAuthRepository(
          _FakeFirebaseAuth(freshUser),
          clock: () => now,
        );
        await freshRepo.ensureRecentLogin();
        expect(freshUser.idTokenResultCalls, 1);

        final staleUser = _FakeFirebaseUser(
          uid: 'user-stale',
          isAnonymous: false,
          authTime: DateTime.utc(2026, 8, 7, 11, 50),
        );
        final staleRepo = FirebaseAuthRepository(
          _FakeFirebaseAuth(staleUser),
          clock: () => now,
        );
        await expectLater(
          staleRepo.ensureRecentLogin(),
          throwsA(isA<RecentLoginRequiredAuthFailure>()),
        );
      },
    );

    test(
      'reauthenticateWithPassword uses user email and calls reauthenticateWithCredential',
      () async {
        final user = _FakeFirebaseUser(
          uid: 'user-1',
          email: 'user@example.com',
          isAnonymous: false,
        );
        final repository = FirebaseAuthRepository(_FakeFirebaseAuth(user));

        await repository.reauthenticateWithPassword(password: 's3cr3t-pass');

        expect(user.reauthenticatedCredentials, hasLength(1));
      },
    );

    test(
      'deleteCurrentUser maps requires-recent-login to RecentLoginRequiredAuthFailure',
      () async {
        final user = _FakeFirebaseUser(
          uid: 'user-1',
          isAnonymous: false,
          deleteException: firebase_auth.FirebaseAuthException(
            code: 'requires-recent-login',
            message: 'Please sign in again.',
          ),
        );
        final repository = FirebaseAuthRepository(_FakeFirebaseAuth(user));

        await expectLater(
          repository.deleteCurrentUser(),
          throwsA(isA<RecentLoginRequiredAuthFailure>()),
        );
      },
    );

    test(
      'deleteCurrentUser maps other FirebaseAuthException errors to AuthFailure',
      () async {
        final user = _FakeFirebaseUser(
          uid: 'user-1',
          isAnonymous: true,
          deleteException: firebase_auth.FirebaseAuthException(
            code: 'network-request-failed',
            message: 'Offline',
          ),
        );
        final repository = FirebaseAuthRepository(_FakeFirebaseAuth(user));

        await expectLater(
          repository.deleteCurrentUser(),
          throwsA(
            allOf(
              isA<AuthFailure>(),
              isNot(isA<RecentLoginRequiredAuthFailure>()),
            ),
          ),
        );
      },
    );
  });
}

class _FakeFirebaseAuth implements firebase_auth.FirebaseAuth {
  _FakeFirebaseAuth(this._user);

  final firebase_auth.User? _user;

  @override
  firebase_auth.User? get currentUser => _user;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeFirebaseUser implements firebase_auth.User {
  _FakeFirebaseUser({
    required this.uid,
    this.email,
    required this.isAnonymous,
    this.token = 'fake-token',
    this.authTime,
    this.deleteException,
  });

  @override
  final String uid;
  @override
  final String? email;
  @override
  final bool isAnonymous;
  final String? token;
  final DateTime? authTime;
  final firebase_auth.FirebaseAuthException? deleteException;

  final List<bool> forceRefreshCalls = <bool>[];
  int idTokenResultCalls = 0;
  final List<firebase_auth.AuthCredential> reauthenticatedCredentials =
      <firebase_auth.AuthCredential>[];

  @override
  Future<String?> getIdToken([bool forceRefresh = false]) async {
    forceRefreshCalls.add(forceRefresh);
    return token;
  }

  @override
  Future<firebase_auth.IdTokenResult> getIdTokenResult([
    bool forceRefresh = false,
  ]) async {
    forceRefreshCalls.add(forceRefresh);
    idTokenResultCalls += 1;
    return _FakeIdTokenResult(authTime);
  }

  @override
  Future<firebase_auth.UserCredential> reauthenticateWithCredential(
    firebase_auth.AuthCredential credential,
  ) async {
    reauthenticatedCredentials.add(credential);
    return _FakeUserCredential(this);
  }

  @override
  Future<void> delete() async {
    if (deleteException != null) {
      throw deleteException!;
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeIdTokenResult implements firebase_auth.IdTokenResult {
  _FakeIdTokenResult(this.authTime);

  @override
  final DateTime? authTime;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeUserCredential implements firebase_auth.UserCredential {
  _FakeUserCredential(this.user);

  @override
  final firebase_auth.User? user;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
