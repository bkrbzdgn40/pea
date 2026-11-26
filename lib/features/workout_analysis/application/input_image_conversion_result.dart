import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';

/// Reasons a camera frame could not be safely converted into an [InputImage].
enum InputImageUnsupportedReason {
  emptyOrInvalidDimensions,
  unresolvedRotation,
  unsupportedPlatform,
  multiPlaneYuv,
  unexpectedImageFormat,
  multiPlaneBgra,
  invalidBytesPerPixel,
  insufficientPlaneBuffer,
}

/// Safe, byte-free metadata describing the rejected [CameraImage] format.
class InputImageFormatDiagnostics {
  const InputImageFormatDiagnostics({
    required this.platformName,
    required this.rawFormatCode,
    required this.formatGroupName,
    required this.resolvedFormatName,
    required this.planeCount,
    required this.width,
    required this.height,
  });

  final String platformName;
  final int? rawFormatCode;
  final String? formatGroupName;
  final String? resolvedFormatName;
  final int planeCount;
  final int width;
  final int height;

  /// Converts diagnostics into primitive-only key/value pairs for telemetry.
  Map<String, Object> toMetadataMap() {
    return <String, Object>{
      'platform': platformName,
      'raw_format_code': ?rawFormatCode,
      'format_group': ?formatGroupName,
      'resolved_format': ?resolvedFormatName,
      'plane_count': planeCount,
      'width': width,
      'height': height,
    };
  }
}

/// Typed result produced by `InputImageConverter.convert`.
sealed class InputImageConversionResult {
  const InputImageConversionResult();
}

/// Conversion produced a valid ML Kit [InputImage].
final class InputImageConversionSuccess extends InputImageConversionResult {
  const InputImageConversionSuccess(this.inputImage);

  final InputImage inputImage;
}

/// Base type for failed camera-frame conversions.
sealed class InputImageConversionFailure extends InputImageConversionResult {
  const InputImageConversionFailure();
}

/// Conversion declined an unsupported or incomplete camera frame format.
final class InputImageConversionUnsupportedFormat
    extends InputImageConversionFailure {
  const InputImageConversionUnsupportedFormat({
    required this.reason,
    required this.diagnostics,
  });

  final InputImageUnsupportedReason reason;
  final InputImageFormatDiagnostics diagnostics;
}

/// Conversion caught an unexpected exception while inspecting frame metadata.
final class InputImageConversionError extends InputImageConversionFailure {
  const InputImageConversionError({
    required this.error,
    required this.stackTrace,
    this.diagnostics,
  });

  final Object error;
  final StackTrace stackTrace;
  final InputImageFormatDiagnostics? diagnostics;
}
