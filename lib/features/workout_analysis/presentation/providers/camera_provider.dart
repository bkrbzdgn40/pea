import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';

import '../models/workout_camera_selection_state.dart';
import 'settings_provider.dart';

export '../models/workout_camera_selection_state.dart';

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

typedef AvailableCamerasLoader = Future<List<CameraDescription>> Function();
typedef CameraPermissionStatusReader = Future<PermissionStatus> Function();
typedef WorkoutCameraControllerFactory =
    CameraController Function(
      CameraDescription description,
      ResolutionPreset resolutionPreset, {
      required int fps,
      required ImageFormatGroup imageFormatGroup,
    });

/// Injectable hardware loader for available cameras (overridden in tests).
final availableCamerasLoaderProvider = Provider<AvailableCamerasLoader>((ref) {
  return availableCameras;
});

/// Injectable permission status reader (overridden in tests).
final cameraPermissionStatusReaderProvider =
    Provider<CameraPermissionStatusReader>((ref) {
      return () => Permission.camera.status;
    });

/// Injectable [CameraController] builder (overridden in tests).
final workoutCameraControllerFactoryProvider =
    Provider<WorkoutCameraControllerFactory>((ref) {
      return (
        description,
        resolutionPreset, {
        required fps,
        required imageFormatGroup,
      }) {
        return CameraController(
          description,
          resolutionPreset,
          enableAudio: false,
          fps: fps,
          imageFormatGroup: imageFormatGroup,
        );
      };
    });

/// Publishes whether the active workout camera matched the requested lens or
/// fell back to another available camera.
final workoutCameraLensStatusProvider =
    NotifierProvider<
      WorkoutCameraLensStatusController,
      WorkoutCameraLensStatus
    >(WorkoutCameraLensStatusController.new);

class WorkoutCameraLensStatusController
    extends Notifier<WorkoutCameraLensStatus> {
  @override
  WorkoutCameraLensStatus build() {
    return const WorkoutCameraLensStatus.matched();
  }

  void setMatched({
    required CameraLensDirection requestedLens,
    required CameraLensDirection actualLens,
  }) {
    state = WorkoutCameraLensStatus.matched(
      requestedLens: requestedLens,
      actualLens: actualLens,
    );
  }

  void setFallback({
    required CameraLensDirection requestedLens,
    required CameraLensDirection actualLens,
  }) {
    state = WorkoutCameraLensStatus.fallback(
      requestedLens: requestedLens,
      actualLens: actualLens,
    );
  }

  void reset() {
    state = const WorkoutCameraLensStatus.matched();
  }
}

/// Resolves the preferred camera lens or exposes fallback / empty camera state.
WorkoutCameraSelectionResult selectWorkoutCamera({
  required List<CameraDescription> cameras,
  required WorkoutCameraPreference preference,
}) {
  final requestedLens = _cameraLensDirection(preference);
  if (cameras.isEmpty) {
    return WorkoutCameraNoneAvailable(requestedLens: requestedLens);
  }

  for (final camera in cameras) {
    if (camera.lensDirection == requestedLens) {
      return WorkoutCameraSelected(
        selectedCamera: camera,
        requestedLens: requestedLens,
        isLensFallback: false,
      );
    }
  }

  return WorkoutCameraSelected(
    selectedCamera: cameras.first,
    requestedLens: requestedLens,
    isLensFallback: true,
  );
}

final cameraProvider = FutureProvider.autoDispose<CameraController>((
  ref,
) async {
  var isDisposed = false;
  ref.onDispose(() {
    isDisposed = true;
  });

  final permissionStatus = await ref.read(
    cameraPermissionStatusReaderProvider,
  )();
  if (!permissionStatus.isGranted) {
    if (!isDisposed) {
      ref.read(workoutCameraLensStatusProvider.notifier).reset();
    }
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
    final cameras = await ref.read(availableCamerasLoaderProvider)();
    final selection = selectWorkoutCamera(
      cameras: cameras,
      preference: cameraSettings.cameraPreference,
    );

    final selected = switch (selection) {
      WorkoutCameraNoneAvailable() =>
        throw const NoAvailableWorkoutCameraException(),
      WorkoutCameraSelected() => selection,
    };

    final initializedController =
        ref.read(workoutCameraControllerFactoryProvider)(
          selected.selectedCamera,
          workoutCameraResolutionPreset(cameraSettings.cameraQuality),
          fps: kWorkoutCameraTargetFps,
          imageFormatGroup: workoutCameraImageFormatGroupForPlatform(
            defaultTargetPlatform,
          ),
        );
    controller = initializedController;

    await initializedController.initialize();
    if (!isDisposed) {
      final lensNotifier = ref.read(workoutCameraLensStatusProvider.notifier);
      if (selected.isLensFallback) {
        lensNotifier.setFallback(
          requestedLens: selected.requestedLens,
          actualLens: selected.actualLens,
        );
      } else {
        lensNotifier.setMatched(
          requestedLens: selected.requestedLens,
          actualLens: selected.actualLens,
        );
      }
    }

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
    if (!isDisposed) {
      ref.read(workoutCameraLensStatusProvider.notifier).reset();
    }
    debugPrint('Workout camera initialization failed: ${error.runtimeType}');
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
