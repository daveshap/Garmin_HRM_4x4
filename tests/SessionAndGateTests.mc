import Toybox.Application;
import Toybox.Lang;
import Toybox.Position;
import Toybox.System;
import Toybox.Test;

// Unit tests for FourByFourSession, FourByFourDelegate & HrmManager:
//   - Strict Dual Pre-Start Gate (all 4 truth-table cases + Save -> returnToLobby reset!)
//   - Pause/Resume stale-HR purge + Discard rollback of unconfirmed Hill Cal
//   - FR965 SWIPE_RIGHT isolation (onBack NEVER pauses active runs) + time-bounded drag suppression
//   - Burn-in-safe 48s Max-Awake cap (Standard default, DISPLAY_OFF recovery without auto-wake!)
//   - Onboard OHR suppression + symmetric sanitizer + stale HR expiry + HrmManager active drop/recover

(:test)
function testDualGateSaveAndReturnToLobbyReset(logger as Test.Logger) as Boolean {
    var sess = new FourByFourSession();
    var nowMs = System.getTimer();

    // 1. Neither HRM nor GPS -> blocked
    Test.assert(!sess.canStartFromLobby());
    Test.assert(!sess.requestStartFromLobby());

    // 2. GPS locked, HRM disconnected -> MUST block!
    sess.setGpsQualityForTest(Position.QUALITY_GOOD);
    Test.assert(sess.isGpsLocked());
    Test.assert(!sess.hrm.isConnected());
    Test.assert(!sess.canStartFromLobby());
    Test.assert(!sess.requestStartFromLobby());

    // 3. HRM locked, GPS lost -> MUST block!
    sess.setGpsQualityForTest(Position.QUALITY_NOT_AVAILABLE);
    sess.hrm.onExternalHrPacket(74, "BLE", 0, nowMs);
    Test.assert(sess.hrm.isConnected());
    Test.assert(!sess.canStartFromLobby());
    Test.assert(!sess.requestStartFromLobby());

    // 4. Both HRM + GPS locked -> start succeeds!
    sess.setGpsQualityForTest(Position.QUALITY_GOOD);
    Test.assert(sess.requestStartFromLobby());
    Test.assertEqual(sess.phase(), FourByFourSession.PHASE_ACTIVE);

    // 5. Save shuts down ALL runtime hardware AND returnToLobby MUST NOT inherit stale GPS/HRM lock!
    sess.saveSession();
    Test.assertEqual(sess.phase(), FourByFourSession.PHASE_SAVED);
    Test.assert(!sess.areRuntimeServicesActive());
    Test.assert(!sess.isGpsHardwareEnabled());
    Test.assert(!sess.hrm.isRadioActive());
    Test.assert(!sess.isGpsLocked());
    Test.assert(!sess.hrm.isConnected());

    sess.returnToLobby();
    Test.assertEqual(sess.phase(), FourByFourSession.PHASE_LOBBY);
    Test.assert(!sess.hrm.isConnected());
    Test.assert(!sess.canStartFromLobby());

    sess.stopAppServices();
    return true;
}

(:test)
function testSwipeRightNeverPausesAndSlowDragNeverEatsButtons(logger as Test.Logger) as Boolean {
    var sess = new FourByFourSession();
    var nowMs = System.getTimer();
    sess.hrm.onExternalHrPacket(72, "ANT+", 4242, nowMs);
    sess.setGpsQualityForTest(Position.QUALITY_USABLE);
    Test.assert(sess.requestStartFromLobby());
    Test.assertEqual(sess.page(), FourByFourSession.PAGE_COCKPIT);

    var del = new FourByFourDelegate(sess);

    // 1. Touchscreen SWIPE_RIGHT (onBack without physical KEY_ESC) turns page back WITHOUT pausing!
    var swipeAt = System.getTimer();
    Test.assert(del.simulateTouchSwipeRightForTest(swipeAt));
    Test.assertEqual(sess.phase(), FourByFourSession.PHASE_ACTIVE);
    Test.assertEqual(sess.page(), FourByFourSession.PAGE_RUN_ELEV);

    // 2. Rapid duplicate touch inside 450ms cooldown is ignored
    del.handleTouchTurn(1, swipeAt + 200);
    Test.assertEqual(sess.page(), FourByFourSession.PAGE_RUN_ELEV);

    // 3. Slow drag followed 2s later by physical DOWN button MUST advance page (no sticky boolean eating key!)
    del.simulateSlowDragThenPhysicalKeyForTest(swipeAt + 2000);
    Test.assertEqual(sess.page(), FourByFourSession.PAGE_COCKPIT);
    Test.assert(del.onNextPage());
    Test.assertEqual(sess.page(), FourByFourSession.PAGE_HR_TREND);

    sess.discardSession();
    sess.stopAppServices();
    return true;
}

