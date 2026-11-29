import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';

import '../../application/input_image_conversion_result.dart';
import 'input_image_rotation_resolver.dart';

export '../../application/input_image_conversion_result.dart';

/// Converts platform camera frames into ML Kit input images when the format is safe.
class InputImageConverter {
  const InputImageConverter({
    InputImageRotationResolver rotationResolver =
        const InputImageRotationResolver(),
    TargetPlatform? targetPlatformOverride,
  }) : _rotationResolver = rotationResolver,
       _targetPlatformOverride = targetPlatformOverride;

  final InputImageRotationResolver _rotationResolver;
  final TargetPlatform? _targetPlatformOverride;

  TargetPlatform get _effectivePlatform =>
      _targetPlatformOverride ?? defaultTargetPlatform;

  /// Converts [image] into a typed result instead of manufacturing unsafe bytes.
  InputImageConversionResult convert(
    CameraImage image, {
    required int sensorOrientation,
    required DeviceOrientation? deviceOrientation,
    required CameraLensDirection? lensDirection,
  }) {
    final platform = _effectivePlatform;
    try {
      final rawFormat = image.format.raw;
      final rawFormatCode = rawFormat is int ? rawFormat : null;
      final resolvedFormat = rawFormatCode == null
          ? null
          : InputImageFormatValue.fromRawValue(rawFormatCode);
      final diagnostics = InputImageFormatDiagnostics(
        platformName: platform.name,
        rawFormatCode: rawFormatCode,
        formatGroupName: image.format.group.name,
        resolvedFormatName: resolvedFormat?.name,
        planeCount: image.planes.length,
        width: image.width,
        height: image.height,
      );

      if (image.width <= 0 || image.height <= 0 || image.planes.isEmpty) {
        return InputImageConversionUnsupportedFormat(
          reason: InputImageUnsupportedReason.emptyOrInvalidDimensions,
          diagnostics: diagnostics,
        );
      }

      if (platform != TargetPlatform.android &&
          platform != TargetPlatform.iOS) {
        return InputImageConversionUnsupportedFormat(
          reason: InputImageUnsupportedReason.unsupportedPlatform,
          diagnostics: diagnostics,
        );
      }

      final rotation = _rotationResolver.resolve(
        platform: platform,
        sensorOrientation: sensorOrientation,
        deviceOrientation: deviceOrientation,
        lensDirection: lensDirection,
      );
      if (rotation == null) {
        return InputImageConversionUnsupportedFormat(
          reason: InputImageUnsupportedReason.unresolvedRotation,
          diagnostics: diagnostics,
        );
      }

      switch (platform) {
        case TargetPlatform.android:
          return _androidNv21InputImage(
            image,
            rotation,
            diagnostics: diagnostics,
            resolvedFormat: resolvedFormat,
          );
        case TargetPlatform.iOS:
          return _iosBgra8888InputImage(
            image,
            rotation,
            diagnostics: diagnostics,
            resolvedFormat: resolvedFormat,
          );
        default:
          return InputImageConversionUnsupportedFormat(
            reason: InputImageUnsupportedReason.unsupportedPlatform,
            diagnostics: diagnostics,
          );
      }
    } catch (error, stackTrace) {
      return InputImageConversionError(error: error, stackTrace: stackTrace);
    }
  }

  InputImageConversionResult _androidNv21InputImage(
    CameraImage image,
    InputImageRotation rotation, {
    required InputImageFormatDiagnostics diagnostics,
    required InputImageFormat? resolvedFormat,
  }) {
    final isMultiPlane = image.planes.length != 1;
    final isYuvFamily =
        resolvedFormat == InputImageFormat.nv21 ||
        resolvedFormat == InputImageFormat.yuv_420_888 ||
        resolvedFormat == InputImageFormat.yuv420 ||
        image.format.group == ImageFormatGroup.yuv420 ||
        image.format.group == ImageFormatGroup.nv21;
    if (isMultiPlane && isYuvFamily) {
      // Multi-plane YUV needs stride-aware conversion; do not fake NV21 by
      // concatenating planes because that can corrupt ML Kit input.
      return InputImageConversionUnsupportedFormat(
        reason: InputImageUnsupportedReason.multiPlaneYuv,
        diagnostics: diagnostics,
      );
    }

    if (resolvedFormat != InputImageFormat.nv21) {
      return InputImageConversionUnsupportedFormat(
        reason: InputImageUnsupportedReason.unexpectedImageFormat,
        diagnostics: diagnostics,
      );
    }

    if (isMultiPlane) {
      return InputImageConversionUnsupportedFormat(
        reason: InputImageUnsupportedReason.multiPlaneYuv,
        diagnostics: diagnostics,
      );
    }

    final plane = image.planes.first;
    final minimumBytes = image.width * image.height * 3 ~/ 2;
    if (plane.bytes.length < minimumBytes || plane.bytesPerRow < image.width) {
      return InputImageConversionUnsupportedFormat(
        reason: InputImageUnsupportedReason.insufficientPlaneBuffer,
        diagnostics: diagnostics,
      );
    }

    return InputImageConversionSuccess(
      _buildInputImage(
        image: image,
        rotation: rotation,
        format: InputImageFormat.nv21,
        bytes: plane.bytes,
        bytesPerRow: plane.bytesPerRow,
      ),
    );
  }

  InputImageConversionResult _iosBgra8888InputImage(
    CameraImage image,
    InputImageRotation rotation, {
    required InputImageFormatDiagnostics diagnostics,
    required InputImageFormat? resolvedFormat,
  }) {
    if (resolvedFormat != InputImageFormat.bgra8888) {
      return InputImageConversionUnsupportedFormat(
        reason: InputImageUnsupportedReason.unexpectedImageFormat,
        diagnostics: diagnostics,
      );
    }

    if (image.planes.length != 1) {
      return InputImageConversionUnsupportedFormat(
        reason: InputImageUnsupportedReason.multiPlaneBgra,
        diagnostics: diagnostics,
      );
    }

    final plane = image.planes.first;
    final bytesPerPixel = plane.bytesPerPixel;
    if (bytesPerPixel != null && bytesPerPixel != 4) {
      return InputImageConversionUnsupportedFormat(
        reason: InputImageUnsupportedReason.invalidBytesPerPixel,
        diagnostics: diagnostics,
      );
    }

    final minimumBytesPerRow = image.width * 4;
    final minimumBytes = plane.bytesPerRow * image.height;
    if (plane.bytesPerRow < minimumBytesPerRow ||
        plane.bytes.length < minimumBytes) {
      return InputImageConversionUnsupportedFormat(
        reason: InputImageUnsupportedReason.insufficientPlaneBuffer,
        diagnostics: diagnostics,
      );
    }

    return InputImageConversionSuccess(
      _buildInputImage(
        image: image,
        rotation: rotation,
        format: InputImageFormat.bgra8888,
        bytes: plane.bytes,
        bytesPerRow: plane.bytesPerRow,
      ),
    );
  }

  InputImage _buildInputImage({
    required CameraImage image,
    required InputImageRotation rotation,
    required InputImageFormat format,
    required Uint8List bytes,
    required int bytesPerRow,
  }) {
    return InputImage.fromBytes(
      bytes: bytes,
      metadata: InputImageMetadata(
        size: Size(image.width.toDouble(), image.height.toDouble()),
        rotation: rotation,
        format: format,
        bytesPerRow: bytesPerRow,
      ),
    );
  }
}
