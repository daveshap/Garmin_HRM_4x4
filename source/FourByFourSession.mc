import Toybox.Activity;
import Toybox.ActivityMonitor;
import Toybox.ActivityRecording;
import Toybox.Application;
import Toybox.Attention;
import Toybox.FitContributor;
import Toybox.Lang;
import Toybox.Position;
import Toybox.Sensor;
import Toybox.System;
import Toybox.Timer;
import Toybox.UserProfile;
import Toybox.WatchUi;

// Coordinates dual HRM 600 + SatIQ GPS pre-start gate, native SPORT_RUNNING .FIT recording + lap markers,
// continuous MESG_TYPE_SESSION + Smart-Recording-friendly FitContributor fields, 1-ms R-R beat-to-beat
// filtering, Norwegian 4x4 HR-gated state machine, Auto-Hill Max HR calibration, onboard wrist OHR
// suppression, burn-in-safe 48s Max-Awake AMOLED screen hold, and 0-Hz post-save radio/GPS shutdown.
class FourByFourSession {
    public static const PHASE_LOBBY  = 0;
    public static const PHASE_ACTIVE = 1;
    public static const PHASE_PAUSED = 2;
    public static const PHASE_SAVED  = 3;

    public static const PAGE_COCKPIT  = 0; // Page 1/4: Giant 4x4 Timer / Hill Cal Live HR + Gauge + 2-Column Split
    public static const PAGE_HR_TREND = 1; // Page 2/4: Full-Session HR Trend over Shaded Target Band
    public static const PAGE_STAMINA  = 2; // Page 3/4: Video-Game Stamina / RPM Gauge (DFA A1 + BR / MIN)
    public static const PAGE_RUN_ELEV = 3; // Page 4/4: Shaded Elevation Profile + Overlaid Strain Curve
    public static const PAGE_COUNT    = 4;

    public static const SUMMARY_HERO  = 0; // Saved Page 1/3: 4x4 Effective Work / Calibrated Max HR + Zones
    public static const SUMMARY_CHART = 1; // Saved Page 2/3: Full HR Band Curve + Time / Pace / Kcal / Recovery
    public static const SUMMARY_DONE  = 2; // Saved Page 3/3: Saved Plaque + Optional Max HR Apply + New Run
    public static const SUMMARY_PAGE_COUNT = 3;

    public static const DISPLAY_HIGH_POWER = 0;
    public static const DISPLAY_LOW_POWER  = 1;
    public static const DISPLAY_OFF        = 2;
    public static const LOW_POWER_REDRAW_PERIOD_SEC = 5;

    public static const ONBOARD_SUPPRESS_WATCHDOG_MS     = 3500;
    public static const ONBOARD_SUPPRESS_PROVE_WINDOW_MS = 10000;
    public static const POST_SAVE_SETTLE_DELAY_MS        = 2500;

    // Burn-in-safe maximum screen-awake window (< Garmin's 60s BacklightOnTooLongException limit)
    public static const KEEP_AWAKE_MAX_WINDOW_MS     = 48000;
    public static const KEEP_AWAKE_PULSE_INTERVAL_MS = 3000;

    private const FIT_PCT_MAX_RECORD_ID = 0;
    private const FIT_GRADE_RECORD_ID   = 1;
    private const FIT_ZONE_SEC_SESS_ID  = 2;
    private const FIT_PEAK_3S_SESS_ID   = 3;

    public var hrm as HrmManager;
    public var engine as IntervalEngine;
    public var stamina as StaminaEngine;
    public var hrSeries as FullSeriesBuffer;
    public var elevSeries as FullSeriesBuffer;
    public var strainSeries as FullSeriesBuffer;

    private var mUiTimer as Timer.Timer;
    private var mPostSaveTimer as Timer.Timer;
    private var mAppActive as Boolean = true;
    private var mServicesRunning as Boolean = false;
    private var mUiTimerRunning as Boolean = false;
    private var mPostSaveTimerRunning as Boolean = false;
    private var mPostSaveAttempts as Number = 0;
    private var mPreSaveRecHrs as Number = -1;

    private var mGpsEnabled as Boolean = false;
    private var mGpsQuality as Position.Quality = Position.QUALITY_NOT_AVAILABLE;
    private var mHrSensorEnabled as Boolean = false;
    private var mBeatListenerActive as Boolean = false;
    private var mOnboardHrSuppressed as Boolean = false;
    private var mOnboardSuppressedAtMs as Number? = null;
    private var mOnboardSuppressionBlocked as Boolean = false;

    // Persisted configuration & calibrated HRmax anchor
    private var mMode as Number = IntervalEngine.MODE_4X4;
    private var mMaxHr as Number = 185;
    private var mIsCalibratedMaxHr as Boolean = false;
    private var mPreRunMaxHr as Number = 185;
    private var mPreRunWasCalibrated as Boolean = false;
    private var mAudioMode as Number = IntervalAudio.AUDIO_PIEZO;
    private var mAutoEndEnabled as Boolean = true;
    // Outdoor running default: Standard wrist-raise wake (toggleable to Max Awake in Tune / Pause menu)
    private var mKeepAwakeEnabled as Boolean = false;

    private var mPhase as Number = PHASE_LOBBY;
    private var mPage as Number = PAGE_COCKPIT;
    private var mSummaryPage as Number = SUMMARY_HERO;

    private var mGateWarnAtMs as Number? = null;
    private var mDisplayTickCount as Number = 0;
    private var mLastDisplayMode as Number = DISPLAY_HIGH_POWER;
    private var mLastHrmState as Number = HrmManager.STATE_SEARCHING;

    // Managed burn-in-safe AMOLED screen hold state (never auto-wakes arm-down watch!)
    private var mKeepAwakeWindowStartMs as Number? = null;
    private var mLastBacklightPulseMs as Number? = null;
    private var mKeepAwakeRestStartMs as Number? = null;
    private var mKeepAwakeCoolingDown as Boolean = false;
    private var mBacklightPulseCount as Number = 0;

    // Live telemetry & fresh-only HR sanitizer state
    private var mActiveSeconds as Number = 0;
    private var mSystemHr as Number? = null;
    private var mLastSystemHrMs as Number? = null;
    private var mLastSanitizeAttemptMs as Number? = null;
    private var mHrJumpGraceUntilMs as Number? = null;
    private var mSysHrUpRejectCount as Number = 0;
    private var mSysHrDownRejectCount as Number = 0;
    private var mPendingDownHr as Number? = null;

    private var mLiveSpeedMps as Float? = null;
    private var mAvgSpeedMps as Float? = null;
    private var mLiveDistM as Float = 0.0f;
    private var mLiveAltM as Float? = null;
    private var mLastBaroAltMs as Number? = null;
    private var mLiveCadence as Number? = null;
    private var mLiveCalories as Number? = null;

    private var mFitSession as ActivityRecording.Session? = null;
    private var mFitPctMaxField as FitContributor.Field? = null;
    private var mFitGradeField as FitContributor.Field? = null;
    private var mFitZoneSecField as FitContributor.Field? = null;
    private var mFitPeak3sField as FitContributor.Field? = null;
    private var mLastFitPctMax as Number = -1;
    private var mLastFitGrade as Number = -999;
    private var mLastFitZoneSec as Number = -1;
    private var mLastFitPeak3s as Number = -1;

    private var mSavedSummary as Dictionary = {};

    public function initialize() {
        hrm = new HrmManager();
        engine = new IntervalEngine();
        stamina = new StaminaEngine();
        hrSeries = new FullSeriesBuffer();
        elevSeries = new FullSeriesBuffer();
        strainSeries = new FullSeriesBuffer();
        mUiTimer = new Timer.Timer();
        mPostSaveTimer = new Timer.Timer();
        loadPreferences();
        engine.reset(mMode, mMaxHr);
    }

    private function readStorageSafe(key as String) as Application.PropertyValueType {
        try {
            return Application.Storage.getValue(key);
        } catch (e) {
        }
        return null;
    }

    private function writeStorageSafe(key as String, val as Application.PropertyValueType) as Void {
        try {
            Application.Storage.setValue(key, val);
        } catch (e) {
        }
    }

