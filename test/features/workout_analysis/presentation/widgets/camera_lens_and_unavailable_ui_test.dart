import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:pose_estimation_app/app/localization/app_localizations.dart';
import 'package:pose_estimation_app/features/auth/presentation/providers/auth_providers.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/exercise_type.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/active_analysis_exercise_provider.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/camera_provider.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/exercise_config_provider.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/pose_provider.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/preparation_camera_controller.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/screen_awake_controller.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/selected_exercise_provider.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/session_repository_provider.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/screens/live_analysis_screen.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/screens/preparation_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../support/presentation_test_support.dart';
import '../../../../support/workout_analysis_test_support.dart';

void main() {
  const frontCamera = CameraDescription(
    name: 'front',
    lensDirection: CameraLensDirection.front,
    sensorOrientation: 270,
  );
  const backCamera = CameraDescription(
    name: 'back',
    lensDirection: CameraLensDirection.back,
    sensorOrientation: 90,
  );

  for (final scenario in <(Locale, String, String)>[
    (
      const Locale('tr'),
      'İstenen kamera yok, diğer kamera kullanılıyor.',
      'Kamera bulunamadı.',
    ),
    (
      const Locale('en'),
      'Requested camera is unavailable; using the other camera.',
      'No camera was found on this device.',
    ),
  ]) {
    final locale = scenario.$1;
    final lensFallbackText = scenario.$2;
    final noCameraText = scenario.$3;

    group('Camera status UI (${locale.languageCode})', () {
      testWidgets(
        'PreparationScreen shows lens fallback notice when requested lens falls back',
        (tester) async {
          SharedPreferences.setMockInitialValues(const <String, Object>{
            'settings.cameraPreference': 'front',
          });
          await pumpTestApp(
            tester,
            locale: locale,
            home: const PreparationScreen(),
            overrides: <Override>[
              selectedExerciseProvider.overrideWith(
                (ref) => ExerciseType.squat,
              ),
              exerciseConfigProvider.overrideWith((ref) => buildSquatConfig()),
              cameraPermissionStatusReaderProvider.overrideWithValue(
                () async => PermissionStatus.granted,
              ),
              availableCamerasLoaderProvider.overrideWithValue(
                () async => const <CameraDescription>[backCamera],
              ),
              workoutCameraControllerFactoryProvider.overrideWithValue((
                description,
                preset, {
                required fps,
                required imageFormatGroup,
              }) {
                return _FakeCameraController(description: description);
              }),
              preparationCameraControllerProvider.overrideWith(
                () => _NoopPreparationCameraController(),
              ),
              screenAwakeControllerProvider.overrideWithValue(
                ScreenAwakeController(toggle: (_) async {}),
              ),
            ],
          );
          await tester.pump();
          await tester.pump();
          await tester.pump();

          expect(
            find.byKey(
              const ValueKey<String>('preparation-camera-lens-fallback-notice'),
            ),
            findsOneWidget,
          );
          expect(find.text(lensFallbackText), findsOneWidget);
          expect(find.text(noCameraText), findsNothing);
        },
      );

      testWidgets(
        'PreparationScreen shows no-camera message when cameras list is empty',
        (tester) async {
          SharedPreferences.setMockInitialValues(const <String, Object>{
            'settings.cameraPreference': 'front',
          });
          await pumpTestApp(
            tester,
            locale: locale,
            home: const PreparationScreen(),
            overrides: <Override>[
              selectedExerciseProvider.overrideWith(
                (ref) => ExerciseType.squat,
              ),
              exerciseConfigProvider.overrideWith((ref) => buildSquatConfig()),
              cameraPermissionStatusReaderProvider.overrideWithValue(
                () async => PermissionStatus.granted,
              ),
              availableCamerasLoaderProvider.overrideWithValue(
                () async => const <CameraDescription>[],
              ),
              preparationCameraControllerProvider.overrideWith(
                () => _NoopPreparationCameraController(),
              ),
              screenAwakeControllerProvider.overrideWithValue(
                ScreenAwakeController(toggle: (_) async {}),
              ),
            ],
          );
          await tester.pump();
          await tester.pump();

          expect(
            find.byKey(const ValueKey<String>('preparation-camera-error')),
            findsOneWidget,
          );
          expect(find.text(noCameraText), findsOneWidget);
          expect(find.text(lensFallbackText), findsNothing);
        },
      );

      testWidgets(
        'PreparationScreen hides both notices when requested lens matches normally',
        (tester) async {
          SharedPreferences.setMockInitialValues(const <String, Object>{
            'settings.cameraPreference': 'front',
          });
          await pumpTestApp(
            tester,
            locale: locale,
            home: const PreparationScreen(),
            overrides: <Override>[
              selectedExerciseProvider.overrideWith(
                (ref) => ExerciseType.squat,
              ),
              exerciseConfigProvider.overrideWith((ref) => buildSquatConfig()),
              cameraPermissionStatusReaderProvider.overrideWithValue(
                () async => PermissionStatus.granted,
              ),
              availableCamerasLoaderProvider.overrideWithValue(
                () async => const <CameraDescription>[backCamera, frontCamera],
              ),
              workoutCameraControllerFactoryProvider.overrideWithValue((
                description,
                preset, {
                required fps,
                required imageFormatGroup,
              }) {
                return _FakeCameraController(description: description);
              }),
              preparationCameraControllerProvider.overrideWith(
                () => _NoopPreparationCameraController(),
              ),
              screenAwakeControllerProvider.overrideWithValue(
                ScreenAwakeController(toggle: (_) async {}),
              ),
            ],
          );
          await tester.pump();
          await tester.pump();
          await tester.pump();

          expect(
            find.byKey(
              const ValueKey<String>('preparation-camera-lens-fallback-notice'),
            ),
            findsNothing,
          );
          expect(find.text(lensFallbackText), findsNothing);
          expect(find.text(noCameraText), findsNothing);
        },
      );

      testWidgets(
        'LiveAnalysisScreen shows lens fallback banner only when lens fallback occurred',
        (tester) async {
          SharedPreferences.setMockInitialValues(const <String, Object>{
            'settings.cameraPreference': 'front',
          });

          Future<void> pumpLiveWithCameras(
            List<CameraDescription> cameras,
          ) async {
            final container = ProviderContainer(
              overrides: <Override>[
                selectedExerciseProvider.overrideWith(
                  (ref) => ExerciseType.squat,
                ),
                activeAnalysisExerciseProvider.overrideWithValue(
                  ExerciseType.squat,
                ),
                exerciseConfigProvider.overrideWith(
                  (ref) => buildSquatConfig(),
                ),
                poseDetectorProvider.overrideWith(
                  (ref) => TestQueuedPoseDetector(),
                ),
                authRepositoryProvider.overrideWithValue(
                  const TestAuthRepository(currentUserId: 'test-user'),
                ),
                sessionRepositoryProvider.overrideWithValue(
                  TestSessionRepository(),
                ),
                screenAwakeControllerProvider.overrideWithValue(
                  ScreenAwakeController(toggle: (_) async {}),
                ),
                cameraPermissionStatusReaderProvider.overrideWithValue(
                  () async => PermissionStatus.granted,
                ),
                availableCamerasLoaderProvider.overrideWithValue(
                  () async => cameras,
                ),
                workoutCameraControllerFactoryProvider.overrideWithValue((
                  description,
                  preset, {
                  required fps,
                  required imageFormatGroup,
                }) {
                  return _FakeCameraController(description: description);
                }),
              ],
            );

            await tester.pumpWidget(
              UncontrolledProviderScope(
                container: container,
                child: MaterialApp(
                  locale: locale,
                  supportedLocales: AppLocalizations.supportedLocales,
                  localizationsDelegates:
                      const <LocalizationsDelegate<dynamic>>[
                        GlobalMaterialLocalizations.delegate,
                        GlobalWidgetsLocalizations.delegate,
                        GlobalCupertinoLocalizations.delegate,
                      ],
                  home: const LiveAnalysisScreen(),
                ),
              ),
            );
            await tester.pump();
            await tester.pump();
            await tester.pump();

            if (cameras.isEmpty) {
              expect(
                find.byKey(const ValueKey<String>('live-camera-error')),
                findsOneWidget,
              );
              expect(find.text(noCameraText), findsOneWidget);
              expect(find.text(lensFallbackText), findsNothing);
            } else if (!cameras.any(
              (c) => c.lensDirection == CameraLensDirection.front,
            )) {
              expect(
                find.byKey(
                  const ValueKey<String>('live-camera-lens-fallback-banner'),
                ),
                findsOneWidget,
              );
              expect(find.text(lensFallbackText), findsOneWidget);
              expect(find.text(noCameraText), findsNothing);
            } else {
              expect(
                find.byKey(
                  const ValueKey<String>('live-camera-lens-fallback-banner'),
                ),
                findsNothing,
              );
              expect(find.text(lensFallbackText), findsNothing);
              expect(find.text(noCameraText), findsNothing);
            }

            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump(const Duration(milliseconds: 1));
            container.dispose();
            await tester.pump(const Duration(milliseconds: 1));
          }

          await pumpLiveWithCameras(const <CameraDescription>[backCamera]);
          await pumpLiveWithCameras(const <CameraDescription>[]);
          await pumpLiveWithCameras(const <CameraDescription>[
            backCamera,
            frontCamera,
          ]);
        },
      );
    });
  }
}

