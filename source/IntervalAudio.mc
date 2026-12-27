import Toybox.Attention;
import Toybox.Lang;
import Toybox.System;

// Outdoor-tuned FR965 piezo ToneProfile (1950-4200 Hz resonance band) + orthogonal ERM haptic grammar
// for Norwegian 4x4 & Auto-Hill Max HR Calibration.
//
// Hardware invariants verified against Connect IQ SDK 9.2.0 / Forerunner 965:
//   1. All ToneProfile frequencies sit inside FR965's 1950-4200 Hz piezo resonance band (zero 0-Hz rests;
//      every custom ToneProfile catch block falls back to built-in Attention.TONE_*).
//   2. Forerunner devices run vibration at a single motor intensity, so every cue is differentiated strictly
//      by orthogonal pulse-count + long/short timing (>= 85 ms ON, >= 110 ms OFF, <= 7 entries).
//   3. Supports 3 audio modes: Piezo Custom (watch buzzer), BT / System Tones (routes over Bluetooth earbuds),
//      and Vibe Only.
module IntervalAudio {
    const AUDIO_PIEZO     = 0; // Custom FR965 piezo ToneProfile + haptics
    const AUDIO_SYSTEM    = 1; // Built-in Attention.TONE_* (routes to Bluetooth headphones) + haptics
    const AUDIO_VIBE_ONLY = 2; // Haptics only (no tones)
    const AUDIO_MODE_COUNT = 3;

    const CUE_NONE             = 0;
    const CUE_R2D2_LOCK_IN     = 1; // Hit >= 85% HRmax (timer armed/resumed) OR Max HR Calibration Locked!
    const CUE_TOO_LOW          = 2; // Dropped < 85% (work frozen) OR < 70% (recovery too slow)
    const CUE_TOO_HIGH         = 3; // Exceeded > 95% HRmax (ease back)
    const CUE_COUNTDOWN_PIP    = 4; // 5..1 countdown pip before transition
    const CUE_REST_START       = 5; // 4:00 rep done -> enter 3:00 active recovery
    const CUE_NEXT_REP_GO      = 6; // 3:00 rest done -> start next rep
    const CUE_CLIMB_START      = 7; // Auto-hill detected start of uphill climb
    const CUE_WORKOUT_COMPLETE = 8; // 4x4 finished
    const CUE_CLIMB_BANKED     = 9; // Auto-hill climb qualified & recorded (waiting for lock)
    const CUE_SESSION_START    = 10; // Run started cleanly
    const CUE_PAUSE            = 11; // Run paused
    const CUE_RESUME           = 12; // Run resumed
    const CUE_SAVE_DONE        = 13; // Manual save confirmed
    const CUE_HRM_DROPPED      = 14; // External HRM 600 dropped mid-run
    const CUE_HRM_RECONNECTED  = 15; // External HRM 600 recovered mid-run
    const CUE_GATE_BLOCKED     = 16; // Pre-start HRM/GPS gate blocked
    const CUE_INTERVAL_START   = 17; // Running stride confirmed (4s) -> 4:00 interval clock started!

    var mVibeBusyUntilMs as Number? = null;

    function audioModeShortLabel(mode as Number) as String {
        if (mode == AUDIO_SYSTEM) { return "BT TONES"; }
        if (mode == AUDIO_VIBE_ONLY) { return "VIBE ONLY"; }
        return "TONES ON";
    }

    function audioModeMenuLabel(mode as Number) as String {
        if (mode == AUDIO_SYSTEM) { return "BT / Sys Tones"; }
        if (mode == AUDIO_VIBE_ONLY) { return "Vibe Only"; }
        return "Piezo + Vibe";
    }

    function isAlertVibeInFlight(nowMs as Number) as Boolean {
        if (mVibeBusyUntilMs == null) {
            return false;
        }
        // Returns true if nowMs is still before mVibeBusyUntilMs (wraparound-safe via elapsedMs)
        var remain = Fmt.elapsedMs(mVibeBusyUntilMs as Number, nowMs);
        return (remain > 0 && remain <= 3000);
    }

