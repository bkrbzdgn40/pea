import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/camera_lifecycle_recovery_coordinator.dart';

void main() {
  group('CameraLifecycleRecoveryCoordinator', () {
    test('rejects negative resumeDebounceDuration', () {
      expect(
        () => CameraLifecycleRecoveryCoordinator(
          resumeDebounceDuration: const Duration(milliseconds: -1),
        ),
        throwsArgumentError,
      );
    });

    test(
      'inactive -> resumed and hidden -> resumed debounce and resume healthy stream',
      () async {
        final timers = _FakeTimerHost();
        final coordinator = CameraLifecycleRecoveryCoordinator(
          timerFactory: timers.create,
        );
        final controller = _TestCameraController();
        addTearDown(() async {
          coordinator.dispose();
          await controller.dispose();
        });

        final pauseKinds = <CameraLifecyclePauseKind>[];
        var resumedStreams = 0;
        var fullRebuilds = 0;

        Future<void> dispatch(AppLifecycleState state) {
          return coordinator.handleLifecycleState(
            state,
            onPause: pauseKinds.add,
            onDebouncedResume: () {
              return coordinator.resumeOrRebuild(
                readCameraState: () =>
                    AsyncValue<CameraController>.data(controller),
                forceFullRebuild: false,
                requirePreviewSize: true,
                onResumeHealthyStream: (_) async => resumedStreams += 1,
                onFullRebuild: () async => fullRebuilds += 1,
              );
            },
          );
        }

        await dispatch(AppLifecycleState.inactive);
        expect(pauseKinds, <CameraLifecyclePauseKind>[
          CameraLifecyclePauseKind.transient,
        ]);
        expect(coordinator.isAppResumed, isFalse);
        expect(coordinator.requiresFullCameraRebuild, isFalse);
        expect(coordinator.canStartStream, isFalse);

        await dispatch(AppLifecycleState.resumed);
        expect(coordinator.isAppResumed, isTrue);
        expect(coordinator.isResumeDebouncePending, isTrue);
        expect(coordinator.canStartStream, isFalse);
        expect(resumedStreams, 0);

        await timers.fireLatest();
        expect(coordinator.isResumeDebouncePending, isFalse);
        expect(coordinator.canStartStream, isTrue);
        expect(resumedStreams, 1);
        expect(fullRebuilds, 0);

        await dispatch(AppLifecycleState.hidden);
        await dispatch(AppLifecycleState.resumed);
        await timers.fireLatest();

        expect(pauseKinds, <CameraLifecyclePauseKind>[
          CameraLifecyclePauseKind.transient,
          CameraLifecyclePauseKind.transient,
        ]);
        expect(resumedStreams, 2);
        expect(fullRebuilds, 0);
      },
    );

    test(
      'paused -> hidden -> inactive -> resumed preserves fullRebuildRequired across transient states',
      () async {
        final timers = _FakeTimerHost();
        final coordinator = CameraLifecycleRecoveryCoordinator(
          timerFactory: timers.create,
        );
        final controller = _TestCameraController();
        addTearDown(() async {
          coordinator.dispose();
          await controller.dispose();
        });

        final pauseKinds = <CameraLifecyclePauseKind>[];
        var resumedStreams = 0;
        var fullRebuilds = 0;

        Future<void> dispatch(AppLifecycleState state) {
          return coordinator.handleLifecycleState(
            state,
            onPause: pauseKinds.add,
            onDebouncedResume: () {
              return coordinator.resumeOrRebuild(
                readCameraState: () =>
                    AsyncValue<CameraController>.data(controller),
                forceFullRebuild: false,
                onResumeHealthyStream: (_) async => resumedStreams += 1,
                onFullRebuild: () async {
                  fullRebuilds += 1;
                  coordinator.clearRequiresFullRebuild();
                },
              );
            },
          );
        }

        await dispatch(AppLifecycleState.paused);
        await dispatch(AppLifecycleState.hidden);
        await dispatch(AppLifecycleState.inactive);
        expect(coordinator.requiresFullCameraRebuild, isTrue);
        expect(coordinator.canStartStream, isFalse);

        await dispatch(AppLifecycleState.resumed);
        expect(coordinator.canStartStream, isFalse);
        expect(fullRebuilds, 0);

        await timers.fireLatest();
        expect(fullRebuilds, 1);
        expect(resumedStreams, 0);
        expect(coordinator.requiresFullCameraRebuild, isFalse);
        expect(coordinator.canStartStream, isTrue);

        await dispatch(AppLifecycleState.detached);
        await dispatch(AppLifecycleState.resumed);
        await timers.fireLatest();
        expect(fullRebuilds, 2);
        expect(resumedStreams, 0);
      },
    );

    test(
      'rapid inactive <-> resumed oscillations coalesce to one debounced resume',
      () async {
        final timers = _FakeTimerHost();
        final coordinator = CameraLifecycleRecoveryCoordinator(
          timerFactory: timers.create,
        );
        final controller = _TestCameraController();
        addTearDown(() async {
          coordinator.dispose();
          await controller.dispose();
        });

        var debouncedResumes = 0;
        Future<void> dispatch(AppLifecycleState state) {
          return coordinator.handleLifecycleState(
            state,
            onPause: (_) {},
            onDebouncedResume: () async {
              debouncedResumes += 1;
            },
          );
        }

        await dispatch(AppLifecycleState.inactive);
        await dispatch(AppLifecycleState.resumed);
        expect(timers.activeTimerCount, 1);

        await dispatch(AppLifecycleState.inactive);
        expect(timers.activeTimerCount, 0);

        await dispatch(AppLifecycleState.resumed);
        await dispatch(AppLifecycleState.inactive);
        await dispatch(AppLifecycleState.resumed);
        expect(timers.activeTimerCount, 1);
        expect(debouncedResumes, 0);

        await timers.fireLatest();
        expect(debouncedResumes, 1);
      },
    );

    test(
      'falls back to full rebuild when camera state or controller is unhealthy',
      () async {
        final timers = _FakeTimerHost();
        final coordinator = CameraLifecycleRecoveryCoordinator(
          resumeDebounceDuration: Duration.zero,
          timerFactory: timers.create,
        );
        addTearDown(coordinator.dispose);

        Future<({int resumedStreams, int fullRebuilds})> runForState(
          AsyncValue<CameraController> cameraState, {
          bool requirePreviewSize = false,
        }) async {
          var resumedStreams = 0;
          var fullRebuilds = 0;
          await coordinator.handleLifecycleState(
            AppLifecycleState.inactive,
            onPause: (_) {},
            onDebouncedResume: () => coordinator.resumeOrRebuild(
              readCameraState: () => cameraState,
              forceFullRebuild: false,
              requirePreviewSize: requirePreviewSize,
              onResumeHealthyStream: (_) async => resumedStreams += 1,
              onFullRebuild: () async => fullRebuilds += 1,
            ),
          );
          await coordinator.handleLifecycleState(
            AppLifecycleState.resumed,
            onPause: (_) {},
            onDebouncedResume: () => coordinator.resumeOrRebuild(
              readCameraState: () => cameraState,
              forceFullRebuild: false,
              requirePreviewSize: requirePreviewSize,
              onResumeHealthyStream: (_) async => resumedStreams += 1,
              onFullRebuild: () async => fullRebuilds += 1,
            ),
          );
          return (resumedStreams: resumedStreams, fullRebuilds: fullRebuilds);
        }

        expect(
          await runForState(const AsyncValue<CameraController>.loading()),
          (resumedStreams: 0, fullRebuilds: 1),
        );
        expect(
          await runForState(
            AsyncValue<CameraController>.error(
              StateError('boom'),
              StackTrace.current,
            ),
          ),
          (resumedStreams: 0, fullRebuilds: 1),
        );

        final uninitialized = _TestCameraController()
          ..value = _TestCameraController().value.copyWith(
            isInitialized: false,
          );
        expect(
          await runForState(AsyncValue<CameraController>.data(uninitialized)),
          (resumedStreams: 0, fullRebuilds: 1),
        );
        await uninitialized.dispose();

        final errorController = _TestCameraController()
          ..value = _TestCameraController().value.copyWith(
            errorDescription: 'hardware disconnected',
          );
        expect(
          await runForState(AsyncValue<CameraController>.data(errorController)),
          (resumedStreams: 0, fullRebuilds: 1),
        );
        await errorController.dispose();

        final missingPreviewSize = _TestCameraController(previewSize: null);
        expect(
          await runForState(
            AsyncValue<CameraController>.data(missingPreviewSize),
            requirePreviewSize: true,
          ),
          (resumedStreams: 0, fullRebuilds: 1),
        );
        expect(
          await runForState(
            AsyncValue<CameraController>.data(missingPreviewSize),
            requirePreviewSize: false,
          ),
          (resumedStreams: 1, fullRebuilds: 0),
        );
        await missingPreviewSize.dispose();

        final disposedController = _TestCameraController();
        await disposedController.dispose();
        expect(
          await runForState(
            AsyncValue<CameraController>.data(disposedController),
          ),
          (resumedStreams: 0, fullRebuilds: 1),
        );
      },
    );

    test('dispose cancels pending resume timer', () async {
      final timers = _FakeTimerHost();
      final coordinator = CameraLifecycleRecoveryCoordinator(
        timerFactory: timers.create,
      );
      var debouncedCalled = false;

      await coordinator.handleLifecycleState(
        AppLifecycleState.resumed,
        onPause: (_) {},
        onDebouncedResume: () {
          debouncedCalled = true;
        },
      );
      expect(timers.activeTimerCount, 1);

      coordinator.dispose();
      expect(timers.activeTimerCount, 0);
      expect(coordinator.canStartStream, isFalse);
      await timers.fireAllCreated();
      expect(debouncedCalled, isFalse);
    });
  });
}

