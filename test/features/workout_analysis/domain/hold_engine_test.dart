import 'package:flutter_test/flutter_test.dart';
import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/hold_diagnostics.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/hold_engine.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/hold_form_policy.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/hold_posture_policy.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/stability_engine.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/analysis_frame.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/exercise_config.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/hold_contract.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/hold_feedback_code.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/hold_phase.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/hold_signal_validity.dart';
import 'package:pose_estimation_app/features/workout_analysis/domain/models/hold_signal_values.dart';

void main() {
  group('HoldEngine', () {
    test('initial state reports prepare feedback and default diagnostics', () {
      final engine = _plankEngine();

      expect(engine.phaseLabel, 'READY');
      expect(engine.feedbackCode, HoldFeedbackCode.preparePosition);
      expect(engine.feedback, HoldFeedbackCode.preparePosition.code);
      expect(engine.diagnosticsSnapshot.phase, HoldPhase.ready);
      expect(
        engine.diagnosticsSnapshot.feedbackCode,
        HoldFeedbackCode.preparePosition,
      );
      _expectDefaultPostureSnapshot(
        engine.diagnosticsSnapshot.lastVisiblePosture,
      );
    });

    test('can run with an injected fake hold policy', () {
      final clock = _TestClock();
      final engine = HoldEngine(
        posturePolicy: _FakeHoldFormPolicy(targetSignal: HoldSignal.support),
        now: clock.now,
      );

      engine.update(
        _policyDrivenFrame(
          values: <HoldSignal, double>{HoldSignal.support: 1.0},
        ),
      );

      expect(engine.phaseLabel, 'HOLDING');
      expect(engine.feedbackCode, HoldFeedbackCode.holdPosition);
      expect(engine.diagnosticsSnapshot.isHolding, isTrue);
      expect(
        engine.diagnosticsSnapshot.lastVisiblePosture.isArmSupported,
        isTrue,
      );
    });

    test(
      'generic signal evaluation can drive hold transitions without plank fields',
      () {
        final clock = _TestClock();
        final engine = HoldEngine(
          posturePolicy: _FakeHoldFormPolicy(targetSignal: HoldSignal.support),
          now: clock.now,
        );

        engine.update(
          _policyDrivenFrame(
            values: <HoldSignal, double>{HoldSignal.support: 1.0},
          ),
        );
        clock.advance(const Duration(milliseconds: 100));
        engine.update(
          _policyDrivenFrame(
            values: <HoldSignal, double>{HoldSignal.support: 0.5},
          ),
        );

        expect(engine.phaseLabel, 'HOLDING');
        expect(engine.feedbackCode, HoldFeedbackCode.correctForm);
        expect(engine.diagnosticsSnapshot.isFormBreakGraceActive, isTrue);

        clock.advance(const Duration(milliseconds: 201));
        engine.update(
          _policyDrivenFrame(
            values: <HoldSignal, double>{HoldSignal.support: 0.5},
          ),
        );

        expect(engine.phaseLabel, 'BROKEN');
        expect(engine.feedbackCode, HoldFeedbackCode.correctForm);
        expect(engine.diagnosticsSnapshot.isHolding, isFalse);
        expect(engine.diagnosticsSnapshot.hadFormBreak, isTrue);
      },
    );

    test(
      'starts holding when body line, arm support, and leg extension are valid',
      () {
        final clock = _TestClock();
        final engine = _plankEngine(now: clock.now);

        engine.update(_validHoldFrame());

        expect(engine.phaseLabel, 'HOLDING');
        expect(engine.feedbackCode, HoldFeedbackCode.holdPosition);
        expect(engine.feedback, HoldFeedbackCode.holdPosition.code);
        expect(engine.diagnosticsSnapshot.phase, HoldPhase.holding);
        expect(
          engine.diagnosticsSnapshot.feedbackCode,
          HoldFeedbackCode.holdPosition,
        );
        expect(engine.diagnosticsSnapshot.isHolding, isTrue);
        expect(engine.diagnosticsSnapshot.currentHoldSeconds, 0.0);
        _expectValidPostureSnapshot(
          engine.diagnosticsSnapshot.lastVisiblePosture,
        );
      },
    );

    test('accumulates current hold seconds over time', () {
      final clock = _TestClock();
      final engine = _plankEngine(now: clock.now);

      engine.update(_validHoldFrame());
      clock.advance(const Duration(seconds: 2));
      engine.update(_validHoldFrame());

      expect(engine.diagnosticsSnapshot.isHolding, isTrue);
      expect(
        engine.diagnosticsSnapshot.currentHoldSeconds,
        closeTo(2.0, 0.001),
      );
    });

    test('keeps hold stability unmeasured until two valid samples exist', () {
      final engine = HoldEngine(
        posturePolicy: HoldPosturePolicy(
          config: _plankConfig().resolvedHoldPosture,
        ),
        stabilityConfig: const StabilityEngineConfig(
          standardDeviationAtZeroScore: 10.0,
        ),
      );

      engine.update(_validHoldFrame());

      expect(engine.currentStability, isNotNull);
      expect(engine.currentStability!.sampleCount, 1);
      expect(engine.currentStability!.stabilityScore, isNull);
      expect(engine.diagnosticsSnapshot.currentStabilityScore, isNull);
      expect(engine.diagnosticsSnapshot.sessionStabilityScore, isNull);

      engine.update(_validHoldFrame());

      expect(engine.currentStability!.stabilityScore, 100.0);
      expect(engine.diagnosticsSnapshot.currentStabilityScore, 100.0);
      expect(engine.diagnosticsSnapshot.sessionStabilityScore, 100.0);
    });

    test('finalizes stability when an active hold ends', () {
      final engine = HoldEngine(
        posturePolicy: HoldPosturePolicy(
          config: _plankConfig().resolvedHoldPosture,
        ),
        stabilityConfig: const StabilityEngineConfig(
          standardDeviationAtZeroScore: 10.0,
        ),
      );

      engine.update(
        _holdFrame(
          bodyLineAngle: 170.0,
          armSupportAngle: 90.0,
          legExtensionAngle: 170.0,
        ),
      );
      engine.update(
        _holdFrame(
          bodyLineAngle: 168.0,
          armSupportAngle: 92.0,
          legExtensionAngle: 168.0,
        ),
      );
      engine.update(_armUnsupportedFrame());

      expect(engine.currentStability, isNull);
      expect(engine.lastCompletedStability, isNotNull);
      expect(engine.lastCompletedStability!.sampleCount, 2);
      expect(engine.lastCompletedStability!.averageStandardDeviation, 1.0);
      expect(engine.lastCompletedStability!.stabilityScore, 90.0);
      expect(engine.diagnosticsSnapshot.lastCompletedStabilityScore, 90.0);
      expect(engine.diagnosticsSnapshot.sessionStabilityScore, 90.0);
    });

    test('interrupt preserves session stability and reset clears it', () {
      final engine = _plankEngine();

      engine.update(_validHoldFrame());
      engine.update(_validHoldFrame());
      engine.interrupt(reason: 'app paused');

      expect(engine.currentStability, isNull);
      expect(engine.lastCompletedStability, isNotNull);
      expect(engine.stabilitySessionSummary.sampleCount, 2);
      expect(engine.stabilitySessionSummary.stabilityScore, 100.0);

      engine.reset();

      expect(engine.lastCompletedStability, isNull);
      expect(engine.stabilitySessionSummary.sampleCount, 0);
      expect(engine.stabilitySessionSummary.stabilityScore, isNull);
    });

    test('short visibility gap excludes hidden hold time', () {
      final clock = _TestClock();
      final engine = _plankEngine(now: clock.now);
      final gapControl = engine as HoldVisibilityGapControl;

      engine.update(_validHoldFrame());
      clock.advance(const Duration(seconds: 5));
      engine.update(_validHoldFrame());

      gapControl.beginVisibilityGap();
      expect(engine.diagnosticsSnapshot.isVisibilitySuspended, isTrue);
      expect(engine.diagnosticsSnapshot.phase, HoldPhase.holding);
      clock.advance(const Duration(milliseconds: 200));

      final result = gapControl.resumeAfterVisibilityGap();
      engine.update(_validHoldFrame());
      clock.advance(const Duration(seconds: 1));
      engine.update(_validHoldFrame());

      expect(result.disposition, HoldVisibilityResumeDisposition.resumed);
      expect(result.gapDuration, const Duration(milliseconds: 200));
      expect(
        engine.diagnosticsSnapshot.currentHoldSeconds,
        closeTo(6.0, 0.001),
      );
    });

    test('one-second visibility gap resumes without counting hidden time', () {
      final clock = _TestClock();
      final engine = _plankEngine(now: clock.now);
      final gapControl = engine as HoldVisibilityGapControl;

      engine.update(_validHoldFrame());
      clock.advance(const Duration(seconds: 5));
      engine.update(_validHoldFrame());

      gapControl.beginVisibilityGap();
      clock.advance(const Duration(seconds: 1));

      final result = gapControl.resumeAfterVisibilityGap();
      engine.update(_validHoldFrame());
      clock.advance(const Duration(seconds: 1));
      engine.update(_validHoldFrame());

      expect(result.disposition, HoldVisibilityResumeDisposition.resumed);
      expect(
        engine.diagnosticsSnapshot.currentHoldSeconds,
        closeTo(6.0, 0.001),
      );
    });

    test('visibility gap at the freeze boundary ends the hold without a '
        'form-break penalty', () {
      final clock = _TestClock();
      final engine = _plankEngine(now: clock.now);
      final gapControl = engine as HoldVisibilityGapControl;

      engine.update(_validHoldFrame());
      clock.advance(const Duration(seconds: 5));
      engine.update(_validHoldFrame());

      gapControl.beginVisibilityGap();
      clock.advance(const Duration(milliseconds: 1200));

      final result = gapControl.resumeAfterVisibilityGap();

      expect(result.disposition, HoldVisibilityResumeDisposition.ended);
      expect(result.gapDuration, const Duration(milliseconds: 1200));
      expect(engine.phaseLabel, 'READY');
      expect(engine.feedbackCode, HoldFeedbackCode.preparePosition);
      expect(engine.diagnosticsSnapshot.phase, HoldPhase.ready);
      expect(engine.diagnosticsSnapshot.currentHoldSeconds, 0.0);
      expect(engine.diagnosticsSnapshot.bestHoldSeconds, closeTo(5.0, 0.001));
      expect(engine.diagnosticsSnapshot.isHolding, isFalse);
      expect(engine.diagnosticsSnapshot.hadFormBreak, isFalse);

      engine.update(_validHoldFrame());
      expect(engine.diagnosticsSnapshot.currentHoldSeconds, 0.0);
      expect(engine.diagnosticsSnapshot.isHolding, isTrue);

      clock.advance(const Duration(seconds: 1));
      engine.update(_validHoldFrame());
      expect(
        engine.diagnosticsSnapshot.currentHoldSeconds,
        closeTo(1.0, 0.001),
      );
    });

    test('updates best hold seconds across multiple hold attempts', () {
      final clock = _TestClock();
      final engine = _plankEngine(now: clock.now);

      engine.update(_validHoldFrame());
      clock.advance(const Duration(seconds: 2));
      engine.update(_validHoldFrame());
      _breakHoldAfterGraceWindow(clock, engine);

      engine.update(_validHoldFrame());
      clock.advance(const Duration(seconds: 1));
      engine.update(_validHoldFrame());

      expect(engine.diagnosticsSnapshot.bestHoldSeconds, closeTo(2.0, 0.001));
      expect(
        engine.diagnosticsSnapshot.currentHoldSeconds,
        closeTo(1.0, 0.001),
      );
    });

    test('uses the grace window before breaking a temporary misalignment', () {
      final clock = _TestClock();
      final engine = _plankEngine(now: clock.now);

      engine.update(_validHoldFrame());
      clock.advance(const Duration(milliseconds: 150));
      engine.update(_bodyMisalignedFrame());

      expect(engine.phaseLabel, 'HOLDING');
      expect(engine.feedbackCode, HoldFeedbackCode.alignHips);
      expect(engine.diagnosticsSnapshot.phase, HoldPhase.holding);
      expect(engine.diagnosticsSnapshot.isFormBreakGraceActive, isTrue);
      expect(engine.diagnosticsSnapshot.isHolding, isTrue);
      expect(engine.diagnosticsSnapshot.hadFormBreak, isFalse);
      expect(
        engine.diagnosticsSnapshot.lastVisiblePosture.hasActivePosture,
        isTrue,
      );
      expect(
        engine.diagnosticsSnapshot.lastVisiblePosture.isBodyAligned,
        isFalse,
      );
    });

    for (final scenario
        in <
          ({
            int elapsedMillis,
            HoldPhase expectedPhase,
            bool expectedHolding,
            bool expectedFormBreak,
          })
        >[
          (
            elapsedMillis: 299,
            expectedPhase: HoldPhase.holding,
            expectedHolding: true,
            expectedFormBreak: false,
          ),
          (
            elapsedMillis: 300,
            expectedPhase: HoldPhase.broken,
            expectedHolding: false,
            expectedFormBreak: true,
          ),
          (
            elapsedMillis: 301,
            expectedPhase: HoldPhase.broken,
            expectedHolding: false,
            expectedFormBreak: true,
          ),
        ]) {
      test('form-break grace boundary at ${scenario.elapsedMillis} ms '
          'keeps the current production outcome', () {
        final clock = _TestClock();
        final engine = _plankEngine(now: clock.now);

        engine.update(_validHoldFrame());
        engine.update(_bodyMisalignedFrame());
        clock.advance(Duration(milliseconds: scenario.elapsedMillis));
        engine.update(_bodyMisalignedFrame());

        expect(engine.phaseLabel, scenario.expectedPhase.legacyLabel);
        expect(engine.feedbackCode, HoldFeedbackCode.alignHips);
        expect(engine.diagnosticsSnapshot.phase, scenario.expectedPhase);
        expect(engine.diagnosticsSnapshot.isHolding, scenario.expectedHolding);
        expect(
          engine.diagnosticsSnapshot.hadFormBreak,
          scenario.expectedFormBreak,
        );
        expect(
          engine.diagnosticsSnapshot.isFormBreakGraceActive,
          scenario.elapsedMillis < 300,
        );
      });
    }

    test(
      'body misalignment breaks the hold after the grace window expires',
      () {
        final clock = _TestClock();
        final engine = _plankEngine(now: clock.now);

        engine.update(_validHoldFrame());
        _breakHoldAfterGraceWindow(clock, engine);

        expect(engine.phaseLabel, 'BROKEN');
        expect(engine.isFormBad, isTrue);
        expect(engine.feedbackCode, HoldFeedbackCode.alignHips);
        expect(engine.feedback, HoldFeedbackCode.alignHips.code);
        expect(engine.diagnosticsSnapshot.phase, HoldPhase.broken);
        expect(engine.diagnosticsSnapshot.isHolding, isFalse);
        expect(engine.diagnosticsSnapshot.hadFormBreak, isTrue);
        expect(engine.diagnosticsSnapshot.isFormBreakGraceActive, isFalse);
      },
    );

    test(
      'missing body-line metric ends the hold without grace or form-break',
      () {
        final clock = _TestClock();
        final engine = _plankEngine(now: clock.now);

        engine.update(_validHoldFrame());
        clock.advance(const Duration(milliseconds: 100));
        engine.update(_missingBodyMetricFrame());

        expect(engine.phaseLabel, 'READY');
        expect(engine.feedbackCode, HoldFeedbackCode.preparePosition);
        expect(engine.feedback, HoldFeedbackCode.preparePosition.code);
        expect(engine.diagnosticsSnapshot.phase, HoldPhase.ready);
        expect(engine.diagnosticsSnapshot.isHolding, isFalse);
        expect(engine.diagnosticsSnapshot.currentHoldSeconds, 0.0);
        expect(engine.diagnosticsSnapshot.hadFormBreak, isFalse);
        expect(
          engine.diagnosticsSnapshot.lastVisiblePosture.hasCompleteMetrics,
          isFalse,
        );
        expect(
          engine.diagnosticsSnapshot.lastVisiblePosture.hasActivePosture,
          isFalse,
        );
      },
    );

    for (final scenario
        in <
          ({
            String name,
            AnalysisFrame frame,
            HoldFeedbackCode expectedFeedbackCode,
          })
        >[
          (
            name:
                'missing arm-support metric immediately breaks and reports body feedback',
            frame: _missingArmMetricFrame(),
            expectedFeedbackCode: HoldFeedbackCode.alignHips,
          ),
          (
            name:
                'missing leg-extension metric immediately breaks and reports body feedback',
            frame: _missingLegMetricFrame(),
            expectedFeedbackCode: HoldFeedbackCode.alignHips,
          ),
          (
            name: 'arm support failure breaks with arm-priority feedback',
            frame: _armUnsupportedFrame(),
            expectedFeedbackCode: HoldFeedbackCode.adjustElbowSupport,
          ),
          (
            name: 'leg extension failure breaks with leg-priority feedback',
            frame: _legsNotExtendedFrame(),
            expectedFeedbackCode: HoldFeedbackCode.extendLegs,
          ),
        ]) {
      test(scenario.name, () {
        final clock = _TestClock();
        final engine = _plankEngine(now: clock.now);

        engine.update(_validHoldFrame());
        clock.advance(const Duration(milliseconds: 100));
        engine.update(scenario.frame);

        expect(engine.phaseLabel, 'BROKEN');
        expect(engine.feedbackCode, scenario.expectedFeedbackCode);
        expect(engine.feedback, scenario.expectedFeedbackCode.code);
        expect(engine.diagnosticsSnapshot.phase, HoldPhase.broken);
        expect(engine.diagnosticsSnapshot.isHolding, isFalse);
        expect(engine.diagnosticsSnapshot.currentHoldSeconds, 0.0);
        expect(engine.diagnosticsSnapshot.hadFormBreak, isTrue);
      });
    }

    test('continuous valid plank still accumulates over 30 seconds', () {
      final clock = _TestClock();
      final engine = _plankEngine(now: clock.now);

      engine.update(_validHoldFrame());
      clock.advance(const Duration(seconds: 30));
      engine.update(_validHoldFrame());

      expect(engine.phaseLabel, 'HOLDING');
      expect(engine.feedbackCode, HoldFeedbackCode.holdPosition);
      expect(engine.diagnosticsSnapshot.isHolding, isTrue);
      expect(
        engine.diagnosticsSnapshot.currentHoldSeconds,
        closeTo(30.0, 0.001),
      );
    });

    test('reset clears the active and best hold state', () {
      final clock = _TestClock();
      final engine = _plankEngine(now: clock.now);

      engine.update(_validHoldFrame());
      clock.advance(const Duration(seconds: 2));
      engine.update(_validHoldFrame());
      _breakHoldAfterGraceWindow(clock, engine);

      engine.reset();

      expect(engine.phaseLabel, 'READY');
      expect(engine.isFormBad, isFalse);
      expect(engine.feedbackCode, HoldFeedbackCode.preparePosition);
      expect(engine.feedback, HoldFeedbackCode.preparePosition.code);
      expect(engine.diagnosticsSnapshot.phase, HoldPhase.ready);
      expect(engine.diagnosticsSnapshot.currentHoldSeconds, 0.0);
      expect(engine.diagnosticsSnapshot.bestHoldSeconds, 0.0);
      expect(engine.diagnosticsSnapshot.isHolding, isFalse);
      expect(engine.diagnosticsSnapshot.hadFormBreak, isFalse);
      _expectDefaultPostureSnapshot(
        engine.diagnosticsSnapshot.lastVisiblePosture,
      );
    });

    test('lifecycle interruption hard-ends the active hold', () {
      final clock = _TestClock();
      final engine = _plankEngine(now: clock.now);

      engine.update(_validHoldFrame());
      clock.advance(const Duration(seconds: 5));
      engine.update(_validHoldFrame());

      engine.interrupt(reason: 'paused');

      expect(engine.phaseLabel, 'READY');
      expect(engine.feedbackCode, HoldFeedbackCode.preparePosition);
      expect(engine.diagnosticsSnapshot.phase, HoldPhase.ready);
      expect(engine.diagnosticsSnapshot.currentHoldSeconds, 0.0);
      expect(engine.diagnosticsSnapshot.bestHoldSeconds, closeTo(5.0, 0.001));
      expect(engine.diagnosticsSnapshot.isHolding, isFalse);
      expect(engine.diagnosticsSnapshot.isVisibilitySuspended, isFalse);
      expect(engine.diagnosticsSnapshot.hadFormBreak, isFalse);
      _expectDefaultPostureSnapshot(
        engine.diagnosticsSnapshot.lastVisiblePosture,
      );
    });

    test('lifecycle interruption clears an active visibility suspension', () {
      final clock = _TestClock();
      final engine = _plankEngine(now: clock.now);
      final gapControl = engine as HoldVisibilityGapControl;

      engine.update(_validHoldFrame());
      clock.advance(const Duration(seconds: 5));
      engine.update(_validHoldFrame());
      gapControl.beginVisibilityGap();

      expect(engine.diagnosticsSnapshot.isVisibilitySuspended, isTrue);

      engine.interrupt(reason: 'paused');

      expect(engine.phaseLabel, 'READY');
      expect(engine.feedbackCode, HoldFeedbackCode.preparePosition);
      expect(engine.diagnosticsSnapshot.phase, HoldPhase.ready);
      expect(engine.diagnosticsSnapshot.currentHoldSeconds, 0.0);
      expect(engine.diagnosticsSnapshot.bestHoldSeconds, closeTo(5.0, 0.001));
      expect(engine.diagnosticsSnapshot.isHolding, isFalse);
      expect(engine.diagnosticsSnapshot.isVisibilitySuspended, isFalse);
      expect(engine.diagnosticsSnapshot.hadFormBreak, isFalse);
      _expectDefaultPostureSnapshot(
        engine.diagnosticsSnapshot.lastVisiblePosture,
      );
    });

    test(
      'visibility gap at 1199 ms resumes and keeps hidden time excluded',
      () {
        final clock = _TestClock();
        final engine = _plankEngine(now: clock.now);
        final gapControl = engine as HoldVisibilityGapControl;

        engine.update(_validHoldFrame());
        clock.advance(const Duration(seconds: 5));
        engine.update(_validHoldFrame());

        gapControl.beginVisibilityGap();
        clock.advance(const Duration(milliseconds: 1199));

        final result = gapControl.resumeAfterVisibilityGap();
        engine.update(_validHoldFrame());
        clock.advance(const Duration(seconds: 1));
        engine.update(_validHoldFrame());

        expect(result.disposition, HoldVisibilityResumeDisposition.resumed);
        expect(
          engine.diagnosticsSnapshot.currentHoldSeconds,
          closeTo(6.0, 0.001),
        );
      },
    );

    test('visibility gap at 1201 ms ends the hold', () {
      final clock = _TestClock();
      final engine = _plankEngine(now: clock.now);
      final gapControl = engine as HoldVisibilityGapControl;

      engine.update(_validHoldFrame());
      clock.advance(const Duration(seconds: 5));
      engine.update(_validHoldFrame());

      gapControl.beginVisibilityGap();
      clock.advance(const Duration(milliseconds: 1201));

      final result = gapControl.resumeAfterVisibilityGap();

      expect(result.disposition, HoldVisibilityResumeDisposition.ended);
      expect(engine.phaseLabel, 'READY');
      expect(engine.feedbackCode, HoldFeedbackCode.preparePosition);
      expect(engine.diagnosticsSnapshot.bestHoldSeconds, closeTo(5.0, 0.001));
      expect(engine.diagnosticsSnapshot.hadFormBreak, isFalse);
    });

    test('beginning a visibility gap while not holding remains a no-op', () {
      final engine = _plankEngine();
      final gapControl = engine as HoldVisibilityGapControl;

      gapControl.beginVisibilityGap();
      final result = gapControl.resumeAfterVisibilityGap();

      expect(result.disposition, HoldVisibilityResumeDisposition.noGap);
      expect(engine.phaseLabel, 'READY');
      expect(engine.feedbackCode, HoldFeedbackCode.preparePosition);
      expect(engine.diagnosticsSnapshot.isVisibilitySuspended, isFalse);
    });

    test('repeated beginVisibilityGap calls keep the original gap start', () {
      final clock = _TestClock();
      final engine = _plankEngine(now: clock.now);
      final gapControl = engine as HoldVisibilityGapControl;

      engine.update(_validHoldFrame());
      clock.advance(const Duration(seconds: 5));
      engine.update(_validHoldFrame());

      gapControl.beginVisibilityGap();
      clock.advance(const Duration(milliseconds: 1000));
      gapControl.beginVisibilityGap();
      clock.advance(const Duration(milliseconds: 250));

      final result = gapControl.resumeAfterVisibilityGap();

      expect(result.disposition, HoldVisibilityResumeDisposition.ended);
      expect(engine.phaseLabel, 'READY');
      expect(engine.diagnosticsSnapshot.bestHoldSeconds, closeTo(5.0, 0.001));
    });

    test(
      'resumeAfterVisibilityGap without a gap leaves an active hold unchanged',
      () {
        final engine = _plankEngine();
        final gapControl = engine as HoldVisibilityGapControl;

        engine.update(_validHoldFrame());
        final result = gapControl.resumeAfterVisibilityGap();

        expect(result.disposition, HoldVisibilityResumeDisposition.noGap);
        expect(engine.phaseLabel, 'HOLDING');
        expect(engine.feedbackCode, HoldFeedbackCode.holdPosition);
        expect(engine.diagnosticsSnapshot.isHolding, isTrue);
        expect(engine.diagnosticsSnapshot.currentHoldSeconds, 0.0);
      },
    );

    test(
      'a new valid attempt clears hadFormBreak and preserves the best hold',
      () {
        final clock = _TestClock();
        final engine = _plankEngine(now: clock.now);

        engine.update(_validHoldFrame());
        clock.advance(const Duration(seconds: 2));
        engine.update(_validHoldFrame());
        _breakHoldAfterGraceWindow(clock, engine);

        expect(engine.diagnosticsSnapshot.hadFormBreak, isTrue);
        expect(engine.diagnosticsSnapshot.bestHoldSeconds, closeTo(2.0, 0.001));

        engine.update(_validHoldFrame());

        expect(engine.phaseLabel, 'HOLDING');
        expect(engine.feedbackCode, HoldFeedbackCode.holdPosition);
        expect(engine.diagnosticsSnapshot.currentHoldSeconds, 0.0);
        expect(engine.diagnosticsSnapshot.hadFormBreak, isFalse);
        expect(engine.diagnosticsSnapshot.bestHoldSeconds, closeTo(2.0, 0.001));
      },
    );

    test(
      'stops accumulating hold duration when identity lock is lost or changes',
      () {
        final clock = _TestClock();
        final engine = _plankEngine(now: clock.now);

        engine.update(_holdFrame(identityLockId: 1));
        clock.advance(const Duration(seconds: 3));
        engine.update(_holdFrame(identityLockId: 1));
        expect(engine.diagnosticsSnapshot.isHolding, isTrue);
        expect(
          engine.diagnosticsSnapshot.currentHoldSeconds,
          closeTo(3.0, 1e-6),
        );
        expect(engine.diagnosticsSnapshot.bestHoldSeconds, closeTo(3.0, 1e-6));

        // Explicit lock loss immediately interrupts and freezes best hold.
        clock.advance(const Duration(seconds: 2));
        engine.handleIdentityLockLost();
        expect(engine.diagnosticsSnapshot.isHolding, isFalse);
        expect(engine.diagnosticsSnapshot.phase, HoldPhase.ready);
        expect(engine.diagnosticsSnapshot.currentHoldSeconds, 0.0);
        expect(engine.diagnosticsSnapshot.bestHoldSeconds, closeTo(3.0, 1e-6));

        // Direct identityLockId jump during an active hold cannot carry time across.
        engine.update(_holdFrame(identityLockId: 1));
        clock.advance(const Duration(seconds: 4));
        engine.update(_holdFrame(identityLockId: 1));
        expect(
          engine.diagnosticsSnapshot.currentHoldSeconds,
          closeTo(4.0, 1e-6),
        );

        clock.advance(const Duration(seconds: 5));
        engine.update(_holdFrame(identityLockId: 2));
        expect(engine.diagnosticsSnapshot.isHolding, isTrue);
        expect(engine.diagnosticsSnapshot.currentHoldSeconds, 0.0);
        expect(engine.diagnosticsSnapshot.bestHoldSeconds, closeTo(4.0, 1e-6));

        clock.advance(const Duration(seconds: 1));
        engine.update(_holdFrame(identityLockId: 2));
        expect(
          engine.diagnosticsSnapshot.currentHoldSeconds,
          closeTo(1.0, 1e-6),
        );
        expect(engine.diagnosticsSnapshot.bestHoldSeconds, closeTo(4.0, 1e-6));
      },
    );
  });
}