    function playCue(cue as Number, audioMode as Number) as Void {
        if (cue == CUE_NONE) {
            return;
        }
        var ds = System.getDeviceSettings();
        var canTone = (audioMode != AUDIO_VIBE_ONLY) && (Toybox has :Attention) && (Attention has :playTone);
        var useCustom = canTone && (audioMode == AUDIO_PIEZO) && (Attention has :ToneProfile);
        var canVibe = ds.vibrateOn && (Toybox has :Attention) && (Attention has :vibrate);

        if (cue == CUE_R2D2_LOCK_IN) {
            playToneSafe(canTone, useCustom, [
                new Attention.ToneProfile(2100, 70),
                new Attention.ToneProfile(2950, 70),
                new Attention.ToneProfile(2400, 60),
                new Attention.ToneProfile(3500, 80),
                new Attention.ToneProfile(4200, 140)
            ] as Array<Attention.ToneProfile>, Attention.TONE_START);
            playVibeSafe(canVibe, [
                new Attention.VibeProfile(90, 100),
                new Attention.VibeProfile(0, 140),
                new Attention.VibeProfile(100, 320)
            ], 620);
        } else if (cue == CUE_TOO_LOW) {
            playToneSafe(canTone, useCustom, [
                new Attention.ToneProfile(2800, 100),
                new Attention.ToneProfile(2350, 100),
                new Attention.ToneProfile(1950, 185)
            ] as Array<Attention.ToneProfile>, Attention.TONE_ALERT_LO);
            playVibeSafe(canVibe, [
                new Attention.VibeProfile(100, 165),
                new Attention.VibeProfile(0, 135),
                new Attention.VibeProfile(100, 165),
                new Attention.VibeProfile(0, 135),
                new Attention.VibeProfile(100, 165)
            ], 820);
        } else if (cue == CUE_TOO_HIGH) {
            // Non-zero urgent high-frequency siren trill right on FR965 piezo resonance peak
            playToneSafe(canTone, useCustom, [
                new Attention.ToneProfile(4100, 90),
                new Attention.ToneProfile(3200, 65),
                new Attention.ToneProfile(4100, 90),
                new Attention.ToneProfile(3200, 65),
                new Attention.ToneProfile(4100, 120)
            ] as Array<Attention.ToneProfile>, Attention.TONE_ALERT_HI);
            playVibeSafe(canVibe, [
                new Attention.VibeProfile(100, 95),
                new Attention.VibeProfile(0, 110),
                new Attention.VibeProfile(100, 95),
                new Attention.VibeProfile(0, 110),
                new Attention.VibeProfile(100, 95),
                new Attention.VibeProfile(0, 110),
                new Attention.VibeProfile(100, 95)
            ], 760);
        } else if (cue == CUE_COUNTDOWN_PIP) {
            playToneSafe(canTone, useCustom, [
                new Attention.ToneProfile(3100, 85)
            ] as Array<Attention.ToneProfile>, Attention.TONE_KEY);
            playVibeSafe(canVibe, [new Attention.VibeProfile(90, 85)], 140);
        } else if (cue == CUE_REST_START) {
            playToneSafe(canTone, useCustom, [
                new Attention.ToneProfile(3000, 110),
                new Attention.ToneProfile(2200, 185)
            ] as Array<Attention.ToneProfile>, Attention.TONE_INTERVAL_ALERT);
            playVibeSafe(canVibe, [new Attention.VibeProfile(100, 620)], 680);
        } else if (cue == CUE_NEXT_REP_GO) {
            playToneSafe(canTone, useCustom, [
                new Attention.ToneProfile(2200, 90),
                new Attention.ToneProfile(2950, 90),
                new Attention.ToneProfile(3800, 150)
            ] as Array<Attention.ToneProfile>, Attention.TONE_START);
            playVibeSafe(canVibe, [
                new Attention.VibeProfile(100, 340),
                new Attention.VibeProfile(0, 140),
                new Attention.VibeProfile(100, 115)
            ], 650);
        } else if (cue == CUE_CLIMB_START) {
            playToneSafe(canTone, useCustom, [
                new Attention.ToneProfile(2400, 95),
                new Attention.ToneProfile(3400, 135)
            ] as Array<Attention.ToneProfile>, Attention.TONE_LAP);
            playVibeSafe(canVibe, [new Attention.VibeProfile(90, 160)], 220);
        } else if (cue == CUE_CLIMB_BANKED) {
            playToneSafe(canTone, useCustom, [
                new Attention.ToneProfile(3200, 85),
                new Attention.ToneProfile(2600, 110)
            ] as Array<Attention.ToneProfile>, Attention.TONE_LAP);
            playVibeSafe(canVibe, [
                new Attention.VibeProfile(90, 120),
                new Attention.VibeProfile(0, 130),
                new Attention.VibeProfile(90, 120)
            ], 420);
        } else if (cue == CUE_WORKOUT_COMPLETE) {
            playToneSafe(canTone, useCustom, [
                new Attention.ToneProfile(2100, 80),
                new Attention.ToneProfile(2650, 80),
                new Attention.ToneProfile(3300, 80),
                new Attention.ToneProfile(2800, 70),
                new Attention.ToneProfile(4100, 200)
            ] as Array<Attention.ToneProfile>, Attention.TONE_SUCCESS);
            playVibeSafe(canVibe, [
                new Attention.VibeProfile(100, 110),
                new Attention.VibeProfile(0, 120),
                new Attention.VibeProfile(100, 110),
                new Attention.VibeProfile(0, 120),
                new Attention.VibeProfile(100, 580)
            ], 1100);
        } else if (cue == CUE_SESSION_START) {
            playToneSafe(canTone, useCustom, [
                new Attention.ToneProfile(2400, 90),
                new Attention.ToneProfile(3300, 130)
            ] as Array<Attention.ToneProfile>, Attention.TONE_START);
            playVibeSafe(canVibe, [new Attention.VibeProfile(95, 220)], 280);
        } else if (cue == CUE_PAUSE) {
            playToneSafe(canTone, useCustom, [
                new Attention.ToneProfile(2900, 90),
                new Attention.ToneProfile(2100, 130)
            ] as Array<Attention.ToneProfile>, Attention.TONE_STOP);
            playVibeSafe(canVibe, [new Attention.VibeProfile(95, 200)], 260);
        } else if (cue == CUE_RESUME) {
            playToneSafe(canTone, useCustom, [
                new Attention.ToneProfile(2100, 90),
                new Attention.ToneProfile(2900, 130)
            ] as Array<Attention.ToneProfile>, Attention.TONE_START);
            playVibeSafe(canVibe, [new Attention.VibeProfile(95, 140)], 200);
        } else if (cue == CUE_SAVE_DONE) {
            playToneSafe(canTone, useCustom, [
                new Attention.ToneProfile(2600, 90),
                new Attention.ToneProfile(3600, 160)
            ] as Array<Attention.ToneProfile>, Attention.TONE_SUCCESS);
            playVibeSafe(canVibe, [new Attention.VibeProfile(95, 260)], 320);
        } else if (cue == CUE_HRM_DROPPED) {
            playToneSafe(canTone, useCustom, [
                new Attention.ToneProfile(3400, 120),
                new Attention.ToneProfile(2000, 220)
            ] as Array<Attention.ToneProfile>, Attention.TONE_ERROR);
            playVibeSafe(canVibe, [
                new Attention.VibeProfile(100, 420),
                new Attention.VibeProfile(0, 180),
                new Attention.VibeProfile(100, 420)
            ], 1080);
        } else if (cue == CUE_HRM_RECONNECTED) {
            playToneSafe(canTone, useCustom, [
                new Attention.ToneProfile(2500, 80),
                new Attention.ToneProfile(3400, 120)
            ] as Array<Attention.ToneProfile>, Attention.TONE_KEY);
            playVibeSafe(canVibe, [
                new Attention.VibeProfile(90, 110),
                new Attention.VibeProfile(0, 130),
                new Attention.VibeProfile(95, 170)
            ], 460);
        } else if (cue == CUE_GATE_BLOCKED) {
            playToneSafe(canTone, false, [] as Array<Attention.ToneProfile>, Attention.TONE_ERROR);
            playVibeSafe(canVibe, [
                new Attention.VibeProfile(95, 130),
                new Attention.VibeProfile(0, 110),
                new Attention.VibeProfile(95, 130)
            ], 420);
        } else if (cue == CUE_INTERVAL_START) {
            // Crisp stopwatch-start double chirp when running stride starts the 4:00 interval timer
            playToneSafe(canTone, useCustom, [
                new Attention.ToneProfile(2750, 75),
                new Attention.ToneProfile(3650, 115)
            ] as Array<Attention.ToneProfile>, Attention.TONE_INTERVAL_ALERT);
            playVibeSafe(canVibe, [
                new Attention.VibeProfile(95, 95),
                new Attention.VibeProfile(0, 110),
                new Attention.VibeProfile(95, 125)
            ], 380);
        }
    }

    function playToneSafe(
        canTone as Boolean,
        useCustom as Boolean,
        seq as Array<Attention.ToneProfile>,
        fallbackTone as Attention.Tone
    ) as Void {
        if (!canTone) {
            return;
        }
        if (useCustom && seq.size() > 0) {
            try {
                var opts = { :toneProfile => seq } as Dictionary;
                Attention.playTone(opts);
                return;
            } catch (eCustom) {
            }
        }
        try {
            Attention.playTone(fallbackTone);
        } catch (eFallback) {
        }
    }

    function playVibeSafe(
        canVibe as Boolean,
        vibes as Array<Attention.VibeProfile>,
        durationMs as Number
    ) as Void {
        if (!canVibe) {
            return;
        }
        try {
            Attention.vibrate(vibes);
            mVibeBusyUntilMs = System.getTimer() + durationMs;
        } catch (e) {
        }
    }
}