class _FakeTimerHost {
  final List<_FakeTimer> _timers = <_FakeTimer>[];

  int get activeTimerCount => _timers.where((timer) => timer.isActive).length;

  Timer create(Duration duration, void Function() callback) {
    final timer = _FakeTimer(callback);
    _timers.add(timer);
    return timer;
  }

  Future<void> fireLatest() async {
    final active = _timers.where((timer) => timer.isActive).toList();
    if (active.isEmpty) {
      return;
    }
    active.last.fire();
    await Future<void>.delayed(Duration.zero);
  }

  Future<void> fireAllCreated() async {
    for (final timer in List<_FakeTimer>.from(_timers)) {
      if (timer.isActive) {
        timer.fire();
      }
    }
    await Future<void>.delayed(Duration.zero);
  }
}

class _FakeTimer implements Timer {
  _FakeTimer(this._callback);

  final void Function() _callback;
  bool _isActive = true;

  @override
  bool get isActive => _isActive;

  @override
  int get tick => _isActive ? 0 : 1;

  @override
  void cancel() {
    _isActive = false;
  }

  void fire() {
    if (!_isActive) {
      return;
    }
    _isActive = false;
    _callback();
  }
}

class _TestCameraController extends CameraController {
  _TestCameraController({Size? previewSize = const Size(640, 480)})
    : super(
        const CameraDescription(
          name: 'test-cam',
          lensDirection: CameraLensDirection.back,
          sensorOrientation: 0,
        ),
        ResolutionPreset.low,
        enableAudio: false,
      ) {
    value = value.copyWith(
      isInitialized: true,
      previewSize: previewSize,
      isStreamingImages: false,
    );
  }
}
