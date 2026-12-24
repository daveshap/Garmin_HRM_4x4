import Toybox.Lang;
import Toybox.Test;

// Unit tests for IntervalEngine:
//   - Norwegian 4x4 exact 240s work laps, zero oscillation cheating, 2s resume debounce, strap-loss silence
//   - Anti-harmonic R-R filter immunity against missed-beat 1/2x HR lock & 3s strap divergence recovery
//   - Auto-Hill calibration: false-low rejection, non-contiguous plateau rejection, progressive 3-rep + overshoot,
//     DEM >=25m discontinuity protection, flat-ridge crest exit, stationary grade decay, post-lock silence

(:test)
function testFourByFourFullLifecycleAndAntiCheat(logger as Test.Logger) as Boolean {
    var eng = new IntervalEngine();
    // Max HR = 200 -> ceil(85%) = 170, floor(95%) = 190, ceil(70%) = 140
    eng.reset(IntervalEngine.MODE_4X4, 200);
    Test.assertEqual(eng.workLowBpm(), 170);
    Test.assertEqual(eng.workHighBpm(), 190);
    Test.assertEqual(eng.restLowBpm(), 140);
    Test.assertEqual(eng.state(), IntervalEngine.ST_RAMP_UP);

    var t = 1;
    // 1. Ramp below 85% -> workRemainingSec stays 240
    for (var w = 0; w < 4; w++) {
        Test.assertEqual(eng.onActiveSecondTick(165, 165, true, 100.0f, w.toFloat() * 3.0f, 3.0f, t, t * 1000), IntervalAudio.CUE_NONE);
        Test.assertEqual(eng.workRemainingSec(), 240);
        t += 1;
    }

    // 2. Hit >= 85% for 2s -> R2-D2 chirp + FIT lap opens at exact 240s (4:00 work lap!)
    eng.onActiveSecondTick(172, 172, true, 100.0f, 20.0f, 3.5f, t, t * 1000);
    t += 1;
    var cLock = eng.onActiveSecondTick(174, 174, true, 100.0f, 23.5f, 3.5f, t, t * 1000);
    Test.assertEqual(cLock, IntervalAudio.CUE_R2D2_LOCK_IN);
    Test.assertEqual(eng.state(), IntervalEngine.ST_WORK_RUNNING);
    Test.assertEqual(eng.workRemainingSec(), 240);
    Test.assert(eng.consumeFitLapNeeded());
    t += 1;

    // 3. Anti-cheat oscillation check: dipping to 168 MUST NOT decrement workRemainingSec or credit zone time!
    eng.onActiveSecondTick(175, 175, true, 100.0f, 27.0f, 3.5f, t, t * 1000);
    Test.assertEqual(eng.workRemainingSec(), 239);
    t += 1;
    eng.onActiveSecondTick(168, 168, true, 100.0f, 30.0f, 3.0f, t, t * 1000);
    Test.assertEqual(eng.workRemainingSec(), 239); // Held, zero cheating!
    Test.assertEqual(eng.totalZoneWorkSec(), 1);
    t += 1;

    // 4. Surge > 95% (193 BPM) for 3s -> fires CUE_TOO_HIGH while ticking
    var sawTooHigh = false;
    for (var hi = 0; hi < 3; hi++) {
        if (eng.onActiveSecondTick(193, 193, true, 100.0f, 35.0f + hi.toFloat() * 4.0f, 4.0f, t, t * 1000) == IntervalAudio.CUE_TOO_HIGH) {
            sawTooHigh = true;
        }
        t += 1;
    }
    Test.assert(sawTooHigh);
    Test.assert(eng.isTooHighActive());

    // 5. Deep drop (160 BPM <= workLow - 3) for 2s -> freezes + fires CUE_TOO_LOW
    var remBefore = eng.workRemainingSec();
    eng.onActiveSecondTick(160, 160, true, 100.0f, 50.0f, 2.5f, t, t * 1000);
    t += 1;
    var cFrz = eng.onActiveSecondTick(160, 160, true, 100.0f, 52.5f, 2.5f, t, t * 1000);
    Test.assertEqual(cFrz, IntervalAudio.CUE_TOO_LOW);
    Test.assertEqual(eng.state(), IntervalEngine.ST_WORK_FROZEN);
    Test.assertEqual(eng.workRemainingSec(), remBefore);
    t += 1;

    // 6. Boundary resume at exact 170 requires 2s sustained (eliminates ping-pong!)
    Test.assertEqual(eng.onActiveSecondTick(170, 170, true, 100.0f, 56.0f, 3.5f, t, t * 1000), IntervalAudio.CUE_NONE);
    Test.assertEqual(eng.state(), IntervalEngine.ST_WORK_FROZEN);
    t += 1;
    var cRes = eng.onActiveSecondTick(170, 170, true, 100.0f, 60.0f, 3.5f, t, t * 1000);
    Test.assertEqual(cRes, IntervalAudio.CUE_R2D2_LOCK_IN);
    Test.assertEqual(eng.state(), IntervalEngine.ST_WORK_RUNNING);
    t += 1;

    // 7. Strap loss (hrTrusted == false / null) immediately freezes clock WITHOUT spamming CUE_TOO_LOW!
    var remDrop = eng.workRemainingSec();
    var cDrop = eng.onActiveSecondTick(null, null, false, 100.0f, 64.0f, 3.5f, t, t * 1000);
    Test.assertEqual(cDrop, IntervalAudio.CUE_NONE);
    Test.assertEqual(eng.state(), IntervalEngine.ST_WORK_FROZEN);
    Test.assert(eng.isHrLostActive());
    Test.assertEqual(eng.workRemainingSec(), remDrop);
    t += 1;

    // Recover strap at 176 (>= workLow + 2 -> instant 1s resume!)
    eng.onActiveSecondTick(176, 176, true, 100.0f, 68.0f, 3.6f, t, t * 1000);
    Test.assertEqual(eng.state(), IntervalEngine.ST_WORK_RUNNING);
    t += 1;

    // 8. Finish Rep 1 -> verify 5 countdown pips + ST_REST
    var pips = 0;
    var sawRest = false;
    while (eng.state() == IntervalEngine.ST_WORK_RUNNING) {
        var cw = eng.onActiveSecondTick(178, 178, true, 100.0f, 100.0f, 3.6f, t, t * 1000);
        if (cw == IntervalAudio.CUE_COUNTDOWN_PIP) { pips += 1; }
        if (cw == IntervalAudio.CUE_REST_START) { sawRest = true; }
        t += 1;
    }
    Test.assertEqual(pips, 5);
    Test.assert(sawRest);
    Test.assertEqual(eng.state(), IntervalEngine.ST_REST);
    Test.assertEqual(eng.completedReps(), 1);

    // 9. During Rep 1 rest, drop < 70% (132) for 4s -> fires CUE_TOO_LOW
    var sawRestLow = false;
    for (var rl = 0; rl < 4; rl++) {
        if (eng.onActiveSecondTick(132, 132, true, 100.0f, 200.0f, 1.5f, t, t * 1000) == IntervalAudio.CUE_TOO_LOW) {
            sawRestLow = true;
        }
        t += 1;
    }
    Test.assert(sawRestLow);
    Test.assert(eng.isTooLowRestActive());

    // 10. Complete remaining 3 reps + Rep 4 final cooldown (verify Rep 4 cooldown does NOT nag <70%)
    var sawComplete = false;
    var safety = 0;
    while (eng.state() != IntervalEngine.ST_COMPLETE && safety < 2500) {
        var targetHr = (eng.state() == IntervalEngine.ST_REST) ? ((eng.rep() == 4) ? 120 : 148) : 178;
        var ca = eng.onActiveSecondTick(targetHr, targetHr, true, 100.0f, 500.0f, 3.5f, t, t * 1000);
        if (eng.state() == IntervalEngine.ST_REST && eng.rep() == 4) {
            Test.assert(ca != IntervalAudio.CUE_TOO_LOW);
        }
        if (ca == IntervalAudio.CUE_WORKOUT_COMPLETE) { sawComplete = true; }
        t += 1;
        safety += 1;
    }
    Test.assert(sawComplete);
    Test.assertEqual(eng.state(), IntervalEngine.ST_COMPLETE);
    Test.assertEqual(eng.completedReps(), 4);
    Test.assertEqual(eng.totalZoneWorkSec(), 960);

    // Cooldown ticks increment cooldownSec cleanly
    eng.onActiveSecondTick(125, 125, true, 100.0f, 505.0f, 2.0f, t, t * 1000);
    Test.assertEqual(eng.cooldownSec(), 1);
    return true;
}