    private function deleteStorageSafe(key as String) as Void {
        try {
            Application.Storage.deleteValue(key);
        } catch (e) {
        }
    }

    private function loadPreferences() as Void {
        mMaxHr = readWatchProfileMaxHr();
        mIsCalibratedMaxHr = false;

        var calHr = readStorageSafe("calibratedMaxHr");
        if (calHr instanceof Number && (calHr as Number) >= 120 && (calHr as Number) <= 230) {
            mMaxHr = calHr as Number;
            mIsCalibratedMaxHr = true;
        }
        var md = readStorageSafe("f4x4Mode");
        if (md instanceof Number && (md as Number) >= 0 && (md as Number) < IntervalEngine.MODE_COUNT) {
            mMode = md as Number;
        }
        var am = readStorageSafe("f4x4AudioMode");
        if (am instanceof Number && (am as Number) >= 0 && (am as Number) < IntervalAudio.AUDIO_MODE_COUNT) {
            mAudioMode = am as Number;
        } else {
            var legacyTones = readStorageSafe("f4x4Tones");
            if (legacyTones instanceof Boolean) {
                mAudioMode = (legacyTones as Boolean) ? IntervalAudio.AUDIO_PIEZO : IntervalAudio.AUDIO_VIBE_ONLY;
            }
        }
        var ae = readStorageSafe("f4x4AutoEnd");
        if (ae instanceof Boolean) {
            mAutoEndEnabled = ae as Boolean;
        }
        var ka = readStorageSafe("f4x4KeepAwake");
        if (ka instanceof Boolean) {
            mKeepAwakeEnabled = ka as Boolean;
        }
    }

    public static function readWatchProfileMaxHr() as Number {
        if (UserProfile has :getHeartRateZones) {
            try {
                var zones = UserProfile.getHeartRateZones(UserProfile.HR_ZONE_SPORT_RUNNING);
                if (zones != null && zones.size() >= 6 && (zones[5] instanceof Number)) {
                    var z5 = zones[5] as Number;
                    if (z5 >= 120 && z5 <= 230) {
                        return z5;
                    }
                }
            } catch (eRun) {
            }
            try {
                var genZones = UserProfile.getHeartRateZones(UserProfile.HR_ZONE_SPORT_GENERIC);
                if (genZones != null && genZones.size() >= 6 && (genZones[5] instanceof Number)) {
                    var g5 = genZones[5] as Number;
                    if (g5 >= 120 && g5 <= 230) {
                        return g5;
                    }
                }
            } catch (eGen) {
            }
        }
        return 185;
    }

    public function setAppActive(active as Boolean) as Void {
        mAppActive = active;
        if (active && mServicesRunning) {
            var nowMs = System.getTimer();
            syncOnboardOpticalHrState(nowMs);
            syncBeatIntervalListener();
            WatchUi.requestUpdate();
        }
    }

    public static function currentSystemDisplayMode() as Number {
        if (System has :getDisplayMode) {
            var mode = System.getDisplayMode();
            if (mode == System.DISPLAY_MODE_OFF) {
                return DISPLAY_OFF;
            }
            if (mode == System.DISPLAY_MODE_LOW_POWER) {
                return DISPLAY_LOW_POWER;
            }
        }
        return DISPLAY_HIGH_POWER;
    }

    public function displayMode() as Number {
        return currentSystemDisplayMode();
    }

    public static function shouldRequestDisplayUpdate(
        displayMode as Number,
        tickCounter as Number,
        prevDisplayMode as Number,
        hrmStateChanged as Boolean
    ) as Boolean {
        if (displayMode == DISPLAY_OFF) {
            return false;
        }
        if (displayMode == DISPLAY_LOW_POWER) {
            if (prevDisplayMode != DISPLAY_LOW_POWER || hrmStateChanged) {
                return true;
            }
            return (tickCounter % LOW_POWER_REDRAW_PERIOD_SEC) == 0;
        }
        return true;
    }

    public function startAppServices() as Void {
        if (mPhase == PHASE_SAVED) {
            return;
        }
        mServicesRunning = true;
        enableHeartRateSensor();
        enableSatIqGps();
        hrm.setSessionPaused(mPhase == PHASE_PAUSED);
        hrm.startListening();
        var nowMs = System.getTimer();
        mHrJumpGraceUntilMs = nowMs + 5000;
        syncOnboardOpticalHrState(nowMs);
        syncBeatIntervalListener();
        if (!mUiTimerRunning) {
            mUiTimer.start(method(:onSecondTimer), 1000, true);
            mUiTimerRunning = true;
        }
        notifyUserInteraction(nowMs);
    }

    private function shutdownRuntimeHardware() as Void {
        if (mUiTimerRunning) {
            try {
                mUiTimer.stop();
            } catch (e) {
            }
            mUiTimerRunning = false;
        }
        stopPostSaveTimer();
        unregisterBeatIntervalListener();
        disableHeartRateSensor();
        disableGps();
        hrm.stopListening();
        mServicesRunning = false;
    }

    private function stopPostSaveTimer() as Void {
        if (mPostSaveTimerRunning) {
            try {
                mPostSaveTimer.stop();
            } catch (e) {
            }
            mPostSaveTimerRunning = false;
        }
    }

    public function stopAppServices() as Void {
        if (mFitSession != null) {
            try {
                var sess = mFitSession as ActivityRecording.Session;
                if (mActiveSeconds >= 10) {
                    engine.flushActiveClimbOnSave();
                    writeSessionFitSummaries();
                    if (sess.isRecording()) {
                        sess.stop();
                    }
                    var ok = sess.save();
                    if (!ok) {
                        try { sess.discard(); } catch (eD) {}
                    }
                } else {
                    if (sess.isRecording()) {
                        sess.stop();
                    }
                    sess.discard();
                }
            } catch (e) {
                try { (mFitSession as ActivityRecording.Session).discard(); } catch (eD2) {}
            }
            clearFitHandles();
        }
        shutdownRuntimeHardware();
    }

    // --- Hardware Sensor & SatIQ GPS Management ---

    private function enableHeartRateSensor() as Void {
        if (mHrSensorEnabled) {
            return;
        }
        try {
            Sensor.setEnabledSensors([Sensor.SENSOR_HEARTRATE] as Array<Sensor.SensorType>);
            Sensor.enableSensorEvents(method(:onSensorEvent));
            mHrSensorEnabled = true;
        } catch (e) {
            mHrSensorEnabled = false;
        }
    }

    public function onSensorEvent(info as Sensor.Info) as Void {
        if (info.heartRate != null && (info.heartRate as Number) > 0) {
            acceptSanitizedSystemHr(info.heartRate as Number, System.getTimer());
        }
    }

    // Symmetric spike/dropout sanitizer for BLE 0x2A37 HR with 700ms deduplication (prevents 2Hz double-counting)
    // and automatic 5s grace window after start/resume/reconnect so genuine HR transitions pass immediately.
    public function acceptSanitizedSystemHr(rawHr as Number, nowMs as Number) as Boolean {
        if (rawHr < 28 || rawHr > 230) {
            return false;
        }
        var inGrace = (mHrJumpGraceUntilMs != null) && (Fmt.elapsedMs(mHrJumpGraceUntilMs as Number, nowMs) > 0)
            && (Fmt.elapsedMs(mHrJumpGraceUntilMs as Number, nowMs) <= 6000);
        var freshPrev = (mSystemHr != null && mLastSystemHrMs != null && Fmt.elapsedMs(nowMs, mLastSystemHrMs) <= 4000);
        var isNewTick = (mLastSanitizeAttemptMs == null || Fmt.elapsedMs(nowMs, mLastSanitizeAttemptMs) >= 700);

        if (!inGrace && freshPrev) {
            var prev = mSystemHr as Number;
            // Upward split-beat spike guard (requires 4s sustained persistence)
            if (rawHr > prev + 22 && (rawHr.toFloat() > prev.toFloat() * 1.32f)) {
                if (isNewTick) {
                    mSysHrUpRejectCount += 1;
                    mLastSanitizeAttemptMs = nowMs;
                }
                if (mSysHrUpRejectCount < 4) {
                    return false;
                }
            } else if (rawHr < prev - 25 && (rawHr.toFloat() < prev.toFloat() * 0.72f)) {
                // Downward 1-second dropout glitch guard (requires 2 consecutive consistent samples <=12 BPM apart)
                if (isNewTick) {
                    if (mPendingDownHr != null && (rawHr - (mPendingDownHr as Number)).abs() <= 12) {
                        mSysHrDownRejectCount += 1;
                    } else {
                        mSysHrDownRejectCount = 1;
                    }
                    mPendingDownHr = rawHr;
                    mLastSanitizeAttemptMs = nowMs;
                }
                if (mSysHrDownRejectCount < 2) {
                    return false;
                }
            }
        }

        mSysHrUpRejectCount = 0;
        mSysHrDownRejectCount = 0;
        mPendingDownHr = null;
        mLastSanitizeAttemptMs = nowMs;
        mSystemHr = rawHr;
        mLastSystemHrMs = nowMs;
        return true;
    }

