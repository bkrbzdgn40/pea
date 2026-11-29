import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pose_estimation_app/app/localization/app_localizations.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/workout_analysis_failure_policy.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/models/workout_analysis_health_state.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/workout_analysis_health_controller.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/widgets/live_analysis/workout_analysis_failure_overlay.dart';

void main() {
  testWidgets('blocked timeout shows a retryable safety overlay', (
    tester,
  ) async {
    final container = ProviderContainer();
    final healthSubscription = container.listen<WorkoutAnalysisHealthState>(
      workoutAnalysisHealthControllerProvider,
      (previous, next) {},
      fireImmediately: true,
    );
    addTearDown(() {
      healthSubscription.close();
      container.dispose();
    });
    container
        .read(workoutAnalysisHealthControllerProvider.notifier)
        .publish(
          const WorkoutAnalysisFailureDecision(
            kind: WorkoutAnalysisFailureKind.poseDetectionTimeout,
            disposition: WorkoutAnalysisFailureDisposition.blocked,
            consecutiveFailureCount: 1,
          ),
        );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          locale: Locale('tr'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: <LocalizationsDelegate<dynamic>>[
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: Scaffold(
            body: Stack(children: <Widget>[WorkoutAnalysisFailureOverlay()]),
          ),
        ),
      ),
    );

    expect(
      find.byKey(const ValueKey<String>('workout-analysis-failure-overlay')),
      findsOneWidget,
    );
    expect(find.text('Analiz durduruldu'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('workout-analysis-retry-button')),
      findsOneWidget,
    );
  });

  testWidgets('recovering failure does not expose retry yet', (tester) async {
    final container = ProviderContainer();
    final healthSubscription = container.listen<WorkoutAnalysisHealthState>(
      workoutAnalysisHealthControllerProvider,
      (previous, next) {},
      fireImmediately: true,
    );
    addTearDown(() {
      healthSubscription.close();
      container.dispose();
    });
    container
        .read(workoutAnalysisHealthControllerProvider.notifier)
        .publish(
          const WorkoutAnalysisFailureDecision(
            kind: WorkoutAnalysisFailureKind.processingException,
            disposition: WorkoutAnalysisFailureDisposition.recovering,
            consecutiveFailureCount: 1,
          ),
        );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          locale: Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: <LocalizationsDelegate<dynamic>>[
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: Scaffold(
            body: Stack(children: <Widget>[WorkoutAnalysisFailureOverlay()]),
          ),
        ),
      ),
    );

    expect(find.text('Recovering analysis'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('workout-analysis-retry-button')),
      findsNothing,
    );
  });

  testWidgets(
    'blocked unsupported camera format shows localized Turkish and English copy',
    (tester) async {
      for (final entry in <(Locale, String, String)>[
        (
          const Locale('tr'),
          'Kamera formatı desteklenmiyor',
          'Bu cihazın kamera görüntü formatı canlı analiz için desteklenmiyor',
        ),
        (
          const Locale('en'),
          'Camera format not supported',
          'camera image format is not supported for live analysis',
        ),
      ]) {
        final container = ProviderContainer();
        final healthSubscription = container.listen<WorkoutAnalysisHealthState>(
          workoutAnalysisHealthControllerProvider,
          (previous, next) {},
          fireImmediately: true,
        );
        container
            .read(workoutAnalysisHealthControllerProvider.notifier)
            .publish(
              const WorkoutAnalysisFailureDecision(
                kind: WorkoutAnalysisFailureKind.unsupportedImageFormat,
                disposition: WorkoutAnalysisFailureDisposition.blocked,
                consecutiveFailureCount: 5,
                converterDropRate: 1.0,
                converterDropWindowSamples: 5,
              ),
            );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              locale: entry.$1,
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
              home: const Scaffold(
                body: Stack(
                  children: <Widget>[WorkoutAnalysisFailureOverlay()],
                ),
              ),
            ),
          ),
        );

        expect(find.text(entry.$2), findsOneWidget);
        expect(find.textContaining(entry.$3), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('workout-analysis-retry-button')),
          findsOneWidget,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        healthSubscription.close();
        await tester.pump(const Duration(milliseconds: 1));
        container.dispose();
        await tester.pump(const Duration(milliseconds: 1));
      }
    },
  );
}