(:test)
function testAntiHarmonicRrAndPeak3sImmunity(logger as Test.Logger) as Boolean {
    var eng = new IntervalEngine();
    eng.reset(IntervalEngine.MODE_4X4, 185);

    // 1. Split-beat EMG artifact [400, 400] at stable 75 BPM (800ms) -> recombines to ~75 BPM
    var nowMs = 10000;
    for (var i = 0; i < 6; i++) {
        eng.onRrIntervals([800], nowMs);
        nowMs += 800;
    }
    eng.onRrIntervals([400, 400], nowMs);
    var afterSplit = eng.instantaneousBpm(nowMs);
    Test.assert(afterSplit != null && (afterSplit as Number) <= 82);

    // 2. FATAL REGRESSION GUARD: Missed beat 726ms at start followed by 20x real 363ms (165 BPM) MUST NOT lock at 83 BPM!
    eng.reset(IntervalEngine.MODE_4X4, 185);
    nowMs = 30000;
    eng.onRrIntervals([726, 363, 363, 363], nowMs);
    for (var k = 0; k < 6; k++) {
        nowMs += 1000;
        eng.onRrIntervals([363, 363, 363], nowMs);
    }
    var recBpm = eng.instantaneousBpm(nowMs);
    Test.assert(recBpm != null && (recBpm as Number) >= 158 && (recBpm as Number) <= 172);

    // 3. 15-second sustained rolling mean ignores short 3s spikes AND resets across null dropout gaps!
    for (var s0 = 0; s0 < 12; s0++) {
        eng.onActiveSecondTick(160, 160, true, 50.0f, 10.0f + s0.toFloat() * 3.0f, 3.0f, 1 + s0, 50000 + s0 * 1000);
    }
    // Only 12s elapsed (< 15s) -> sustainedPeakHr MUST still be null!
    Test.assert(eng.sustainedPeakHr() == null);

    // 3 brief high samples (160x12 + 205x3 -> mean = 169, NOT 205!)
    for (var sp = 0; sp < 3; sp++) {
        eng.onActiveSecondTick(205, 205, true, 50.0f, 50.0f + sp.toFloat() * 3.0f, 3.0f, 13 + sp, 62000 + sp * 1000);
    }
    Test.assertEqual(eng.sustainedPeakHr(), 169);

    // Inject dropout gap after 10 ticks at 190 -> resets 15s window so pre-gap + post-gap NEVER stitch!
    for (var g1 = 0; g1 < 10; g1++) {
        eng.onActiveSecondTick(190, 190, true, 50.0f, 70.0f + g1.toFloat() * 3.0f, 3.5f, 20 + g1, 70000 + g1 * 1000);
    }
    eng.onActiveSecondTick(null, null, false, 50.0f, 105.0f, 3.5f, 31, 81000);
    for (var g2 = 0; g2 < 10; g2++) {
        eng.onActiveSecondTick(190, 190, true, 50.0f, 110.0f + g2.toFloat() * 3.0f, 3.5f, 32 + g2, 82000 + g2 * 1000);
    }
    Test.assertEqual(eng.sustainedPeakHr(), 169); // Still 169 because 10 + gap + 10 < 15 consecutive!

    // Complete 5 more consecutive trusted ticks at 190 (15 consecutive @ 190!) -> updates sustainedPeakHr to 190!
    for (var g3 = 0; g3 < 5; g3++) {
        eng.onActiveSecondTick(190, 190, true, 50.0f, 145.0f + g3.toFloat() * 3.0f, 3.5f, 42 + g3, 92000 + g3 * 1000);
    }
    Test.assertEqual(eng.sustainedPeakHr(), 190);
    Test.assertEqual(eng.newMaxHrObserved(), 190);
    return true;
}