    private function disableHeartRateSensor() as Void {
        if (!mHrSensorEnabled) {
            mSystemHr = null;
            mLastSystemHrMs = null;
            return;
        }
        // Restore onboard OHR before clearing sensors so back-to-back sessions never stay blind!
        if (mOnboardHrSuppressed) {
            restoreOnboardOpticalHr();
        }
        try {
            Sensor.enableSensorEvents(null);
        } catch (e) {
        }
        try {
            Sensor.setEnabledSensors([] as Array<Sensor.SensorType>);
        } catch (e2) {
        }
        mHrSensorEnabled = false;
        mOnboardHrSuppressed = false;
        mOnboardSuppressedAtMs = null;
        mSystemHr = null;
        mLastSystemHrMs = null;
        mSysHrUpRejectCount = 0;
        mSysHrDownRejectCount = 0;
        mPendingDownHr = null;
    }

    public function syncOnboardOpticalHrState(nowMs as Number) as Void {
        if (!mAppActive || !mServicesRunning || !mHrSensorEnabled) {
            return;
        }
        if (!(Sensor has :disableSensorType) || !(Sensor has :enableSensorType) || !(Sensor has :SENSOR_ONBOARD_HEARTRATE)) {
            return;
        }

        var strapConnected = hrm.isConnected();
        var reconnecting = (hrm.state() == HrmManager.STATE_RECONNECTING);

        if (mOnboardHrSuppressed && strapConnected && mOnboardSuppressedAtMs != null) {
            var sinceSuppressMs = Fmt.elapsedMs(nowMs, mOnboardSuppressedAtMs);
            var hrStale = (mLastSystemHrMs == null)
                || (Fmt.elapsedMs(nowMs, mLastSystemHrMs) >= ONBOARD_SUPPRESS_WATCHDOG_MS);
            if (sinceSuppressMs >= ONBOARD_SUPPRESS_WATCHDOG_MS
                && sinceSuppressMs <= ONBOARD_SUPPRESS_PROVE_WINDOW_MS
                && hrStale) {
                mOnboardSuppressionBlocked = true;
                restoreOnboardOpticalHr();
                return;
            }
        }

        var wantSuppress = !mOnboardSuppressionBlocked && (strapConnected || (mOnboardHrSuppressed && reconnecting));
        if (wantSuppress && !mOnboardHrSuppressed) {
            try {
                Sensor.enableSensorType(Sensor.SENSOR_HEARTRATE);
                var disabled = Sensor.disableSensorType(Sensor.SENSOR_ONBOARD_HEARTRATE);
                if (disabled) {
                    mOnboardHrSuppressed = true;
                    mOnboardSuppressedAtMs = nowMs;
                }
            } catch (e) {
                mOnboardHrSuppressed = false;
                mOnboardSuppressedAtMs = null;
            }
        } else if (!wantSuppress && mOnboardHrSuppressed) {
            restoreOnboardOpticalHr();
        }
    }

    private function restoreOnboardOpticalHr() as Void {
        try {
            if ((Sensor has :enableSensorType) && (Sensor has :SENSOR_ONBOARD_HEARTRATE)) {
                Sensor.enableSensorType(Sensor.SENSOR_HEARTRATE);
                Sensor.enableSensorType(Sensor.SENSOR_ONBOARD_HEARTRATE);
            } else {
                Sensor.setEnabledSensors([Sensor.SENSOR_HEARTRATE] as Array<Sensor.SensorType>);
            }
        } catch (e) {
        }
        mOnboardHrSuppressed = false;
        mOnboardSuppressedAtMs = null;
    }

    private function enableSatIqGps() as Void {
        if (mGpsEnabled) {
            return;
        }
        try {
            if ((Position has :hasConfigurationSupport)
                && (Position has :CONFIGURATION_SAT_IQ)
                && Position.hasConfigurationSupport(Position.CONFIGURATION_SAT_IQ)) {
                var satOpts = {
                    :acquisitionType => Position.LOCATION_CONTINUOUS,
                    :configuration => Position.CONFIGURATION_SAT_IQ
                } as Dictionary;
                Position.enableLocationEvents(satOpts, method(:onPositionEvent));
            } else {
                Position.enableLocationEvents(Position.LOCATION_CONTINUOUS, method(:onPositionEvent));
            }
            mGpsEnabled = true;
        } catch (e) {
            try {
                Position.enableLocationEvents(Position.LOCATION_CONTINUOUS, method(:onPositionEvent));
                mGpsEnabled = true;
            } catch (e2) {
                mGpsEnabled = false;
            }
        }
        // Pick up an already-warm GPS fix immediately if available
        try {
            var pInfo = Position.getInfo();
            if (pInfo != null && pInfo.accuracy != null) {
                mGpsQuality = pInfo.accuracy as Position.Quality;
            }
        } catch (eWarm) {
        }
    }

    private function disableGps() as Void {
        mGpsQuality = Position.QUALITY_NOT_AVAILABLE;
        if (!mGpsEnabled) {
            return;
        }
        try {
            Position.enableLocationEvents(Position.LOCATION_DISABLE, null);
        } catch (e) {
        }
        mGpsEnabled = false;
    }

    public function onPositionEvent(info as Position.Info) as Void {
        if (info.accuracy != null) {
            mGpsQuality = info.accuracy as Position.Quality;
        }
        // NEVER overwrite fresh FR965 barometric altitude with noisy GPS altitude!
        var nowMs = System.getTimer();
        var baroFresh = (mLastBaroAltMs != null && Fmt.elapsedMs(nowMs, mLastBaroAltMs) <= 5000);
        if (!baroFresh && info.altitude != null) {
            mLiveAltM = (info.altitude as Numeric).toFloat();
        }
        if (mLiveSpeedMps == null && info.speed != null) {
            mLiveSpeedMps = (info.speed as Numeric).toFloat();
        }
    }

    private function syncBeatIntervalListener() as Void {
        var wantListen = mAppActive && mServicesRunning && (mPhase == PHASE_ACTIVE) && hrm.isConnected();
        if (!wantListen) {
            unregisterBeatIntervalListener();
            return;
        }
        if (mBeatListenerActive || !(Sensor has :registerSensorDataListener)) {
            return;
        }
        try {
            var hbiOpts = { :enabled => true } as Dictionary;
            var opts = { :period => 1, :heartBeatIntervals => hbiOpts } as Dictionary;
            Sensor.registerSensorDataListener(method(:onHighRateSensorData), opts);
            mBeatListenerActive = true;
        } catch (e) {
            mBeatListenerActive = false;
        }
    }

    private function unregisterBeatIntervalListener() as Void {
        if (!mBeatListenerActive || !(Sensor has :unregisterSensorDataListener)) {
            return;
        }
        try {
            Sensor.unregisterSensorDataListener();
        } catch (e) {
        }
        mBeatListenerActive = false;
    }

