import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';

import 'settings_provider.dart';

/// Target hardware capture frame rate requested from the camera plugin.
///
/// On iOS (`camera_avfoundation`), `fps` caps capture at ~15 fps in hardware.
/// On Android, `pubspec.yaml` explicitly selects `camera_android` (Camera2)
/// instead of CameraX (`camera_android_camerax`) to avoid per-frame eager
/// `PlaneProxy` + `ImageProxyUtils` LOS byte-array allocations. Because
/// `camera_android` applies `MediaSettings.fps` only during video recording,
/// Android live image streaming relies on the Dart `100 ms` deadline throttle as
/// its pacing fallback.
const int kWorkoutCameraTargetFps = 15;

final cameraProvider = FutureProvider.autoDispose<CameraController>((
  ref,
) async {
  final permissionStatus = await Permission.camera.status;
  if (!permissionStatus.isGranted) {
    throw CameraException(
      'cameraPermission',
      ref.read(appLocalizationsProvider).cameraPermissionAnalysisRequired,
    );
  }

  CameraController? controller;
  try {
    final cameraSettings = await ref.watch(
      settingsControllerProvider.selectAsync(
        (settings) => (
          cameraPreference: settings.cameraPreference,
          cameraQuality: settings.cameraQuality,
        ),
      ),
    );
    final cameras = await availableCameras();

    if (cameras.isEmpty) {
      throw CameraException(
        'cameraUnavailable',
        'No camera is available on this device.',
      );
    }

    final selectedCamera = cameras.firstWhere(
      (camera) =>
          camera.lensDirection ==
          _cameraLensDirection(cameraSettings.cameraPreference),
      orElse: () => cameras.first,
    );

    final initializedController = CameraController(
      selectedCamera,
      workoutCameraResolutionPreset(cameraSettings.cameraQuality),
      enableAudio: false,
      fps: kWorkoutCameraTargetFps,
      imageFormatGroup: workoutCameraImageFormatGroupForPlatform(
        defaultTargetPlatform,
      ),
    );
    controller = initializedController;

    await initializedController.initialize();

    ref.onDispose(() {
      unawaited(
        initializedController.dispose().catchError((
          Object error,
          StackTrace stackTrace,
        ) {
          debugPrint('Workout camera dispose failed: $error');
        }),
      );
    });

    return initializedController;
  } catch (error, stackTrace) {
    await controller?.dispose();
    debugPrint('Workout camera initialization failed: $error');
    debugPrintStack(stackTrace: stackTrace);
    Error.throwWithStackTrace(error, stackTrace);
  }
});

CameraLensDirection _cameraLensDirection(WorkoutCameraPreference preference) {
  return switch (preference) {
    WorkoutCameraPreference.front => CameraLensDirection.front,
    WorkoutCameraPreference.back => CameraLensDirection.back,
  };
}

@visibleForTesting
ResolutionPreset workoutCameraResolutionPreset(WorkoutCameraQuality quality) {
  return switch (quality) {
    WorkoutCameraQuality.low => ResolutionPreset.low,
    WorkoutCameraQuality.medium => ResolutionPreset.medium,
    WorkoutCameraQuality.high => ResolutionPreset.high,
  };
}

@visibleForTesting
ImageFormatGroup workoutCameraImageFormatGroupForPlatform(
  TargetPlatform platform,
) {
  switch (platform) {
    case TargetPlatform.iOS:
      return ImageFormatGroup.bgra8888;
    case TargetPlatform.android:
      return ImageFormatGroup.nv21;
    default:
      return ImageFormatGroup.nv21;
  }
}