(:test)
function testAutoHillFalseLowRejectionAndDemJumpSafety(logger as Test.Logger) as Boolean {
    var eng = new IntervalEngine();
    eng.reset(IntervalEngine.MODE_HILL_CAL, 185);

    var alt = 100.0f;
    var dist = 0.0f;
    var t = 1;

    // 1. +35m DEM / GPS-to-baro datum jump on flat ground MUST NOT trigger phantom climb or brick totalAscent!
    for (var f = 0; f < 5; f++) {
        dist += 3.0f;
        eng.onActiveSecondTick(135, 135, true, alt, dist, 3.0f, t, t * 1000);
        t += 1;
    }
    alt = 135.0f; // +35m datum jump!
    dist += 3.0f;
    eng.onActiveSecondTick(135, 135, true, alt, dist, 3.0f, t, t * 1000);
    t += 1;
    Test.assertEqual(eng.attemptedClimbs(), 0);
    Test.assertEqual(eng.totalAscentFeet(), 0);

    // 2. Climb #1 (priming @ 160 BPM) + Climb #2 (steady submaximal Zone 3 @ 162 BPM < 90% of 185 = 167!)
    //    MUST NOT false-lock at 162 BPM!
    for (var lap = 0; lap < 2; lap++) {
        for (var u = 0; u < 30; u++) {
            dist += 3.0f;
            alt += 0.25f;
            var hr = (lap == 0) ? 160 : 162;
            eng.onActiveSecondTick(hr, hr, true, alt, dist, 3.0f, t, t * 1000);
            t += 1;
        }
        for (var d = 0; d < 18; d++) {
            dist += 3.0f;
            alt -= 0.25f;
            eng.onActiveSecondTick(140, 140, true, alt, dist, 3.0f, t, t * 1000);
            t += 1;
        }
    }
    Test.assertEqual(eng.validClimbs(), 2);
    // Ascent accumulator survived the +35m jump cleanly!
    Test.assert(eng.totalAscentFeet() >= 35);

    // 3. Standing still at bottom -> mLiveGradePct decays to 0.0% (never frozen at -8%!)
    for (var st = 0; st < 6; st++) {
        eng.onActiveSecondTick(120, 120, true, alt, dist, 0.0f, t, t * 1000);
        t += 1;
    }
    var g = eng.liveGradePct();
    Test.assert(g != null && (g as Float).abs() <= 0.1f);
    return true;
}

