import 'dart:async';

import 'package:camera/camera.dart';
// ignore: depend_on_referenced_packages
import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/camera_image_stream_coordinator.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/active_analysis_exercise_provider.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/camera_provider.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/settings_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const permissionChannel = MethodChannel(
    'flutter.baseflow.com/permissions/methods',
  );

  void mockPermissionStatus(int status) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(permissionChannel, (call) async {
          if (call.method == 'checkPermissionStatus') {
            return status;
          }
          if (call.method == 'checkServiceStatus') {
            return 1;
          }
          return 0;
        });
  }

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    mockPermissionStatus(1); // PermissionStatus.granted
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(permissionChannel, null);
  });

  test('kWorkoutCameraTargetFps targets 10-15 fps source capture', () {
    expect(kWorkoutCameraTargetFps, 15);
    expect(kWorkoutCameraTargetFps, inInclusiveRange(10, 15));
  });

  test('maps WorkoutCameraQuality to ResolutionPreset', () {
    expect(
      workoutCameraResolutionPreset(WorkoutCameraQuality.low),
      ResolutionPreset.low,
    );
    expect(
      workoutCameraResolutionPreset(WorkoutCameraQuality.medium),
      ResolutionPreset.medium,
    );
    expect(
      workoutCameraResolutionPreset(WorkoutCameraQuality.high),
      ResolutionPreset.high,
    );
  });

  test('maps platform to ML Kit compatible ImageFormatGroup', () {
    expect(
      workoutCameraImageFormatGroupForPlatform(TargetPlatform.android),
      ImageFormatGroup.nv21,
    );
    expect(
      workoutCameraImageFormatGroupForPlatform(TargetPlatform.iOS),
      ImageFormatGroup.bgra8888,
    );
  });

  test(
    'cameraProvider configures target fps and audio off across every quality preset',
    () async {
      final originalCameraPlatform = CameraPlatform.instance;
      final fakePlatform = _TestCameraPlatform(
        cameras: const <CameraDescription>[
          CameraDescription(
            name: 'front-cam',
            lensDirection: CameraLensDirection.front,
            sensorOrientation: 270,
          ),
        ],
      );
      CameraPlatform.instance = fakePlatform;

      final container = ProviderContainer();
      final subscription = container.listen<AsyncValue<CameraController>>(
        cameraProvider,
        (_, _) {},
        fireImmediately: true,
      );
      addTearDown(() async {
        subscription.close();
        container.dispose();
        await fakePlatform.waitForDisposals(fakePlatform.createCallCount);
        CameraPlatform.instance = originalCameraPlatform;
      });

      final settings = container.read(settingsControllerProvider.notifier);

      final expectedPresets = <WorkoutCameraQuality, ResolutionPreset>{
        WorkoutCameraQuality.low: ResolutionPreset.low,
        WorkoutCameraQuality.medium: ResolutionPreset.medium,
        WorkoutCameraQuality.high: ResolutionPreset.high,
      };

      for (final entry in expectedPresets.entries) {
        await settings.setCameraQuality(entry.key);
        final controller = await container.read(cameraProvider.future);

        expect(controller.resolutionPreset, entry.value);
        expect(controller.mediaSettings.fps, kWorkoutCameraTargetFps);
        expect(controller.mediaSettings.enableAudio, isFalse);
        expect(controller.enableAudio, isFalse);
        expect(
          fakePlatform.createdMediaSettings.last.resolutionPreset,
          entry.value,
        );
        expect(
          fakePlatform.createdMediaSettings.last.fps,
          kWorkoutCameraTargetFps,
        );
        expect(fakePlatform.createdMediaSettings.last.enableAudio, isFalse);
        expect(
          fakePlatform.initializedImageFormatGroups.last,
          ImageFormatGroup.nv21,
        );
        expect(controller.supportsImageStreaming(), isTrue);
      }

      expect(fakePlatform.createCallCount, WorkoutCameraQuality.values.length);
      expect(fakePlatform.supportsImageStreamingChecked, isTrue);
    },
  );

  test(
    'cameraProvider throws cameraPermission when camera permission is denied',
    () async {
      mockPermissionStatus(0); // PermissionStatus.denied
      final container = ProviderContainer();
      addTearDown(container.dispose);

      await expectLater(
        container.read(cameraProvider.future),
        throwsA(
          isA<CameraException>().having(
            (error) => error.code,
            'code',
            'cameraPermission',
          ),
        ),
      );
    },
  );

  test(
    'cameraProvider throws cameraUnavailable when device exposes no cameras',
    () async {
      final originalCameraPlatform = CameraPlatform.instance;
      CameraPlatform.instance = _TestCameraPlatform(
        cameras: const <CameraDescription>[],
      );
      final container = ProviderContainer();
      addTearDown(() {
        container.dispose();
        CameraPlatform.instance = originalCameraPlatform;
      });

      await expectLater(
        container.read(cameraProvider.future),
        throwsA(
          isA<CameraException>().having(
            (error) => error.code,
            'code',
            'cameraUnavailable',
          ),
        ),
      );
    },
  );

  test(
    'preserves 100ms Dart frame throttle fallback when hardware emits >10 fps',
    () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      expect(
        container.read(activeAnalysisFrameIntervalProvider),
        const Duration(milliseconds: 100),
      );

      final coordinator = CameraImageStreamCoordinator();
      addTearDown(coordinator.dispose);
      expect(coordinator.ownsImageStream, isFalse);
    },
  );
}