    public function onHighRateSensorData(data as Sensor.SensorData) as Void {
        if (mPhase != PHASE_ACTIVE || !hrm.isConnected()) {
            return;
        }
        if ((data has :heartRateData) && data.heartRateData != null) {
            var hrData = data.heartRateData as Sensor.HeartRateData;
            if ((hrData has :heartBeatIntervals) && hrData.heartBeatIntervals != null) {
                var bbi = hrData.heartBeatIntervals;
                if (bbi.size() > 0) {
                    var tRr = System.getTimer();
                    engine.onRrIntervals(bbi, tRr);
                    stamina.onRrIntervals(bbi, true, tRr);
                }
            }
        }
    }

    // --- Burn-In-Safe Maximum Screen-Awake Hold (Never Deadlocks on DISPLAY_OFF, Never Auto-Wakes Arm Down!) ---

    private function resetKeepAwakeWindow() as Void {
        mKeepAwakeCoolingDown = false;
        mKeepAwakeWindowStartMs = null;
        mKeepAwakeRestStartMs = null;
        mLastBacklightPulseMs = null;
    }

    public function notifyUserInteraction(nowMs as Number) as Void {
        if (!mAppActive || !mKeepAwakeEnabled || mPhase == PHASE_SAVED || mPhase == PHASE_PAUSED) {
            return;
        }
        if (mKeepAwakeCoolingDown) {
            if (mKeepAwakeRestStartMs != null && Fmt.elapsedMs(nowMs, mKeepAwakeRestStartMs) >= 1500) {
                mKeepAwakeCoolingDown = false;
                mKeepAwakeRestStartMs = null;
                mKeepAwakeWindowStartMs = nowMs;
                pulseBacklightSafe(nowMs);
            }
            return;
        }
        if (mKeepAwakeWindowStartMs == null) {
            mKeepAwakeWindowStartMs = nowMs;
        }
        if (Fmt.elapsedMs(nowMs, mKeepAwakeWindowStartMs) < KEEP_AWAKE_MAX_WINDOW_MS) {
            if (mLastBacklightPulseMs == null || Fmt.elapsedMs(nowMs, mLastBacklightPulseMs) >= 1000) {
                pulseBacklightSafe(nowMs);
            }
        }
    }

    public function manageScreenKeepAwake(nowMs as Number, dispMode as Number, prevDispMode as Number) as Void {
        if (!mAppActive || !mKeepAwakeEnabled || (mPhase != PHASE_ACTIVE && mPhase != PHASE_LOBBY)) {
            return;
        }
        // Wrist-raise wake cleanly resets cooldown once display rested >= 2.0s in EITHER LOW_POWER or DISPLAY_OFF
        if (prevDispMode != DISPLAY_HIGH_POWER && dispMode == DISPLAY_HIGH_POWER) {
            if (!mKeepAwakeCoolingDown || (mKeepAwakeRestStartMs != null && Fmt.elapsedMs(nowMs, mKeepAwakeRestStartMs) >= 2000)) {
                mKeepAwakeCoolingDown = false;
                mKeepAwakeRestStartMs = null;
                mKeepAwakeWindowStartMs = nowMs;
                pulseBacklightSafe(nowMs);
                return;
            }
        }
        if (mKeepAwakeCoolingDown) {
            // Track rest start across BOTH DISPLAY_LOW_POWER and DISPLAY_OFF; NEVER auto-wake an arm-down watch!
            if (dispMode != DISPLAY_HIGH_POWER && mKeepAwakeRestStartMs == null) {
                mKeepAwakeRestStartMs = nowMs;
            }
            return;
        }
        if (dispMode != DISPLAY_HIGH_POWER) {
            mKeepAwakeWindowStartMs = null;
            return;
        }
        if (mKeepAwakeWindowStartMs == null) {
            mKeepAwakeWindowStartMs = nowMs;
        }
        if (Fmt.elapsedMs(nowMs, mKeepAwakeWindowStartMs) >= KEEP_AWAKE_MAX_WINDOW_MS) {
            mKeepAwakeCoolingDown = true;
            mKeepAwakeRestStartMs = null;
            return;
        }
        if (mLastBacklightPulseMs == null || Fmt.elapsedMs(nowMs, mLastBacklightPulseMs) >= KEEP_AWAKE_PULSE_INTERVAL_MS) {
            pulseBacklightSafe(nowMs);
        }
    }

    private function pulseBacklightSafe(nowMs as Number) as Void {
        mLastBacklightPulseMs = nowMs;
        mBacklightPulseCount += 1;
        if ((Toybox has :Attention) && (Attention has :backlight)) {
            try {
                Attention.backlight(true);
            } catch (e) {
                mKeepAwakeCoolingDown = true;
                mKeepAwakeRestStartMs = null;
            }
        }
    }

    // --- Main 1-Hz Telemetry & State Machine Tick ---

    public function onSecondTimer() as Void {
        var nowMs = System.getTimer();
        var actInfo = Activity.getActivityInfo();

        // Sample ONLY genuinely fresh native HR (no 6s+8s timestamp laundering!)
        var freshSysHr = sampleFreshSystemHeartRate(actInfo, nowMs);

        // Inform HrmManager if external proof is actively alive (OHR suppressed OR fresh R-R stream)
        hrm.setExternalProofAlive(mOnboardHrSuppressed || engine.hasFreshRrStream(nowMs));
        if (mAppActive) {
            hrm.onSecondTickWithHr(nowMs, mPhase == PHASE_ACTIVE, freshSysHr);
            if (hrm.consumeBeatListenerRefreshNeeded()) {
                // Sensor.enableSensorType(SENSOR_HEARTRATE) just ran -> re-arm OHR suppression & R-R listener!
                mOnboardHrSuppressed = false;
                mOnboardSuppressedAtMs = null;
                mHrJumpGraceUntilMs = nowMs + 5000;
                unregisterBeatIntervalListener();
            }
            syncOnboardOpticalHrState(nowMs);
            syncBeatIntervalListener();
        }

        // Unconditionally poll Position.getInfo() at 1 Hz so tunnel/canopy GPS drops degrade mGpsQuality!
        try {
            var pInfo = Position.getInfo();
            if (pInfo != null && pInfo.accuracy != null) {
                mGpsQuality = pInfo.accuracy as Position.Quality;
            }
        } catch (ePos) {
        }

        // Barometer-first altitude per tick (Activity.Info -> Sensor.Info -> GPS only if baro stale > 5s)
        var gotBaroAlt = false;
        if (actInfo != null) {
            if (actInfo.altitude != null) {
                mLiveAltM = (actInfo.altitude as Numeric).toFloat();
                mLastBaroAltMs = nowMs;
                gotBaroAlt = true;
            }
            if (actInfo.elapsedDistance != null) {
                mLiveDistM = (actInfo.elapsedDistance as Numeric).toFloat();
            }
            if (actInfo.currentSpeed != null) {
                mLiveSpeedMps = (actInfo.currentSpeed as Numeric).toFloat();
            } else {
                mLiveSpeedMps = null;
            }
            if (actInfo.averageSpeed != null) {
                mAvgSpeedMps = (actInfo.averageSpeed as Numeric).toFloat();
            }
            if (actInfo.currentCadence != null) {
                mLiveCadence = actInfo.currentCadence as Number;
            } else {
                mLiveCadence = null;
            }
            if (actInfo.calories != null) {
                mLiveCalories = actInfo.calories as Number;
            }
        }
        if (!gotBaroAlt) {
            try {
                var sAlt = Sensor.getInfo();
                if (sAlt != null && sAlt.altitude != null) {
                    mLiveAltM = (sAlt.altitude as Numeric).toFloat();
                    mLastBaroAltMs = nowMs;
                }
            } catch (eBaro) {
            }
        }

        if (mPhase == PHASE_ACTIVE) {
            mActiveSeconds += 1;
            var hrTrusted = hrm.isConnected();
            var liveHr = effectiveHeartRateAt(nowMs);
            var strapRef = hrTrusted ? hrm.strapBpm() : null;

            engine.setGaitTelemetry(hrm.strapWalkingFlag(nowMs), mLiveCadence);
            var engCue = engine.onActiveSecondTick(
                liveHr,
                strapRef,
                hrTrusted,
                mLiveAltM,
                mLiveDistM,
                mLiveSpeedMps,
                mActiveSeconds,
                nowMs
            );

            var autoSavingNow = (mMode == IntervalEngine.MODE_4X4 && mAutoEndEnabled && engine.state() == IntervalEngine.ST_COMPLETE);
            // Drain internal transition flag WITHOUT calling mFitSession.addLap() so Garmin Connect Mobile
            // on the phone NEVER speaks "Lap 1" / "Lap 2" voice prompts over the phone speaker!
            engine.consumeFitLapNeeded();

            // Single per-tick alert priority arbiter (prevents HrmManager drop vibe from being clobbered!)
            var hrmEvt = hrm.consumeHrmEvent();
            var finalCue = resolveTickCue(engCue, hrmEvt);
            if (finalCue != IntervalAudio.CUE_NONE) {
                IntervalAudio.playCue(finalCue, mAudioMode);
            }

            var sysResp = null as Number?;
            try {
                var ami = ActivityMonitor.getInfo();
                if (ami != null && (ami has :respirationRate) && ami.respirationRate != null) {
                    sysResp = ami.respirationRate as Number;
                }
            } catch (eResp) {
            }
            stamina.onSecondTick(nowMs, true, hrTrusted, sysResp);

            hrSeries.pushSecond(liveHr);
            var elevFt = (mLiveAltM != null) ? Fmt.round((mLiveAltM as Float) * 3.28084f) : null;
            elevSeries.pushSecond(elevFt);
            strainSeries.pushSecond(stamina.strainPct());
            writeRecordAndSessionFitFields(liveHr);

            if (autoSavingNow) {
                saveSessionInternal(false);
                return;
            }
        }

        var dispMode = currentSystemDisplayMode();
        var prevDispMode = mLastDisplayMode;
        manageScreenKeepAwake(nowMs, dispMode, prevDispMode);
        mLastDisplayMode = dispMode;

        var hrmState = hrm.state();
        var hrmStateChanged = (hrmState != mLastHrmState);
        mLastHrmState = hrmState;
        mDisplayTickCount += 1;

        if (mAppActive && shouldRequestDisplayUpdate(dispMode, mDisplayTickCount, prevDispMode, hrmStateChanged)) {
            WatchUi.requestUpdate();
        }
    }

