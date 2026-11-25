import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pose_estimation_app/app/bootstrap/bootstrap_failure_app.dart';
import 'package:pose_estimation_app/main.dart';

void main() {
  testWidgets(
    'shows Turkish error screen with Tekrar Dene when bootstrap fails and retries on tap',
    (WidgetTester tester) async {
      tester.platformDispatcher.localesTestValue = const <Locale>[
        Locale('tr', 'TR'),
      ];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);

      var bootstrapCalls = 0;
      final reportedSources = <String>[];

      await launchPoseAnalysisApp(
        bootstrap: () async {
          bootstrapCalls += 1;
          if (bootstrapCalls == 1) {
            throw StateError('init failed');
          }
        },
        appRunner: tester.pumpWidget,
        successAppBuilder: (_) => const MaterialApp(
          home: Scaffold(body: Text('Ana uygulama açıldı')),
        ),
        onUnhandledError: (error, stackTrace, {required source}) {
          reportedSources.add(source);
        },
      );
      await tester.pumpAndSettle();

      expect(bootstrapCalls, 1);
      expect(reportedSources, <String>['FirebaseBootstrap']);
      expect(find.text('Uygulama başlatılamadı'), findsOneWidget);
      expect(
        find.text(
          'Başlangıç servisleri hazırlanamadı. Tekrar dene; sorun sürerse uygulamayı güncelle.',
        ),
        findsOneWidget,
      );
      expect(find.text('Tekrar Dene'), findsOneWidget);

      await tester.tap(find.text('Tekrar Dene'));
      await tester.pumpAndSettle();

      expect(bootstrapCalls, 2);
      expect(find.text('Ana uygulama açıldı'), findsOneWidget);
      expect(find.text('Uygulama başlatılamadı'), findsNothing);
    },
  );

  testWidgets(
    'shows loading state during retry and restores retry button if retry also fails',
    (WidgetTester tester) async {
      tester.platformDispatcher.localesTestValue = const <Locale>[
        Locale('tr', 'TR'),
      ];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);

      var bootstrapCalls = 0;
      final retryCompleter = Completer<void>();
      final reportedSources = <String>[];

      await launchPoseAnalysisApp(
        bootstrap: () async {
          bootstrapCalls += 1;
          if (bootstrapCalls == 1) {
            throw StateError('initial failure');
          }
          await retryCompleter.future;
        },
        appRunner: tester.pumpWidget,
        successAppBuilder: (_) => const MaterialApp(
          home: Scaffold(body: Text('Ana uygulama açıldı')),
        ),
        onUnhandledError: (error, stackTrace, {required source}) {
          reportedSources.add(source);
        },
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Tekrar Dene'));
      await tester.pump();

      expect(find.text('Uygulama yeniden başlatılıyor...'), findsOneWidget);
      expect(find.text('Tekrar Dene'), findsNothing);

      retryCompleter.completeError(
        StateError('still offline'),
        StackTrace.current,
      );
      await tester.pumpAndSettle();

      expect(bootstrapCalls, 2);
      expect(find.text('Tekrar Dene'), findsOneWidget);
      expect(reportedSources, contains('FirebaseBootstrap.retry'));
    },
  );

  testWidgets('renders English copy when locale is English', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      BootstrapFailureApp(locale: const Locale('en'), onRetry: () async {}),
    );
    await tester.pumpAndSettle();

    expect(find.text('App could not start'), findsOneWidget);
    expect(
      find.text(
        'Startup services could not be initialized. Try again; if the problem persists, update the app.',
      ),
      findsOneWidget,
    );
    expect(find.text('Retry'), findsOneWidget);
  });

  test(
    'registerGlobalErrorHandlers wires FlutterError.onError and PlatformDispatcher.onError',
    () {
      final previousFlutterOnError = FlutterError.onError;
      final previousPresentError = FlutterError.presentError;
      final previousPlatformOnError = PlatformDispatcher.instance.onError;
      addTearDown(() {
        FlutterError.onError = previousFlutterOnError;
        FlutterError.presentError = previousPresentError;
        PlatformDispatcher.instance.onError = previousPlatformOnError;
      });

      FlutterError.presentError = (_) {};

      final recorded = <({Object error, StackTrace? stack, String source})>[];
      registerGlobalErrorHandlers(
        onUnhandledError: (error, stackTrace, {required source}) {
          recorded.add((error: error, stack: stackTrace, source: source));
        },
      );

      final flutterException = StateError('flutter error');
      FlutterError.onError!(
        FlutterErrorDetails(
          exception: flutterException,
          stack: StackTrace.current,
        ),
      );

      final platformError = ArgumentError('platform error');
      final handled = PlatformDispatcher.instance.onError!(
        platformError,
        StackTrace.current,
      );

      expect(handled, isTrue);
      expect(recorded.length, 2);
      expect(recorded[0].source, 'FlutterError');
      expect(recorded[0].error, same(flutterException));
      expect(recorded[1].source, 'PlatformDispatcher');
      expect(recorded[1].error, same(platformError));
    },
  );

  test('defaultUnhandledErrorReporter logs only when isDebugMode is true', () {
    final previousDebugPrint = debugPrint;
    addTearDown(() {
      debugPrint = previousDebugPrint;
    });

    final logs = <String?>[];
    debugPrint = (String? message, {int? wrapWidth}) {
      logs.add(message);
    };

    defaultUnhandledErrorReporter(
      StateError('release error'),
      StackTrace.current,
      source: 'ReleaseCheck',
      isDebugMode: false,
    );
    expect(logs, isEmpty);

    defaultUnhandledErrorReporter(
      StateError('debug error'),
      StackTrace.current,
      source: 'DebugCheck',
      isDebugMode: true,
    );
    expect(logs, isNotEmpty);
    expect(
      logs.first,
      contains(
        '[DebugCheck] Unhandled error (StateError): Bad state: debug error',
      ),
    );
  });
}