class _TestCameraPlatform extends CameraPlatform {
  _TestCameraPlatform({required this.cameras});

  final List<CameraDescription> cameras;
  int createCallCount = 0;
  bool supportsImageStreamingChecked = false;
  final List<MediaSettings> createdMediaSettings = <MediaSettings>[];
  final List<ImageFormatGroup> initializedImageFormatGroups =
      <ImageFormatGroup>[];
  final List<int> disposedCameraIds = <int>[];
  int? _expectedDisposeCount;
  Completer<void>? _disposalsCompleter;

  Future<void> waitForDisposals(int expectedCount) {
    if (disposedCameraIds.length >= expectedCount) {
      return Future<void>.value();
    }
    _expectedDisposeCount = expectedCount;
    var completer = _disposalsCompleter;
    if (completer == null || completer.isCompleted) {
      completer = Completer<void>();
      _disposalsCompleter = completer;
    }
    return completer.future;
  }

  @override
  bool supportsImageStreaming() {
    supportsImageStreamingChecked = true;
    return true;
  }

  @override
  Future<List<CameraDescription>> availableCameras() async => cameras;

  @override
  Future<int> createCamera(
    CameraDescription cameraDescription,
    ResolutionPreset? resolutionPreset, {
    bool enableAudio = false,
  }) async {
    createCallCount += 1;
    createdMediaSettings.add(
      MediaSettings(
        resolutionPreset: resolutionPreset,
        enableAudio: enableAudio,
      ),
    );
    return createCallCount;
  }

  @override
  Future<int> createCameraWithSettings(
    CameraDescription cameraDescription,
    MediaSettings mediaSettings,
  ) async {
    createCallCount += 1;
    createdMediaSettings.add(mediaSettings);
    return createCallCount;
  }

  @override
  Future<void> initializeCamera(
    int cameraId, {
    ImageFormatGroup imageFormatGroup = ImageFormatGroup.unknown,
  }) async {
    initializedImageFormatGroups.add(imageFormatGroup);
  }

  @override
  Stream<CameraInitializedEvent> onCameraInitialized(int cameraId) {
    return Stream<CameraInitializedEvent>.value(
      CameraInitializedEvent(
        cameraId,
        640,
        480,
        ExposureMode.auto,
        true,
        FocusMode.auto,
        true,
      ),
    );
  }

  @override
  Stream<CameraErrorEvent> onCameraError(int cameraId) {
    return Stream<CameraErrorEvent>.multi((_) {});
  }

  @override
  Stream<DeviceOrientationChangedEvent> onDeviceOrientationChanged() {
    return const Stream<DeviceOrientationChangedEvent>.empty();
  }

  @override
  Future<void> dispose(int cameraId) async {
    disposedCameraIds.add(cameraId);
    final expected = _expectedDisposeCount;
    final completer = _disposalsCompleter;
    if (expected != null &&
        completer != null &&
        !completer.isCompleted &&
        disposedCameraIds.length >= expected) {
      _disposalsCompleter = null;
      _expectedDisposeCount = null;
      completer.complete();
    }
  }
}