    private function resolveTickCue(engCue as Number, hrmEvt as Number) as Number {
        if (engCue == IntervalAudio.CUE_WORKOUT_COMPLETE
            || engCue == IntervalAudio.CUE_REST_START
            || engCue == IntervalAudio.CUE_NEXT_REP_GO) {
            return engCue;
        }
        if (hrmEvt == HrmManager.EVT_DROPPED) {
            return IntervalAudio.CUE_HRM_DROPPED;
        }
        if (engCue != IntervalAudio.CUE_NONE) {
            return engCue;
        }
        if (hrmEvt == HrmManager.EVT_RECONNECTED) {
            return IntervalAudio.CUE_HRM_RECONNECTED;
        }
        return IntervalAudio.CUE_NONE;
    }

    // Returns ONLY a freshly accepted live HR sample on this tick (or null). NEVER launders cached HR!
    private function sampleFreshSystemHeartRate(actInfo as Activity.Info?, nowMs as Number) as Number? {
        var gotFresh = false;
        if (actInfo != null && actInfo.currentHeartRate != null && (actInfo.currentHeartRate as Number) > 0) {
            gotFresh = acceptSanitizedSystemHr(actInfo.currentHeartRate as Number, nowMs);
        } else {
            var sInfo = Sensor.getInfo();
            if (sInfo != null && sInfo.heartRate != null && (sInfo.heartRate as Number) > 0) {
                gotFresh = acceptSanitizedSystemHr(sInfo.heartRate as Number, nowMs);
            }
        }
        if (gotFresh) {
            return mSystemHr;
        }
        if (mLastSystemHrMs != null && Fmt.elapsedMs(nowMs, mLastSystemHrMs) <= 1800) {
            // Accept recent onSensorEvent() push delivered inside the last 1.8s
            return mSystemHr;
        }
        if (mLastSystemHrMs != null && Fmt.elapsedMs(nowMs, mLastSystemHrMs) > 6000) {
            mSystemHr = null;
        }
        return null;
    }

    // --- Strict Dual Pre-Start Gate (Requires BOTH HRM 600 Lock AND Usable GPS Lock) ---

    public function isGpsLocked() as Boolean {
        return mGpsQuality == Position.QUALITY_USABLE || mGpsQuality == Position.QUALITY_GOOD;
    }

    public function canStartFromLobby() as Boolean {
        return hrm.isConnected() && isGpsLocked();
    }

    public function requestStartFromLobby() as Boolean {
        if (mPhase != PHASE_LOBBY) {
            return false;
        }
        var nowMs = System.getTimer();
        if (!canStartFromLobby()) {
            mGateWarnAtMs = nowMs;
            IntervalAudio.playCue(IntervalAudio.CUE_GATE_BLOCKED, mAudioMode);
            if (!hrm.isConnected() && hrm.state() != HrmManager.STATE_RECONNECTING) {
                forceReconnectHrm(false);
            }
            WatchUi.requestUpdate();
            return false;
        }
        mGateWarnAtMs = null;
        startSessionNow();
        return true;
    }

    public function forceReconnectHrm(withHaptic as Boolean) as Void {
        mSystemHr = null;
        mLastSystemHrMs = null;
        mOnboardSuppressionBlocked = false;
        mHrJumpGraceUntilMs = System.getTimer() + 6000;
        engine.clearRrState();
        stamina.onPause();
        hrm.reconnectNow(withHaptic);
    }

    private function startSessionNow() as Void {
        mActiveSeconds = 0;
        mLiveDistM = 0.0f;
        mLiveSpeedMps = null;
        mAvgSpeedMps = null;
        mLiveAltM = null;
        mLastBaroAltMs = null;
        mLiveCadence = null;
        mLiveCalories = null;
        mPreRunMaxHr = mMaxHr;
        mPreRunWasCalibrated = mIsCalibratedMaxHr;
        mLastFitPctMax = -1;
        mLastFitGrade = -999;
        mLastFitZoneSec = -1;
        mLastFitPeak3s = -1;
        mHrJumpGraceUntilMs = System.getTimer() + 5000;
        resetKeepAwakeWindow();

        hrSeries.reset();
        elevSeries.reset();
        strainSeries.reset();
        stamina.reset();
        engine.reset(mMode, mMaxHr);

        createFitSession();
        if (mFitSession != null) {
            try {
                (mFitSession as ActivityRecording.Session).start();
            } catch (e) {
            }
        }

        mPhase = PHASE_ACTIVE;
        mPage = PAGE_COCKPIT;
        hrm.setSessionPaused(false);
        syncBeatIntervalListener();
        IntervalAudio.playCue(IntervalAudio.CUE_SESSION_START, mAudioMode);
        WatchUi.requestUpdate();
    }

