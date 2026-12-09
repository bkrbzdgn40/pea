import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app/app.dart';
import 'app/bootstrap/bootstrap_failure_app.dart';
import 'core/firebase/firebase_bootstrap.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';

typedef AppRunner = FutureOr<void> Function(Widget app);

void registerGlobalErrorHandlers({
  UnhandledErrorReporter onUnhandledError = defaultUnhandledErrorReporter,
  PlatformDispatcher? platformDispatcher,
}) {
  FlutterError.onError = (FlutterErrorDetails details) {
    FlutterError.presentError(details);
    onUnhandledError(details.exception, details.stack, source: 'FlutterError');
  };

  final dispatcher = platformDispatcher ?? PlatformDispatcher.instance;
  dispatcher.onError = (Object error, StackTrace stackTrace) {
    onUnhandledError(error, stackTrace, source: 'PlatformDispatcher');
    return true;
  };
}

Future<void> launchPoseAnalysisApp({
  Future<void> Function() bootstrap = FirebaseBootstrap.ensureInitialized,
  AppRunner appRunner = runApp,
  WidgetBuilder? successAppBuilder,
  UnhandledErrorReporter onUnhandledError = defaultUnhandledErrorReporter,
}) async {
  Widget defaultSuccessBuilder(BuildContext _) =>
      const ProviderScope(child: PoseAnalysisApp());
  try {
    await bootstrap();
    final app = successAppBuilder == null
        ? const ProviderScope(child: PoseAnalysisApp())
        : Builder(builder: successAppBuilder);
    await appRunner(app);
  } on Object catch (error, stackTrace) {
    onUnhandledError(error, stackTrace, source: 'FirebaseBootstrap');
    await appRunner(
      BootstrapFailureApp(
        onRetry: bootstrap,
        successBuilder: successAppBuilder ?? defaultSuccessBuilder,
        onRetryError: (retryError, retryStackTrace) {
          onUnhandledError(
            retryError,
            retryStackTrace,
            source: 'FirebaseBootstrap.retry',
          );
        },
      ),
    );
  }
}

// Uygulama açılışında global hata yakalayıcıları ve Flutter binding'ini hazırlar,
// Firebase başlatmasını dener; başarısız olursa yeniden denenebilir hata ekranı açar.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  registerGlobalErrorHandlers();
  await launchPoseAnalysisApp();
  await dotenv.load(fileName: ".env");
}
