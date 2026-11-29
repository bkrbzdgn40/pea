import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';

import '../models/workout_camera_selection_state.dart';
import 'settings_provider.dart';

export '../models/workout_camera_selection_state.dart';

typedef AvailableCamerasLoader = Future<List<CameraDescription>> Function();
typedef CameraPermissionStatusReader = Future<PermissionStatus> Function();
typedef WorkoutCameraControllerFactory =
    CameraController Function(
      CameraDescription description,
      ResolutionPreset resolutionPreset, {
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
      return (description, resolutionPreset, {required imageFormatGroup}) {
        return CameraController(
          description,
          resolutionPreset,
          enableAudio: false,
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
    final settings = await ref.watch(settingsControllerProvider.future);
    final cameras = await ref.read(availableCamerasLoaderProvider)();
    final selection = selectWorkoutCamera(
      cameras: cameras,
      preference: settings.cameraPreference,
    );

    final selected = switch (selection) {
      WorkoutCameraNoneAvailable() =>
        throw const NoAvailableWorkoutCameraException(),
      WorkoutCameraSelected() => selection,
    };

    final initializedController =
        ref.read(workoutCameraControllerFactoryProvider)(
          selected.selectedCamera,
          _resolutionPreset(settings.cameraQuality),
          imageFormatGroup: _cameraImageFormatGroup,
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
      unawaited(initializedController.dispose());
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

ResolutionPreset _resolutionPreset(WorkoutCameraQuality quality) {
  return switch (quality) {
    WorkoutCameraQuality.low => ResolutionPreset.low,
    WorkoutCameraQuality.medium => ResolutionPreset.medium,
    WorkoutCameraQuality.high => ResolutionPreset.high,
  };
}

ImageFormatGroup get _cameraImageFormatGroup {
  switch (defaultTargetPlatform) {
    case TargetPlatform.iOS:
      return ImageFormatGroup.bgra8888;
    case TargetPlatform.android:
      return ImageFormatGroup.nv21;
    default:
      return ImageFormatGroup.nv21;
  }
}
