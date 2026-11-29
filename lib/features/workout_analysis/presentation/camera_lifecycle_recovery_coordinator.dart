import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Coalesces rapid `inactive` <-> `resumed` focus transitions before restarting
/// the image stream so transient OS interruptions neither double-start nor
/// exceed the <1s resume target.
const Duration defaultCameraLifecycleResumeDebounce = Duration(
  milliseconds: 180,
);

typedef CameraLifecycleTimerFactory =
    Timer Function(Duration duration, void Function() callback);

Timer _defaultCameraLifecycleTimerFactory(
  Duration duration,
  void Function() callback,
) {
  return Timer(duration, callback);
}

enum CameraLifecyclePauseKind { transient, fullRebuildRequired }

/// Safely reads [controller.value] without throwing on disposed controllers.
CameraValue? safeCameraControllerValue(CameraController controller) {
  try {
    return controller.value;
  } catch (_) {
    return null;
  }
}

/// Returns the active [CameraController] only when it is still usable without
/// rebuilding [cameraProvider].
CameraController? reusableHealthyCameraController(
  AsyncValue<CameraController> cameraState, {
  bool requirePreviewSize = false,
}) {
  if (cameraState.isLoading || cameraState.hasError) {
    return null;
  }

  final controller = cameraState.asData?.value;
  if (controller == null) {
    return null;
  }

  final value = safeCameraControllerValue(controller);
  if (value == null || !value.isInitialized || value.hasError) {
    return null;
  }
  if (requirePreviewSize && value.previewSize == null) {
    return null;
  }

  try {
    void noopListener() {}
    controller.addListener(noopListener);
    controller.removeListener(noopListener);
  } catch (_) {
    return null;
  }

  return controller;
}

/// Coordinates transient vs full-rebuild camera lifecycle transitions with
/// debounced resume across camera screens.
class CameraLifecycleRecoveryCoordinator {
  CameraLifecycleRecoveryCoordinator({
    Duration resumeDebounceDuration = defaultCameraLifecycleResumeDebounce,
    CameraLifecycleTimerFactory timerFactory =
        _defaultCameraLifecycleTimerFactory,
  }) : _resumeDebounceDuration = resumeDebounceDuration,
       _timerFactory = timerFactory {
    if (_resumeDebounceDuration < Duration.zero) {
      throw ArgumentError.value(
        resumeDebounceDuration,
        'resumeDebounceDuration',
        'Must not be negative.',
      );
    }
  }

  final Duration _resumeDebounceDuration;
  final CameraLifecycleTimerFactory _timerFactory;

  Timer? _resumeDebounceTimer;
  bool _isAppResumed = true;
  bool _requiresFullCameraRebuild = false;
  bool _isDisposed = false;

  bool get isAppResumed => _isAppResumed;

  bool get isResumeDebouncePending => _resumeDebounceTimer != null;

  bool get requiresFullCameraRebuild => _requiresFullCameraRebuild;

  bool get canStartStream =>
      !_isDisposed &&
      _isAppResumed &&
      !isResumeDebouncePending &&
      !_requiresFullCameraRebuild;

  void markRequiresFullRebuild() {
    _requiresFullCameraRebuild = true;
  }

  void clearRequiresFullRebuild() {
    _requiresFullCameraRebuild = false;
  }

  void cancelPendingResume() {
    _resumeDebounceTimer?.cancel();
    _resumeDebounceTimer = null;
  }

  Future<void> handleLifecycleState(
    AppLifecycleState state, {
    required FutureOr<void> Function(CameraLifecyclePauseKind kind) onPause,
    required FutureOr<void> Function() onDebouncedResume,
  }) async {
    if (_isDisposed) {
      return;
    }

    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      cancelPendingResume();
      _isAppResumed = false;
      await onPause(CameraLifecyclePauseKind.transient);
      return;
    }

    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      cancelPendingResume();
      _isAppResumed = false;
      _requiresFullCameraRebuild = true;
      await onPause(CameraLifecyclePauseKind.fullRebuildRequired);
      return;
    }

    if (state == AppLifecycleState.resumed) {
      cancelPendingResume();
      _isAppResumed = true;
      if (_resumeDebounceDuration == Duration.zero) {
        await onDebouncedResume();
        return;
      }
      _resumeDebounceTimer = _timerFactory(_resumeDebounceDuration, () {
        _resumeDebounceTimer = null;
        if (_isDisposed || !_isAppResumed) {
          return;
        }
        unawaited(Future<void>.sync(onDebouncedResume));
      });
    }
  }

  Future<void> resumeOrRebuild({
    required AsyncValue<CameraController> Function() readCameraState,
    required bool forceFullRebuild,
    required Future<void> Function(CameraController controller)
    onResumeHealthyStream,
    required Future<void> Function() onFullRebuild,
    bool requirePreviewSize = false,
  }) async {
    if (_isDisposed || !_isAppResumed) {
      return;
    }

    if (forceFullRebuild || _requiresFullCameraRebuild) {
      await onFullRebuild();
      return;
    }

    final controller = reusableHealthyCameraController(
      readCameraState(),
      requirePreviewSize: requirePreviewSize,
    );
    if (controller == null) {
      await onFullRebuild();
      return;
    }

    await onResumeHealthyStream(controller);
  }

  void dispose() {
    _isDisposed = true;
    cancelPendingResume();
  }
}