    private function createFitSession() as Void {
        clearFitHandles();
        try {
            // Keep session :name <= 15 chars per Connect IQ ActivityRecording SDK guideline
            var sessName = "Norwegian 4x4";
            if (mMode == IntervalEngine.MODE_HILL_CAL) {
                sessName = "Max HR Hill Cal";
            } else if (mMode == IntervalEngine.MODE_HILL_INTERVALS) {
                sessName = "Hill Intervals";
            }
            var fitOpts = {
                :name => sessName,
                :sport => Activity.SPORT_RUNNING,
                :subSport => Activity.SUB_SPORT_GENERIC
            } as Dictionary;
            var sess = ActivityRecording.createSession(fitOpts);
            mFitSession = sess;

            try {
                var pctOpts = {
                    :mesgType => FitContributor.MESG_TYPE_RECORD,
                    :units => WatchUi.loadResource(Rez.Strings.FitPctUnits) as String
                } as Dictionary;
                mFitPctMaxField = sess.createField(
                    WatchUi.loadResource(Rez.Strings.FitPctMaxLabel) as String,
                    FIT_PCT_MAX_RECORD_ID,
                    FitContributor.DATA_TYPE_UINT8,
                    pctOpts
                );
            } catch (e1) {}

            try {
                var gradeOpts = {
                    :mesgType => FitContributor.MESG_TYPE_RECORD,
                    :units => WatchUi.loadResource(Rez.Strings.FitPctUnits) as String
                } as Dictionary;
                mFitGradeField = sess.createField(
                    WatchUi.loadResource(Rez.Strings.FitGradeLabel) as String,
                    FIT_GRADE_RECORD_ID,
                    FitContributor.DATA_TYPE_SINT8,
                    gradeOpts
                );
            } catch (e2) {}

            try {
                var zoneOpts = {
                    :mesgType => FitContributor.MESG_TYPE_SESSION,
                    :units => WatchUi.loadResource(Rez.Strings.FitSecUnits) as String
                } as Dictionary;
                mFitZoneSecField = sess.createField(
                    WatchUi.loadResource(Rez.Strings.FitZoneSecLabel) as String,
                    FIT_ZONE_SEC_SESS_ID,
                    FitContributor.DATA_TYPE_UINT16,
                    zoneOpts
                );
                if (mFitZoneSecField != null) {
                    (mFitZoneSecField as FitContributor.Field).setData(0);
                    mLastFitZoneSec = 0;
                }
            } catch (e3) {}

            try {
                var pkOpts = {
                    :mesgType => FitContributor.MESG_TYPE_SESSION,
                    :units => WatchUi.loadResource(Rez.Strings.FitBpmUnits) as String
                } as Dictionary;
                mFitPeak3sField = sess.createField(
                    WatchUi.loadResource(Rez.Strings.FitPeak3sLabel) as String,
                    FIT_PEAK_3S_SESS_ID,
                    FitContributor.DATA_TYPE_UINT8,
                    pkOpts
                );
            } catch (e4) {}
        } catch (e) {
            mFitSession = null;
        }
    }

    // Smart-Recording compliant: only calls setData() when integer value changes; writes 0 on HRM dropout
    // so charts don't flatline, and continuously updates MESG_TYPE_SESSION fields while recording!
    private function writeRecordAndSessionFitFields(liveHr as Number?) as Void {
        var pct = engine.pctOfMax(liveHr);
        var pctVal = (pct != null) ? Fmt.clampInt(pct as Number, 0, 200) : 0;
        if (mFitPctMaxField != null && pctVal != mLastFitPctMax && (pct != null || mLastFitPctMax > 0)) {
            try {
                (mFitPctMaxField as FitContributor.Field).setData(pctVal);
                mLastFitPctMax = pctVal;
            } catch (e1) {
            }
        }
        var gr = engine.liveGradePct();
        if (mFitGradeField != null && gr != null) {
            var grVal = Fmt.clampInt(Fmt.round(gr as Float), -50, 50);
            if (grVal != mLastFitGrade) {
                try {
                    (mFitGradeField as FitContributor.Field).setData(grVal);
                    mLastFitGrade = grVal;
                } catch (e2) {
                }
            }
        }
        writeSessionFitSummaries();
    }

    private function writeSessionFitSummaries() as Void {
        var zSec = Fmt.clampInt(engine.totalZoneWorkSec(), 0, 65000);
        if (mFitZoneSecField != null && zSec != mLastFitZoneSec) {
            try {
                (mFitZoneSecField as FitContributor.Field).setData(zSec);
                mLastFitZoneSec = zSec;
            } catch (e1) {
            }
        }
        var pk3 = engine.sustainedPeakHr();
        if (mFitPeak3sField != null && pk3 != null) {
            var pkVal = Fmt.clampInt(pk3 as Number, 0, 250);
            if (pkVal != mLastFitPeak3s) {
                try {
                    (mFitPeak3sField as FitContributor.Field).setData(pkVal);
                    mLastFitPeak3s = pkVal;
                } catch (e2) {
                }
            }
        }
    }

    private function clearFitHandles() as Void {
        mFitSession = null;
        mFitPctMaxField = null;
        mFitGradeField = null;
        mFitZoneSecField = null;
        mFitPeak3sField = null;
    }

    public function pauseSession() as Void {
        if (mPhase != PHASE_ACTIVE) {
            return;
        }
        writeSessionFitSummaries();
        if (mFitSession != null) {
            try {
                if ((mFitSession as ActivityRecording.Session).isRecording()) {
                    (mFitSession as ActivityRecording.Session).stop();
                }
            } catch (e) {
            }
        }
        mPhase = PHASE_PAUSED;
        engine.onSessionPause();
        stamina.onPause();
        hrm.setSessionPaused(true);
        unregisterBeatIntervalListener();
        IntervalAudio.playCue(IntervalAudio.CUE_PAUSE, mAudioMode);
        WatchUi.requestUpdate();
    }

    public function resumeSession() as Void {
        if (mPhase != PHASE_PAUSED) {
            return;
        }
        if (mFitSession != null) {
            try {
                if (!(mFitSession as ActivityRecording.Session).isRecording()) {
                    (mFitSession as ActivityRecording.Session).start();
                }
            } catch (e) {
            }
        }
        var nowMs = System.getTimer();
        mHrJumpGraceUntilMs = nowMs + 5000;
        resetKeepAwakeWindow();
        engine.onSessionResume(effectiveHeartRateAt(nowMs), mLiveAltM);
        mPhase = PHASE_ACTIVE;
        hrm.setSessionPaused(false);
        syncBeatIntervalListener();
        notifyUserInteraction(nowMs);
        IntervalAudio.playCue(IntervalAudio.CUE_RESUME, mAudioMode);
        WatchUi.requestUpdate();
    }

    public function saveSession() as Void {
        saveSessionInternal(true);
    }

    private function saveSessionInternal(playConfirmCue as Boolean) as Void {
        if (mPhase != PHASE_ACTIVE && mPhase != PHASE_PAUSED) {
            return;
        }
        engine.flushActiveClimbOnSave();
        writeSessionFitSummaries();

        // MUST stop() BEFORE snapshotting Activity.Info so Garmin finalizes averageSpeed, calories & avgHR!
        if (mFitSession != null) {
            try {
                if ((mFitSession as ActivityRecording.Session).isRecording()) {
                    (mFitSession as ActivityRecording.Session).stop();
                }
            } catch (eStop) {
            }
        }

        mPreSaveRecHrs = readNativeRecoveryHours();
        // Never silently overwrite mMaxHr on save — present explicit SET MAX Y vs KEEP X choice on After-Action!
        captureSavedSummary(false);

        var fitSavedOk = true;
        if (mFitSession != null) {
            try {
                fitSavedOk = (mFitSession as ActivityRecording.Session).save();
                if (!fitSavedOk) {
                    try { (mFitSession as ActivityRecording.Session).discard(); } catch (eD) {}
                }
            } catch (eSave) {
                fitSavedOk = false;
                try { (mFitSession as ActivityRecording.Session).discard(); } catch (eD2) {}
            }
            clearFitHandles();
        }
        mSavedSummary[:fitSaved] = fitSavedOk;

        mPhase = PHASE_SAVED;
        mSummaryPage = SUMMARY_HERO;
        shutdownRuntimeHardware();
        schedulePostSaveRecoveryRefresh();
        if (playConfirmCue) {
            IntervalAudio.playCue(IntervalAudio.CUE_SAVE_DONE, mAudioMode);
        }
        WatchUi.requestUpdate();
    }

    private function schedulePostSaveRecoveryRefresh() as Void {
        stopPostSaveTimer();
        mPostSaveAttempts = 0;
        try {
            mPostSaveTimer.start(method(:onPostSaveRecoveryRefresh), POST_SAVE_SETTLE_DELAY_MS, false);
            mPostSaveTimerRunning = true;
        } catch (e) {
            mPostSaveTimerRunning = false;
        }
    }

