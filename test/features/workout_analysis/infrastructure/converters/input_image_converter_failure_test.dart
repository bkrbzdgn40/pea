import 'package:camera/camera.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';
import 'package:pose_estimation_app/features/workout_analysis/infrastructure/converters/input_image_converter.dart';

void main() {
  group('InputImageConverter', () {
    test(
      'converts valid Android 1-plane NV21 frame into InputImageSuccess',
      () {
        const converter = InputImageConverter(
          targetPlatformOverride: TargetPlatform.android,
        );
        final image = _FakeCameraImage(
          width: 16,
          height: 16,
          format: _FakeImageFormat(
            raw: 17, // nv21
            group: ImageFormatGroup.nv21,
          ),
          planes: <Plane>[
            _FakePlane(
              bytes: Uint8List(16 * 16 * 3 ~/ 2),
              bytesPerRow: 16,
              bytesPerPixel: 1,
            ),
          ],
        );

        final result = converter.convert(
          image,
          sensorOrientation: 90,
          deviceOrientation: DeviceOrientation.portraitUp,
          lensDirection: CameraLensDirection.back,
        );

        expect(result, isA<InputImageConversionSuccess>());
        final success = result as InputImageConversionSuccess;
        final metadata = success.inputImage.metadata!;
        expect(metadata.format, InputImageFormat.nv21);
        expect(metadata.rotation, InputImageRotation.rotation90deg);
        expect(metadata.size, const Size(16, 16));
        expect(metadata.bytesPerRow, 16);
      },
    );

    test(
      'returns typed multiPlaneYuv failure for 3-plane YUV_420_888 without fabricating NV21',
      () {
        const converter = InputImageConverter(
          targetPlatformOverride: TargetPlatform.android,
        );
        final image = _FakeCameraImage(
          width: 64,
          height: 48,
          format: _FakeImageFormat(
            raw: 35, // yuv_420_888
            group: ImageFormatGroup.yuv420,
          ),
          planes: <Plane>[
            _FakePlane(bytes: Uint8List(64 * 48), bytesPerRow: 64),
            _FakePlane(bytes: Uint8List(32 * 24), bytesPerRow: 32),
            _FakePlane(bytes: Uint8List(32 * 24), bytesPerRow: 32),
          ],
        );

        final result = converter.convert(
          image,
          sensorOrientation: 90,
          deviceOrientation: DeviceOrientation.portraitUp,
          lensDirection: CameraLensDirection.back,
        );

        expect(result, isA<InputImageConversionUnsupportedFormat>());
        final failure = result as InputImageConversionUnsupportedFormat;
        expect(failure.reason, InputImageUnsupportedReason.multiPlaneYuv);
        expect(failure.diagnostics.platformName, 'android');
        expect(failure.diagnostics.rawFormatCode, 35);
        expect(failure.diagnostics.formatGroupName, 'yuv420');
        expect(failure.diagnostics.planeCount, 3);
        expect(failure.diagnostics.width, 64);
        expect(failure.diagnostics.height, 48);
        expect(
          failure.diagnostics.toMetadataMap().values.whereType<Uint8List>(),
          isEmpty,
        );
      },
    );

    test(
      'returns multiPlaneYuv when Android reports raw nv21 with 3 planes',
      () {
        const converter = InputImageConverter(
          targetPlatformOverride: TargetPlatform.android,
        );
        final image = _FakeCameraImage(
          width: 16,
          height: 16,
          format: _FakeImageFormat(raw: 17, group: ImageFormatGroup.nv21),
          planes: <Plane>[
            _FakePlane(bytes: Uint8List(256), bytesPerRow: 16),
            _FakePlane(bytes: Uint8List(64), bytesPerRow: 8),
            _FakePlane(bytes: Uint8List(64), bytesPerRow: 8),
          ],
        );

        final result = converter.convert(
          image,
          sensorOrientation: 90,
          deviceOrientation: DeviceOrientation.portraitUp,
          lensDirection: CameraLensDirection.front,
        );

        expect(result, isA<InputImageConversionUnsupportedFormat>());
        expect(
          (result as InputImageConversionUnsupportedFormat).reason,
          InputImageUnsupportedReason.multiPlaneYuv,
        );
      },
    );

    test(
      'returns unexpectedImageFormat and insufficientPlaneBuffer on Android',
      () {
        const converter = InputImageConverter(
          targetPlatformOverride: TargetPlatform.android,
        );

        final badFormat = converter.convert(
          _FakeCameraImage(
            width: 16,
            height: 16,
            format: _FakeImageFormat(raw: 999, group: ImageFormatGroup.unknown),
            planes: <Plane>[_FakePlane(bytes: Uint8List(512), bytesPerRow: 16)],
          ),
          sensorOrientation: 90,
          deviceOrientation: DeviceOrientation.portraitUp,
          lensDirection: CameraLensDirection.back,
        );
        expect(
          (badFormat as InputImageConversionUnsupportedFormat).reason,
          InputImageUnsupportedReason.unexpectedImageFormat,
        );

        final shortBuffer = converter.convert(
          _FakeCameraImage(
            width: 16,
            height: 16,
            format: _FakeImageFormat(raw: 17, group: ImageFormatGroup.nv21),
            planes: <Plane>[_FakePlane(bytes: Uint8List(10), bytesPerRow: 16)],
          ),
          sensorOrientation: 90,
          deviceOrientation: DeviceOrientation.portraitUp,
          lensDirection: CameraLensDirection.back,
        );
        expect(
          (shortBuffer as InputImageConversionUnsupportedFormat).reason,
          InputImageUnsupportedReason.insufficientPlaneBuffer,
        );
      },
    );

    test('converts valid iOS BGRA8888 and classifies invalid iOS frames', () {
      const converter = InputImageConverter(
        targetPlatformOverride: TargetPlatform.iOS,
      );

      final valid = converter.convert(
        _FakeCameraImage(
          width: 16,
          height: 16,
          format: _FakeImageFormat(
            raw: 1111970369, // bgra8888
            group: ImageFormatGroup.bgra8888,
          ),
          planes: <Plane>[
            _FakePlane(
              bytes: Uint8List(16 * 4 * 16),
              bytesPerRow: 16 * 4,
              bytesPerPixel: 4,
            ),
          ],
        ),
        sensorOrientation: 90,
        deviceOrientation: DeviceOrientation.portraitUp,
        lensDirection: CameraLensDirection.front,
      );
      expect(valid, isA<InputImageConversionSuccess>());
      expect(
        (valid as InputImageConversionSuccess).inputImage.metadata!.format,
        InputImageFormat.bgra8888,
      );

      final badPixelWidth = converter.convert(
        _FakeCameraImage(
          width: 16,
          height: 16,
          format: _FakeImageFormat(
            raw: 1111970369,
            group: ImageFormatGroup.bgra8888,
          ),
          planes: <Plane>[
            _FakePlane(
              bytes: Uint8List(16 * 4 * 16),
              bytesPerRow: 16 * 4,
              bytesPerPixel: 2,
            ),
          ],
        ),
        sensorOrientation: 90,
        deviceOrientation: null,
        lensDirection: null,
      );
      expect(
        (badPixelWidth as InputImageConversionUnsupportedFormat).reason,
        InputImageUnsupportedReason.invalidBytesPerPixel,
      );

      final multiPlaneBgra = converter.convert(
        _FakeCameraImage(
          width: 16,
          height: 16,
          format: _FakeImageFormat(
            raw: 1111970369,
            group: ImageFormatGroup.bgra8888,
          ),
          planes: <Plane>[
            _FakePlane(bytes: Uint8List(16 * 4 * 16), bytesPerRow: 64),
            _FakePlane(bytes: Uint8List(16 * 4 * 16), bytesPerRow: 64),
          ],
        ),
        sensorOrientation: 90,
        deviceOrientation: null,
        lensDirection: null,
      );
      expect(
        (multiPlaneBgra as InputImageConversionUnsupportedFormat).reason,
        InputImageUnsupportedReason.multiPlaneBgra,
      );
    });

    test(
      'returns typed reasons for invalid dimensions, unresolved rotation, and unsupported platform',
      () {
        const androidConverter = InputImageConverter(
          targetPlatformOverride: TargetPlatform.android,
        );
        const desktopConverter = InputImageConverter(
          targetPlatformOverride: TargetPlatform.windows,
        );

        final invalidDims = androidConverter.convert(
          _FakeCameraImage(
            width: 0,
            height: 16,
            format: _FakeImageFormat(raw: 17, group: ImageFormatGroup.nv21),
            planes: <Plane>[_FakePlane(bytes: Uint8List(16), bytesPerRow: 16)],
          ),
          sensorOrientation: 90,
          deviceOrientation: DeviceOrientation.portraitUp,
          lensDirection: CameraLensDirection.back,
        );
        expect(
          (invalidDims as InputImageConversionUnsupportedFormat).reason,
          InputImageUnsupportedReason.emptyOrInvalidDimensions,
        );

        final badRotation = androidConverter.convert(
          _FakeCameraImage(
            width: 16,
            height: 16,
            format: _FakeImageFormat(raw: 17, group: ImageFormatGroup.nv21),
            planes: <Plane>[_FakePlane(bytes: Uint8List(384), bytesPerRow: 16)],
          ),
          sensorOrientation: 45,
          deviceOrientation: DeviceOrientation.portraitUp,
          lensDirection: CameraLensDirection.back,
        );
        expect(
          (badRotation as InputImageConversionUnsupportedFormat).reason,
          InputImageUnsupportedReason.unresolvedRotation,
        );

        final unsupportedPlatform = desktopConverter.convert(
          _FakeCameraImage(
            width: 16,
            height: 16,
            format: _FakeImageFormat(raw: 17, group: ImageFormatGroup.nv21),
            planes: <Plane>[_FakePlane(bytes: Uint8List(384), bytesPerRow: 16)],
          ),
          sensorOrientation: 90,
          deviceOrientation: DeviceOrientation.portraitUp,
          lensDirection: CameraLensDirection.back,
        );
        expect(
          (unsupportedPlatform as InputImageConversionUnsupportedFormat).reason,
          InputImageUnsupportedReason.unsupportedPlatform,
        );
      },
    );

    test(
      'surfaces unexpected exceptions via InputImageConversionError instead of swallowing them',
      () {
        const converter = InputImageConverter(
          targetPlatformOverride: TargetPlatform.android,
        );
        final throwingImage = _ThrowingPlanesCameraImage(
          StateError('corrupt native plane descriptor'),
        );

        final result = converter.convert(
          throwingImage,
          sensorOrientation: 90,
          deviceOrientation: DeviceOrientation.portraitUp,
          lensDirection: CameraLensDirection.back,
        );

        expect(result, isA<InputImageConversionError>());
        final errorResult = result as InputImageConversionError;
        expect(errorResult.error, isA<StateError>());
        expect(errorResult.stackTrace, isNot(StackTrace.empty));
      },
    );
  });
}

class _FakeCameraImage implements CameraImage {
  _FakeCameraImage({
    required this.width,
    required this.height,
    required this.format,
    required this.planes,
  });

  @override
  final int width;

  @override
  final int height;

  @override
  final ImageFormat format;

  @override
  final List<Plane> planes;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ThrowingPlanesCameraImage implements CameraImage {
  _ThrowingPlanesCameraImage(this.error);

  final Object error;

  @override
  int get width => 16;

  @override
  int get height => 16;

  @override
  ImageFormat get format =>
      _FakeImageFormat(raw: 17, group: ImageFormatGroup.nv21);

  @override
  List<Plane> get planes => throw error;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeImageFormat implements ImageFormat {
  _FakeImageFormat({required this.raw, required this.group});

  @override
  final dynamic raw;

  @override
  final ImageFormatGroup group;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlane implements Plane {
  _FakePlane({
    required this.bytes,
    required this.bytesPerRow,
    this.bytesPerPixel,
  });

  @override
  final Uint8List bytes;

  @override
  final int bytesPerRow;

  @override
  final int? bytesPerPixel;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