class _TestClock {
  DateTime _current = DateTime(2026, 1, 1, 12);

  DateTime now() => _current;

  void advance(Duration duration) {
    _current = _current.add(duration);
  }
}

class _FakeHoldFormPolicy implements HoldFormPolicy {
  _FakeHoldFormPolicy({required this.targetSignal});

  final HoldSignal targetSignal;

  @override
  final Duration breakGraceDuration = const Duration(milliseconds: 200);

  @override
  HoldSignalValues targetSignalValues({required bool isHolding}) {
    return HoldSignalValues(
      values: <HoldSignal, double>{targetSignal: isHolding ? 2.0 : 1.0},
    );
  }

  @override
  HoldFormEvaluation evaluate(
    HoldSignalValues signals, {
    required bool isHolding,
  }) {
    final value = signals.valueFor(targetSignal);
    final hasCompleteMetrics = value != null;
    final hasActivePosture = value != null && value > 0.0;
    final isValid = value != null && value >= 1.0;

    return HoldFormEvaluation(
      hasActivePosture: hasActivePosture,
      hasCompleteMetrics: hasCompleteMetrics,
      targetSignalValues: targetSignalValues(isHolding: isHolding),
      postureDiagnostics: HoldPostureDiagnosticsSnapshot(
        hasCompleteMetrics: hasCompleteMetrics,
        hasActivePosture: hasActivePosture,
        signalValidity: HoldSignalValidity(
          values: <HoldSignal, bool>{targetSignal: isValid},
        ),
      ),
      correctiveFeedbackCode: HoldFeedbackCode.correctForm,
      holdValidity: isValid
          ? HoldValidityStatus.valid
          : HoldValidityStatus.invalid,
      breakDisposition: isValid
          ? HoldBreakDisposition.continueHold
          : (hasCompleteMetrics && hasActivePosture
                ? HoldBreakDisposition.graceEligible
                : HoldBreakDisposition.breakImmediately),
    );
  }
}

