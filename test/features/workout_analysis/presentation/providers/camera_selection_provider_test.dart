import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/camera_provider.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/settings_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

  group('selectWorkoutCamera', () {
    test('returns matched selection when requested lens is available', () {
      final result = selectWorkoutCamera(
        cameras: const <CameraDescription>[backCamera, frontCamera],
        preference: WorkoutCameraPreference.front,
      );

      expect(result, isA<WorkoutCameraSelected>());
      final selected = result as WorkoutCameraSelected;
      expect(selected.selectedCamera, frontCamera);
      expect(selected.requestedLens, CameraLensDirection.front);
      expect(selected.actualLens, CameraLensDirection.front);
      expect(selected.isLensFallback, isFalse);
    });

    test(
      'returns fallback selection pointing to cameras.first when requested lens is missing',
      () {
        final result = selectWorkoutCamera(
          cameras: const <CameraDescription>[backCamera],
          preference: WorkoutCameraPreference.front,
        );

        expect(result, isA<WorkoutCameraSelected>());
        final selected = result as WorkoutCameraSelected;
        expect(selected.selectedCamera, backCamera);
        expect(selected.requestedLens, CameraLensDirection.front);
        expect(selected.actualLens, CameraLensDirection.back);
        expect(selected.isLensFallback, isTrue);
      },
    );

    test('returns WorkoutCameraNoneAvailable when camera list is empty', () {
      final result = selectWorkoutCamera(
        cameras: const <CameraDescription>[],
        preference: WorkoutCameraPreference.back,
      );

      expect(result, isA<WorkoutCameraNoneAvailable>());
      expect(
        (result as WorkoutCameraNoneAvailable).requestedLens,
        CameraLensDirection.back,
      );
    });
  });

  group('cameraProvider', () {
    test(
      'publishes matched lens status when preferred camera exists',
      () async {
        SharedPreferences.setMockInitialValues(const <String, Object>{
          'settings.cameraPreference': 'front',
        });
        final container = ProviderContainer(
          overrides: <Override>[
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
          ],
        );
        addTearDown(container.dispose);

        final controller = await container.read(cameraProvider.future);
        expect(controller.description, frontCamera);

        final status = container.read(workoutCameraLensStatusProvider);
        expect(status.isFallback, isFalse);
        expect(status.requestedLens, CameraLensDirection.front);
        expect(status.actualLens, CameraLensDirection.front);
      },
    );

    test(
      'falls back to cameras.first and exposes fallback lens status when requested lens is missing',
      () async {
        SharedPreferences.setMockInitialValues(const <String, Object>{
          'settings.cameraPreference': 'front',
        });
        final container = ProviderContainer(
          overrides: <Override>[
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
          ],
        );
        addTearDown(container.dispose);

        final controller = await container.read(cameraProvider.future);
        expect(controller.description, backCamera);

        final status = container.read(workoutCameraLensStatusProvider);
        expect(status.isFallback, isTrue);
        expect(status.requestedLens, CameraLensDirection.front);
        expect(status.actualLens, CameraLensDirection.back);
      },
    );

    test(
      'throws NoAvailableWorkoutCameraException and resets lens status when no camera exists',
      () async {
        SharedPreferences.setMockInitialValues(const <String, Object>{
          'settings.cameraPreference': 'front',
        });
        final container = ProviderContainer(
          overrides: <Override>[
            cameraPermissionStatusReaderProvider.overrideWithValue(
              () async => PermissionStatus.granted,
            ),
            availableCamerasLoaderProvider.overrideWithValue(
              () async => const <CameraDescription>[],
            ),
          ],
        );
        addTearDown(container.dispose);

        await expectLater(
          container.read(cameraProvider.future),
          throwsA(isA<NoAvailableWorkoutCameraException>()),
        );
        expect(
          container.read(workoutCameraLensStatusProvider).isFallback,
          isFalse,
        );
      },
    );

    test(
      'resets previous fallback status when permission check later fails',
      () async {
        SharedPreferences.setMockInitialValues(const <String, Object>{});
        final container = ProviderContainer(
          overrides: <Override>[
            cameraPermissionStatusReaderProvider.overrideWithValue(
              () async => PermissionStatus.denied,
            ),
          ],
        );
        addTearDown(container.dispose);

        container
            .read(workoutCameraLensStatusProvider.notifier)
            .setFallback(
              requestedLens: CameraLensDirection.front,
              actualLens: CameraLensDirection.back,
            );
        expect(
          container.read(workoutCameraLensStatusProvider).isFallback,
          isTrue,
        );

        await expectLater(
          container.read(cameraProvider.future),
          throwsA(isA<CameraException>()),
        );
        expect(
          container.read(workoutCameraLensStatusProvider).isFallback,
          isFalse,
        );
      },
    );
  });
}

class _FakeCameraController extends CameraController {
  _FakeCameraController({required CameraDescription description})
    : super(description, ResolutionPreset.low, enableAudio: false);

  @override
  Future<void> initialize() async {
    value = value.copyWith(
      isInitialized: true,
      previewSize: const Size(640, 480),
    );
  }

  @override
  Future<void> dispose() async {
    await super.dispose();
  }
}