(:test)
function testPauseResumeStaleHrPurgeAndKeepAwakeNoDeadlock(logger as Test.Logger) as Boolean {
    Application.Storage.deleteValue("f4x4KeepAwake");
    Application.Storage.deleteValue("f4x4Mode");
    var sess = new FourByFourSession();
    var nowMs = System.getTimer();

    // Outdoor running default MUST be Standard (false)
    Test.assert(!sess.keepAwakeEnabled());
    sess.toggleKeepAwake();
    Test.assert(sess.keepAwakeEnabled());

    sess.hrm.onExternalHrPacket(172, "BLE", 0, nowMs);
    sess.setSystemHrSampleForTest(172, nowMs);
    sess.setGpsQualityForTest(Position.QUALITY_GOOD);
    Test.assert(sess.requestStartFromLobby());

    // Enter WORK_RUNNING via 4s running stride above workLowBpm, Pause, drop HR to 110 BPM -> warns below zone;
    // Pause again and lose HR completely -> Resume freezes in ST_WORK_FROZEN!
    var workHr = sess.engine.workLowBpm() + 5;
    for (var st = 0; st < 4; st++) {
        sess.engine.onActiveSecondTick(workHr, workHr, true, 100.0f, 10.0f + st.toFloat() * 3.5f, 3.5f, 1 + st, nowMs + (1 + st) * 1000);
    }
    Test.assertEqual(sess.engine.state(), IntervalEngine.ST_WORK_RUNNING);
    Test.assert(sess.engine.hasReachedZoneThisRep());

    sess.pauseSession();
    Test.assertEqual(sess.phase(), FourByFourSession.PHASE_PAUSED);
    sess.setSystemHrSampleForTest(110, System.getTimer());
    sess.hrm.onExternalHrPacket(110, "BLE", 0, System.getTimer());
    sess.resumeSession();
    Test.assertEqual(sess.phase(), FourByFourSession.PHASE_ACTIVE);
    Test.assertEqual(sess.engine.state(), IntervalEngine.ST_WORK_RUNNING);
    Test.assert(sess.engine.isBelowWorkWarnActive());

    sess.pauseSession();
    sess.setSystemHrSampleForTest(null, null);
    sess.hrm.stopListening();
    sess.resumeSession();
    Test.assertEqual(sess.engine.state(), IntervalEngine.ST_WORK_FROZEN);
    sess.hrm.onExternalHrPacket(workHr, "BLE", 0, System.getTimer());

    // Keep-Awake: 48s cap -> cooldown -> DISPLAY_OFF rest MUST NOT auto-wake, MUST unlock on wrist raise!
    var t0 = System.getTimer() + 10000;
    sess.notifyUserInteraction(t0);
    var p0 = sess.backlightPulseCountForTest();
    Test.assert(p0 >= 1);
    sess.manageScreenKeepAwake(t0 + 49000, FourByFourSession.DISPLAY_HIGH_POWER, FourByFourSession.DISPLAY_HIGH_POWER);
    Test.assert(sess.isKeepAwakeCoolingDownForTest());

    var pBeforeOff = sess.backlightPulseCountForTest();
    sess.manageScreenKeepAwake(t0 + 50000, FourByFourSession.DISPLAY_OFF, FourByFourSession.DISPLAY_HIGH_POWER);
    sess.manageScreenKeepAwake(t0 + 57000, FourByFourSession.DISPLAY_OFF, FourByFourSession.DISPLAY_OFF);
    Test.assertEqual(sess.backlightPulseCountForTest(), pBeforeOff); // Zero arm-down auto-wake!

    // Wrist raise after >2s rest in DISPLAY_OFF MUST break cooldown cleanly (no deadlock!)
    sess.manageScreenKeepAwake(t0 + 58000, FourByFourSession.DISPLAY_HIGH_POWER, FourByFourSession.DISPLAY_OFF);
    Test.assert(!sess.isKeepAwakeCoolingDownForTest());
    Test.assert(sess.backlightPulseCountForTest() > pBeforeOff);

    // Restore clean storage default
    sess.toggleKeepAwake();
    sess.discardSession();
    sess.stopAppServices();
    return true;
}

