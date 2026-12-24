import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Math;
import Toybox.System;
import Toybox.WatchUi;

// High-Legibility Fighter-Pilot Avionics 454x454 AMOLED Renderer for Forerunner 965.
//
// Strict Running-Legibility Invariants (from Walk/Hike FR965 field logs):
//   - Oversized RobotoCondensedBold scale (128px / 104px / 76px / 60px / 44px / 34px / 26px Bold hard floor).
//   - ZERO microscopic fonts (< 26px) and ZERO FONT_XTINY anywhere in the app.
//   - Outer-bezel perimeter progress gauge (R = 220, penW = 10) unlocks the full 454x454 face for
//     massive center heroes and wide 2-column telemetry splits (never cramped 3-column tiny decks).
class FourByFourView extends WatchUi.View {
    private const CX = 227;
    private const ICON_W = 26;

    private var mSession as FourByFourSession;

    private var fB128 as Graphics.FontType;
    private var fB104 as Graphics.FontType;
    private var fB76  as Graphics.FontType;
    private var fB60  as Graphics.FontType;
    private var fB44  as Graphics.FontType;
    private var fB34  as Graphics.FontType;
    private var fB26  as Graphics.FontType;
    private var fIcons as Graphics.FontType;

    // Pre-allocated single-pass plot vertex buffers (smooth 5-point binomial curves, zero per-frame alloc)
    private var mPlotX as Array<Number>;
    private var mPlotY as Array<Number>;

    public function initialize(session as FourByFourSession) {
        View.initialize();
        mSession = session;

        fB128 = loadBoldFont(128, Graphics.FONT_NUMBER_THAI_HOT);
        fB104 = loadBoldFont(104, Graphics.FONT_NUMBER_HOT);
        fB76  = loadBoldFont(76,  Graphics.FONT_NUMBER_MEDIUM);
        fB60  = loadBoldFont(60,  Graphics.FONT_NUMBER_MILD);
        fB44  = loadBoldFont(44,  Graphics.FONT_LARGE);
        fB34  = loadBoldFont(34,  Graphics.FONT_MEDIUM);
        fB26  = loadBoldFont(26,  Graphics.FONT_SMALL);
        fIcons = WatchUi.loadResource(Rez.Fonts.F_icons24) as Graphics.FontType;

        mPlotX = new Array<Number>[FullSeriesBuffer.CAPACITY];
        mPlotY = new Array<Number>[FullSeriesBuffer.CAPACITY];
        for (var i = 0; i < FullSeriesBuffer.CAPACITY; i++) {
            mPlotX[i] = -1;
            mPlotY[i] = -1;
        }
    }

    private function loadBoldFont(px as Number, fallback as Graphics.FontDefinition) as Graphics.FontType {
        if (Graphics has :getVectorFont) {
            try {
                var opts = {
                    :face => ["RobotoCondensedBold", "RobotoBold", "BionicBold"],
                    :size => px
                } as Dictionary;
                var vf = Graphics.getVectorFont(opts);
                if (vf != null) {
                    return vf as Graphics.FontType;
                }
            } catch (e) {
            }
        }
        return fallback;
    }

    private function fitHeroFont(dc as Dc, txt as String, maxPx as Number) as Graphics.FontType {
        if (dc.getTextWidthInPixels(txt, fB128) <= maxPx) {
            return fB128;
        }
        return fB104;
    }

    private function fitSplitFont(dc as Dc, txt as String, maxPx as Number) as Graphics.FontType {
        if (dc.getTextWidthInPixels(txt, fB76) <= maxPx) {
            return fB76;
        }
        if (dc.getTextWidthInPixels(txt, fB60) <= maxPx) {
            return fB60;
        }
        return fB44;
    }

    private function fitBannerFont(dc as Dc, txt as String, maxPx as Number) as Graphics.FontType {
        if (dc.getTextWidthInPixels(txt, fB44) <= maxPx) {
            return fB44;
        }
        if (dc.getTextWidthInPixels(txt, fB34) <= maxPx) {
            return fB34;
        }
        return fB26;
    }

    private function drawHDivider(dc as Dc, y as Number, halfSpan as Number) as Void {
        dc.setPenWidth(2);
        dc.setColor(Pal.HAIRLINE, Graphics.COLOR_TRANSPARENT);
        dc.drawLine(CX - halfSpan, y, CX + halfSpan, y);
        dc.setPenWidth(1);
    }

    private function drawVDivider(dc as Dc, x as Number, y1 as Number, y2 as Number) as Void {
        dc.setPenWidth(2);
        dc.setColor(Pal.HAIRLINE, Graphics.COLOR_TRANSPARENT);
        dc.drawLine(x, y1, x, y2);
        dc.setPenWidth(1);
    }

    public function onUpdate(dc as Dc) as Void {
        var dispMode = mSession.displayMode();
        if (dispMode == FourByFourSession.DISPLAY_OFF) {
            return;
        }
        if (dispMode == FourByFourSession.DISPLAY_LOW_POWER) {
            drawLowPowerAod(dc);
            return;
        }

        if (dc has :setAntiAlias) {
            dc.setAntiAlias(true);
        }
        dc.setColor(Pal.BG, Pal.BG);
        dc.clear();

        var ph = mSession.phase();
        var nowMs = System.getTimer();
        if (ph == FourByFourSession.PHASE_LOBBY) {
            drawLobby(dc, nowMs);
        } else if (ph == FourByFourSession.PHASE_SAVED) {
            drawSavedSummary(dc);
        } else {
            var pg = mSession.page();
            if (pg == FourByFourSession.PAGE_COCKPIT) {
                drawCockpitPage(dc);
            } else if (pg == FourByFourSession.PAGE_HR_TREND) {
                drawHrBandPage(dc);
            } else {
                drawRunElevPage(dc);
            }
        }
    }

    // --- Burn-In-Safe ~60% Luminance Orbiting AOD (Oversized 104px/34px Readout) ---