HoldEngine _plankEngine({DateTime Function()? now}) {
  return HoldEngine(
    posturePolicy: HoldPosturePolicy(
      config: _plankConfig().resolvedHoldPosture,
    ),
    now: now,
  );
}

void _breakHoldAfterGraceWindow(_TestClock clock, HoldEngine engine) {
  engine.update(_bodyMisalignedFrame());
  clock.advance(const Duration(milliseconds: 301));
  engine.update(_bodyMisalignedFrame());
}

AnalysisFrame _validHoldFrame() {
  return _holdFrame();
}

AnalysisFrame _armUnsupportedFrame() {
  return _holdFrame(armSupportAngle: 59.0);
}

AnalysisFrame _legsNotExtendedFrame() {
  return _holdFrame(legExtensionAngle: 164.0);
}

AnalysisFrame _missingBodyMetricFrame() {
  return _holdFrame(bodyLineAngle: null);
}

AnalysisFrame _missingArmMetricFrame() {
  return _holdFrame(armSupportAngle: null);
}

AnalysisFrame _missingLegMetricFrame() {
  return _holdFrame(legExtensionAngle: null);
}

AnalysisFrame _holdFrame({
  double? bodyLineAngle = 170.0,
  double? armSupportAngle = 90.0,
  double? legExtensionAngle = 170.0,
  int? identityLockId,
}) {
  return AnalysisFrame(
    primaryMetric: bodyLineAngle ?? 170.0,
    formMetric: bodyLineAngle ?? 170.0,
    bodyLineAngle: bodyLineAngle,
    armSupportAngle: armSupportAngle,
    legExtensionAngle: legExtensionAngle,
    identityLockId: identityLockId,
  );
}

