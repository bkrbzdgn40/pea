// ignore_for_file: depend_on_referenced_packages

import 'dart:async';

import 'package:camera/camera.dart';
import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pose_estimation_app/features/workout_analysis/application/feedback_delivery_controller.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/camera_provider.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/settings_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('defaults to Turkish when no language preference is stored', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final settings = await container.read(settingsControllerProvider.future);

    expect(settings.language, AppLanguage.turkish);
    expect(container.read(runtimeAppLanguageProvider), AppLanguage.turkish);
  });

  test('defaults voice feedback preferences to enabled and normal', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final settings = await container.read(settingsControllerProvider.future);

    expect(settings.voiceCoachEnabled, isTrue);
    expect(settings.feedbackFrequency, FeedbackFrequency.normal);

    final runtimeSettings = container.read(runtimeWorkoutSettingsProvider);
    expect(runtimeSettings.voiceCoachEnabled, isTrue);
    expect(runtimeSettings.feedbackFrequency, FeedbackFrequency.normal);
  });

  test('loads and persists the selected application language', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'settings.language': AppLanguage.english.name,
    });
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final initial = await container.read(settingsControllerProvider.future);
    expect(initial.language, AppLanguage.english);
    expect(container.read(runtimeAppLanguageProvider), AppLanguage.english);

    await container
        .read(settingsControllerProvider.notifier)
        .setLanguage(AppLanguage.turkish);

    expect(
      container.read(settingsControllerProvider).valueOrNull?.language,
      AppLanguage.turkish,
    );
    expect(container.read(runtimeAppLanguageProvider), AppLanguage.turkish);

    final preferences = await SharedPreferences.getInstance();
    expect(
      preferences.getString('settings.language'),
      AppLanguage.turkish.name,
    );
  });

  test('loads and persists voice feedback preferences', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'settings.voiceCoachEnabled': false,
      'settings.feedbackFrequency': FeedbackFrequency.reduced.name,
    });
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final initial = await container.read(settingsControllerProvider.future);
    expect(initial.voiceCoachEnabled, isFalse);
    expect(initial.feedbackFrequency, FeedbackFrequency.reduced);

    final initialRuntime = container.read(runtimeWorkoutSettingsProvider);
    expect(initialRuntime.voiceCoachEnabled, isFalse);
    expect(initialRuntime.feedbackFrequency, FeedbackFrequency.reduced);

    final controller = container.read(settingsControllerProvider.notifier);
    await controller.setVoiceCoachEnabled(true);
    await controller.setFeedbackFrequency(FeedbackFrequency.frequent);

    final updated = container.read(settingsControllerProvider).valueOrNull;
    expect(updated?.voiceCoachEnabled, isTrue);
    expect(updated?.feedbackFrequency, FeedbackFrequency.frequent);

    final updatedRuntime = container.read(runtimeWorkoutSettingsProvider);
    expect(updatedRuntime.voiceCoachEnabled, isTrue);
    expect(updatedRuntime.feedbackFrequency, FeedbackFrequency.frequent);

    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getBool('settings.voiceCoachEnabled'), isTrue);
    expect(
      preferences.getString('settings.feedbackFrequency'),
      FeedbackFrequency.frequent.name,
    );
  });

  test('runtime localization follows the selected language', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    expect(container.read(appLocalizationsProvider).ttsLanguageTag, 'tr-TR');

    container.read(runtimeAppLanguageProvider.notifier).state =
        AppLanguage.english;

    expect(container.read(appLocalizationsProvider).ttsLanguageTag, 'en-US');
    expect(
      container.read(appLocalizationsProvider).assessmentCompletedFeedback,
      'Camera measurement completed.',
    );
  });

  test('WorkoutSettings equality and hashCode account for every field', () {
    WorkoutSettings buildExplicit({
      required AppLanguage language,
      required WorkoutCameraPreference cameraPreference,
      required WorkoutCameraQuality cameraQuality,
      required bool voiceCoachEnabled,
      required FeedbackFrequency feedbackFrequency,
    }) {
      return WorkoutSettings(
        language: language,
        cameraPreference: cameraPreference,
        cameraQuality: cameraQuality,
        voiceCoachEnabled: voiceCoachEnabled,
        feedbackFrequency: feedbackFrequency,
      );
    }

    final baseline = buildExplicit(
      language: AppLanguage.turkish,
      cameraPreference: WorkoutCameraPreference.front,
      cameraQuality: WorkoutCameraQuality.low,
      voiceCoachEnabled: true,
      feedbackFrequency: FeedbackFrequency.normal,
    );
    final identicalCopy = buildExplicit(
      language: AppLanguage.turkish,
      cameraPreference: WorkoutCameraPreference.front,
      cameraQuality: WorkoutCameraQuality.low,
      voiceCoachEnabled: true,
      feedbackFrequency: FeedbackFrequency.normal,
    );

    expect(identicalCopy, equals(baseline));
    expect(identicalCopy.hashCode, equals(baseline.hashCode));

    final singleFieldMutations = <String, WorkoutSettings>{
      'language': baseline.copyWith(language: AppLanguage.english),
      'cameraPreference': baseline.copyWith(
        cameraPreference: WorkoutCameraPreference.back,
      ),
      'cameraQuality': baseline.copyWith(
        cameraQuality: WorkoutCameraQuality.high,
      ),
      'voiceCoachEnabled': baseline.copyWith(voiceCoachEnabled: false),
      'feedbackFrequency': baseline.copyWith(
        feedbackFrequency: FeedbackFrequency.reduced,
      ),
    };

    for (final entry in singleFieldMutations.entries) {
      expect(
        entry.value,
        isNot(equals(baseline)),
        reason: 'Changing ${entry.key} must break WorkoutSettings equality.',
      );
    }
  });

  test(
    'cameraProvider does not rebuild when unrelated settings change via selectAsync',
    () async {
      const permissionChannel = MethodChannel(
        'flutter.baseflow.com/permissions/methods',
      );
      final originalCameraPlatform = CameraPlatform.instance;
      final fakeCameraPlatform = _FakeCameraPlatform();
      CameraPlatform.instance = fakeCameraPlatform;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(permissionChannel, (call) async {
            if (call.method == 'checkPermissionStatus') {
              return 1; // PermissionStatus.granted
            }
            if (call.method == 'checkServiceStatus') {
              return 1;
            }
            return 0;
          });

      final container = ProviderContainer();
      final cameraBuilds = <AsyncValue<CameraController>>[];
      final subscription = container.listen<AsyncValue<CameraController>>(
        cameraProvider,
        (_, next) => cameraBuilds.add(next),
        fireImmediately: true,
      );
      addTearDown(() async {
        subscription.close();
        container.dispose();
        await fakeCameraPlatform.waitForDisposals(
          fakeCameraPlatform.createCallCount,
        );
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(permissionChannel, null);
        CameraPlatform.instance = originalCameraPlatform;
      });

      final initialController = await container.read(cameraProvider.future);
      expect(fakeCameraPlatform.createCallCount, 1);
      expect(fakeCameraPlatform.createdMediaSettings, hasLength(1));
      expect(
        fakeCameraPlatform.createdMediaSettings.last.fps,
        kWorkoutCameraTargetFps,
      );
      expect(fakeCameraPlatform.createdMediaSettings.last.enableAudio, isFalse);

      final settingsController = container.read(
        settingsControllerProvider.notifier,
      );
      await settingsController.setLanguage(AppLanguage.english);
      await settingsController.setVoiceCoachEnabled(false);
      await settingsController.setFeedbackFrequency(FeedbackFrequency.frequent);
      await Future<void>.delayed(Duration.zero);

      expect(fakeCameraPlatform.createCallCount, 1);
      expect(
        container.read(cameraProvider).requireValue,
        same(initialController),
      );

      // Camera preference and quality changes DO trigger camera rebuilds.
      await settingsController.setCameraPreference(
        WorkoutCameraPreference.back,
      );
      final backController = await container.read(cameraProvider.future);
      expect(fakeCameraPlatform.createCallCount, 2);
      expect(backController, isNot(same(initialController)));
      expect(
        backController.description.lensDirection,
        CameraLensDirection.back,
      );
      expect(
        fakeCameraPlatform.createdMediaSettings.last.fps,
        kWorkoutCameraTargetFps,
      );

      await settingsController.setCameraQuality(WorkoutCameraQuality.high);
      final highQualityController = await container.read(cameraProvider.future);
      expect(fakeCameraPlatform.createCallCount, 3);
      expect(highQualityController, isNot(same(backController)));
      expect(highQualityController.resolutionPreset, ResolutionPreset.high);
      expect(
        fakeCameraPlatform.createdMediaSettings.last.fps,
        kWorkoutCameraTargetFps,
      );

      await fakeCameraPlatform.waitForDisposals(2);
      expect(fakeCameraPlatform.disposedCameraIds, <int>[1, 2]);
    },
  );
}

class _FakeCameraPlatform extends CameraPlatform {
  int createCallCount = 0;
  final List<int> disposedCameraIds = <int>[];
  final List<MediaSettings> createdMediaSettings = <MediaSettings>[];
  final List<ImageFormatGroup> initializedImageFormatGroups =
      <ImageFormatGroup>[];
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
  bool supportsImageStreaming() => true;

  @override
  Future<List<CameraDescription>> availableCameras() async {
    return const <CameraDescription>[
      CameraDescription(
        name: 'front-cam',
        lensDirection: CameraLensDirection.front,
        sensorOrientation: 270,
      ),
      CameraDescription(
        name: 'back-cam',
        lensDirection: CameraLensDirection.back,
        sensorOrientation: 90,
      ),
    ];
  }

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
