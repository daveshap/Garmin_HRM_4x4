import Toybox.Lang;
import Toybox.Test;

// Unit tests for FullSeriesBuffer 180-slot folding, Fmt formatting edge cases, and live FR965 IntervalAudio execution.

(:test)
function testFullSeriesBufferFoldingAndMissingGaps(logger as Test.Logger) as Boolean {
    var buf = new FullSeriesBuffer();
    Test.assert(!buf.hasValidData());
    Test.assert(buf.minValue() == null);

    // Push 500 seconds including negative elevations (-50 ft) and MISSING dropout gaps
    for (var i = 0; i < 500; i++) {
        if (i >= 100 && i < 110) {
            buf.pushSecond(null);
        } else {
            buf.pushSecond(-50 + i);
        }
    }
    // 500s exceeds 180 (1s) and 360 (2s), so stepSeconds MUST double twice -> 4s!
    Test.assertEqual(buf.stepSeconds(), 4);
    Test.assertEqual(buf.totalSeconds(), 500);
    Test.assertEqual(buf.count(), 125);
    Test.assert(buf.hasValidData());
    Test.assertEqual(buf.minValue(), -50);
    Test.assertEqual(buf.maxValue(), 449);
    return true;
}

(:test)
function testFmtFormattingEdgeCases(logger as Test.Logger) as Boolean {
    // 32-bit wraparound
    Test.assertEqual(Fmt.elapsedMs(-2147483640, 2147483640), 16);

    // Round, ceilInt, floorInt
    Test.assertEqual(Fmt.round(59.6f), 60);
    Test.assertEqual(Fmt.round(-0.6f), -1);
    Test.assertEqual(Fmt.ceilInt(185.0f * 0.85f), 158);
    Test.assertEqual(Fmt.floorInt(185.0f * 0.95f), 175);

    // Timer formatting (0, negative clamp, >1 hour)
    Test.assert(Fmt.timerMS(-5).equals("0:00"));
    Test.assert(Fmt.timerMS(240).equals("4:00"));
    Test.assert(Fmt.timerMS(3665).equals("1:01:05"));

    // Pace formatting: rejects stationary & GPS teleport spikes (<2:00/mi), rounds 59.6s cleanly without ":60"
    Test.assert(Fmt.paceMinPerMile(null).equals("--:--"));
    Test.assert(Fmt.paceMinPerMile(0.2f).equals("--:--"));
    Test.assert(Fmt.paceMinPerMile(25.0f).equals("--:--")); // GPS teleport
    Test.assert(Fmt.paceMinPerMile(3.8318f).equals("7:00")); // 1609.344 / 420 = 3.8318

    // Miles & signed grade
    Test.assert(Fmt.milesStr(-10.0f).equals("0.00"));
    Test.assert(Fmt.milesStr(1609.344f).equals("1.00"));
    Test.assert(Fmt.signedGradeStr(null).equals("--%"));
    Test.assert(Fmt.signedGradeStr(7.4f).equals("+7%"));
    Test.assert(Fmt.signedGradeStr(-4.6f).equals("-5%"));
    return true;
}

(:test)
function testAllIntervalAudioCuesExecuteCleanlyInSimulator(logger as Test.Logger) as Boolean {
    // Execute EVERY single cue (0..17) across Piezo Custom, BT/System Tones, and Vibe Only inside FR965 VM!
    for (var mode = 0; mode < IntervalAudio.AUDIO_MODE_COUNT; mode++) {
        for (var cue = 0; cue <= IntervalAudio.CUE_INTERVAL_START; cue++) {
            IntervalAudio.playCue(cue, mode);
        }
    }
    Test.assert(IntervalAudio.audioModeShortLabel(IntervalAudio.AUDIO_PIEZO).equals("TONES ON"));
    Test.assert(IntervalAudio.audioModeShortLabel(IntervalAudio.AUDIO_SYSTEM).equals("BT TONES"));
    Test.assert(IntervalAudio.audioModeShortLabel(IntervalAudio.AUDIO_VIBE_ONLY).equals("VIBE ONLY"));
    return true;
}
