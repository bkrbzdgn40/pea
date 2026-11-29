import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';

import '../../application/workout_frame_processor.dart';

/// Factory used to construct fresh ML Kit pose detectors.
final poseDetectorFactoryProvider = Provider<WorkoutPoseDetectorFactory>((ref) {
  return () {
    final options = PoseDetectorOptions(
      model: PoseDetectionModel.base,
      mode: PoseDetectionMode.stream,
    );
    return PoseDetector(options: options);
  };
});

/// Creates the ML Kit pose detector used by the live camera stream.
final poseDetectorProvider = Provider.autoDispose<PoseDetector>((ref) {
  final detector = ref.watch(poseDetectorFactoryProvider)();

  ref.onDispose(() {
    unawaited(
      closePoseDetectorOnce(detector).catchError((
        Object error,
        StackTrace stackTrace,
      ) {
        debugPrint('PoseDetector dispose close failed: $error');
      }),
    );
  });

  return detector;
});
