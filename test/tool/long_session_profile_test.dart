import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/long_session_profile.dart';

void main() {
  group('parseProfileArgs', () {
    test('uses 15-minute defaults and builds optional adb -s prefix', () {
      final config = parseProfileArgs(const <String>[]);

      expect(config.packageId, defaultAndroidPackageId);
      expect(config.durationSeconds, 900);
      expect(config.sampleIntervalSeconds, 60);
      expect(config.serial, isNull);
      expect(config.adbArgs(const <String>['logcat', '-c']), const <String>[
        'logcat',
        '-c',
      ]);

      final withSerial = parseProfileArgs(const <String>[
        '--serial=FAKE_DEV_SERIAL_99',
        '--duration-seconds',
        '120',
        '--sample-interval-seconds=30',
        '--device-class',
        'mid',
      ]);
      expect(withSerial.durationSeconds, 120);
      expect(withSerial.sampleIntervalSeconds, 30);
      expect(withSerial.deviceClass, 'mid');
      expect(withSerial.adbArgs(const <String>['logcat', '-c']), const <String>[
        '-s',
        'FAKE_DEV_SERIAL_99',
        'logcat',
        '-c',
      ]);
    });

    test('rejects invalid duration and device-class arguments', () {
      expect(
        () => parseProfileArgs(const <String>['--duration-seconds', '0']),
        throwsArgumentError,
      );
      expect(
        () => parseProfileArgs(const <String>['--device-class', 'ultra']),
        throwsArgumentError,
      );
      expect(
        () => parseProfileArgs(const <String>['--unknown-flag']),
        throwsArgumentError,
      );
    });
  });

  group('log and dumpsys parsers', () {
    test('parses CameraFrameBackpressure lines and honors label filter', () {
      const liveLine =
          '11-27 09:00:05.120 I/flutter ( 4321): '
          'CameraFrameBackpressure[live-analysis]: callback=75 forwarded=38 '
          'busyDrop=12 intervalDrop=25 inactiveDrop=0 handlerError=0 '
          'cameraFps=15.0 forwardedFps=7.6';
      const prepLine =
          '11-27 09:00:05.125 I/flutter ( 4321): '
          'CameraFrameBackpressure[preparation]: callback=74 forwarded=37 '
          'busyDrop=0 intervalDrop=37 inactiveDrop=0 handlerError=0 '
          'cameraFps=14.8 forwardedFps=7.4';

      expect(parseCameraFrameBackpressureLine(prepLine), isNull);

      final liveSample = parseCameraFrameBackpressureLine(liveLine);
      expect(liveSample, isNotNull);
      expect(liveSample!.callbackCount, 75);
      expect(liveSample.forwardedCount, 38);
      expect(liveSample.busyDropCount, 12);
      expect(liveSample.intervalDropCount, 25);
      expect(liveSample.cameraFps, 15.0);
      expect(liveSample.forwardedFps, 7.6);

      final unfilteredPrep = parseCameraFrameBackpressureLine(
        prepLine,
        labelFilter: 'all',
      );
      expect(unfilteredPrep?.label, 'preparation');
    });

    test('parses ART GC lines with us, ms, s and LOS object counts', () {
      const losLine =
          '11-27 09:00:10.011 I/pose_est ( 4321): '
          'Background concurrent copying GC freed 420(18MB) AllocSpace objects, '
          '12(4MB) LOS objects, 45% free, 8MB/15MB, paused 150us,1.25ms '
          'total 43.200ms';
      const slowCompactLine =
          '11-27 09:00:20.022 I/pose_est ( 4321): '
          'Explicit concurrent mark compact GC freed 100(2MB) AllocSpace objects, '
          '30% free, 7MB/10MB, paused 2.5ms total 0.12s';

      final sample1 = parseArtGcLine(losLine);
      expect(sample1, isNotNull);
      expect(sample1!.losObjectsFreed, 12);
      expect(sample1.pauseDurationMs, closeTo(1.4, 0.001));
      expect(sample1.totalDurationMs, closeTo(43.2, 0.001));

      final sample2 = parseArtGcLine(slowCompactLine);
      expect(sample2, isNotNull);
      expect(sample2!.losObjectsFreed, isNull);
      expect(sample2.pauseDurationMs, closeTo(2.5, 0.001));
      expect(sample2.totalDurationMs, closeTo(120.0, 0.001));

      expect(
        parseArtGcLine('I/flutter ( 4321): unrelated log message'),
        isNull,
      );
    });

    test('parses dumpsys meminfo summary and returns nulls when absent', () {
      const meminfoOutput = '''
Applications Memory Usage (in Kilobytes):
** MEMINFO in pid 4321 [com.bekir.pose_estimation_app] **
                       Pss  Private  Private
                     Total    Dirty    Clean
                    ------   ------   ------
     Native Heap     41200    41000        0
     Dalvik Heap      8200     7900       80

 App Summary
                       Pss(KB)                        Rss(KB)
                        ------                         ------
           Java Heap:     7980                          14500
         Native Heap:    41000                          43200
                Code:    21000                          44000
               Graphics:  29500                          29500

           TOTAL PSS:   105432            TOTAL RSS:   131200
''';

      final parsed = parseDumpsysMeminfo(meminfoOutput);
      expect(parsed.totalPssKb, 105432);
      expect(parsed.javaHeapKb, 7980);
      expect(parsed.nativeHeapKb, 41000);
      expect(parsed.graphicsKb, 29500);

      final missing = parseDumpsysMeminfo(
        'No process found for: com.bekir.pose_estimation_app',
      );
      expect(missing.hasAnyMetric, isFalse);
      expect(missing.totalPssKb, isNull);
    });

    test('parses dumpsys thermalservice status and skin temperature', () {
      const thermalOutput = '''
HAL Ready: true
Cached temperatures:
    Temperature{mValue=31.0, mType=3, mName=skin, mStatus=0}
Current Temperatures from HAL:
    Temperature{mValue=41.5, mType=0, mName=cpu0, mStatus=1}
    Temperature{mValue=35.4, mType=3, mName=skin, mStatus=1}
Current Status: 2
''';

      final parsed = parseDumpsysThermalservice(thermalOutput);
      expect(parsed.statusCode, 2);
      expect(parsed.statusName, 'MODERATE');
      expect(parsed.skinTempC, 35.4);
    });
  });

  group('redactSensitiveText', () {
    test(
      'redacts serials, paths, emails, IPs, coordinates, API keys, and tokens',
      () {
        final syntheticJwt = <String>[
          'ey'
              'JhbGciOiJIUzI1NiJ9',
          'syntheticPayloadData123',
          'syntheticSigValue1234',
        ].join('.');
        final syntheticRefresh =
            '${'refresh'}_token=synthetic_value_1234567890';
        final syntheticTemp =
            '${'temporary'}_token=${syntheticJwt.substring(0, 24)}';
        final syntheticApiKey = <String>[
          'AIza',
          'SySyntheticKeyValue1234567890123456',
        ].join();
        final raw =
            'serial=TECNO999888 user=OwnerName '
            'path1=C:\\Users\\OwnerName\\project\\file.txt '
            'path2=/data/user/0/com.bekir.pose_estimation_app/files/out.json '
            'email=tester@example.com ip=192.168.1.42 lat=39.9207 lon=32.8541 '
            '$syntheticRefresh $syntheticTemp '
            'token=$syntheticJwt key=$syntheticApiKey';

        final redacted = redactSensitiveText(
          raw,
          extraSecrets: const <String>['TECNO999888'],
          environment: const <String, String>{
            'USERNAME': 'OwnerName',
            'ANDROID_SERIAL': 'TECNO999888',
          },
        );

        expect(redacted, isNot(contains('TECNO999888')));
        expect(redacted, isNot(contains('OwnerName')));
        expect(redacted, isNot(contains('C:\\Users')));
        expect(redacted, isNot(contains('/data/user/0')));
        expect(redacted, isNot(contains('tester@example.com')));
        expect(redacted, isNot(contains('192.168.1.42')));
        expect(redacted, isNot(contains('39.9207')));
        expect(redacted, isNot(contains('32.8541')));
        expect(redacted, isNot(contains('eyJ')));
        expect(redacted, isNot(contains('AIza')));
        expect(redacted, isNot(contains('synthetic_value_1234567890')));
        expect(redacted, contains('[REDACTED]'));
      },
    );
  });

  group('runLongSessionProfile', () {
    test(
      'aggregates 15-minute simulated session and redacts all sensitive data',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('pea_prof_test_');
        addTearDown(() async => tempDir.delete(recursive: true));

        final jsonFile = File('${tempDir.path}/summary.json');
        final markdownFile = File('${tempDir.path}/summary.md');

        var simulatedTime = DateTime.utc(2026, 11, 27, 10, 0, 0);
        var sampleIndex = 0;
        final logcatController = StreamController<String>();
        addTearDown(() async {
          if (!logcatController.isClosed) {
            await logcatController.close();
          }
        });

        final syntheticJwt = <String>[
          'ey'
              'JhbGciOiJIUzI1NiJ9',
          'payloadTokenSegment987',
          'sigSegment987654',
        ].join('.');

        final commands = <List<String>>[];

        Future<ProfileCommandResult> fakeRunCommand(
          String executable,
          List<String> arguments,
        ) async {
          commands.add(<String>[executable, ...arguments]);
          if (executable == 'git') {
            if (arguments.contains('rev-parse')) {
              return const ProfileCommandResult(
                exitCode: 0,
                stdout: '0123456789abcdef0123456789abcdef01234567\n',
                stderr: '',
              );
            }
            return const ProfileCommandResult(
              exitCode: 0,
              stdout: '',
              stderr: '',
            );
          }

          final joined = arguments.join(' ');
          if (joined.contains('pidof')) {
            return const ProfileCommandResult(
              exitCode: 0,
              stdout: '4321\n',
              stderr: '',
            );
          }
          if (joined.contains('ro.product.manufacturer')) {
            return const ProfileCommandResult(
              exitCode: 0,
              stdout: 'TECNO\n',
              stderr: '',
            );
          }
          if (joined.contains('ro.product.model')) {
            return const ProfileCommandResult(
              exitCode: 0,
              stdout: 'CK6n\n',
              stderr: '',
            );
          }
          if (joined.contains('ro.build.version.release')) {
            return const ProfileCommandResult(
              exitCode: 0,
              stdout: '14\n',
              stderr: '',
            );
          }
          if (joined.contains('ro.build.version.sdk')) {
            return const ProfileCommandResult(
              exitCode: 0,
              stdout: '34\n',
              stderr: '',
            );
          }
          if (joined.contains('logcat -c')) {
            return const ProfileCommandResult(
              exitCode: 0,
              stdout: '',
              stderr: '',
            );
          }
          if (joined.contains('dumpsys meminfo')) {
            final pss = 100000 + sampleIndex * 100;
            sampleIndex += 1;
            return ProfileCommandResult(
              exitCode: 0,
              stdout:
                  '''
 App Summary
           Java Heap:     8200
         Native Heap:    42000
            Graphics:    28000
           TOTAL PSS:   $pss
''',
              stderr: '',
            );
          }
          if (joined.contains('dumpsys thermalservice')) {
            final status = sampleIndex > 10 ? 1 : 0;
            final skinTemp = 32.0 + (sampleIndex * 0.2);
            return ProfileCommandResult(
              exitCode: 0,
              stdout:
                  '''
Current Temperatures from HAL:
    Temperature{mValue=${skinTemp.toStringAsFixed(1)}, mType=3, mName=skin, mStatus=$status}
Current Status: $status
''',
              stderr: '',
            );
          }
          return const ProfileCommandResult(
            exitCode: 0,
            stdout: '',
            stderr: '',
          );
        }

        Future<ProfileLogcatProcess> fakeStartLogcat(
          String executable,
          List<String> arguments,
        ) async {
          expect(arguments, contains('--pid=4321'));
          // Feed synthetic metrics plus a secret-bearing line that must never
          // reach the redacted summary.
          logcatController.add(
            'I/Auth(4321): email=hidden@example.com token=$syntheticJwt',
          );
          for (var i = 0; i < 5; i += 1) {
            logcatController.add(
              'I/flutter (4321): CameraFrameBackpressure[live-analysis]: '
              'callback=75 forwarded=42 busyDrop=3 intervalDrop=30 '
              'inactiveDrop=0 handlerError=0 '
              'cameraFps=${(14.5 + i * 0.1).toStringAsFixed(1)} '
              'forwardedFps=${(8.4 + i * 0.1).toStringAsFixed(1)}',
            );
          }
          for (var i = 0; i < 45; i += 1) {
            logcatController.add(
              'I/pose_est (4321): Background concurrent copying GC freed '
              '200(5MB) AllocSpace objects, 4(1MB) LOS objects, 45% free, '
              '8MB/14MB, paused 200us,300us total ${15.0 + i * 0.5}ms',
            );
          }
          return _FakeLogcatProcess(logcatController);
        }

        Future<void> fakeDelay(Duration duration) async {
          simulatedTime = simulatedTime.add(duration);
        }

        final outBuffer = StringBuffer();
        final errBuffer = StringBuffer();

        final code = await runLongSessionProfile(
          <String>[
            '--serial',
            'MY_PRIVATE_SERIAL_123',
            '--duration-seconds',
            '900',
            '--sample-interval-seconds',
            '60',
            '--device-class',
            'mid',
            '--exercise',
            'squat',
            '--output',
            jsonFile.path,
            '--markdown-output',
            markdownFile.path,
          ],
          out: outBuffer,
          err: errBuffer,
          runCommand: fakeRunCommand,
          startLogcat: fakeStartLogcat,
          delay: fakeDelay,
          nowUtc: () => simulatedTime,
          environment: const <String, String>{
            'USERNAME': 'LocalTestUser',
            'ANDROID_SERIAL': 'MY_PRIVATE_SERIAL_123',
          },
        );

        expect(code, 0);
        expect(errBuffer.toString(), isEmpty);
        expect(outBuffer.toString(), isNot(contains('MY_PRIVATE_SERIAL_123')));
        expect(outBuffer.toString(), isNot(contains(tempDir.path)));
        expect(outBuffer.toString(), contains('summary.json'));

        // Never query device serial number.
        expect(
          commands.any((cmd) => cmd.join(' ').contains('serialno')),
          isFalse,
        );

        final rawJson = await jsonFile.readAsString();
        final rawMd = await markdownFile.readAsString();
        for (final text in <String>[rawJson, rawMd]) {
          expect(text, isNot(contains('MY_PRIVATE_SERIAL_123')));
          expect(text, isNot(contains('LocalTestUser')));
          expect(text, isNot(contains('hidden@example.com')));
          expect(text, isNot(contains('eyJ')));
          expect(text, isNot(contains(tempDir.path)));
        }

        final decoded = jsonDecode(rawJson) as Map<String, dynamic>;
        expect(decoded['redacted'], isTrue);
        expect(decoded['session']['actualDurationSeconds'], 900.0);
        expect(decoded['session']['sampleCount'], 16);
        expect(decoded['session']['processRestartOrCrashDetected'], isFalse);

        final backpressure =
            decoded['cameraFrameBackpressure'] as Map<String, dynamic>;
        expect(backpressure['windowCount'], 5);
        expect(backpressure['callbackTotal'], 375);
        expect(backpressure['forwardedTotal'], 210);
        expect(backpressure['forwardedFps']['p50'], 8.6);

        final artGc = decoded['artGc'] as Map<String, dynamic>;
        expect(artGc['gcCount'], 45);
        expect(artGc['gcPerMinute'], 3.0);
        expect(artGc['losObjectsFreedTotal'], 180);

        final meminfo = decoded['meminfo'] as Map<String, dynamic>;
        expect(meminfo['totalPss']['initialKb'], 100000);
        expect(meminfo['totalPss']['finalKb'], 101500);
        expect(meminfo['totalPss']['deltaKb'], 1500);

        final thermal = decoded['thermal'] as Map<String, dynamic>;
        expect(thermal['maxStatusCode'], 1);
        expect(thermal['maxStatusName'], 'LIGHT');
        expect(thermal['thermalThrottleDetected'], isFalse);
      },
    );

    test('detects process crash or PID replacement during session', () async {
      var simulatedTime = DateTime.utc(2026, 11, 27, 10, 0, 0);
      var pidChecks = 0;
      final logcatController = StreamController<String>();
      addTearDown(() async {
        if (!logcatController.isClosed) {
          await logcatController.close();
        }
      });

      final outBuffer = StringBuffer();
      final code = await runLongSessionProfile(
        const <String>[
          '--duration-seconds',
          '180',
          '--sample-interval-seconds',
          '60',
        ],
        out: outBuffer,
        runCommand: (executable, arguments) async {
          if (executable == 'git') {
            return const ProfileCommandResult(
              exitCode: 0,
              stdout: 'abcdef1\n',
              stderr: '',
            );
          }
          final joined = arguments.join(' ');
          if (joined.contains('pidof')) {
            pidChecks += 1;
            // Initial check (1) + t=0 (2) return 4321; next check (3) drops PID.
            return ProfileCommandResult(
              exitCode: pidChecks >= 3 ? 1 : 0,
              stdout: pidChecks >= 3 ? '' : '4321\n',
              stderr: '',
            );
          }
          if (joined.contains('dumpsys thermalservice')) {
            return const ProfileCommandResult(
              exitCode: 0,
              stdout: 'Current Status: 3\n',
              stderr: '',
            );
          }
          return const ProfileCommandResult(
            exitCode: 0,
            stdout: '',
            stderr: '',
          );
        },
        startLogcat: (_, _) async => _FakeLogcatProcess(logcatController),
        delay: (duration) async {
          simulatedTime = simulatedTime.add(duration);
        },
        nowUtc: () => simulatedTime,
      );

      expect(code, 1);
      final decoded = jsonDecode(outBuffer.toString()) as Map<String, dynamic>;
      expect(decoded['session']['processRestartOrCrashDetected'], isTrue);
      expect(decoded['cameraFrameBackpressure']['windowCount'], 0);
      expect(decoded['cameraFrameBackpressure']['cameraFps']['p50'], isNull);
      expect(decoded['thermal']['maxStatusName'], 'SEVERE');
      expect(decoded['thermal']['thermalThrottleDetected'], isTrue);
    });

    test('prints usage and returns 0 when --help is passed', () async {
      final outBuffer = StringBuffer();
      final errBuffer = StringBuffer();
      final code = await runLongSessionProfile(
        const <String>['--help'],
        out: outBuffer,
        err: errBuffer,
      );

      expect(code, 0);
      expect(errBuffer.toString(), isEmpty);
      expect(outBuffer.toString(), contains('--duration-seconds'));
      expect(outBuffer.toString(), contains('--sample-interval-seconds'));
    });

    test(
      'fails cleanly with exit code 2 when target process is not running',
      () async {
        final errBuffer = StringBuffer();
        final code = await runLongSessionProfile(
          const <String>['--duration-seconds', '60'],
          err: errBuffer,
          runCommand: (_, _) async =>
              const ProfileCommandResult(exitCode: 1, stdout: '', stderr: ''),
        );

        expect(code, 2);
        expect(errBuffer.toString(), contains('not running'));
      },
    );
  });
}

class _FakeLogcatProcess implements ProfileLogcatProcess {
  _FakeLogcatProcess(this._controller);

  final StreamController<String> _controller;

  @override
  Stream<String> get lines => _controller.stream;

  @override
  Future<int> get exitCode async => 0;

  @override
  void kill() {
    if (!_controller.isClosed) {
      unawaited(_controller.close());
    }
  }
}