(:test)
function testHrmActiveDropReconnectAndSanitizerExpiry(logger as Test.Logger) as Boolean {
    var sess = new FourByFourSession();
    sess.startAppServices();
    var t0 = System.getTimer();

    // 1. Stale mSystemHr (>6s old) expires cleanly to null
    sess.setSystemHrSampleForTest(169, t0 - 8000);
    Test.assert(sess.effectiveHeartRateAt(t0) == null);

    // 2. Sanitizer rejects isolated 1s upward spike (76 -> 136) AND isolated 1s downward dropout (175 -> 95)
    sess.setSystemHrSampleForTest(null, null);
    Test.assert(sess.acceptSanitizedSystemHr(76, t0 + 10000));
    Test.assert(!sess.acceptSanitizedSystemHr(136, t0 + 11000));
    Test.assertEqual(sess.effectiveHeartRateAt(t0 + 11000), 76);

    sess.setSystemHrSampleForTest(175, t0 + 20000);
    Test.assert(!sess.acceptSanitizedSystemHr(95, t0 + 21000));
    Test.assertEqual(sess.effectiveHeartRateAt(t0 + 21000), 175);

    // 3. HrmManager active-session drop -> EVT_DROPPED -> 2-packet confirmation recovery -> EVT_RECONNECTED
    //    Also tests 32-bit negative System.getTimer() uptime (>24.85d)!
    var negT = -800000000;
    var hrm = new HrmManager();
    hrm.onExternalHrPacket(164, "ANT+", 7777, negT);
    Test.assert(hrm.isConnected());
    hrm.onSecondTickWithHr(negT + 1000, true, 166);
    Test.assert(hrm.isConnected());

    // Stream dies > 6.5s -> drops and queues EVT_DROPPED
    hrm.onSecondTickWithHr(negT + 9000, true, null);
    Test.assertEqual(hrm.state(), HrmManager.STATE_DROPPED);
    Test.assertEqual(hrm.consumeHrmEvent(), HrmManager.EVT_DROPPED);

    // Active recovery requires 2 packets >= 600ms apart
    hrm.onExternalHrPacket(168, "ANT+", 7777, negT + 11000);
    Test.assert(!hrm.isConnected());
    hrm.onExternalHrPacket(170, "ANT+", 7777, negT + 11900);
    Test.assert(hrm.isConnected());
    Test.assertEqual(hrm.consumeHrmEvent(), HrmManager.EVT_RECONNECTED);

    sess.stopAppServices();
    return true;
}

(:test)
function testHillCalibrationSavesAsRunningActivityAndRestoresStorage(logger as Test.Logger) as Boolean {
    var sess = new FourByFourSession();
    var origMode = sess.mode();
    while (sess.mode() != IntervalEngine.MODE_HILL_CAL) {
        sess.stepMode(1);
    }
    Test.assertEqual(sess.mode(), IntervalEngine.MODE_HILL_CAL);

    var nowMs = System.getTimer();
    sess.hrm.onExternalHrPacket(74, "BLE", 0, nowMs);
    sess.setGpsQualityForTest(Position.QUALITY_GOOD);
    Test.assert(sess.requestStartFromLobby());
    Test.assertEqual(sess.phase(), FourByFourSession.PHASE_ACTIVE);

    sess.saveSession();
    Test.assertEqual(sess.phase(), FourByFourSession.PHASE_SAVED);
    var sum = sess.savedSummary();
    Test.assertEqual(sum[:mode] as Number, IntervalEngine.MODE_HILL_CAL);
    Test.assert(!sess.areRuntimeServicesActive());
    Test.assert(!sess.isGpsHardwareEnabled());

    // Restore original mode preference in simulator storage
    sess.returnToLobby();
    while (sess.mode() != origMode) {
        sess.stepMode(1);
    }
    sess.stopAppServices();
    return true;
}

(:test)
function testBinaryMaxHrChoiceSupportsDownwardAndUpwardRecalibration(logger as Test.Logger) as Boolean {
    var sess = new FourByFourSession();
    var origMax = sess.maxHr();
    var origCal = sess.isCalibratedMaxHr();
    var origMode = sess.mode();

    // Seed calibrated Max HR = 177, switch to HILL MAX HR mode
    sess.saveCalibratedMaxHr(177);
    while (sess.mode() != IntervalEngine.MODE_HILL_CAL) {
        sess.stepMode(1);
    }

    var nowMs = System.getTimer();
    sess.hrm.onExternalHrPacket(174, "BLE", 0, nowMs);
    sess.setGpsQualityForTest(Position.QUALITY_GOOD);
    Test.assert(sess.requestStartFromLobby());

    // Run 20s hill sustaining 174 BPM (< 177!)
    for (var s = 0; s < 20; s++) {
        sess.engine.onActiveSecondTick(174, 174, true, 100.0f + s.toFloat() * 0.3f, s.toFloat() * 3.0f, 3.0f, 1 + s, nowMs + s * 1000);
    }
    sess.saveSession();

    // Must NOT silently overwrite 177; must present binary choice 177 -> 174!
    Test.assertEqual(sess.maxHr(), 177);
    Test.assert(sess.isSummaryMaxChoicePending());
    Test.assertEqual(sess.pendingSummaryMaxHr(), 174);

    // Accepting choice ("SET MAX 174") updates calibrated Max HR downward to 174!
    Test.assert(sess.resolveSummaryMaxHrChoice(true));
    Test.assert(!sess.isSummaryMaxChoicePending());
    Test.assertEqual(sess.maxHr(), 174);

    // Restore original simulator state cleanly
    sess.returnToLobby();
    if (origCal) {
        sess.saveCalibratedMaxHr(origMax);
    } else {
        sess.resetMaxHrToWatch();
    }
    while (sess.mode() != origMode) {
        sess.stepMode(1);
    }
    sess.stopAppServices();
    return true;
}