    public function drawLowPowerAod(dc as Dc) as Void {
        if (dc has :setAntiAlias) {
            dc.setAntiAlias(false);
        }
        dc.setColor(Pal.BG, Pal.BG);
        dc.clear();

        var nowMs = System.getTimer();
        var orbitStep = ((nowMs & 0x7FFFFFFF) / 15000) % 4;
        var ox = (orbitStep == 0 || orbitStep == 3) ? -3 : 3;
        var oy = (orbitStep < 2) ? -3 : 3;

        var ph = mSession.phase();
        if (ph == FourByFourSession.PHASE_SAVED) {
            var sum = mSession.savedSummary();
            var isCal = (sumInt(sum, :mode, 0) == IntervalEngine.MODE_HILL_CAL);
            var autoSaved = sumBool(sum, :calAutoApplied, false);
            var title = isCal ? (autoSaved ? "MAX HR SAVED" : "HILL SAVED") : "4x4 SAVED";
            dc.setColor((!isCal || autoSaved) ? Pal.AOD_GREEN : Pal.AOD_AMBER, Graphics.COLOR_TRANSPARENT);
            dc.drawText(CX + ox, 134 + oy, fB34, title, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

            var calMax = sumInt(sum, :calMaxHr, 0);
            var pk3 = sumInt(sum, :peak3sHr, 0);
            var bestBpm = (calMax > 0) ? calMax : pk3;
            var valTxt = isCal
                ? ((bestBpm > 0) ? bestBpm.toString() : "--")
                : Fmt.timerMS(sumInt(sum, :zoneWorkSec, 0));
            dc.setColor(Pal.AOD_INK, Graphics.COLOR_TRANSPARENT);
            dc.drawText(CX + ox, 224 + oy, fB104, valTxt, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
            return;
        }

        var eng = mSession.engine;
        var hr = mSession.effectiveHeartRateAt(nowMs);
        var topTxt = "WAIT HRM+GPS";
        var topCol = Pal.AOD_AMBER;
        var heroTxt = "--";

        if (ph == FourByFourSession.PHASE_LOBBY) {
            topTxt = mSession.canStartFromLobby() ? "READY" : "WAIT HRM+GPS";
            topCol = mSession.canStartFromLobby() ? Pal.AOD_GREEN : Pal.AOD_AMBER;
            heroTxt = (hr != null) ? (hr as Number).toString() : "--";
        } else if (ph == FourByFourSession.PHASE_PAUSED) {
            topTxt = "PAUSED";
            topCol = Pal.AOD_AMBER;
            heroTxt = Fmt.timerMS(mSession.activeSeconds());
        } else if (mSession.mode() == IntervalEngine.MODE_HILL_CAL) {
            var cst = eng.calState();
            if (cst == IntervalEngine.CAL_ASCENDING) {
                topTxt = "ASCEND #" + eng.attemptedClimbs().toString();
                topCol = Pal.AOD_RED;
            } else if (cst == IntervalEngine.CAL_TOP) {
                topTxt = "AT THE TOP";
                topCol = Pal.AOD_GREEN;
            } else if (cst == IntervalEngine.CAL_DESCENDING) {
                topTxt = "DESCENDING";
                topCol = Pal.AOD_CYAN;
            } else {
                topTxt = "AT BOTTOM";
                topCol = Pal.AOD_AMBER;
            }
            heroTxt = (hr != null) ? (hr as Number).toString() : "--";
        } else {
            var st = eng.state();
            if (st == IntervalEngine.ST_COMPLETE) {
                topTxt = "4x4 DONE";
                topCol = Pal.AOD_GREEN;
                heroTxt = Fmt.timerMS(mSession.activeSeconds());
            } else if (st == IntervalEngine.ST_WORK_RUNNING) {
                topTxt = eng.isTooHighActive() ? ("R" + eng.rep().toString() + " · HIGH") : ("R" + eng.rep().toString() + "/4 · WORK");
                topCol = eng.isTooHighActive() ? Pal.AOD_RED : Pal.AOD_GREEN;
                heroTxt = Fmt.timerMS(eng.workRemainingSec());
            } else if (st == IntervalEngine.ST_WORK_FROZEN) {
                topTxt = eng.isHrLostActive() ? "NO HRM" : ("R" + eng.rep().toString() + " · LOW");
                topCol = eng.isHrLostActive() ? Pal.AOD_RED : Pal.AOD_AMBER;
                heroTxt = Fmt.timerMS(eng.workRemainingSec());
            } else if (st == IntervalEngine.ST_REST) {
                topTxt = eng.isTooLowRestActive() ? "JOG UP" : ("R" + eng.rep().toString() + "/4 · REST");
                topCol = eng.isTooLowRestActive() ? Pal.AOD_AMBER : Pal.AOD_CYAN;
                heroTxt = Fmt.timerMS(eng.restRemainingSec());
            } else {
                topTxt = "R" + eng.rep().toString() + " · RAMP";
                topCol = Pal.AOD_AMBER;
                heroTxt = Fmt.timerMS(eng.workRemainingSec());
            }
        }

        dc.setColor(topCol, Graphics.COLOR_TRANSPARENT);
        dc.drawText(CX + ox, 122 + oy, fB34, topTxt, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        dc.setColor(Pal.AOD_INK, Graphics.COLOR_TRANSPARENT);
        dc.drawText(CX + ox, 214 + oy, fB104, heroTxt, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        var foot = ((hr != null) ? ((hr as Number).toString() + " BPM") : "-- BPM")
            + " · " + Fmt.timerMS(mSession.activeSeconds());
        dc.setColor(Pal.AOD_SUB, Graphics.COLOR_TRANSPARENT);
        dc.drawText(CX + ox, 314 + oy, fB26, foot, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
    }

    // --- Pre-Start Lobby (Big Bold Tiles, Clean 2-Line Mode Card, Giant Start Button) ---

    private function drawLobby(dc as Dc, nowMs as Number) as Void {
        var hrm = mSession.hrm;
        var hrmOk = hrm.isConnected();
        var hrmState = hrm.state();
        var gpsOk = mSession.isGpsLocked();
        var gateWarn = mSession.isGateWarningActive();
        var lobbyHr = mSession.effectiveHeartRateAt(nowMs);

        var strapVal = "WAIT";
        if (hrmOk) {
            strapVal = (lobbyHr != null) ? (lobbyHr as Number).toString() : "OK";
        } else if (hrmState == HrmManager.STATE_RECONNECTING) {
            strapVal = hrm.reconnectSecondsLeft(nowMs).toString() + "S";
        } else if (hrmState == HrmManager.STATE_DROPPED) {
            strapVal = "TAP";
        }

        // 1. Dual Top Lock Tiles: Left = HRM (x=82..222), Right = GPS (x=232..372), y=46..134 (h=88)
        drawLobbySensorTile(
            dc, 82, 46, 140, 88,
            "C",
            "HRM",
            strapVal,
            hrmOk ? Pal.ZONE_OK : ((gateWarn || hrmState == HrmManager.STATE_DROPPED) ? Pal.HIGH_RED : Pal.WARN_AMB),
            hrmOk
        );
        drawLobbySensorTile(
            dc, 232, 46, 140, 88,
            "S",
            "GPS",
            gpsOk ? "READY" : "WAIT",
            gpsOk ? Pal.ZONE_OK : (gateWarn ? Pal.HIGH_RED : Pal.WARN_AMB),
            gpsOk
        );

        // 2. Clean 2-Line Mode Card: x=46..408 (w=362), y=144..258 (h=114, r=22)
        var mode = mSession.mode();
        var isHill = (mode == IntervalEngine.MODE_HILL_CAL);
        var cardAccent = isHill ? Pal.REST_CYAN : Pal.ZONE_OK;

        dc.setColor(Pal.CARD, Pal.CARD);
        dc.fillRoundedRectangle(46, 144, 362, 114, 22);
        dc.setPenWidth(2);
        dc.setColor(cardAccent, Graphics.COLOR_TRANSPARENT);
        dc.drawRoundedRectangle(46, 144, 362, 114, 22);

        dc.setColor(Pal.SUB, Graphics.COLOR_TRANSPARENT);
        dc.drawText(66, 201, fB44, "<", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        dc.drawText(388, 201, fB44, ">", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        var modeTitle = isHill ? "HILL MAX HR" : "NORWEGIAN 4x4";
        var modeSub = isHill
            ? "AUTO HILL LAPS"
            : (mSession.engine.workLowBpm().toString() + "-" + mSession.engine.workHighBpm().toString() + " BPM");

        dc.setColor(Pal.INK, Graphics.COLOR_TRANSPARENT);
        dc.drawText(CX, 178, fitBannerFont(dc, modeTitle, 290), modeTitle, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        dc.setColor(cardAccent, Graphics.COLOR_TRANSPARENT);
        dc.drawText(CX, 226, fB34, modeSub, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        // 3. Two Bold Quick-Tap Option Pills: y=268..318 (h=50)
        var maxLabel = "MAX " + mSession.maxHr().toString();
        drawLobbyPill(dc, 64, 268, 158, 50, maxLabel, mSession.isCalibratedMaxHr() ? Pal.ZONE_OK : Pal.INK);

        var am = mSession.audioMode();
        var toneTxt = (am == IntervalAudio.AUDIO_VIBE_ONLY) ? "VIBE ONLY" : ((am == IntervalAudio.AUDIO_SYSTEM) ? "BT AUDIO" : "TONES ON");
        var toneCol = (am == IntervalAudio.AUDIO_VIBE_ONLY) ? Pal.WARN_AMB : Pal.REST_CYAN;
        drawLobbyPill(dc, 232, 268, 158, 50, toneTxt, toneCol);

        // 4. Big Primary Start CTA Pill: x=89..365 (w=276), y=328..404 (h=76, r=38)
        var ready = hrmOk && gpsOk;
        var ctaText = isHill ? "START HILL" : "START 4x4";
        if (ready) {
            dc.setColor(Pal.ZONE_OK, Pal.ZONE_OK);
            dc.fillRoundedRectangle(89, 328, 276, 76, 38);
            dc.setColor(Pal.BG, Graphics.COLOR_TRANSPARENT);
        } else {
            if (!hrmOk && !gpsOk) {
                ctaText = "WAIT HRM+GPS";
            } else if (!hrmOk) {
                ctaText = "WAIT HRM";
            } else {
                ctaText = "WAIT GPS";
            }
            var blkCol = (gateWarn || !hrmOk) ? Pal.HIGH_RED : Pal.WARN_AMB;
            dc.setColor(Pal.CARD_HI, Pal.CARD_HI);
            dc.fillRoundedRectangle(89, 328, 276, 76, 38);
            dc.setPenWidth(3);
            dc.setColor(blkCol, Graphics.COLOR_TRANSPARENT);
            dc.drawRoundedRectangle(89, 328, 276, 76, 38);
            dc.setColor(blkCol, Graphics.COLOR_TRANSPARENT);
        }
        dc.drawText(CX, 366, fitBannerFont(dc, ctaText, 240), ctaText, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
    }

    private function drawLobbySensorTile(
        dc as Dc,
        x as Number,
        y as Number,
        w as Number,
        h as Number,
        glyph as String,
        title as String,
        status as String,
        accent as Number,
        locked as Boolean
    ) as Void {
        dc.setColor(Pal.CARD, Pal.CARD);
        dc.fillRoundedRectangle(x, y, w, h, 20);
        dc.setPenWidth(locked ? 3 : 2);
        dc.setColor(accent, Graphics.COLOR_TRANSPARENT);
        dc.drawRoundedRectangle(x, y, w, h, 20);

        var tcx = x + w / 2;
        var titleW = dc.getTextWidthInPixels(title, fB26);
        var startX = tcx - ((ICON_W + 4 + titleW) / 2);
        dc.setColor(accent, Graphics.COLOR_TRANSPARENT);
        dc.drawText(startX + (ICON_W / 2), y + 24, fIcons, glyph, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        dc.setColor(Pal.SUB, Graphics.COLOR_TRANSPARENT);
        dc.drawText(startX + ICON_W + 4, y + 24, fB26, title, Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);

        var valFont = (dc.getTextWidthInPixels(status, fB44) <= (w - 20)) ? fB44 : fB34;
        dc.setColor(locked ? Pal.INK : accent, Graphics.COLOR_TRANSPARENT);
        dc.drawText(tcx, y + 61, valFont, status, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
    }

    private function drawLobbyPill(
        dc as Dc,
        x as Number,
        y as Number,
        w as Number,
        h as Number,
        txt as String,
        col as Number
    ) as Void {
        dc.setColor(Pal.CARD_HI, Pal.CARD_HI);
        dc.fillRoundedRectangle(x, y, w, h, 20);
        dc.setPenWidth(2);
        dc.setColor(Pal.HAIRLINE, Graphics.COLOR_TRANSPARENT);
        dc.drawRoundedRectangle(x, y, w, h, 20);
        dc.setColor(col, Graphics.COLOR_TRANSPARENT);
        dc.drawText(x + w / 2, y + h / 2, fB26, txt, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
    }

    // --- Shared Bold 26px Top Status Pills (y = 46..82, max radius 209.7px -> 8.3px clear of R=222 outer arc!) ---

    private function drawActiveHeader(dc as Dc, activePage as Number) as Void {
        for (var i = 0; i < FourByFourSession.PAGE_COUNT; i++) {
            var dx = CX + (i - 1) * 18;
            if (i == activePage) {
                dc.setColor(Pal.INK, Pal.INK);
                dc.fillCircle(dx, 25, 4);
            } else {
                dc.setColor(Pal.MUTED, Pal.MUTED);
                dc.fillCircle(dx, 25, 3);
            }
        }

        // Left Pill: [ HRM ] / [ SYNC ] / solid red [ NO HRM ] (x=108..222, y=46..82, w=114, h=36, r=18)
        var hrmOk = mSession.hrm.isConnected();
        var hrmReconn = (!hrmOk && mSession.hrm.state() == HrmManager.STATE_RECONNECTING);
        var hrmDropped = (!hrmOk && !hrmReconn);

        if (hrmDropped) {
            dc.setColor(Pal.HIGH_RED, Pal.HIGH_RED);
            dc.fillRoundedRectangle(108, 46, 114, 36, 18);
            dc.setColor(Pal.BG, Graphics.COLOR_TRANSPARENT);
            dc.drawText(165, 64, fB26, "NO HRM", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        } else if (hrmReconn) {
            dc.setColor(Pal.WARN_AMB, Pal.WARN_AMB);
            dc.fillRoundedRectangle(108, 46, 114, 36, 18);
            dc.setColor(Pal.BG, Graphics.COLOR_TRANSPARENT);
            dc.drawText(165, 64, fB26, "SYNC", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        } else {
            dc.setColor(Pal.CARD_HI, Pal.CARD_HI);
            dc.fillRoundedRectangle(108, 46, 114, 36, 18);
            dc.setPenWidth(2);
            dc.setColor(Pal.ZONE_OK, Graphics.COLOR_TRANSPARENT);
            dc.drawRoundedRectangle(108, 46, 114, 36, 18);

            var hw = dc.getTextWidthInPixels("HRM", fB26);
            var hx = 165 - ((ICON_W + 4 + hw) / 2);
            dc.setColor(Pal.ZONE_OK, Graphics.COLOR_TRANSPARENT);
            dc.drawText(hx + (ICON_W / 2), 64, fIcons, "C", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
            dc.drawText(hx + ICON_W + 4, 64, fB26, "HRM", Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);
        }

        // Right Pill: Solid Amber [ PAUSED ] when paused, else GPS status + bold run timer (x=232..346)
        if (mSession.phase() == FourByFourSession.PHASE_PAUSED) {
            dc.setColor(Pal.WARN_AMB, Pal.WARN_AMB);
            dc.fillRoundedRectangle(232, 46, 114, 36, 18);
            dc.setColor(Pal.BG, Graphics.COLOR_TRANSPARENT);
            dc.drawText(289, 64, fB26, "PAUSED", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        } else {
            var gpsOk = mSession.isGpsLocked();
            var gpsCol = gpsOk ? Pal.ZONE_OK : Pal.WARN_AMB;
            var clkTxt = Fmt.timerMS(mSession.activeSeconds());

            dc.setColor(Pal.CARD_HI, Pal.CARD_HI);
            dc.fillRoundedRectangle(232, 46, 114, 36, 18);
            dc.setPenWidth(2);
            dc.setColor(gpsCol, Graphics.COLOR_TRANSPARENT);
            dc.drawRoundedRectangle(232, 46, 114, 36, 18);

            var cw = dc.getTextWidthInPixels(clkTxt, fB26);
            if (ICON_W + 3 + cw <= 98) {
                var cx0 = 289 - ((ICON_W + 3 + cw) / 2);
                dc.setColor(gpsCol, Graphics.COLOR_TRANSPARENT);
                dc.drawText(cx0 + (ICON_W / 2), 64, fIcons, "S", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
                dc.setColor(Pal.INK, Graphics.COLOR_TRANSPARENT);
                dc.drawText(cx0 + ICON_W + 3, 64, fB26, clkTxt, Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);
            } else {
                dc.setColor(Pal.INK, Graphics.COLOR_TRANSPARENT);
                dc.drawText(289, 64, fB26, clkTxt, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
            }
        }
    }

    // --- Active Page 1/3: Full-Screen Outer-Perimeter Cockpit (128px Hero + 76px 2-Column Split) ---

    private function drawCockpitPage(dc as Dc) as Void {
        if (mSession.mode() == IntervalEngine.MODE_HILL_CAL) {
            drawHillCalCockpit(dc);
        } else {
            drawFourByFourCockpit(dc);
        }
        drawActiveHeader(dc, FourByFourSession.PAGE_COCKPIT);
    }

    private function drawFourByFourCockpit(dc as Dc) as Void {
        var eng = mSession.engine;
        var st = eng.state();
        var hr = mSession.effectiveHeartRate();
        var pct = eng.pctOfMax(hr);

        var ringCol = Pal.WARN_AMB;
        var heroCol = Pal.INK;
        var bannerTxt = "R" + eng.rep().toString() + "/4 · PUSH " + eng.workLowBpm().toString() + "+";
        var heroTxt = Fmt.timerMS(eng.workRemainingSec());
        var frac = 0.0f;

        if (st == IntervalEngine.ST_RAMP_UP) {
            ringCol = Pal.WARN_AMB;
            heroCol = Pal.WARN_AMB;
            var curHr = (hr != null) ? (hr as Number).toFloat() : 0.0f;
            var lo = eng.restLowBpm().toFloat();
            var hi = eng.workLowBpm().toFloat();
            frac = (hi > lo) ? Fmt.clampFloat((curHr - lo) / (hi - lo), 0.06f, 0.95f) : 0.15f;
        } else if (st == IntervalEngine.ST_WORK_RUNNING) {
            var elapsedW = IntervalEngine.WORK_DURATION_SEC - eng.workRemainingSec();
            frac = Fmt.clampFloat(elapsedW.toFloat() / IntervalEngine.WORK_DURATION_SEC.toFloat(), 0.03f, 1.0f);
            if (eng.isTooHighActive()) {
                ringCol = Pal.HIGH_RED;
                heroCol = Pal.HIGH_RED;
                bannerTxt = "R" + eng.rep().toString() + "/4 · EASE " + eng.workHighBpm().toString();
            } else {
                ringCol = Pal.ZONE_OK;
                heroCol = Pal.INK;
                bannerTxt = "R" + eng.rep().toString() + "/4 · WORK";
            }
        } else if (st == IntervalEngine.ST_WORK_FROZEN) {
            var elapsedF = IntervalEngine.WORK_DURATION_SEC - eng.workRemainingSec();
            frac = Fmt.clampFloat(elapsedF.toFloat() / IntervalEngine.WORK_DURATION_SEC.toFloat(), 0.04f, 1.0f);
            if (eng.isHrLostActive()) {
                ringCol = Pal.HIGH_RED;
                heroCol = Pal.HIGH_RED;
                bannerTxt = "R" + eng.rep().toString() + "/4 · NO HRM!";
            } else {
                ringCol = Pal.WARN_AMB;
                heroCol = Pal.WARN_AMB;
                bannerTxt = "R" + eng.rep().toString() + "/4 · PUSH " + eng.workLowBpm().toString() + "+";
            }
        } else if (st == IntervalEngine.ST_REST) {
            var elapsedR = IntervalEngine.REST_DURATION_SEC - eng.restRemainingSec();
            frac = Fmt.clampFloat(elapsedR.toFloat() / IntervalEngine.REST_DURATION_SEC.toFloat(), 0.03f, 1.0f);
            heroTxt = Fmt.timerMS(eng.restRemainingSec());
            if (eng.isHrLostActive()) {
                ringCol = Pal.HIGH_RED;
                heroCol = Pal.INK;
                bannerTxt = "R" + eng.rep().toString() + "/4 · CHECK HRM";
            } else if (eng.isTooLowRestActive()) {
                ringCol = Pal.WARN_AMB;
                heroCol = Pal.WARN_AMB;
                bannerTxt = "R" + eng.rep().toString() + "/4 · JOG " + eng.restLowBpm().toString() + "+";
            } else {
                ringCol = Pal.REST_CYAN;
                heroCol = Pal.REST_CYAN;
                bannerTxt = "R" + eng.rep().toString() + "/4 · REST";
            }
        } else {
            frac = 1.0f;
            ringCol = Pal.ZONE_OK;
            heroCol = Pal.ZONE_OK;
            bannerTxt = "4x4 DONE!";
            heroTxt = mSession.autoEndEnabled() ? "0:00" : Fmt.timerMS(eng.cooldownSec());
        }

        // 4x4 Horizontal Progress Gauge (acts as both visual divider & 0..100% rep/rest progress bar!)
        dc.setColor(ringCol, Graphics.COLOR_TRANSPARENT);
        dc.drawText(CX, 108, fitBannerFont(dc, bannerTxt, 336), bannerTxt, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        dc.setColor(heroCol, Graphics.COLOR_TRANSPARENT);
        dc.drawText(CX, 184, fitHeroFont(dc, heroTxt, 380), heroTxt, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        drawHorizontalGauge(dc, CX - 168, 246, 336, 12, frac, ringCol);
        drawVDivider(dc, CX, 268, 384);

        var hrStr = (hr != null) ? (hr as Number).toString() : "--";
        var hrLbl = (pct != null) ? ("HR · " + (pct as Number).toString() + "%") : "HR BPM";
        var paceStr = Fmt.paceMinPerMile(mSession.liveSpeedMps());

        drawBigSplitCell(dc, 138, 282, 342, hrLbl, hrStr, colorForLiveHr(hr));
        drawBigSplitCell(dc, 316, 282, 342, "PACE", paceStr, Pal.INK);
    }

    private function drawHillCalCockpit(dc as Dc) as Void {
        var eng = mSession.engine;
        var hr = mSession.effectiveHeartRate();
        var cst = eng.calState();

        var ringCol = Pal.WARN_AMB;
        var bannerTxt = "AT BOTTOM";
        var hrVal = (hr != null) ? (hr as Number).toFloat() : 0.0f;
        var loHr = eng.restLowBpm().toFloat();
        var hiHr = eng.maxHr().toFloat();
        var frac = (hiHr > loHr) ? Fmt.clampFloat((hrVal - loHr) / (hiHr - loHr), 0.12f, 0.98f) : 0.20f;

        if (cst == IntervalEngine.CAL_ASCENDING) {
            ringCol = Pal.HR_CORAL;
            bannerTxt = "ASCEND #" + eng.attemptedClimbs().toString();
        } else if (cst == IntervalEngine.CAL_TOP) {
            ringCol = Pal.ZONE_OK;
            bannerTxt = "AT THE TOP";
        } else if (cst == IntervalEngine.CAL_DESCENDING) {
            ringCol = Pal.REST_CYAN;
            bannerTxt = "DESCENDING";
        }

        dc.setColor(ringCol, Graphics.COLOR_TRANSPARENT);
        dc.drawText(CX, 108, fitBannerFont(dc, bannerTxt, 336), bannerTxt, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        var hrStr = (hr != null) ? (hr as Number).toString() : "--";
        var hrW = dc.getTextWidthInPixels(hrStr, fB128);
        var unitW = dc.getTextWidthInPixels("BPM", fB26);
        var lockX = CX - ((hrW + 12 + unitW) / 2);
        dc.setColor(Pal.INK, Graphics.COLOR_TRANSPARENT);
        dc.drawText(lockX, 184, fB128, hrStr, Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);
        dc.setColor(ringCol, Graphics.COLOR_TRANSPARENT);
        dc.drawText(lockX + hrW + 12, 166, fB26, "HR", Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);
        dc.setColor(Pal.LABEL, Graphics.COLOR_TRANSPARENT);
        dc.drawText(lockX + hrW + 12, 198, fB26, "BPM", Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);

        drawHorizontalGauge(dc, CX - 168, 246, 336, 12, frac, ringCol);
        drawVDivider(dc, CX, 268, 384);

        var pk15 = eng.sustainedPeakHr();
        var pkStr = (pk15 != null) ? (pk15 as Number).toString() : "--";
        var isNewHigh = (pk15 != null && (pk15 as Number) > mSession.maxHr());
        var vc = eng.validClimbs();
        var pkLbl = isNewHigh
            ? "NEW MAX!"
            : ((vc > 0) ? ("15S · H" + vc.toString()) : "15S MAX");
        var gradeCol = (cst == IntervalEngine.CAL_ASCENDING)
            ? Pal.HR_CORAL
            : ((cst == IntervalEngine.CAL_DESCENDING) ? Pal.REST_CYAN : ((cst == IntervalEngine.CAL_TOP) ? Pal.ZONE_OK : Pal.SUB));

        drawBigSplitCell(dc, 138, 282, 342, "GRADE", Fmt.signedGradeStr(eng.liveGradePct()), gradeCol);
        drawBigSplitCell(dc, 316, 282, 342, pkLbl, pkStr, isNewHigh ? Pal.ZONE_OK : Pal.INK);
    }

    private function drawBigSplitCell(
        dc as Dc,
        cx as Number,
        lblY as Number,
        valY as Number,
        lbl as String,
        val as String,
        valCol as Number
    ) as Void {
        dc.setColor(Pal.LABEL, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, lblY, fB26, lbl, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        dc.setColor(valCol, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, valY, fitSplitFont(dc, val, 154), val, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
    }

    private function drawHorizontalGauge(
        dc as Dc,
        x as Number,
        y as Number,
        w as Number,
        h as Number,
        frac as Float,
        col as Number
    ) as Void {
        var r = h / 2;
        dc.setColor(Pal.CARD_HI, Pal.CARD_HI);
        dc.fillRoundedRectangle(x, y, w, h, r);
        var fillW = Fmt.round(Fmt.clampFloat(frac, 0.0f, 1.0f) * w.toFloat());
        if (fillW >= h) {
            dc.setColor(col, col);
            dc.fillRoundedRectangle(x, y, fillW, h, r);
        } else if (fillW > 0) {
            dc.setColor(col, col);
            dc.fillRoundedRectangle(x, y, h, h, r);
        }
    }

    // --- Active Page 2/3: Smooth HR Curve over Shaded 85-95% Band + Giant 2-Column Split ---

    private function drawHrBandPage(dc as Dc) as Void {
        drawActiveHeader(dc, FourByFourSession.PAGE_HR_TREND);
        drawHrBandCard(dc, 50, 88, 354, 158, true, mSession.maxHr());

        drawHDivider(dc, 256, 172);
        drawVDivider(dc, CX, 266, 382);

        var eng = mSession.engine;
        var pk3 = eng.sustainedPeakHr();
        var pkStr = (pk3 != null) ? (pk3 as Number).toString() : "--";

        if (mSession.mode() == IntervalEngine.MODE_HILL_CAL) {
            var avg = eng.avgSessionBpm();
            drawBigSplitCell(dc, 138, 280, 340, "AVG HR", (avg != null) ? (avg as Number).toString() : "--", Pal.INK);
        } else {
            drawBigSplitCell(dc, 138, 280, 340, "85%+ TIME", Fmt.timerMS(eng.totalZoneWorkSec()), Pal.ZONE_OK);
        }
        drawBigSplitCell(dc, 316, 280, 340, "PEAK 15S", pkStr, Pal.HR_CORAL);
    }

    private function drawHrBandCard(
        dc as Dc,
        x as Number,
        y as Number,
        w as Number,
        h as Number,
        showLive as Boolean,
        anchorMaxHr as Number
    ) as Void {
        dc.setColor(Pal.CARD, Pal.CARD);
        dc.fillRoundedRectangle(x, y, w, h, 16);
        dc.setPenWidth(2);
        dc.setColor(Pal.HAIRLINE, Graphics.COLOR_TRANSPARENT);
        dc.drawRoundedRectangle(x, y, w, h, 16);
        dc.setPenWidth(1);

        var workLo = IntervalEngine.workLowForMax(anchorMaxHr);
        var workHi = IntervalEngine.workHighForMax(anchorMaxHr);
        var restLo = IntervalEngine.restLowForMax(anchorMaxHr);

        var plotX = x + 14;
        var plotY = y + 14;
        var plotW = w - 74;
        var plotH = h - 28;
        var scaleLeftX = plotX + plotW + 10;

        var lo = (restLo - 10).toFloat();
        var hi = (workHi + 8).toFloat();
        var minV = mSession.hrSeries.minValue();
        var maxV = mSession.hrSeries.maxValue();
        if (minV != null && (minV as Number).toFloat() < lo) { lo = (minV as Number).toFloat() - 4.0f; }
        if (maxV != null && (maxV as Number).toFloat() > hi) { hi = (maxV as Number).toFloat() + 4.0f; }
        var span = (hi - lo > 12.0f) ? (hi - lo) : 12.0f;

        var y95 = plotY + plotH - Fmt.round(Fmt.clampFloat((workHi.toFloat() - lo) / span, 0.0f, 1.0f) * plotH.toFloat());
        var y85 = plotY + plotH - Fmt.round(Fmt.clampFloat((workLo.toFloat() - lo) / span, 0.0f, 1.0f) * plotH.toFloat());
        var y70 = plotY + plotH - Fmt.round(Fmt.clampFloat((restLo.toFloat() - lo) / span, 0.0f, 1.0f) * plotH.toFloat());

        var bandH = y85 - y95;
        if (bandH < 6) { bandH = 6; }
        dc.setColor(Pal.BAND_FILL, Pal.BAND_FILL);
        dc.fillRectangle(plotX, y95, plotW, bandH);

        dc.setPenWidth(2);
        dc.setColor(Pal.HIGH_RED, Graphics.COLOR_TRANSPARENT);
        dc.drawLine(plotX, y95, plotX + plotW, y95);
        dc.setColor(Pal.ZONE_OK, Graphics.COLOR_TRANSPARENT);
        dc.drawLine(plotX, y85, plotX + plotW, y85);
        dc.setPenWidth(1);

        dc.setColor(Pal.REST_CYAN, Graphics.COLOR_TRANSPARENT);
        for (var dx = plotX; dx < plotX + plotW - 6; dx += 12) {
            dc.drawLine(dx, y70, dx + 6, y70);
        }

        // Bold 26px target BPM bounds (e.g. "177" and "159") cleanly separated in right gutter
        var yHiLbl = y95;
        var yLoLbl = y85;
        if (yLoLbl - yHiLbl < 30) {
            var midY = (yHiLbl + yLoLbl) / 2;
            yHiLbl = midY - 15;
            yLoLbl = midY + 15;
        }
        if (yHiLbl < y + 18) {
            yHiLbl = y + 18;
            if (yLoLbl < yHiLbl + 30) { yLoLbl = yHiLbl + 30; }
        }
        if (yLoLbl > y + h - 18) {
            yLoLbl = y + h - 18;
            if (yHiLbl > yLoLbl - 30) { yHiLbl = yLoLbl - 30; }
        }

        dc.setColor(Pal.HIGH_RED, Graphics.COLOR_TRANSPARENT);
        dc.drawText(scaleLeftX, yHiLbl, fB26, workHi.toString(), Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);
        dc.setColor(Pal.ZONE_OK, Graphics.COLOR_TRANSPARENT);
        dc.drawText(scaleLeftX, yLoLbl, fB26, workLo.toString(), Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);

        if (mSession.hrSeries.count() < 2 || !mSession.hrSeries.hasValidData()) {
            dc.setColor(Pal.LABEL, Graphics.COLOR_TRANSPARENT);
            dc.drawText(plotX + plotW / 2, plotY + plotH / 2, fB26, "RECORDING HR...", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
            return;
        }
        plotScaledBuffer(dc, mSession.hrSeries, plotX, plotY, plotW, plotH, lo, span, Pal.HR_CORAL, 0, showLive);
    }

    // --- Active Page 3/3: Smooth Elevation Curve + Giant 2-Column Split (GAIN FT | MILES) ---

    private function drawRunElevPage(dc as Dc) as Void {
        drawActiveHeader(dc, FourByFourSession.PAGE_RUN_ELEV);

        var x = 50;
        var y = 88;
        var w = 354;
        var h = 158;
        dc.setColor(Pal.CARD, Pal.CARD);
        dc.fillRoundedRectangle(x, y, w, h, 16);
        dc.setPenWidth(2);
        dc.setColor(Pal.HAIRLINE, Graphics.COLOR_TRANSPARENT);
        dc.drawRoundedRectangle(x, y, w, h, 16);
        dc.setPenWidth(1);

        var plotX = x + 14;
        var plotY = y + 16;
        var plotH = h - 32;

        if (mSession.elevSeries.count() < 2 || !mSession.elevSeries.hasValidData()) {
            dc.setColor(Pal.LABEL, Graphics.COLOR_TRANSPARENT);
            dc.drawText(CX, y + h / 2, fB26, "TRACKING ELEV...", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        } else {
            var mnE = (mSession.elevSeries.minValue() as Number).toFloat();
            var mxE = (mSession.elevSeries.maxValue() as Number).toFloat();
            var spanE = mxE - mnE;
            if (spanE < 20.0f) {
                var midE = (mxE + mnE) * 0.5f;
                mnE = midE - 10.0f;
                mxE = midE + 10.0f;
                spanE = 20.0f;
            }
            var lblTop = Fmt.round(mxE).toString();
            var lblBot = Fmt.round(mnE).toString();

            var maxLblW = dc.getTextWidthInPixels(lblTop, fB26);
            var wBot = dc.getTextWidthInPixels(lblBot, fB26);
            if (wBot > maxLblW) { maxLblW = wBot; }
            var plotW = w - 28 - maxLblW - 14;
            if (plotW < 176) { plotW = 176; }
            var axisRightX = x + w - 10;

            dc.setColor(Pal.SUB, Graphics.COLOR_TRANSPARENT);
            dc.drawText(axisRightX - dc.getTextWidthInPixels(lblTop, fB26), plotY + 6, fB26, lblTop, Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);
            dc.setColor(Pal.LABEL, Graphics.COLOR_TRANSPARENT);
            dc.drawText(axisRightX - dc.getTextWidthInPixels(lblBot, fB26), plotY + plotH - 6, fB26, lblBot, Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);

            plotScaledBuffer(dc, mSession.elevSeries, plotX, plotY, plotW, plotH, mnE, spanE, Pal.REST_CYAN, Pal.ELEV_FILL, true);
        }

        drawHDivider(dc, 256, 172);
        drawVDivider(dc, CX, 266, 382);

        var gainStr = "+" + mSession.engine.totalAscentFeet().toString();
        drawBigSplitCell(dc, 138, 280, 340, "GAIN · FT", gainStr, Pal.ZONE_OK);
        drawBigSplitCell(dc, 316, 280, 340, "MILES", Fmt.milesStr(mSession.liveDistM()), Pal.INK);
    }

    // Single-pass smoothed vertex calculation + seam-free 2px topo shading + bold 4px AA stroke
    private function plotScaledBuffer(
        dc as Dc,
        buf as FullSeriesBuffer,
        plotX as Number,
        plotY as Number,
        plotW as Number,
        plotH as Number,
        lo as Float,
        span as Float,
        col as Number,
        areaFillCol as Number,
        showLiveDot as Boolean
    ) as Void {
        var n = buf.count();
        if (n < 2) {
            return;
        }
        var vals = buf.values();
        var baseY = plotY + plotH;

        for (var i = 0; i < n; i++) {
            if (vals[i] != FullSeriesBuffer.MISSING) {
                var vf = smoothedSeriesSample(vals, n, i);
                var norm = Fmt.clampFloat((vf - lo) / span, 0.0f, 1.0f);
                mPlotX[i] = plotX + Fmt.round((i.toFloat() / (n - 1).toFloat()) * plotW.toFloat());
                mPlotY[i] = baseY - Fmt.round(norm * plotH.toFloat());
            } else {
                mPlotX[i] = -1;
                mPlotY[i] = -1;
            }
        }

        if (areaFillCol > 0) {
            if (dc has :setAntiAlias) { dc.setAntiAlias(false); }
            dc.setColor(areaFillCol, areaFillCol);
            var prevFx = -1;
            var prevFy = -1;
            var nextFillX = plotX;
            for (var f = 0; f < n; f++) {
                var fx = mPlotX[f];
                var fy = mPlotY[f];
                if (fx >= 0) {
                    if (prevFx >= 0 && fx > prevFx) {
                        var dxSpan = (fx - prevFx).toFloat();
                        var sx = (nextFillX > prevFx) ? nextFillX : prevFx;
                        while (sx < fx) {
                            var bw = ((fx - sx) >= 2) ? 2 : 1;
                            var frac = (sx - prevFx).toFloat() / dxSpan;
                            var sy = Fmt.round(prevFy.toFloat() + frac * (fy - prevFy).toFloat());
                            if (sy < baseY) {
                                dc.fillRectangle(sx, sy, bw, baseY - sy);
                            }
                            sx += bw;
                        }
                        nextFillX = sx;
                    } else if (prevFx < 0) {
                        nextFillX = fx;
                    }
                    prevFx = fx;
                    prevFy = fy;
                } else {
                    prevFx = -1;
                }
            }
            if (prevFx >= 0 && prevFy < baseY && nextFillX <= prevFx) {
                dc.fillRectangle(prevFx, prevFy, 1, baseY - prevFy);
            }
            if (dc has :setAntiAlias) { dc.setAntiAlias(true); }
        }

        dc.setPenWidth(4);
        dc.setColor(col, col);
        var prevX = -1;
        var prevY = -1;
        var lastX = -1;
        var lastY = -1;
        for (var k = 0; k < n; k++) {
            var px = mPlotX[k];
            var py = mPlotY[k];
            if (px >= 0) {
                if (prevX >= 0) {
                    dc.drawLine(prevX, prevY, px, py);
                }
                prevX = px;
                prevY = py;
                lastX = px;
                lastY = py;
            } else {
                prevX = -1;
            }
        }
        dc.setPenWidth(1);
        if (showLiveDot && lastX >= 0) {
            dc.setColor(col, col);
            dc.fillCircle(lastX, lastY, 6);
            dc.setColor(Pal.INK, Pal.INK);
            dc.fillCircle(lastX, lastY, 2);
        }
    }

    private function smoothedSeriesSample(vals as Array<Number>, n as Number, idx as Number) as Float {
        if (idx == 0 || idx == n - 1) {
            return vals[idx].toFloat();
        }
        var sum = vals[idx].toFloat() * 6.0f;
        var w = 6.0f;
        if (vals[idx - 1] != FullSeriesBuffer.MISSING) { sum += vals[idx - 1].toFloat() * 4.0f; w += 4.0f; }
        if (vals[idx + 1] != FullSeriesBuffer.MISSING) { sum += vals[idx + 1].toFloat() * 4.0f; w += 4.0f; }
        if (idx >= 2 && vals[idx - 2] != FullSeriesBuffer.MISSING) { sum += vals[idx - 2].toFloat(); w += 1.0f; }
        if (idx + 2 < n && vals[idx + 2] != FullSeriesBuffer.MISSING) { sum += vals[idx + 2].toFloat(); w += 1.0f; }
        return sum / w;
    }

    private function colorForLiveHr(hr as Number?) as Number {
        if (hr == null) {
            return Pal.SUB;
        }
        var h = hr as Number;
        var eng = mSession.engine;
        if (h > eng.workHighBpm()) { return Pal.HIGH_RED; }
        if (h >= eng.workLowBpm()) { return Pal.ZONE_OK; }
        var st = eng.state();
        if (mSession.mode() == IntervalEngine.MODE_4X4 && st != IntervalEngine.ST_REST && st != IntervalEngine.ST_COMPLETE) {
            return Pal.WARN_AMB;
        }
        if (h >= eng.restLowBpm()) { return Pal.REST_CYAN; }
        return (st == IntervalEngine.ST_COMPLETE) ? Pal.SUB : Pal.WARN_AMB;
    }

    // --- Post-Session 3-Page Saved Summary (Big, Bold 104px/76px Scale) ---

    private function drawSavedSummary(dc as Dc) as Void {
        var pg = mSession.summaryPage();
        for (var i = 0; i < FourByFourSession.SUMMARY_PAGE_COUNT; i++) {
            var dx = CX + (i - 1) * 18;
            if (i == pg) {
                dc.setColor(Pal.ZONE_OK, Pal.ZONE_OK);
                dc.fillCircle(dx, 22, 4);
            } else {
                dc.setColor(Pal.MUTED, Pal.MUTED);
                dc.fillCircle(dx, 22, 3);
            }
        }
        var sum = mSession.savedSummary();
        if (pg == FourByFourSession.SUMMARY_HERO) {
            drawSummaryHeroPage(dc, sum);
        } else if (pg == FourByFourSession.SUMMARY_CHART) {
            drawSummaryChartPage(dc, sum);
        } else {
            drawSummaryDonePage(dc, sum);
        }
    }

    private function drawSummaryHeroPage(dc as Dc, sum as Dictionary) as Void {
        var mode = sumInt(sum, :mode, IntervalEngine.MODE_4X4);
        if (mode == IntervalEngine.MODE_HILL_CAL) {
            var autoSaved = sumBool(sum, :calAutoApplied, false);
            var pk15 = sumInt(sum, :peak3sHr, 0);
            var climbs = sumInt(sum, :validClimbs, 0);
            var gainFt = sumInt(sum, :ascentFt, 0);

            dc.setColor(autoSaved ? Pal.ZONE_OK : Pal.INK, Graphics.COLOR_TRANSPARENT);
            dc.drawText(CX, 56, fB34, autoSaved ? "MAX HR SAVED" : "HILL RUN SAVED", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

            dc.setColor(autoSaved ? Pal.ZONE_OK : Pal.INK, Graphics.COLOR_TRANSPARENT);
            dc.drawText(CX, 146, fB104, (pk15 > 0) ? pk15.toString() : "--", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

            var anchor = mSession.maxHr();
            var zoneBand = IntervalEngine.workLowForMax(anchor).toString() + "-" + IntervalEngine.workHighForMax(anchor).toString() + " BPM";
            dc.setColor(Pal.SUB, Graphics.COLOR_TRANSPARENT);
            dc.drawText(CX, 216, fB26, "85-95% · " + zoneBand, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

            drawHDivider(dc, 248, 172);
            drawVDivider(dc, CX, 258, 378);

            drawBigSplitCell(dc, 138, 274, 336, "HILLS", climbs.toString(), Pal.INK);
            drawBigSplitCell(dc, 316, 274, 336, "GAIN · FT", "+" + gainFt.toString(), Pal.REST_CYAN);
            return;
        }

        var reps = sumInt(sum, :completedReps, 0);
        var zoneSec = sumInt(sum, :zoneWorkSec, 0);
        var distM = sumFloat(sum, :distM, 0.0f);

        dc.setColor(Pal.ZONE_OK, Graphics.COLOR_TRANSPARENT);
        dc.drawText(CX, 56, fB34, (reps >= 4) ? "4x4 COMPLETE" : "4x4 SAVED", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        var zTxt = Fmt.timerMS(zoneSec);
        dc.setColor(Pal.ZONE_OK, Graphics.COLOR_TRANSPARENT);
        dc.drawText(CX, 146, fitHeroFont(dc, zTxt, 360), zTxt, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        dc.setColor(Pal.SUB, Graphics.COLOR_TRANSPARENT);
        dc.drawText(CX, 216, fB26, "IN 85%+ WORK ZONE", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        drawHDivider(dc, 248, 172);
        drawVDivider(dc, CX, 258, 378);

        drawBigSplitCell(dc, 138, 274, 336, "REPS", reps.toString() + "/4", Pal.ZONE_OK);
        drawBigSplitCell(dc, 316, 274, 336, "MILES", Fmt.milesStr(distM), Pal.INK);
    }

    private function drawSummaryChartPage(dc as Dc, sum as Dictionary) as Void {
        var maxUsed = sumInt(sum, :maxHrUsed, mSession.maxHr());
        drawHrBandCard(dc, 62, 56, 330, 176, false, maxUsed);

        drawHDivider(dc, 246, 172);
        drawVDivider(dc, CX, 256, 378);

        var avgHr = sumInt(sum, :avgHr, 0);
        var pk3 = sumInt(sum, :peak3sHr, 0);
        var avgSpd = sumFloat(sum, :avgSpeedMps, 0.0f);
        var hrPair = ((avgHr > 0) ? avgHr.toString() : "--") + "/" + ((pk3 > 0) ? pk3.toString() : "--");

        drawBigSplitCell(dc, 138, 272, 334, "AVG / PEAK", hrPair, Pal.HR_CORAL);
        drawBigSplitCell(dc, 316, 272, 334, "AVG PACE", Fmt.paceMinPerMile((avgSpd > 0.0f) ? avgSpd : null), Pal.INK);
    }

    private function drawSummaryDonePage(dc as Dc, sum as Dictionary) as Void {
        var offerMax = mSession.pendingSummaryMaxHr();
        if (mSession.isSummaryMaxChoicePending() && offerMax > 0) {
            var prevMax = sumInt(sum, :prevMaxHr, mSession.maxHr());

            dc.setColor(Pal.INK, Graphics.COLOR_TRANSPARENT);
            dc.drawText(CX, 58, fB34, "UPDATE MAX HR?", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

            dc.setColor(Pal.WARN_AMB, Graphics.COLOR_TRANSPARENT);
            dc.drawText(CX, 102, fB34, prevMax.toString() + " -> " + offerMax.toString() + " BPM", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

            // Giant Blocky Button 1: SET MAX <Y> (x=67..387, y=140..238, w=320, h=98, r=20)
            dc.setColor(Pal.ZONE_OK, Pal.ZONE_OK);
            dc.fillRoundedRectangle(67, 140, 320, 98, 20);
            dc.setColor(Pal.BG, Graphics.COLOR_TRANSPARENT);
            dc.drawText(CX, 189, fB44, "SET MAX " + offerMax.toString(), Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

            // Giant Blocky Button 2: KEEP <X> (x=67..387, y=254..352, w=320, h=98, r=20)
            dc.setColor(Pal.CARD_HI, Pal.CARD_HI);
            dc.fillRoundedRectangle(67, 254, 320, 98, 20);
            dc.setPenWidth(3);
            dc.setColor(Pal.SUB, Graphics.COLOR_TRANSPARENT);
            dc.drawRoundedRectangle(67, 254, 320, 98, 20);
            dc.setPenWidth(1);
            dc.setColor(Pal.INK, Graphics.COLOR_TRANSPARENT);
            dc.drawText(CX, 303, fB44, "KEEP " + prevMax.toString(), Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

            dc.setColor(Pal.LABEL, Graphics.COLOR_TRANSPARENT);
            dc.drawText(CX, 384, fB26, "TAP OR START / BACK", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
            return;
        }

        var fitSaved = sumBool(sum, :fitSaved, true);
        var durSec = sumInt(sum, :durationSec, 0);
        var kcal = sumInt(sum, :kcal, -1);
        var choiceMade = sumInt(sum, :choiceMade, 0);

        var headTxt = fitSaved ? "RUN SAVED" : "SAVE FAILED";
        var headCol = fitSaved ? Pal.ZONE_OK : Pal.HIGH_RED;
        if (fitSaved && choiceMade == 1) {
            headTxt = "MAX HR: " + mSession.maxHr().toString();
            headCol = Pal.ZONE_OK;
        } else if (fitSaved && choiceMade == -1) {
            headTxt = "KEPT MAX: " + mSession.maxHr().toString();
            headCol = Pal.SUB;
        }

        dc.setColor(headCol, Graphics.COLOR_TRANSPARENT);
        dc.drawText(CX, 56, fB34, headTxt, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        drawVDivider(dc, CX, 104, 206);
        drawBigSplitCell(dc, 138, 112, 172, "TIME", Fmt.timerMS(durSec), Pal.INK);
        drawBigSplitCell(dc, 316, 112, 172, "KCAL", (kcal > 0) ? kcal.toString() : "--", Pal.SUB);

        dc.setColor(Pal.ZONE_OK, Pal.ZONE_OK);
        dc.fillRoundedRectangle(92, 258, 270, 78, 39);
        dc.setColor(Pal.BG, Graphics.COLOR_TRANSPARENT);
        dc.drawText(CX, 297, fB34, "NEW RUN", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        dc.setColor(Pal.LABEL, Graphics.COLOR_TRANSPARENT);
        dc.drawText(CX, 382, fB26, "BACK · EXIT", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
    }

    private function sumInt(sum as Dictionary, key as Symbol, fallback as Number) as Number {
        if (sum.hasKey(key) && (sum[key] instanceof Number)) {
            return sum[key] as Number;
        }
        return fallback;
    }

    private function sumFloat(sum as Dictionary, key as Symbol, fallback as Float) as Float {
        if (sum.hasKey(key) && (sum[key] instanceof Float)) {
            return sum[key] as Float;
        }
        return fallback;
    }

    private function sumBool(sum as Dictionary, key as Symbol, fallback as Boolean) as Boolean {
        if (sum.hasKey(key) && (sum[key] instanceof Boolean)) {
            return sum[key] as Boolean;
        }
        return fallback;
    }
}
