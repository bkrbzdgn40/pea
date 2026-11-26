import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/exercise_type.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/setup_readiness_state.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/controllers/live_camera_session_controller.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/models/live_pause_state.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/active_analysis_exercise_provider.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/camera_provider.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/exercise_config_provider.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/live_pause_controller.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/pose_provider.dart';
import 'package:pose_estimation_app/features/workout_analysis/presentation/providers/selected_exercise_provider.dart';

import '../../../../support/workout_analysis_test_support.dart';

void main() {
  group('LiveCameraSessionController lifecycle separation', () {
    testWidgets(
      'inactive -> resumed restarts stream after debounce without invalidating cameraProvider',
      (tester) async {
        final createdControllers = <_TestCameraController>[];
        final screenAwakeCalls = <bool>[];
        var cameraBuildCount = 0;

        late LiveCameraSessionController sessionController;
        final container = ProviderContainer(
          overrides: <Override>[
            selectedExerciseProvider.overrideWith((ref) => ExerciseType.squat),
            activeAnalysisExerciseProvider.overrideWithValue(
              ExerciseType.squat,
            ),
            exerciseConfigProvider.overrideWith((ref) => buildSquatConfig()),
            poseDetectorProvider.overrideWith(
              (ref) => TestQueuedPoseDetector(),
            ),
            cameraProvider.overrideWith((ref) async {
              cameraBuildCount += 1;
              final controller = _TestCameraController(
                name: 'cam-$cameraBuildCount',
              );
              createdControllers.add(controller);
              ref.onDispose(controller.dispose);
              return controller;
            }),
          ],
        );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              home: _SessionHarnessHost(
                setScreenAwake: (enable) async => screenAwakeCalls.add(enable),
                readPermissionStatus: () async => PermissionStatus.granted,
                onControllerCreated: (c) => sessionController = c,
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();

        expect(cameraBuildCount, 1);
        final firstController = createdControllers.single;
        expect(firstController.startImageStreamCallCount, 1);
        expect(firstController.value.isStreamingImages, isTrue);

        // Verify inactive interrupts resume countdown/monitoring just like paused.
        final pauseNotifier = container.read(
          livePauseControllerProvider.notifier,
        );
        pauseNotifier.pause();
        pauseNotifier.requestResume(readinessSnapshot: _notReadyReadiness());
        expect(
          container.read(livePauseControllerProvider).phase,
          LivePausePhase.resumeMonitoring,
        );

        await sessionController.handleAppLifecycleState(
          AppLifecycleState.inactive,
        );
        await tester.pump();

        expect(firstController.stopImageStreamCallCount, 1);
        expect(firstController.value.isStreamingImages, isFalse);
        expect(sessionController.isRecovering, isFalse);
        expect(
          container.read(livePauseControllerProvider).phase,
          LivePausePhase.paused,
        );
        expect(cameraBuildCount, 1);

        await sessionController.handleAppLifecycleState(
          AppLifecycleState.resumed,
        );
        // Before debounce window completes, stream has not restarted yet.
        await tester.pump(const Duration(milliseconds: 100));
        expect(firstController.startImageStreamCallCount, 1);

        // Once debounce elapses, stream restarts on the existing controller.
        await tester.pump(
          defaultCameraLifecycleResumeDebounce -
              const Duration(milliseconds: 90),
        );
        await tester.pump();

        expect(cameraBuildCount, 1);
        expect(firstController.startImageStreamCallCount, 2);
        expect(firstController.value.isStreamingImages, isTrue);
        expect(screenAwakeCalls.last, isTrue);

        await _disposeHost(tester, container);
      },
    );

    testWidgets(
      'paused -> resumed and detached -> resumed trigger full cameraProvider rebuild',
      (tester) async {
        final createdControllers = <_TestCameraController>[];
        var cameraBuildCount = 0;
        late LiveCameraSessionController sessionController;

        final container = ProviderContainer(
          overrides: <Override>[
            selectedExerciseProvider.overrideWith((ref) => ExerciseType.squat),
            activeAnalysisExerciseProvider.overrideWithValue(
              ExerciseType.squat,
            ),
            exerciseConfigProvider.overrideWith((ref) => buildSquatConfig()),
            poseDetectorProvider.overrideWith(
              (ref) => TestQueuedPoseDetector(),
            ),
            cameraProvider.overrideWith((ref) async {
              cameraBuildCount += 1;
              final controller = _TestCameraController(
                name: 'cam-$cameraBuildCount',
              );
              createdControllers.add(controller);
              ref.onDispose(controller.dispose);
              return controller;
            }),
          ],
        );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              home: _SessionHarnessHost(
                setScreenAwake: (_) async {},
                readPermissionStatus: () async => PermissionStatus.granted,
                onControllerCreated: (c) => sessionController = c,
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(cameraBuildCount, 1);

        await sessionController.handleAppLifecycleState(
          AppLifecycleState.paused,
        );
        await tester.pump();
        expect(sessionController.isRecovering, isTrue);

        await sessionController.handleAppLifecycleState(
          AppLifecycleState.resumed,
        );
        await tester.pump(defaultCameraLifecycleResumeDebounce);
        await tester.pump();
        await tester.pump();

        expect(cameraBuildCount, 2);
        expect(createdControllers[1].startImageStreamCallCount, 1);
        expect(sessionController.isRecovering, isFalse);

        await sessionController.handleAppLifecycleState(
          AppLifecycleState.detached,
        );
        await tester.pump();
        await sessionController.handleAppLifecycleState(
          AppLifecycleState.resumed,
        );
        await tester.pump(defaultCameraLifecycleResumeDebounce);
        await tester.pump();
        await tester.pump();

        expect(cameraBuildCount, 3);
        expect(createdControllers[2].startImageStreamCallCount, 1);

        await _disposeHost(tester, container);
      },
    );

    testWidgets(
      'inactive -> resumed falls back to full rebuild when controller has error, is uninitialized, or is disposed',
      (tester) async {
        final createdControllers = <_TestCameraController>[];
        var cameraBuildCount = 0;
        late LiveCameraSessionController sessionController;

        final container = ProviderContainer(
          overrides: <Override>[
            selectedExerciseProvider.overrideWith((ref) => ExerciseType.squat),
            activeAnalysisExerciseProvider.overrideWithValue(
              ExerciseType.squat,
            ),
            exerciseConfigProvider.overrideWith((ref) => buildSquatConfig()),
            poseDetectorProvider.overrideWith(
              (ref) => TestQueuedPoseDetector(),
            ),
            cameraProvider.overrideWith((ref) async {
              cameraBuildCount += 1;
              final controller = _TestCameraController(
                name: 'cam-$cameraBuildCount',
              );
              createdControllers.add(controller);
              ref.onDispose(controller.dispose);
              return controller;
            }),
          ],
        );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              home: _SessionHarnessHost(
                setScreenAwake: (_) async {},
                readPermissionStatus: () async => PermissionStatus.granted,
                onControllerCreated: (c) => sessionController = c,
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(cameraBuildCount, 1);

        // Case 1: Controller enters error state while inactive.
        await sessionController.handleAppLifecycleState(
          AppLifecycleState.inactive,
        );
        createdControllers[0].value = createdControllers[0].value.copyWith(
          errorDescription: 'camera hardware disconnected',
        );
        await sessionController.handleAppLifecycleState(
          AppLifecycleState.resumed,
        );
        await tester.pump(defaultCameraLifecycleResumeDebounce);
        await tester.pump();
        await tester.pump();
        expect(cameraBuildCount, 2);

        // Case 2: Controller becomes uninitialized while inactive.
        await sessionController.handleAppLifecycleState(
          AppLifecycleState.inactive,
        );
        createdControllers[1].value = createdControllers[1].value.copyWith(
          isInitialized: false,
        );
        await sessionController.handleAppLifecycleState(
          AppLifecycleState.resumed,
        );
        await tester.pump(defaultCameraLifecycleResumeDebounce);
        await tester.pump();
        await tester.pump();
        expect(cameraBuildCount, 3);

        // Case 3: Controller is disposed while inactive.
        await sessionController.handleAppLifecycleState(
          AppLifecycleState.inactive,
        );
        await createdControllers[2].dispose();
        await sessionController.handleAppLifecycleState(
          AppLifecycleState.resumed,
        );
        await tester.pump(defaultCameraLifecycleResumeDebounce);
        await tester.pump();
        await tester.pump();
        expect(cameraBuildCount, 4);

        await _disposeHost(tester, container);
      },
    );

    testWidgets(
      'startImageStream failure during inactive -> resumed triggers full rebuild fallback',
      (tester) async {
        final createdControllers = <_TestCameraController>[];
        var cameraBuildCount = 0;
        late LiveCameraSessionController sessionController;

        final container = ProviderContainer(
          overrides: <Override>[
            selectedExerciseProvider.overrideWith((ref) => ExerciseType.squat),
            activeAnalysisExerciseProvider.overrideWithValue(
              ExerciseType.squat,
            ),
            exerciseConfigProvider.overrideWith((ref) => buildSquatConfig()),
            poseDetectorProvider.overrideWith(
              (ref) => TestQueuedPoseDetector(),
            ),
            cameraProvider.overrideWith((ref) async {
              cameraBuildCount += 1;
              final controller = _TestCameraController(
                name: 'cam-$cameraBuildCount',
                failOnStartCallNumber: cameraBuildCount == 1 ? 2 : null,
              );
              createdControllers.add(controller);
              ref.onDispose(controller.dispose);
              return controller;
            }),
          ],
        );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              home: _SessionHarnessHost(
                setScreenAwake: (_) async {},
                readPermissionStatus: () async => PermissionStatus.granted,
                onControllerCreated: (c) => sessionController = c,
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(cameraBuildCount, 1);

        await sessionController.handleAppLifecycleState(
          AppLifecycleState.inactive,
        );
        await sessionController.handleAppLifecycleState(
          AppLifecycleState.resumed,
        );
        await tester.pump(defaultCameraLifecycleResumeDebounce);
        await tester.pump();
        await tester.pump();

        expect(cameraBuildCount, 2);
        expect(createdControllers[1].startImageStreamCallCount, 1);
        expect(createdControllers[1].value.isStreamingImages, isTrue);

        await _disposeHost(tester, container);
      },
    );

    testWidgets(
      'rapid inactive <-> resumed oscillations debounce to a single stream resume without rebuilding camera',
      (tester) async {
        final createdControllers = <_TestCameraController>[];
        var cameraBuildCount = 0;
        late LiveCameraSessionController sessionController;

        final container = ProviderContainer(
          overrides: <Override>[
            selectedExerciseProvider.overrideWith((ref) => ExerciseType.squat),
            activeAnalysisExerciseProvider.overrideWithValue(
              ExerciseType.squat,
            ),
            exerciseConfigProvider.overrideWith((ref) => buildSquatConfig()),
            poseDetectorProvider.overrideWith(
              (ref) => TestQueuedPoseDetector(),
            ),
            cameraProvider.overrideWith((ref) async {
              cameraBuildCount += 1;
              final controller = _TestCameraController(
                name: 'cam-$cameraBuildCount',
              );
              createdControllers.add(controller);
              ref.onDispose(controller.dispose);
              return controller;
            }),
          ],
        );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              home: _SessionHarnessHost(
                setScreenAwake: (_) async {},
                readPermissionStatus: () async => PermissionStatus.granted,
                onControllerCreated: (c) => sessionController = c,
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();

        final controller = createdControllers.single;
        expect(controller.startImageStreamCallCount, 1);

        // Rapid oscillations below defaultCameraLifecycleResumeDebounce (180ms).
        await sessionController.handleAppLifecycleState(
          AppLifecycleState.inactive,
        );
        await sessionController.handleAppLifecycleState(
          AppLifecycleState.resumed,
        );
        await tester.pump(const Duration(milliseconds: 60));

        await sessionController.handleAppLifecycleState(
          AppLifecycleState.inactive,
        );
        await tester.pump(const Duration(milliseconds: 40));

        await sessionController.handleAppLifecycleState(
          AppLifecycleState.resumed,
        );
        await tester.pump(const Duration(milliseconds: 80));

        await sessionController.handleAppLifecycleState(
          AppLifecycleState.inactive,
        );
        await tester.pump(const Duration(milliseconds: 30));

        await sessionController.handleAppLifecycleState(
          AppLifecycleState.resumed,
        );
        // None of the premature timers should have restarted the stream yet.
        expect(controller.startImageStreamCallCount, 1);
        expect(cameraBuildCount, 1);

        await tester.pump(defaultCameraLifecycleResumeDebounce);
        await tester.pump();

        expect(controller.startImageStreamCallCount, 2);
        expect(cameraBuildCount, 1);
        expect(controller.value.isStreamingImages, isTrue);

        await _disposeHost(tester, container);
      },
    );
  });
}

Future<void> _disposeHost(
  WidgetTester tester,
  ProviderContainer container,
) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 1));
  container.dispose();
  await tester.pump(const Duration(milliseconds: 1));
}

SetupReadinessSnapshot _notReadyReadiness() {
  final now = DateTime.utc(2026, 7, 26, 12);
  return SetupReadinessSnapshot(
    phase: SetupReadinessPhase.initializing,
    evidence: const SetupReadinessEvidence(),
    enteredAt: now,
    updatedAt: now,
    diagnostics: const SetupReadinessDiagnosticsSnapshot(
      rawPhase: SetupReadinessPhase.initializing,
      framingStatus: null,
      cameraViewStatus: null,
      startPoseStatus: null,
      stableEvidenceDuration: Duration.zero,
      temporaryLossDuration: Duration.zero,
      stabilityProgress: 0,
      confidence: 0,
    ),
  );
}

class _SessionHarnessHost extends ConsumerStatefulWidget {
  const _SessionHarnessHost({
    required this.setScreenAwake,
    required this.readPermissionStatus,
    required this.onControllerCreated,
  });

  final Future<void> Function(bool enable) setScreenAwake;
  final Future<PermissionStatus> Function() readPermissionStatus;
  final void Function(LiveCameraSessionController controller)
  onControllerCreated;

  @override
  ConsumerState<_SessionHarnessHost> createState() =>
      _SessionHarnessHostState();
}

class _SessionHarnessHostState extends ConsumerState<_SessionHarnessHost> {
  late final LiveCameraSessionController _controller;

  @override
  void initState() {
    super.initState();
    _controller = LiveCameraSessionController(
      ref: ref,
      isMounted: () => mounted,
      notifyStateChanged: () {
        if (mounted) {
          setState(() {});
        }
      },
      hasAnalysisSelection: () =>
          ref.read(activeAnalysisExerciseProvider) != null,
      isPlanTransitionLocked: () => false,
      sessionLifecycle: () => null,
      setScreenAwake: widget.setScreenAwake,
      onPermissionRequired: () {},
      readCameraPermissionStatus: widget.readPermissionStatus,
    );
    widget.onControllerCreated(_controller);
    _controller.start();
  }

  @override
  void dispose() {
    unawaited(_controller.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(cameraProvider);
    ref.watch(livePauseControllerProvider);
    return const SizedBox.expand();
  }
}

class _TestCameraController extends CameraController {
  _TestCameraController({required String name, this.failOnStartCallNumber})
    : super(
        CameraDescription(
          name: name,
          lensDirection: CameraLensDirection.back,
          sensorOrientation: 0,
        ),
        ResolutionPreset.low,
        enableAudio: false,
      ) {
    value = value.copyWith(
      isInitialized: true,
      previewSize: const Size(640, 480),
      isStreamingImages: false,
    );
  }

  final int? failOnStartCallNumber;
  int startImageStreamCallCount = 0;
  int stopImageStreamCallCount = 0;

  @override
  Future<void> startImageStream(
    void Function(CameraImage image) onLatestImageAvailable,
  ) async {
    startImageStreamCallCount += 1;
    if (failOnStartCallNumber != null &&
        startImageStreamCallCount == failOnStartCallNumber) {
      throw CameraException('streamFailed', 'broken native session');
    }
    value = value.copyWith(isStreamingImages: true);
  }

  @override
  Future<void> stopImageStream() async {
    stopImageStreamCallCount += 1;
    value = value.copyWith(isStreamingImages: false);
  }

  @override
  Future<void> dispose() async {
    await super.dispose();
  }
}
