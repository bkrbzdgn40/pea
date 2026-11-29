import 'package:camera/camera.dart';
// ignore: depend_on_referenced_packages
import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';
import 'package:pose_estimation_app/features/workout_analysis/infrastructure/converters/input_image_converter.dart';

void main() {
  const converter = InputImageConverter();

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
  });

  CameraImage buildCameraImage({
    required int width,
    required int height,
    required ImageFormatGroup group,
    required int rawFormat,
    required List<CameraImagePlane> planes,
  }) {
    return CameraImage.fromPlatformInterface(
      CameraImageData(
        width: width,
        height: height,
        format: CameraImageFormat(group, raw: rawFormat),
        planes: planes,
      ),
    );
  }

  group('InputImageConverter Android NV21', () {
    test(
      'converts single-plane NV21 frames with front and back camera rotations',
      () {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        const width = 320;
        const height = 240;
        final nv21Bytes = Uint8List(width * height * 3 ~/ 2);
        final image = buildCameraImage(
          width: width,
          height: height,
          group: ImageFormatGroup.nv21,
          rawFormat: 17,
          planes: <CameraImagePlane>[
            CameraImagePlane(
              bytes: nv21Bytes,
              bytesPerRow: width,
              bytesPerPixel: 1,
            ),
          ],
        );

        final frontCases = <DeviceOrientation, InputImageRotation>{
          DeviceOrientation.portraitUp: InputImageRotation.rotation270deg,
          DeviceOrientation.landscapeLeft: InputImageRotation.rotation0deg,
          DeviceOrientation.portraitDown: InputImageRotation.rotation90deg,
          DeviceOrientation.landscapeRight: InputImageRotation.rotation180deg,
        };
        for (final entry in frontCases.entries) {
          final converted = converter.convertOrNull(
            image,
            sensorOrientation: 270,
            deviceOrientation: entry.key,
            lensDirection: CameraLensDirection.front,
          );
          expect(converted, isNotNull);
          expect(converted!.bytes, same(nv21Bytes));
          expect(converted.metadata?.format, InputImageFormat.nv21);
          expect(
            converted.metadata?.size,
            Size(width.toDouble(), height.toDouble()),
          );
          expect(converted.metadata?.bytesPerRow, width);
          expect(converted.metadata?.rotation, entry.value);
        }

        final backCases = <DeviceOrientation, InputImageRotation>{
          DeviceOrientation.portraitUp: InputImageRotation.rotation90deg,
          DeviceOrientation.landscapeLeft: InputImageRotation.rotation0deg,
          DeviceOrientation.portraitDown: InputImageRotation.rotation270deg,
          DeviceOrientation.landscapeRight: InputImageRotation.rotation180deg,
        };
        for (final entry in backCases.entries) {
          final converted = converter.convertOrNull(
            image,
            sensorOrientation: 90,
            deviceOrientation: entry.key,
            lensDirection: CameraLensDirection.back,
          );
          expect(converted, isNotNull);
          expect(converted!.metadata?.rotation, entry.value);
        }
      },
    );

    test(
      'returns null for multi-plane YUV420, short buffers, or incomplete rotation context',
      () {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        const width = 320;
        const height = 240;

        final multiPlaneYuv = buildCameraImage(
          width: width,
          height: height,
          group: ImageFormatGroup.yuv420,
          rawFormat: 35,
          planes: <CameraImagePlane>[
            CameraImagePlane(
              bytes: Uint8List(width * height),
              bytesPerRow: width,
            ),
            CameraImagePlane(
              bytes: Uint8List(width * height ~/ 2),
              bytesPerRow: width,
            ),
            CameraImagePlane(
              bytes: Uint8List(width * height ~/ 2),
              bytesPerRow: width,
            ),
          ],
        );
        expect(
          converter.convertOrNull(
            multiPlaneYuv,
            sensorOrientation: 90,
            deviceOrientation: DeviceOrientation.portraitUp,
            lensDirection: CameraLensDirection.back,
          ),
          isNull,
        );

        final wrongRawNv21Claim = buildCameraImage(
          width: width,
          height: height,
          group: ImageFormatGroup.nv21,
          rawFormat: 35,
          planes: <CameraImagePlane>[
            CameraImagePlane(
              bytes: Uint8List(width * height * 3 ~/ 2),
              bytesPerRow: width,
            ),
          ],
        );
        expect(
          converter.convertOrNull(
            wrongRawNv21Claim,
            sensorOrientation: 90,
            deviceOrientation: DeviceOrientation.portraitUp,
            lensDirection: CameraLensDirection.back,
          ),
          isNull,
        );

        final multiPlaneNv21 = buildCameraImage(
          width: width,
          height: height,
          group: ImageFormatGroup.nv21,
          rawFormat: 17,
          planes: <CameraImagePlane>[
            CameraImagePlane(
              bytes: Uint8List(width * height),
              bytesPerRow: width,
            ),
            CameraImagePlane(
              bytes: Uint8List(width * height ~/ 2),
              bytesPerRow: width,
            ),
          ],
        );
        expect(
          converter.convertOrNull(
            multiPlaneNv21,
            sensorOrientation: 90,
            deviceOrientation: DeviceOrientation.portraitUp,
            lensDirection: CameraLensDirection.back,
          ),
          isNull,
        );

        final truncatedNv21 = buildCameraImage(
          width: width,
          height: height,
          group: ImageFormatGroup.nv21,
          rawFormat: 17,
          planes: <CameraImagePlane>[
            CameraImagePlane(
              bytes: Uint8List((width * height * 3 ~/ 2) - 1),
              bytesPerRow: width,
            ),
          ],
        );
        expect(
          converter.convertOrNull(
            truncatedNv21,
            sensorOrientation: 90,
            deviceOrientation: DeviceOrientation.portraitUp,
            lensDirection: CameraLensDirection.back,
          ),
          isNull,
        );

        final badStrideNv21 = buildCameraImage(
          width: width,
          height: height,
          group: ImageFormatGroup.nv21,
          rawFormat: 17,
          planes: <CameraImagePlane>[
            CameraImagePlane(
              bytes: Uint8List(width * height * 3 ~/ 2),
              bytesPerRow: width - 1,
            ),
          ],
        );
        expect(
          converter.convertOrNull(
            badStrideNv21,
            sensorOrientation: 90,
            deviceOrientation: DeviceOrientation.portraitUp,
            lensDirection: CameraLensDirection.back,
          ),
          isNull,
        );

        final validNv21 = buildCameraImage(
          width: width,
          height: height,
          group: ImageFormatGroup.nv21,
          rawFormat: 17,
          planes: <CameraImagePlane>[
            CameraImagePlane(
              bytes: Uint8List(width * height * 3 ~/ 2),
              bytesPerRow: width,
            ),
          ],
        );
        expect(
          converter.convertOrNull(
            validNv21,
            sensorOrientation: 90,
            deviceOrientation: null,
            lensDirection: CameraLensDirection.back,
          ),
          isNull,
        );
        expect(
          converter.convertOrNull(
            validNv21,
            sensorOrientation: 90,
            deviceOrientation: DeviceOrientation.portraitUp,
            lensDirection: null,
          ),
          isNull,
        );
      },
    );
  });

  group('InputImageConverter iOS BGRA8888', () {
    test(
      'converts single-plane BGRA8888 frames and validates pixel stride',
      () {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        const width = 320;
        const height = 240;
        final bgraBytes = Uint8List(width * height * 4);
        final validBgra = buildCameraImage(
          width: width,
          height: height,
          group: ImageFormatGroup.bgra8888,
          rawFormat: 1111970369,
          planes: <CameraImagePlane>[
            CameraImagePlane(
              bytes: bgraBytes,
              bytesPerRow: width * 4,
              bytesPerPixel: 4,
            ),
          ],
        );

        final converted = converter.convertOrNull(
          validBgra,
          sensorOrientation: 90,
          deviceOrientation: null,
          lensDirection: null,
        );
        expect(converted, isNotNull);
        expect(converted!.bytes, same(bgraBytes));
        expect(converted.metadata?.format, InputImageFormat.bgra8888);
        expect(converted.metadata?.bytesPerRow, width * 4);
        expect(converted.metadata?.rotation, InputImageRotation.rotation90deg);

        final badBytesPerPixel = buildCameraImage(
          width: width,
          height: height,
          group: ImageFormatGroup.bgra8888,
          rawFormat: 1111970369,
          planes: <CameraImagePlane>[
            CameraImagePlane(
              bytes: bgraBytes,
              bytesPerRow: width * 4,
              bytesPerPixel: 3,
            ),
          ],
        );
        expect(
          converter.convertOrNull(
            badBytesPerPixel,
            sensorOrientation: 90,
            deviceOrientation: DeviceOrientation.portraitUp,
            lensDirection: CameraLensDirection.front,
          ),
          isNull,
        );

        final truncatedBgra = buildCameraImage(
          width: width,
          height: height,
          group: ImageFormatGroup.bgra8888,
          rawFormat: 1111970369,
          planes: <CameraImagePlane>[
            CameraImagePlane(
              bytes: Uint8List((width * height * 4) - 1),
              bytesPerRow: width * 4,
              bytesPerPixel: 4,
            ),
          ],
        );
        expect(
          converter.convertOrNull(
            truncatedBgra,
            sensorOrientation: 90,
            deviceOrientation: DeviceOrientation.portraitUp,
            lensDirection: CameraLensDirection.front,
          ),
          isNull,
        );
      },
    );
  });
}

/// Adapts the typed conversion result to the nullable shape these
/// format/rotation tests assert on: success yields the image, any typed
/// failure yields null.
extension on InputImageConverter {
  InputImage? convertOrNull(
    CameraImage image, {
    required int sensorOrientation,
    required DeviceOrientation? deviceOrientation,
    required CameraLensDirection? lensDirection,
  }) {
    final result = convert(
      image,
      sensorOrientation: sensorOrientation,
      deviceOrientation: deviceOrientation,
      lensDirection: lensDirection,
    );
    return switch (result) {
      InputImageConversionSuccess(:final inputImage) => inputImage,
      InputImageConversionFailure() => null,
    };
  }
}
