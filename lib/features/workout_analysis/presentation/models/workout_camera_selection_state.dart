import 'package:camera/camera.dart';

/// Thrown when no physical camera is available on the device for workout use.
class NoAvailableWorkoutCameraException implements Exception {
  const NoAvailableWorkoutCameraException();

  @override
  String toString() => 'NoAvailableWorkoutCameraException';
}

/// Typed result produced when resolving a camera matching user preference.
sealed class WorkoutCameraSelectionResult {
  const WorkoutCameraSelectionResult();
}

/// Resolved camera description along with whether lens fallback occurred.
final class WorkoutCameraSelected extends WorkoutCameraSelectionResult {
  const WorkoutCameraSelected({
    required this.selectedCamera,
    required this.requestedLens,
    required this.isLensFallback,
  });

  final CameraDescription selectedCamera;
  final CameraLensDirection requestedLens;
  final bool isLensFallback;

  CameraLensDirection get actualLens => selectedCamera.lensDirection;
}

/// Indicates that `availableCameras()` returned zero cameras.
final class WorkoutCameraNoneAvailable extends WorkoutCameraSelectionResult {
  const WorkoutCameraNoneAvailable({required this.requestedLens});

  final CameraLensDirection requestedLens;
}

enum WorkoutCameraLensResolutionKind { matched, fallback }

/// Exposes whether the active camera matches the requested lens or fell back.
class WorkoutCameraLensStatus {
  const WorkoutCameraLensStatus.matched({this.requestedLens, this.actualLens})
    : kind = WorkoutCameraLensResolutionKind.matched;

  const WorkoutCameraLensStatus.fallback({
    required CameraLensDirection this.requestedLens,
    required CameraLensDirection this.actualLens,
  }) : kind = WorkoutCameraLensResolutionKind.fallback;

  final WorkoutCameraLensResolutionKind kind;
  final CameraLensDirection? requestedLens;
  final CameraLensDirection? actualLens;

  bool get isFallback => kind == WorkoutCameraLensResolutionKind.fallback;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is WorkoutCameraLensStatus &&
            runtimeType == other.runtimeType &&
            kind == other.kind &&
            requestedLens == other.requestedLens &&
            actualLens == other.actualLens;
  }

  @override
  int get hashCode => Object.hash(kind, requestedLens, actualLens);
}