class _NoopPreparationCameraController extends PreparationCameraController {
  @override
  PreparationCameraState build() => PreparationCameraState();

  @override
  Future<void> processCameraImage(
    CameraImage image,
    int sensorOrientation, {
    DeviceOrientation? deviceOrientation,
    CameraLensDirection? lensDirection,
    DateTime? capturedAt,
  }) async {}
}

class _FakeCameraController extends CameraController {
  _FakeCameraController({required CameraDescription description})
    : super(description, ResolutionPreset.medium, enableAudio: false) {
    value = value.copyWith(
      isInitialized: false,
      deviceOrientation: DeviceOrientation.portraitUp,
      isStreamingImages: false,
    );
  }

  @override
  Future<void> initialize() async {
    value = value.copyWith(
      isInitialized: true,
      previewSize: const Size(640, 480),
      deviceOrientation: DeviceOrientation.portraitUp,
      isStreamingImages: false,
    );
  }

  @override
  Widget buildPreview() => const SizedBox.expand();

  @override
  Future<void> startImageStream(
    void Function(CameraImage image) onLatestImageAvailable,
  ) async {
    value = value.copyWith(isStreamingImages: true);
  }

  @override
  Future<void> stopImageStream() async {
    value = value.copyWith(isStreamingImages: false);
  }

  @override
  Future<void> dispose() async {
    await super.dispose();
  }
}
