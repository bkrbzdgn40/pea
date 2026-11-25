import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import '../localization/app_localizations.dart';
import '../presentation/widgets/app_state_views.dart';
import '../theme/app_theme.dart';

typedef UnhandledErrorReporter =
    void Function(
      Object error,
      StackTrace? stackTrace, {
      required String source,
    });

void defaultUnhandledErrorReporter(
  Object error,
  StackTrace? stackTrace, {
  required String source,
  bool isDebugMode = kDebugMode,
}) {
  if (!isDebugMode) {
    return;
  }
  debugPrint('[$source] Unhandled error (${error.runtimeType}): $error');
  if (stackTrace != null) {
    debugPrintStack(stackTrace: stackTrace, label: source);
  }
}

class BootstrapFailureApp extends StatefulWidget {
  const BootstrapFailureApp({
    super.key,
    required this.onRetry,
    this.successBuilder,
    this.locale,
    this.onRetryError,
  });

  final Future<void> Function() onRetry;
  final WidgetBuilder? successBuilder;
  final Locale? locale;
  final void Function(Object error, StackTrace stackTrace)? onRetryError;

  @override
  State<BootstrapFailureApp> createState() => _BootstrapFailureAppState();
}

class _BootstrapFailureAppState extends State<BootstrapFailureApp> {
  bool _isRetrying = false;
  bool _didRecover = false;

  Future<void> _handleRetry() async {
    if (_isRetrying) {
      return;
    }
    setState(() {
      _isRetrying = true;
    });
    try {
      await widget.onRetry();
      if (mounted && widget.successBuilder != null) {
        setState(() {
          _didRecover = true;
          _isRetrying = false;
        });
        return;
      }
    } on Object catch (error, stackTrace) {
      widget.onRetryError?.call(error, stackTrace);
    }
    if (mounted) {
      setState(() {
        _isRetrying = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_didRecover && widget.successBuilder != null) {
      return widget.successBuilder!(context);
    }

    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'PEA',
      theme: AppTheme.dark,
      darkTheme: AppTheme.dark,
      themeMode: ThemeMode.dark,
      locale: widget.locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      localeListResolutionCallback: (locales, supportedLocales) {
        if (locales != null) {
          for (final candidate in locales) {
            final code = candidate.languageCode.toLowerCase();
            if (code == 'en') {
              return const Locale('en');
            }
            if (code == 'tr') {
              return const Locale('tr');
            }
          }
        }
        return const Locale('tr');
      },
      home: Builder(
        builder: (context) {
          final localizations = AppLocalizations.of(context);
          return AppRootStateScaffold(
            child: _isRetrying
                ? AppLoadingView(message: localizations.bootstrapRetrying)
                : AppErrorView(
                    icon: Icons.error_outline_rounded,
                    title: localizations.bootstrapFailedTitle,
                    message: localizations.bootstrapFailedMessage,
                    actionLabel: localizations.retry,
                    onAction: _handleRetry,
                  ),
          );
        },
      ),
    );
  }
}