    // Multi-step post-save settle check (2.5s / 5.0s / 8.0s) while keeping GPS/BLE/ANT+ 100% OFF
    public function onPostSaveRecoveryRefresh() as Void {
        mPostSaveTimerRunning = false;
        if (mPhase != PHASE_SAVED) {
            return;
        }
        mPostSaveAttempts += 1;
        var recHrs = readNativeRecoveryHours();
        if (recHrs >= 0 && (recHrs != mPreSaveRecHrs || mPostSaveAttempts >= 3)) {
            mSavedSummary[:recHrs] = recHrs;
            WatchUi.requestUpdate();
            return;
        }
        if (mPostSaveAttempts < 3) {
            try {
                mPostSaveTimer.start(method(:onPostSaveRecoveryRefresh), (mPostSaveAttempts == 1) ? 2500 : 3000, false);
                mPostSaveTimerRunning = true;
            } catch (e) {
            }
        }
    }

    private function readNativeRecoveryHours() as Number {
        try {
            var mon = ActivityMonitor.getInfo();
            if (mon != null && (mon has :timeToRecovery) && (mon.timeToRecovery instanceof Number)) {
                return mon.timeToRecovery as Number;
            }
        } catch (e) {
        }
        return -1;
    }

    private function captureSavedSummary(hillAutoApplied as Boolean) as Void {
        var actInfo = Activity.getActivityInfo();
        var durSec = mActiveSeconds;
        var distM = mLiveDistM;
        var avgSpd = (mAvgSpeedMps != null) ? (mAvgSpeedMps as Float) : 0.0f;
        var kcal = (mLiveCalories != null) ? (mLiveCalories as Number) : -1;
        var avgHr = (engine.avgSessionBpm() != null) ? (engine.avgSessionBpm() as Number) : 0;

        if (actInfo != null) {
            if (actInfo.timerTime != null && (actInfo.timerTime as Number) >= 1000) {
                var nativeSec = (actInfo.timerTime as Number) / 1000;
                if (nativeSec > durSec) { durSec = nativeSec; }
            }
            if (actInfo.elapsedDistance != null && (actInfo.elapsedDistance as Numeric).toFloat() > distM) {
                distM = (actInfo.elapsedDistance as Numeric).toFloat();
            }
            if (actInfo.averageSpeed != null && (actInfo.averageSpeed as Numeric).toFloat() > 0.0f) {
                avgSpd = (actInfo.averageSpeed as Numeric).toFloat();
            }
            if (actInfo.calories != null && (actInfo.calories as Number) > 0) {
                kcal = actInfo.calories as Number;
            }
            if (actInfo.averageHeartRate != null && (actInfo.averageHeartRate as Number) > 0) {
                avgHr = actInfo.averageHeartRate as Number;
            }
        }
        if (avgSpd <= 0.0f && durSec > 0 && distM > 5.0f) {
            avgSpd = distM / durSec.toFloat();
        }

        var pk15 = (engine.sustainedPeakHr() != null) ? (engine.sustainedPeakHr() as Number) : 0;
        var newMax = (engine.newMaxHrObserved() != null) ? (engine.newMaxHrObserved() as Number) : 0;

        // Explicit After-Action Binary Choice ("SET MAX Y" vs "KEEP X"):
        //   - HILL MAX HR mode: offered whenever pk15 >= 120 and differs from prior Max HR (supports BOTH
        //     upward AND downward recalibration, e.g. 177 -> 174 or 177 -> 180!)
        //   - NORWEGIAN 4x4 mode: offered whenever pk15 > prior Max HR
        var offerMax = 0;
        if (mMode == IntervalEngine.MODE_HILL_CAL && pk15 >= 120 && (!mPreRunWasCalibrated || pk15 != mPreRunMaxHr)) {
            offerMax = pk15;
        } else if (newMax > mPreRunMaxHr) {
            offerMax = newMax;
        }

        mSavedSummary = {
            :mode => mMode,
            :durationSec => durSec,
            :zoneWorkSec => engine.totalZoneWorkSec(),
            :above60Sec => engine.totalAbove60Sec(),
            :above70Sec => engine.totalAbove60Sec(),
            :hillGoalDone => engine.isHillGoalReached(),
            :completedReps => engine.completedReps(),
            :distM => distM,
            :avgSpeedMps => avgSpd,
            :avgHr => avgHr,
            :peak3sHr => pk15,
            :ascentFt => engine.totalAscentFeet(),
            :kcal => kcal,
            :recHrs => -1,
            :maxHrUsed => mPreRunMaxHr,
            :prevMaxHr => mPreRunMaxHr,
            :calAutoApplied => hillAutoApplied,
            :calMaxHr => pk15,
            :validClimbs => engine.validClimbs(),
            :offerMaxHr => offerMax,
            :choicePending => (offerMax > 0),
            :choiceMade => 0,
            :ratchetApplied => false,
            :fitSaved => true
        } as Dictionary;
    }

    public function discardSession() as Void {
        if (mFitSession != null) {
            try {
                if ((mFitSession as ActivityRecording.Session).isRecording()) {
                    (mFitSession as ActivityRecording.Session).stop();
                }
                (mFitSession as ActivityRecording.Session).discard();
            } catch (e) {
            }
            clearFitHandles();
        }
        // Restore pre-run Max HR cleanly (discarding a bad Hill Cal never leaves stale calibration!)
        mMaxHr = mPreRunMaxHr;
        mIsCalibratedMaxHr = mPreRunWasCalibrated;
        mPhase = PHASE_LOBBY;
        mPage = PAGE_COCKPIT;
        mActiveSeconds = 0;
        mLiveDistM = 0.0f;
        mLiveSpeedMps = null;
        mAvgSpeedMps = null;
        mLiveAltM = null;
        mLastBaroAltMs = null;
        mLiveCadence = null;
        mLiveCalories = null;
        mOnboardSuppressionBlocked = false;
        resetKeepAwakeWindow();
        hrSeries.reset();
        elevSeries.reset();
        strainSeries.reset();
        stamina.reset();
        engine.reset(mMode, mMaxHr);
        hrm.resetForLobby();
        unregisterBeatIntervalListener();
        WatchUi.requestUpdate();
    }

    public function returnToLobby() as Void {
        stopPostSaveTimer();
        mPhase = PHASE_LOBBY;
        mPage = PAGE_COCKPIT;
        mSummaryPage = SUMMARY_HERO;
        mActiveSeconds = 0;
        mGateWarnAtMs = null;
        mLiveDistM = 0.0f;
        mLiveSpeedMps = null;
        mAvgSpeedMps = null;
        mLiveAltM = null;
        mLastBaroAltMs = null;
        mLiveCadence = null;
        mLiveCalories = null;
        mOnboardSuppressionBlocked = false;
        resetKeepAwakeWindow();
        hrSeries.reset();
        elevSeries.reset();
        strainSeries.reset();
        stamina.reset();
        engine.reset(mMode, mMaxHr);
        hrm.resetForLobby();
        startAppServices();
        WatchUi.requestUpdate();
    }

    // --- Shared Single Source of Truth for Saved Page 3/3 Max HR Action ---

    public function pendingSummaryMaxHr() as Number {
        if (mPhase != PHASE_SAVED) {
            return 0;
        }
        if (mSavedSummary.hasKey(:ratchetApplied) && (mSavedSummary[:ratchetApplied] instanceof Boolean)
            && (mSavedSummary[:ratchetApplied] as Boolean)) {
            return 0;
        }
        if (mSavedSummary.hasKey(:offerMaxHr) && (mSavedSummary[:offerMaxHr] instanceof Number)) {
            var offer = mSavedSummary[:offerMaxHr] as Number;
            if (offer >= 120 && offer <= 230 && offer != mMaxHr) {
                return offer;
            }
        }
        return 0;
    }

    public function isSummaryMaxChoicePending() as Boolean {
        if (mPhase != PHASE_SAVED) {
            return false;
        }
        return mSavedSummary.hasKey(:choicePending)
            && (mSavedSummary[:choicePending] instanceof Boolean)
            && (mSavedSummary[:choicePending] as Boolean)
            && (pendingSummaryMaxHr() > 0);
    }