AnalysisFrame _policyDrivenFrame({required Map<HoldSignal, double> values}) {
  return AnalysisFrame(
    primaryMetric: 0.0,
    formMetric: 0.0,
    holdSignalValues: HoldSignalValues(values: values),
  );
}

AnalysisFrame _bodyMisalignedFrame() {
  return _holdFrame(bodyLineAngle: 162.0);
}

ExerciseConfig _plankConfig() {
  return ExerciseConfig(
    name: 'Plank',
    primaryJoint: PoseLandmarkType.leftHip,
    joint1: PoseLandmarkType.leftShoulder,
    joint2: PoseLandmarkType.leftAnkle,
    thresholdNeutral: 160.0,
    thresholdActive: 168.0,
    thresholdPeak: 0.0,
    holdPosture: const HoldPostureConfig(
      activePostureAngle: 160.0,
      bodyLineEntryAngle: 168.0,
      bodyLineSustainAngle: 166.0,
      armSupportMinAngle: 60.0,
      armSupportMaxAngle: 120.0,
      legExtensionMinAngle: 165.0,
      breakGraceDuration: Duration(milliseconds: 300),
    ),
  );
}

void _expectDefaultPostureSnapshot(HoldPostureDiagnosticsSnapshot snapshot) {
  expect(snapshot.hasCompleteMetrics, isFalse);
  expect(snapshot.hasActivePosture, isFalse);
  expect(snapshot.isBodyAligned, isFalse);
  expect(snapshot.isArmSupported, isFalse);
  expect(snapshot.areLegsExtended, isFalse);
}

void _expectValidPostureSnapshot(HoldPostureDiagnosticsSnapshot snapshot) {
  expect(snapshot.hasCompleteMetrics, isTrue);
  expect(snapshot.hasActivePosture, isTrue);
  expect(snapshot.isBodyAligned, isTrue);
  expect(snapshot.isArmSupported, isTrue);
  expect(snapshot.areLegsExtended, isTrue);
}