(:test)
function testStaminaEngineDfaAlpha1AndFourPageNavigation(logger as Test.Logger) as Boolean {
    var sess = new FourByFourSession();
    Test.assertEqual(FourByFourSession.PAGE_COUNT, 4);
    Test.assertEqual(FourByFourSession.PAGE_STAMINA, 2);
    Test.assertEqual(FourByFourSession.PAGE_RUN_ELEV, 3);

    var se = sess.stamina;
    se.reset();
    var nowMs = 15000;

    // 1. Warmup < 60 clean beats -> STAM_SYNCING, dfaAlpha1 == null, staminaPct == null
    for (var w = 0; w < 25; w++) {
        nowMs += 600;
        se.ingestRawRr(600 + ((w % 2 == 0) ? 10 : -10), nowMs);
    }
    se.onSecondTick(nowMs, true, true, 22);
    Test.assert(se.dfaAlpha1() == null);
    Test.assert(se.staminaPct() == null);
    Test.assertEqual(se.staminaState(), StaminaEngine.STAM_SYNCING);

    // 2. Recovery / Cruise (120 correlated beats + 20 br/min) -> alpha1 >= 0.80, STAM_CRUISE
    se.reset();
    nowMs = 30000;
    var seed = 24681;
    var ar = 0.0f;
    for (var i = 0; i < 120; i++) {
        seed = ((seed * 1103515245) + 12345) & 0x7FFFFFFF;
        var n = (((seed % 1000).toFloat() / 500.0f) - 1.0f) * 22.0f;
        ar = 0.68f * ar + n;
        var rr = 650 + Fmt.round(ar);
        nowMs += rr;
        se.ingestRawRr(rr, nowMs);
    }
    for (var c = 0; c < 6; c++) {
        nowMs += 1000;
        se.onSecondTick(nowMs, true, true, 20);
    }
    Test.assert(se.dfaAlpha1() != null);
    Test.assert((se.dfaAlpha1() as Float) >= 0.80f);
    Test.assert((se.staminaPct() as Number) >= 70);
    Test.assertEqual(se.staminaState(), StaminaEngine.STAM_CRUISE);

    // 3. Hard 4x4 redline push (anti-correlated R-R + 50 br/min on steep HR ramp) -> alpha1 < 0.50, STAM_WALL
    se.reset();
    nowMs = 300000;
    var ac = 0.0f;
    for (var k = 0; k < 360; k++) {
        seed = ((seed * 1103515245) + 12345) & 0x7FFFFFFF;
        var wn = (((seed % 1000).toFloat() / 500.0f) - 1.0f) * 10.0f;
        ac = -0.50f * ac + wn;
        var rrHi = (490 - ((k * 160) / 360)) + Fmt.round(ac);
        nowMs += rrHi;
        se.ingestRawRr(rrHi, nowMs);
    }
    for (var tw = 0; tw < 8; tw++) {
        nowMs += 1000;
        se.onSecondTick(nowMs, true, true, 50);
    }
    Test.assert(se.dfaAlpha1() != null);
    Test.assert((se.dfaAlpha1() as Float) < 0.50f);
    Test.assertEqual(se.staminaState(), StaminaEngine.STAM_WALL);
    Test.assert((se.staminaPct() as Number) <= 22);

    // 4. Strap disconnect blanks telemetry immediately
    se.onSecondTick(nowMs + 1000, true, false, 50);
    Test.assert(se.dfaAlpha1() == null);
    Test.assert(se.staminaPct() == null);
    Test.assertEqual(se.staminaState(), StaminaEngine.STAM_NO_STRAP);

    sess.stopAppServices();
    return true;
}