    public function resolveSummaryMaxHrChoice(acceptNew as Boolean) as Boolean {
        if (!isSummaryMaxChoicePending()) {
            return false;
        }
        var offer = pendingSummaryMaxHr();
        mSavedSummary[:choicePending] = false;
        if (acceptNew && offer >= 120) {
            saveCalibratedMaxHr(offer);
            mSavedSummary[:ratchetApplied] = true;
            mSavedSummary[:calAutoApplied] = true;
            mSavedSummary[:choiceMade] = 1;
            IntervalAudio.playCue(IntervalAudio.CUE_R2D2_LOCK_IN, mAudioMode);
        } else {
            mSavedSummary[:choiceMade] = -1;
            hrm.feedbackTick();
        }
        WatchUi.requestUpdate();
        return true;
    }

    public function applyObservedNewMaxHrFromSummary() as Boolean {
        return resolveSummaryMaxHrChoice(true);
    }

    public function jumpToSummaryDonePage() as Void {
        mSummaryPage = SUMMARY_DONE;
        hrm.feedbackTick();
        WatchUi.requestUpdate();
    }

    // --- Configuration & Calibration Setters ---

    public function stepMode(dir as Number) as Void {
        if (mPhase != PHASE_LOBBY) {
            return;
        }
        mMode = (mMode + ((dir >= 0) ? 1 : (IntervalEngine.MODE_COUNT - 1))) % IntervalEngine.MODE_COUNT;
        engine.reset(mMode, mMaxHr);
        writeStorageSafe("f4x4Mode", mMode);
        hrm.feedbackTick();
        WatchUi.requestUpdate();
    }

    public function adjustMaxHr(delta as Number) as Void {
        saveCalibratedMaxHr(Fmt.clampInt(mMaxHr + delta, 120, 230));
        hrm.feedbackTick();
        WatchUi.requestUpdate();
    }

    public function saveCalibratedMaxHr(bpm as Number) as Void {
        mMaxHr = Fmt.clampInt(bpm, 120, 230);
        mIsCalibratedMaxHr = true;
        engine.configureMaxHr(mMaxHr);
        writeStorageSafe("calibratedMaxHr", mMaxHr);
    }

    public function resetMaxHrToWatch() as Void {
        mMaxHr = readWatchProfileMaxHr();
        mIsCalibratedMaxHr = false;
        engine.configureMaxHr(mMaxHr);
        deleteStorageSafe("calibratedMaxHr");
        hrm.feedbackTick();
        WatchUi.requestUpdate();
    }

    public function cycleAudioMode() as Void {
        mAudioMode = (mAudioMode + 1) % IntervalAudio.AUDIO_MODE_COUNT;
        writeStorageSafe("f4x4AudioMode", mAudioMode);
        hrm.feedbackTick();
        WatchUi.requestUpdate();
    }

    public function toggleAutoEnd() as Void {
        mAutoEndEnabled = !mAutoEndEnabled;
        writeStorageSafe("f4x4AutoEnd", mAutoEndEnabled);
        hrm.feedbackTick();
        WatchUi.requestUpdate();
    }

    public function toggleKeepAwake() as Void {
        mKeepAwakeEnabled = !mKeepAwakeEnabled;
        resetKeepAwakeWindow();
        writeStorageSafe("f4x4KeepAwake", mKeepAwakeEnabled);
        hrm.feedbackTick();
        WatchUi.requestUpdate();
    }

    public function nextPage() as Void {
        mPage = (mPage + 1) % PAGE_COUNT;
        WatchUi.requestUpdate();
    }

    public function prevPage() as Void {
        mPage = (mPage + PAGE_COUNT - 1) % PAGE_COUNT;
        WatchUi.requestUpdate();
    }

    public function jumpToCockpitPage() as Void {
        if (mPage != PAGE_COCKPIT) {
            mPage = PAGE_COCKPIT;
            hrm.feedbackTick();
            WatchUi.requestUpdate();
        }
    }

    public function nextSummaryPage() as Void {
        mSummaryPage = (mSummaryPage + 1) % SUMMARY_PAGE_COUNT;
        WatchUi.requestUpdate();
    }

    public function prevSummaryPage() as Void {
        mSummaryPage = (mSummaryPage + SUMMARY_PAGE_COUNT - 1) % SUMMARY_PAGE_COUNT;
        WatchUi.requestUpdate();
    }

    // --- Public Telemetry & State Accessors ---

    public function effectiveHeartRate() as Number? {
        return effectiveHeartRateAt(System.getTimer());
    }

    public function effectiveHeartRateAt(nowMs as Number) as Number? {
        if (hrm.isConnected()) {
            var rrBpm = engine.instantaneousBpm(nowMs);
            if (rrBpm != null && (rrBpm as Number) > 0) {
                return rrBpm;
            }
            if (mSystemHr != null && mLastSystemHrMs != null && Fmt.elapsedMs(nowMs, mLastSystemHrMs) <= 6000) {
                return mSystemHr;
            }
            var sb = hrm.strapBpm();
            if (sb != null && (sb as Number) > 0) {
                return sb;
            }
        }
        if (mSystemHr != null && mLastSystemHrMs != null && Fmt.elapsedMs(nowMs, mLastSystemHrMs) <= 6000) {
            return mSystemHr;
        }
        return null;
    }

    public function isGateWarningActive() as Boolean {
        return mGateWarnAtMs != null && Fmt.elapsedMs(System.getTimer(), mGateWarnAtMs) <= 4500;
    }

    public function phase() as Number { return mPhase; }
    public function mode() as Number { return mMode; }
    public function page() as Number { return mPage; }
    public function summaryPage() as Number { return mSummaryPage; }
    public function maxHr() as Number { return mMaxHr; }
    public function isCalibratedMaxHr() as Boolean { return mIsCalibratedMaxHr; }
    public function audioMode() as Number { return mAudioMode; }
    public function autoEndEnabled() as Boolean { return mAutoEndEnabled; }
    public function keepAwakeEnabled() as Boolean { return mKeepAwakeEnabled; }
    public function activeSeconds() as Number { return mActiveSeconds; }
    public function gpsQuality() as Position.Quality { return mGpsQuality; }
    public function liveSpeedMps() as Float? { return mLiveSpeedMps; }
    public function avgSpeedMps() as Float? { return mAvgSpeedMps; }
    public function liveDistM() as Float { return mLiveDistM; }
    public function liveAltM() as Float? { return mLiveAltM; }
    public function liveCadence() as Number? { return mLiveCadence; }
    public function liveCalories() as Number? { return mLiveCalories; }
    public function savedSummary() as Dictionary { return mSavedSummary; }

    public function areRuntimeServicesActive() as Boolean { return mServicesRunning; }
    public function isGpsHardwareEnabled() as Boolean { return mGpsEnabled; }
    public function isBeatIntervalListenerActive() as Boolean { return mBeatListenerActive; }
    public function isOnboardOpticalHrSuppressed() as Boolean { return mOnboardHrSuppressed; }
    public function isPostSaveSettlePending() as Boolean { return mPostSaveTimerRunning; }
    public function backlightPulseCountForTest() as Number { return mBacklightPulseCount; }
    public function isKeepAwakeCoolingDownForTest() as Boolean { return mKeepAwakeCoolingDown; }

    // Deterministic test/preview seams
    public function setGpsQualityForTest(q as Position.Quality) as Void {
        mGpsQuality = q;
    }

    public function setSystemHrSampleForTest(hr as Number?, atMs as Number?) as Void {
        mSystemHr = hr;
        mLastSystemHrMs = atMs;
    }

    public function setPreviewStateForTest(
        phase as Number,
        mode as Number,
        page as Number,
        summaryPage as Number,
        activeSec as Number,
        distM as Float,
        speedMps as Float?,
        avgSpd as Float?,
        cadence as Number?,
        kcal as Number?,
        savedSummary as Dictionary?
    ) as Void {
        mPhase = phase;
        mMode = mode;
        mPage = page;
        mSummaryPage = summaryPage;
        mActiveSeconds = activeSec;
        mLiveDistM = distM;
        mLiveSpeedMps = speedMps;
        mAvgSpeedMps = avgSpd;
        mLiveCadence = cadence;
        mLiveCalories = kcal;
        if (savedSummary != null) {
            mSavedSummary = savedSummary as Dictionary;
        }
    }
}