(:test)
function testFourPhaseHillDetectorAcrossAsymmetricTerrain(logger as Test.Logger) as Boolean {
    var eng = new IntervalEngine();
    eng.reset(IntervalEngine.MODE_HILL_CAL, 180);

    var alt = 100.0f;
    var dist = 0.0f;
    var t = 1;

    // 1. Flat start -> AT BOTTOM
    for (var b0 = 0; b0 < 4; b0++) {
        dist += 3.0f;
        eng.onActiveSecondTick(140, 140, true, alt, dist, 3.0f, t, t * 1000);
        t += 1;
    }
    Test.assertEqual(eng.calState(), IntervalEngine.CAL_BOTTOM);

    // 2. Climb up Hill #1 (100m -> 107m) -> ASCENDING
    for (var u1 = 0; u1 < 20; u1++) {
        dist += 3.0f;
        alt += 0.35f;
        eng.onActiveSecondTick(182, 182, true, alt, dist, 3.0f, t, t * 1000);
        t += 1;
    }
    Test.assertEqual(eng.calState(), IntervalEngine.CAL_ASCENDING);
    Test.assertEqual(eng.validClimbs(), 1);

    // 3. Round the summit crown (flat at ~107m for 6s):
    //    - Enters AT THE TOP after 3s flat
    //    - Stays AT THE TOP until descending
    //    - Fires single post-crest R2-D2 chirp after 5s cardiac-lag window (capturing 186 BPM peak!)
    var sawTop = false;
    var chirpCount = 0;
    for (var top = 0; top < 8; top++) {
        dist += 2.5f;
        var cTop = eng.onActiveSecondTick(186, 186, true, alt, dist, 2.5f, t, t * 1000);
        if (eng.calState() == IntervalEngine.CAL_TOP) { sawTop = true; }
        if (cTop == IntervalAudio.CUE_R2D2_LOCK_IN) { chirpCount += 1; }
        t += 1;
    }
    Test.assert(sawTop);
    Test.assertEqual(eng.calState(), IntervalEngine.CAL_TOP);
    Test.assertEqual(chirpCount, 1);

    // 4. Run down the FAR SIDE of the hill all the way down to 78m (22m lower than starting bottom 100m!) -> DESCENDING
    for (var d1 = 0; d1 < 25; d1++) {
        dist += 3.2f;
        alt -= 1.16f;
        eng.onActiveSecondTick(148, 148, true, alt, dist, 3.2f, t, t * 1000);
        t += 1;
    }
    Test.assertEqual(eng.calState(), IntervalEngine.CAL_DESCENDING);

    // 5. Flatten out at the new 78m far-side valley floor for 4s -> AT BOTTOM (anchored to 78m!)
    for (var b1 = 0; b1 < 4; b1++) {
        dist += 2.8f;
        eng.onActiveSecondTick(140, 140, true, alt, dist, 2.8f, t, t * 1000);
        t += 1;
    }
    Test.assertEqual(eng.calState(), IntervalEngine.CAL_BOTTOM);

    // 6. Hit a second hill starting from 78m -> 84m -> immediately detects ASCENDING #2!
    for (var u2 = 0; u2 < 18; u2++) {
        dist += 3.0f;
        alt += 0.33f;
        eng.onActiveSecondTick(188, 188, true, alt, dist, 3.0f, t, t * 1000);
        t += 1;
    }
    Test.assertEqual(eng.calState(), IntervalEngine.CAL_ASCENDING);
    Test.assertEqual(eng.validClimbs(), 2);
    Test.assertEqual(eng.sustainedPeakHr(), 188);
    return true;
}

(:test)
function testSecondClimbVTurnaroundDetectsWithinFourSeconds(logger as Test.Logger) as Boolean {
    var eng = new IntervalEngine();
    eng.reset(IntervalEngine.MODE_HILL_CAL, 185);

    var alt = 100.0f;
    var dist = 0.0f;
    var t = 1;

    // Climb #1: 24s climb (+6.0m @ +8.3% grade)
    for (var u1 = 0; u1 < 24; u1++) {
        dist += 3.0f;
        alt += 0.25f;
        eng.onActiveSecondTick(172, 172, true, alt, dist, 3.0f, t, t * 1000);
        t += 1;
    }
    Test.assertEqual(eng.calState(), IntervalEngine.CAL_CLIMBING);
    Test.assertEqual(eng.attemptedClimbs(), 1);

    // Descent #1: 27s jog down (-6.0m) — specifically exercises the 27s descent duration that previously
    // primed mFlatCruiseSec to 12 and wiped mValleyAltM right as Climb #2 began!
    for (var d1 = 0; d1 < 27; d1++) {
        dist += 2.4f;
        alt -= 0.222f;
        eng.onActiveSecondTick(144, 144, true, alt, dist, 2.4f, t, t * 1000);
        t += 1;
    }
    Test.assertEqual(eng.calState(), IntervalEngine.CAL_DESCENT);

    // Immediate V-turnaround at bottom into Climb #2 (+0.26 m/s @ 3.2 m/s = +8.1% grade):
    // MUST fire CUE_CLIMB_START within <= 4 seconds of turning around!
    var detectedAtSec = -1;
    for (var u2 = 1; u2 <= 6; u2++) {
        dist += 3.2f;
        alt += 0.26f;
        var c2 = eng.onActiveSecondTick(156 + u2 * 2, 156 + u2 * 2, true, alt, dist, 3.2f, t, t * 1000);
        t += 1;
        if (c2 == IntervalAudio.CUE_CLIMB_START) {
            detectedAtSec = u2;
            break;
        }
    }
    Test.assert(detectedAtSec >= 2 && detectedAtSec <= 4);
    Test.assertEqual(eng.calState(), IntervalEngine.CAL_CLIMBING);
    Test.assertEqual(eng.attemptedClimbs(), 2);
    return true;
}
