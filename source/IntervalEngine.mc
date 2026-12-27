import Toybox.Lang;
import Toybox.Math;

// Clinical NTNU CERG Norwegian 4x4 Stride-Triggered Interval State Machine + Cumulative Hill Intervals (80%+ HIIT)
// + Auto-Hill GPS/Barometer Max HR Calibration Engine + Anti-Harmonic 3-Layer Split-Beat ECG R-R Artifact Filter.
//
// Core Guarantees:
//   1. Norwegian 4x4 (Helgerud et al. 2007 / NTNU CERG):
//      - 4s confirmed break into running stride (HRM 600 AntPlus.RunningDynamicsData.walkingFlag == false,
//        with FR965 wrist cadence + SatIQ GPS velocity fallback) fires CUE_INTERVAL_START and starts the 4:00 clock.
//      - Reaching >= 85% HRmax for 2s fires CUE_R2D2_LOCK_IN target-zone confirmation (90s natural ramp grace).
//      - > 95% HRmax warns CUE_TOO_HIGH; dipping < 85% after reaching zone (or stalling >90s) warns CUE_TOO_LOW;
//        strap loss freezes the clock cleanly without false low-HR spam.
//      - 3:00 Active Recovery uses NTNU CERG's 60-70% HRmax band (warns JOG UP only below 60% HRmax on Reps 1-3).
//   2. Hill Intervals (MODE_HILL_INTERVALS):
//      - Purely cumulative open-ended hill repeats (ZERO 4-minute rep timer or 4-minute stop alerts).
//      - Accumulates 16:00 (960s) >= 80% HRmax (ACSM / Garmin Z4+Z5 HIIT threshold) and 25:00 (1500s) >= 60% HRmax,
//        alerting CUE_WORKOUT_COMPLETE once when done without auto-ending.
//   3. Auto-Hill MAX HR CAL works open-ended on any hill via 4-phase relative terrain tracking + 15s sustained ECG mean.
class IntervalEngine {
    public static const MODE_4X4            = 0;
    public static const MODE_HILL_CAL       = 1;
    public static const MODE_HILL_INTERVALS = 2;
    public static const MODE_HILL_LAPS      = 2; // Alias
    public static const MODE_COUNT          = 3;

    public static const TOTAL_REPS          = 4;
    public static const WORK_DURATION_SEC   = 240; // 4:00 clinical CERG interval per rep x 4
    public static const REST_DURATION_SEC   = 180; // 3:00 active recovery (60-70% HRmax) per rep
    public static const STRIDE_CONFIRM_SEC  = 4;   // 4s sustained running stride starts 4:00 interval clock
    public static const WORK_RAMP_GRACE_SEC = 90;  // 90s natural cardiac lag ramp window inside 4:00 interval

    // Hill Intervals cumulative volume targets (16:00 >= 80% HRmax + 25:00 total >= 60% HRmax; never auto-ends)
    public static const HILL_TARGET_80_SEC      = 960;
    public static const HILL_TARGET_60_SEC      = 1500;
    public static const HILL_LAPS_TARGET_85_SEC = 960;  // Legacy alias
    public static const HILL_LAPS_TARGET_70_SEC = 1500; // Legacy alias

    // Norwegian 4x4 states
    public static const ST_WAIT_STRIDE    = 0; // Waiting for 4s running stride to trigger 4:00 interval timer
    public static const ST_RAMP_UP        = 0; // Alias
    public static const ST_WORK_RUNNING   = 1; // 4:00 interval clock actively counting down
    public static const ST_WORK_FROZEN    = 2; // Strap signal lost mid-interval: 4:00 clock paused until strap returns
    public static const ST_REST           = 3; // 3:00 active recovery (60-70% HRmax) / Rep 4 cooldown
    public static const ST_COMPLETE       = 4; // All 4 reps + 4th 3:00 rest finished

    // 4-Phase Relative Terrain Hill Detector states (works across any elevation floor/ridge topology)
    public static const CAL_BOTTOM        = 0; // At the bottom / flat valley floor (any elevation)
    public static const CAL_ASCENDING     = 1; // Ascending uphill
    public static const CAL_TOP           = 2; // At the top / summit / crest before descending
    public static const CAL_DESCENDING    = 3; // Descending downhill (same hill or down the far side)

    // Aliases
    public static const CAL_WARMUP        = 0;
    public static const CAL_CLIMBING      = 1;
    public static const CAL_DESCENT       = 3;

    public static const RR_MIN_MS         = 260;  // 230.8 BPM ceiling
    public static const RR_MAX_MS         = 2200; // 27.3 BPM floor
    public static const RR_STALE_MS       = 3500; // Fast sprint responsiveness
    public static const PEAK_WIN_SEC      = 15;   // 15-second sustained rolling ECG HRmax window (~45 beats)

    private static const GRADE_WIN        = 5;    // 5-second smoothed grade window (cuts V-turnaround lag 40%)

    // Active mode & HRmax anchor
    private var mMode as Number = MODE_4X4;
    private var mMaxHr as Number = 185;
    private var mWorkLowBpm as Number = 158;     // 85% HRmax (Norwegian 4x4 target floor)
    private var mHillWorkLowBpm as Number = 148; // 80% HRmax (Hill Intervals HIIT / Z4 floor)
    private var mWorkHighBpm as Number = 175;    // 95% HRmax (Redline ceiling)
    private var mRestLowBpm as Number = 111;     // 60% HRmax (CERG 60-70% active recovery floor)

    // Gait / Running-stride telemetry (HRM 600 ANT+ walkingFlag + FR965 wrist cadence)
    private var mStrapWalkingFlag as Boolean? = null;
    private var mLiveCadenceSpm as Number? = null;
    private var mIsRunningGait as Boolean = false;
    private var mStrideConfirmSec as Number = 0;
    private var mNonRunRampSec as Number = 0;

    // 4x4 & Hill Intervals state
    private var mState as Number = ST_WAIT_STRIDE;
    private var mRep as Number = 1;
    private var mCompletedReps as Number = 0;
    private var mWorkRemSec as Number = WORK_DURATION_SEC;
    private var mRestRemSec as Number = REST_DURATION_SEC;
    private var mCooldownSec as Number = 0;
    private var mTotalZoneWorkSec as Number = 0;
    private var mTotalAbove60Sec as Number = 0;
    private var mFrozenTotalSec as Number = 0;
    private var mReachedZoneThisRep as Boolean = false;
    private var mBelowWorkWarnActive as Boolean = false;
    private var mHill80Reached as Boolean = false;
    private var mHillGoalReached as Boolean = false;
    private var mHillInZoneOnClimb as Boolean = false;
    private var mWarmedAbove60 as Boolean = false;

    private var mAboveTargetSec as Number = 0;
    private var mBelowWorkSec as Number = 0;
    private var mAboveHighSec as Number = 0;
    private var mBelowRestSec as Number = 0;
    private var mTooHighActive as Boolean = false;
    private var mTooLowRestActive as Boolean = false;
    private var mHrLostActive as Boolean = false;
    private var mLastLowAlertSec as Number? = null;
    private var mLastHighAlertSec as Number? = null;
    private var mLastLockAudioSec as Number? = null;
    private var mNeedFitLap as Boolean = false;

    // Auto-Hill Calibration & Barometric Kinematics state
    private var mCalState as Number = CAL_WARMUP;
    private var mAltHist as Array<Float>;
    private var mDistHist as Array<Float>;
    private var mHistCount as Number = 0;
    private var mHistHead as Number = 0;
    private var mLiveGradePct as Float? = null;
    private var mPrevAltM as Float? = null;
    private var mAscentRefAltM as Float? = null;
    private var mTotalAscentM as Float = 0.0f;

    private var mValleyAltM as Float? = null;
    private var mValleyDistM as Float = 0.0f;
    private var mLastStepAltDeltaM as Float = 0.0f;
    private var mShortGradePct as Float = 0.0f;
    private var mShortVamMps as Float = 0.0f;
    private var mFlatCruiseSec as Number = 0;
    private var mUphillEntrySec as Number = 0;
    private var mDownhillEntrySec as Number = 0;
    private var mClimbStartAltM as Float = 0.0f;
    private var mClimbPeakAltM as Float = 0.0f;
    private var mClimbPeakDistM as Float = 0.0f;
    private var mClimbSec as Number = 0;
    private var mPhaseHoldSec as Number = 0;
    private var mCurrentClimbCounted as Boolean = false;
    private var mPreClimbBest15s as Number = 0;
    private var mPendingCrestChirp as Boolean = false;
    private var mPostCrestEvalSec as Number = 0;

    private var mValidClimbs as Number = 0;
    private var mAttemptedClimbs as Number = 0;

    // 15-second sustained rolling mean HR tracker (strictly consecutive trusted HRM 600 samples)
    private var mHr15Buf as Array<Number>;
    private var mHr15Sum as Number = 0;
    private var mHr15Count as Number = 0;
    private var mHr15Head as Number = 0;
    private var mSustainedPeakHr as Number = 0;
    private var mNewMaxHrObserved as Number? = null;
    private var mRrDivergeSec as Number = 0;

    // Anti-harmonic 3-layer Split-Beat + Asymmetric Filter + 3-Beat Median ECG R-R DSP
    private var mRecentRr as Array<Number>;
    private var mSortTmp as Array<Number>;
    private var mRecentCount as Number = 0;
    private var mRecentHead as Number = 0;
    private var mPrevValidRr as Number? = null;
    private var mConsecutiveRejects as Number = 0;
    private var mLastRejectedRr as Number? = null;
    private var mPendingShortRr as Number? = null;
    private var mPendingShortAtMs as Number? = null;
    private var mConsecutiveRecombines as Number = 0;
    private var mMed3Rr as Array<Number>;
    private var mMed3Count as Number = 0;
    private var mMed3Head as Number = 0;
    private var mLastRrAtMs as Number? = null;

    private var mInstBpm as Float? = null;
    private var mDisplayBpm as Float? = null;
    private var mBpmSum as Float = 0.0f;
    private var mBpmCount as Number = 0;

    public function initialize() {
        mAltHist = new Array<Float>[GRADE_WIN];
        mDistHist = new Array<Float>[GRADE_WIN];
        mHr15Buf = new Array<Number>[PEAK_WIN_SEC];
        mRecentRr = new Array<Number>[5];
        mSortTmp = new Array<Number>[5];
        mMed3Rr = new Array<Number>[3];
        reset(MODE_4X4, 185);
    }

    // Exact integer ceil(85%, 80%, 60%) and floor(95%) eliminate IEEE-754 float32 200*0.60f=120.000008 -> 121 drift!
    public static function workLowForMax(maxHr as Number) as Number {
        return (maxHr * 85 + 99) / 100;
    }

    public static function hillWorkLowForMax(maxHr as Number) as Number {
        return (maxHr * 80 + 99) / 100;
    }

    public static function workHighForMax(maxHr as Number) as Number {
        return (maxHr * 95) / 100;
    }

    public static function restLowForMax(maxHr as Number) as Number {
        return (maxHr * 60 + 99) / 100;
    }

    public function configureMaxHr(maxHr as Number) as Void {
        mMaxHr = Fmt.clampInt(maxHr, 120, 230);
        mWorkLowBpm = workLowForMax(mMaxHr);
        mHillWorkLowBpm = hillWorkLowForMax(mMaxHr);
        mWorkHighBpm = workHighForMax(mMaxHr);
        mRestLowBpm = restLowForMax(mMaxHr);
    }

    public function setGaitTelemetry(strapWalkingFlag as Boolean?, cadenceSpm as Number?) as Void {
        mStrapWalkingFlag = strapWalkingFlag;
        mLiveCadenceSpm = cadenceSpm;
    }

    public static function detectRunningStride(
        strapWalkingFlag as Boolean?,
        cadenceSpm as Number?,
        speedMps as Float?,
        liveHr as Number?,
        workLowBpm as Number
    ) as Boolean {
        var spd = (speedMps != null) ? (speedMps as Float) : 0.0f;
        // 1. Primary HRM 600 ANT+ RunningDynamics flight-phase boolean (false = running, true = walking)
        if (strapWalkingFlag != null) {
            if (!(strapWalkingFlag as Boolean)) {
                return true;
            }
            return (spd >= 2.85f);
        }
        // 2. Fallback (BLE Open Mode without ANT+ RD): FR965 wrist cadence + SatIQ GPS speed
        var cad = (cadenceSpm != null) ? (cadenceSpm as Number) : 0;
        if (cad >= 146 && (spd >= 1.45f || speedMps == null)) {
            return true;
        }
        if (cad >= 73 && cad <= 112 && spd >= 2.15f) {
            return true;
        }
        if (spd >= 2.25f) {
            return true;
        }
        // 3. Indoor / stationary safety fallback: already at >= 85% HRmax target
        if (liveHr != null && (liveHr as Number) >= workLowBpm) {
            return true;
        }
        return false;
    }

    public function reset(mode as Number, maxHr as Number) as Void {
        mMode = mode;
        configureMaxHr(maxHr);

        for (var i = 0; i < GRADE_WIN; i++) {
            mAltHist[i] = 0.0f;
            mDistHist[i] = 0.0f;
        }
        for (var p = 0; p < PEAK_WIN_SEC; p++) {
            mHr15Buf[p] = 0;
        }
        for (var h = 0; h < 3; h++) {
            mMed3Rr[h] = 0;
        }
        for (var r = 0; r < 5; r++) {
            mRecentRr[r] = 0;
            mSortTmp[r] = 0;
        }

        mState = ST_WAIT_STRIDE;
        mRep = 1;
        mCompletedReps = 0;
        mWorkRemSec = WORK_DURATION_SEC;
        mRestRemSec = REST_DURATION_SEC;
        mCooldownSec = 0;
        mTotalZoneWorkSec = 0;
        mTotalAbove60Sec = 0;
        mFrozenTotalSec = 0;
        mReachedZoneThisRep = false;
        mBelowWorkWarnActive = false;
        mHill80Reached = false;
        mHillGoalReached = false;
        mHillInZoneOnClimb = false;
        mWarmedAbove60 = false;
        mStrapWalkingFlag = null;
        mLiveCadenceSpm = null;
        mIsRunningGait = false;
        mStrideConfirmSec = 0;
        mNonRunRampSec = 0;

        mAboveTargetSec = 0;
        mBelowWorkSec = 0;
        mAboveHighSec = 0;
        mBelowRestSec = 0;
        mTooHighActive = false;
        mTooLowRestActive = false;
        mHrLostActive = false;
        mLastLowAlertSec = null;
        mLastHighAlertSec = null;
        mLastLockAudioSec = null;
        mNeedFitLap = false;

        mCalState = CAL_BOTTOM;
        mHistCount = 0;
        mHistHead = 0;
        mLiveGradePct = null;
        mPrevAltM = null;
        mAscentRefAltM = null;
        mTotalAscentM = 0.0f;

        mValleyAltM = null;
        mValleyDistM = 0.0f;
        mLastStepAltDeltaM = 0.0f;
        mShortGradePct = 0.0f;
        mShortVamMps = 0.0f;
        mFlatCruiseSec = 0;
        mUphillEntrySec = 0;
        mDownhillEntrySec = 0;
        mClimbStartAltM = 0.0f;
        mClimbPeakAltM = 0.0f;
        mClimbPeakDistM = 0.0f;
        mClimbSec = 0;
        mPhaseHoldSec = 0;
        mCurrentClimbCounted = false;
        mPreClimbBest15s = 0;
        mPendingCrestChirp = false;
        mPostCrestEvalSec = 0;

        mValidClimbs = 0;
        mAttemptedClimbs = 0;

        mHr15Sum = 0;
        mHr15Count = 0;
        mHr15Head = 0;
        mSustainedPeakHr = 0;
        mNewMaxHrObserved = null;
        mRrDivergeSec = 0;

        clearRrState();
        mBpmSum = 0.0f;
        mBpmCount = 0;
    }

    public function clearRrState() as Void {
        mRecentCount = 0;
        mRecentHead = 0;
        mPrevValidRr = null;
        mConsecutiveRejects = 0;
        mLastRejectedRr = null;
        mPendingShortRr = null;
        mPendingShortAtMs = null;
        mConsecutiveRecombines = 0;
        mMed3Count = 0;
        mMed3Head = 0;
        mLastRrAtMs = null;
        mInstBpm = null;
        mDisplayBpm = null;
        mRrDivergeSec = 0;
    }

    // Called on Pause: purges stale HR/R-R/altitude buffers so resume never injects pre-pause telemetry.
    public function onSessionPause() as Void {
        clearRrState();
        mHr15Sum = 0;
        mHr15Count = 0;
        mHr15Head = 0;
        mHistCount = 0;
        mHistHead = 0;
        mLiveGradePct = null;
        mAboveTargetSec = 0;
        mBelowWorkSec = 0;
        mAboveHighSec = 0;
        mBelowRestSec = 0;
        mStrideConfirmSec = 0;
        mNonRunRampSec = 0;
        mBelowWorkWarnActive = false;
        mTooHighActive = false;
        mTooLowRestActive = false;
        mLastLowAlertSec = null;
        mLastHighAlertSec = null;
        mLastLockAudioSec = null;
    }

    // Called on Resume: freezes only if HRM signal is absent; otherwise resumes clinical 4x4 clock cleanly.
    public function onSessionResume(liveHr as Number?, altMeters as Float?) as Void {
        clearRrState();
        mHistCount = 0;
        mHistHead = 0;
        mLiveGradePct = null;
        if (altMeters != null) {
            mPrevAltM = altMeters;
            mAscentRefAltM = altMeters;
            if (mCalState == CAL_ASCENDING) {
                mCalState = CAL_BOTTOM;
                mClimbSec = 0;
                mPhaseHoldSec = 0;
            }
            mValleyAltM = altMeters;
            mClimbPeakAltM = altMeters as Float;
        }
        if (mMode == MODE_4X4 && mState == ST_WORK_RUNNING) {
            if (liveHr == null) {
                mState = ST_WORK_FROZEN;
                mHrLostActive = true;
            } else if (mReachedZoneThisRep && (liveHr as Number) < mWorkLowBpm) {
                mBelowWorkWarnActive = true;
            }
        }
    }

    // --- Anti-Harmonic 3-Layer R-R Artifact Filter ---

    public function onRrIntervals(intervalsMs as Array<Number>, nowMs as Number) as Void {
        if (intervalsMs.size() == 0) {
            return;
        }
        if (mLastRrAtMs != null && Fmt.elapsedMs(nowMs, mLastRrAtMs) > RR_STALE_MS) {
            clearRrState();
        }
        for (var i = 0; i < intervalsMs.size(); i++) {
            if (intervalsMs[i] instanceof Number) {
                processSingleRr(intervalsMs[i] as Number, nowMs);
            }
        }
    }

    private function processSingleRr(rawRr as Number, nowMs as Number) as Void {
        var rr = rawRr;
        if (rr < 140 || rr > RR_MAX_MS) {
            mPendingShortRr = null;
            mPendingShortAtMs = null;
            return;
        }

        // Layer 1: Anti-Harmonic Split-Beat Recombiner
        //   - Enabled ONLY once 3+ anchor beats exist (never off Beat 0!)
        //   - Hard-capped at <= 2 consecutive recombinations so real rapid 180-210 BPM beats can NEVER lock at 1/2x HR!
        var anchor = (mRecentCount >= 3) ? medianOfRecentRr() : 0;
        var hasAnchor = (anchor > 0);
        var streamLive = (mLastRrAtMs != null && Fmt.elapsedMs(nowMs, mLastRrAtMs) <= 3500);

        var canRecombine = (rr < RR_MIN_MS) || (mConsecutiveRecombines < 3);
        if (mPendingShortRr != null) {
            if (!hasAnchor || mPendingShortAtMs == null || Fmt.elapsedMs(nowMs, mPendingShortAtMs) > 1600) {
                mPendingShortRr = null;
                mPendingShortAtMs = null;
            } else {
                var wasSubMin = ((mPendingShortRr as Number) < RR_MIN_MS);
                var sumRr = (mPendingShortRr as Number) + rr;
                var ancF = anchor.toFloat();
                if (sumRr.toFloat() < ancF * 0.74f) {
                    mPendingShortRr = sumRr;
                    return;
                }
                mPendingShortRr = null;
                mPendingShortAtMs = null;
                if (sumRr.toFloat() >= ancF * 0.74f && sumRr.toFloat() <= ancF * 1.34f && (wasSubMin || mConsecutiveRecombines < 3)) {
                    rr = sumRr;
                    if (!wasSubMin) {
                        mConsecutiveRecombines += 1;
                    }
                } else if (rr < RR_MIN_MS) {
                    return;
                }
            }
        } else if (streamLive && hasAnchor && canRecombine && rr.toFloat() < anchor.toFloat() * 0.74f) {
            mPendingShortRr = rr;
            mPendingShortAtMs = nowMs;
            return;
        } else {
            mConsecutiveRecombines = 0;
        }

        if (rr < RR_MIN_MS || rr > RR_MAX_MS) {
            return;
        }

        // Layer 2: Asymmetric physiological step/median filter + strict 4-beat consistent re-anchor
        if (!passesMedianArtifactFilter(rr, anchor)) {
            if (mLastRejectedRr != null) {
                var lastRejF = (mLastRejectedRr as Number).toFloat();
                var rejDiff = (rr - (mLastRejectedRr as Number)).abs().toFloat();
                if ((rejDiff / lastRejF) <= 0.15f) {
                    mConsecutiveRejects += 1;
                } else {
                    mConsecutiveRejects = 1;
                }
            } else {
                mConsecutiveRejects = 1;
            }
            mLastRejectedRr = rr;
            if (mConsecutiveRejects < 4) {
                return;
            }
            // Confirmed real rate shift: cleanly re-anchor without old IIR drag
            mRecentCount = 0;
            mRecentHead = 0;
            mMed3Count = 0;
            mMed3Head = 0;
            mPrevValidRr = null;
            mDisplayBpm = null;
            mConsecutiveRecombines = 0;
        }
        mConsecutiveRejects = 0;
        mLastRejectedRr = null;

        pushRecentRr(rr);
        var med3Rr = pushAndGetMedian3Rr(rr);
        mLastRrAtMs = nowMs;
        mPrevValidRr = rr;

        var bpm = 60000.0f / rr.toFloat();
        var med3Bpm = 60000.0f / med3Rr.toFloat();
        mInstBpm = bpm;
        // Time-normalized IIR (~1.4s time constant regardless of 60 vs 200 BPM beat rate!)
        var dtSec = Fmt.clampFloat(rr.toFloat() / 1000.0f, 0.25f, 1.5f);
        var alpha = Fmt.clampFloat(dtSec / (dtSec + 0.85f), 0.18f, 0.60f);
        if (mDisplayBpm == null) {
            mDisplayBpm = med3Bpm;
        } else {
            mDisplayBpm = alpha * med3Bpm + (1.0f - alpha) * (mDisplayBpm as Float);
        }
    }

    // --- Core 1-Hz Tick ---

    public function onActiveSecondTick(
        liveHr as Number?,
        strapRefHr as Number?,
        hrTrusted as Boolean,
        altMeters as Float?,
        distMeters as Float?,
        speedMps as Float?,
        totalActiveSec as Number,
        nowMs as Number
    ) as Number {
        // Expire stale R-R & cross-check R-R against trusted strap HR to make harmonic locks impossible
        if (mLastRrAtMs != null && Fmt.elapsedMs(nowMs, mLastRrAtMs) > RR_STALE_MS) {
            clearRrState();
        } else if (mDisplayBpm != null && strapRefHr != null && (strapRefHr as Number) > 0) {
            var refF = (strapRefHr as Number).toFloat();
            var diffPct = ((mDisplayBpm as Float) - refF).abs() / refF;
            if (diffPct > 0.25f) {
                mRrDivergeSec += 1;
                if (mRrDivergeSec >= 3) {
                    clearRrState();
                }
            } else {
                mRrDivergeSec = 0;
            }
        }

        // Strict consecutive 15-second sustained rolling mean HR (ONLY from trusted external HRM 600!)
        var sustained15sHr = 0;
        if (hrTrusted && liveHr != null && (liveHr as Number) > 0) {
            var hrVal = liveHr as Number;
            mBpmSum += hrVal.toFloat();
            mBpmCount += 1;
            sustained15sHr = pushAndGetSustained15sHr(hrVal);
            if (sustained15sHr > mSustainedPeakHr) {
                mSustainedPeakHr = sustained15sHr;
                if (mSustainedPeakHr > mMaxHr) {
                    mNewMaxHrObserved = mSustainedPeakHr;
                }
            }
        } else {
            // Reset 15-second window on any signal gap so pre-gap + post-gap glitches never merge!
            mHr15Sum = 0;
            mHr15Count = 0;
            mHr15Head = 0;
        }

        var vamMps = updateElevationAndGrade(altMeters, distMeters);

        if (mMode == MODE_HILL_CAL) {
            var curDist = (distMeters != null) ? (distMeters as Float) : 0.0f;
            return stepHillCalibration(hrTrusted, altMeters, curDist, speedMps, vamMps, true);
        }
        if (mMode == MODE_HILL_INTERVALS) {
            var lapDist = (distMeters != null) ? (distMeters as Float) : 0.0f;
            return stepHillIntervals(liveHr, hrTrusted, altMeters, lapDist, speedMps, vamMps, totalActiveSec);
        }
        if (hrTrusted && liveHr != null && (liveHr as Number) >= mRestLowBpm) {
            mTotalAbove60Sec += 1;
            mWarmedAbove60 = true;
        }
        var validHr = (hrTrusted && liveHr != null && (liveHr as Number) > 0) ? (liveHr as Number) : null;
        mIsRunningGait = detectRunningStride(mStrapWalkingFlag, mLiveCadenceSpm, speedMps, validHr, mWorkLowBpm);
        return stepFourByFour(validHr, mIsRunningGait, totalActiveSec);
    }

    // --- Clinical NTNU CERG Stride-Triggered Norwegian 4x4 State Machine ---

    private function stepFourByFour(validHr as Number?, isRunningStride as Boolean, totalActiveSec as Number) as Number {
        if (mState == ST_COMPLETE) {
            mCooldownSec += 1;
            mHrLostActive = (validHr == null);
            return IntervalAudio.CUE_NONE;
        }

        mHrLostActive = (validHr == null);

        // 1. Waiting for 4 consecutive seconds of running stride to start the 4:00 interval clock
        if (mState == ST_WAIT_STRIDE) {
            if (validHr != null && isRunningStride) {
                mStrideConfirmSec += 1;
                if (mStrideConfirmSec >= STRIDE_CONFIRM_SEC) {
                    mState = ST_WORK_RUNNING;
                    mStrideConfirmSec = 0;
                    mNonRunRampSec = 0;
                    mAboveTargetSec = 0;
                    mBelowWorkSec = 0;
                    mAboveHighSec = 0;
                    mBelowWorkWarnActive = false;
                    mTooHighActive = false;
                    mLastLowAlertSec = null;
                    mLastHighAlertSec = null;
                    mNeedFitLap = true;
                    if ((validHr as Number) >= mWorkLowBpm) {
                        mReachedZoneThisRep = true;
                        mLastLockAudioSec = totalActiveSec;
                        return IntervalAudio.CUE_R2D2_LOCK_IN;
                    }
                    mReachedZoneThisRep = false;
                    return IntervalAudio.CUE_INTERVAL_START;
                }
            } else {
                mStrideConfirmSec = 0;
            }
            return IntervalAudio.CUE_NONE;
        }

        // 2. Active 4:00 Work Interval (clinical CERG clock runs through ramp; freezes ONLY on HRM strap loss)
        if (mState == ST_WORK_RUNNING) {
            if (validHr == null) {
                mState = ST_WORK_FROZEN;
                mAboveTargetSec = 0;
                mBelowWorkSec = 0;
                mAboveHighSec = 0;
                mTooHighActive = false;
                mFrozenTotalSec += 1;
                return IntervalAudio.CUE_NONE;
            }

            var hrNow = validHr as Number;
            mWorkRemSec -= 1;

            var wantLockChirp = false;
            var wantTooLowCue = false;
            var wantTooHighCue = false;

            if (hrNow >= mWorkLowBpm) {
                mTotalZoneWorkSec += 1;
                mBelowWorkSec = 0;
                mNonRunRampSec = 0;
                var wasWarnedLow = mBelowWorkWarnActive;
                mBelowWorkWarnActive = false;

                if (!mReachedZoneThisRep) {
                    mAboveTargetSec += 1;
                    if (mAboveTargetSec >= 2) {
                        mReachedZoneThisRep = true;
                        mAboveTargetSec = 0;
                        mLastLockAudioSec = totalActiveSec;
                        wantLockChirp = true;
                    }
                } else if (wasWarnedLow) {
                    mAboveTargetSec += 1;
                    if (mAboveTargetSec >= 2) {
                        mAboveTargetSec = 0;
                        if (mLastLockAudioSec == null || (totalActiveSec - (mLastLockAudioSec as Number)) >= 8) {
                            mLastLockAudioSec = totalActiveSec;
                            wantLockChirp = true;
                        }
                    }
                }
            } else {
                mAboveTargetSec = 0;
                mAboveHighSec = 0;
                mTooHighActive = false;

                var elapsedInRep = WORK_DURATION_SEC - mWorkRemSec;
                if (mReachedZoneThisRep) {
                    // Already reached 85%+ on this rep -> warn if HR slips back below 85%
                    mBelowWorkSec += 1;
                    var deepDrop = (hrNow <= (mWorkLowBpm - 3));
                    if (mBelowWorkSec >= 3 || (deepDrop && mBelowWorkSec >= 2)) {
                        mBelowWorkWarnActive = true;
                        if (mLastLowAlertSec == null || (totalActiveSec - (mLastLowAlertSec as Number)) >= 10) {
                            wantTooLowCue = true;
                        }
                    }
                } else {
                    // Initial cardiac ramp: silent for 90s while running; warn if runner stops running or stalls > 90s
                    if (!isRunningStride) {
                        mNonRunRampSec += 1;
                    } else {
                        mNonRunRampSec = 0;
                    }
                    if (elapsedInRep > WORK_RAMP_GRACE_SEC || mNonRunRampSec >= 4) {
                        mBelowWorkWarnActive = true;
                        if (mLastLowAlertSec == null || (totalActiveSec - (mLastLowAlertSec as Number)) >= 12) {
                            wantTooLowCue = true;
                        }
                    }
                }
            }

            if (mWorkRemSec <= 0) {
                mWorkRemSec = 0;
                mCompletedReps = mRep;
                enterRestState();
                return IntervalAudio.CUE_REST_START;
            }

            if (hrNow > mWorkHighBpm) {
                mAboveHighSec += 1;
                if (mAboveHighSec >= 3) {
                    mTooHighActive = true;
                    if (mLastHighAlertSec == null || (totalActiveSec - (mLastHighAlertSec as Number)) >= 10) {
                        wantTooHighCue = true;
                    }
                }
            } else {
                mAboveHighSec = 0;
                mTooHighActive = false;
            }

            if (mWorkRemSec <= 5) {
                return IntervalAudio.CUE_COUNTDOWN_PIP;
            }
            if (wantTooHighCue) {
                mLastHighAlertSec = totalActiveSec;
                return IntervalAudio.CUE_TOO_HIGH;
            }
            if (wantLockChirp) {
                return IntervalAudio.CUE_R2D2_LOCK_IN;
            }
            if (wantTooLowCue) {
                mLastLowAlertSec = totalActiveSec;
                return IntervalAudio.CUE_TOO_LOW;
            }
            return IntervalAudio.CUE_NONE;
        }

        // 3. Frozen strictly due to external HRM strap signal dropout -> resume clock as soon as HRM returns
        if (mState == ST_WORK_FROZEN) {
            if (validHr == null) {
                mFrozenTotalSec += 1;
                return IntervalAudio.CUE_NONE;
            }
            mState = ST_WORK_RUNNING;
            mHrLostActive = false;
            var hrRes = validHr as Number;
            mWorkRemSec -= 1;
            if (hrRes >= mWorkLowBpm) {
                mTotalZoneWorkSec += 1;
                mBelowWorkWarnActive = false;
                if (!mReachedZoneThisRep) {
                    mReachedZoneThisRep = true;
                    mLastLockAudioSec = totalActiveSec;
                    if (mWorkRemSec > 0) {
                        return IntervalAudio.CUE_R2D2_LOCK_IN;
                    }
                }
            } else if (mReachedZoneThisRep) {
                mBelowWorkWarnActive = true;
            }
            if (mWorkRemSec <= 0) {
                mWorkRemSec = 0;
                mCompletedReps = mRep;
                enterRestState();
                return IntervalAudio.CUE_REST_START;
            }
            return IntervalAudio.CUE_NONE;
        }

        // 4. ST_REST: 3:00 active recovery (CERG 60-70% HRmax; warns < 60% on Reps 1-3, free cooldown on Rep 4)
        mRestRemSec -= 1;
        if (mRestRemSec <= 0) {
            mRestRemSec = 0;
            mTooLowRestActive = false;
            mBelowRestSec = 0;
            mLastLowAlertSec = null;
            mLastHighAlertSec = null;
            if (mRep >= TOTAL_REPS) {
                mState = ST_COMPLETE;
                mCooldownSec = 0;
                mNeedFitLap = true;
                return IntervalAudio.CUE_WORKOUT_COMPLETE;
            }
            mRep += 1;
            mWorkRemSec = WORK_DURATION_SEC;
            mReachedZoneThisRep = false;
            mBelowWorkWarnActive = false;
            mAboveTargetSec = 0;
            mBelowWorkSec = 0;
            mNonRunRampSec = 0;
            mStrideConfirmSec = (validHr != null && isRunningStride) ? 1 : 0;
            mState = ST_WAIT_STRIDE;
            mNeedFitLap = true;
            return IntervalAudio.CUE_NEXT_REP_GO;
        }

        var wantRestLowCue = false;
        if (mRep < TOTAL_REPS && validHr != null) {
            if ((validHr as Number) < mRestLowBpm) {
                mBelowRestSec += 1;
                if (mBelowRestSec >= 4) {
                    mTooLowRestActive = true;
                    if (mLastLowAlertSec == null || (totalActiveSec - (mLastLowAlertSec as Number)) >= 12) {
                        wantRestLowCue = true;
                    }
                }
            } else {
                mBelowRestSec = 0;
                mTooLowRestActive = false;
            }
        } else if (validHr != null) {
            mBelowRestSec = 0;
            mTooLowRestActive = false;
        }

        if (mRestRemSec <= 5) {
            return IntervalAudio.CUE_COUNTDOWN_PIP;
        }
        if (wantRestLowCue) {
            mLastLowAlertSec = totalActiveSec;
            return IntervalAudio.CUE_TOO_LOW;
        }
        return IntervalAudio.CUE_NONE;
    }

    private function enterRestState() as Void {
        mState = ST_REST;
        mRestRemSec = REST_DURATION_SEC;
        mBelowRestSec = 0;
        mTooLowRestActive = false;
        mTooHighActive = false;
        mBelowWorkWarnActive = false;
        mAboveHighSec = 0;
        mBelowWorkSec = 0;
        mAboveTargetSec = 0;
        mStrideConfirmSec = 0;
        mNonRunRampSec = 0;
        mLastLowAlertSec = null;
        mLastHighAlertSec = null;
        mNeedFitLap = true;
    }

    // --- Barometric Elevation, Discontinuity Protection & 5s Grade Kinematics ---
    // Returns 5-second vertical ascent rate (VAM in m/s) for tree-canopy fallback.
    private function updateElevationAndGrade(altMeters as Float?, distMeters as Float?) as Float {
        if (altMeters == null) {
            return 0.0f;
        }
        var alt = altMeters as Float;

        // Detect physically impossible 1s altitude jumps (> 4.0 m/s = 14,400 m/h: FR965 DEM auto-cal or datum switch)
        var step1s = 0.0f;
        if (mPrevAltM != null) {
            var step = alt - (mPrevAltM as Float);
            if (step > 4.0f || step < -4.0f) {
                mPrevAltM = alt;
                mAscentRefAltM = alt;
                mLastStepAltDeltaM = 0.0f;
                mShortGradePct = 0.0f;
                mShortVamMps = 0.0f;
                // Shift history & climb baselines cleanly by the datum step without injecting fake climb/gain!
                for (var s = 0; s < mHistCount; s++) {
                    mAltHist[s] += step;
                }
                if (mValleyAltM != null) { mValleyAltM = (mValleyAltM as Float) + step; }
                mClimbStartAltM += step;
                mClimbPeakAltM += step;
                return 0.0f;
            }
            step1s = step;
        }
        mLastStepAltDeltaM = step1s;
        mPrevAltM = alt;

        // 1.0 m barometric hysteresis accumulator (always re-anchors on >= 25m drift to prevent deadlock!)
        if (mAscentRefAltM == null) {
            mAscentRefAltM = alt;
        } else {
            var diff = alt - (mAscentRefAltM as Float);
            if (diff >= 1.0f && diff < 25.0f) {
                mTotalAscentM += diff;
                mAscentRefAltM = alt;
            } else if (diff <= -1.0f && diff > -25.0f) {
                mAscentRefAltM = alt;
            } else if (diff >= 25.0f || diff <= -25.0f) {
                mAscentRefAltM = alt;
            }
        }

        var dist = (distMeters != null) ? (distMeters as Float) : 0.0f;

        // Fast 2-second local grade & VAM so bottom/crest V-turnarounds respond in 2-3s instead of lagging!
        if (mHistCount >= 2) {
            var idx2 = (mHistHead + GRADE_WIN - 2) % GRADE_WIN;
            var dAlt2 = alt - mAltHist[idx2];
            var dDist2 = dist - mDistHist[idx2];
            mShortVamMps = dAlt2 * 0.5f;
            if (dDist2 >= 2.2f) {
                mShortGradePct = Fmt.clampFloat((dAlt2 / dDist2) * 100.0f, -35.0f, 35.0f);
            } else {
                mShortGradePct = 0.0f;
            }
        } else {
            mShortVamMps = step1s;
            mShortGradePct = 0.0f;
        }

        var vamMps = 0.0f;
        var oldestIdx = (mHistCount < GRADE_WIN) ? 0 : mHistHead;
        if (mHistCount >= 4) {
            var dAlt = alt - mAltHist[oldestIdx];
            var dDist = dist - mDistHist[oldestIdx];
            vamMps = dAlt / mHistCount.toFloat();
            if (dDist < -1.0f) {
                // Distance glitch/reset -> flush history
                mHistCount = 0;
                mHistHead = 0;
                mLiveGradePct = null;
            } else if (dDist >= 6.0f) {
                mLiveGradePct = Fmt.clampFloat((dAlt / dDist) * 100.0f, -35.0f, 35.0f);
            } else if (dDist < 3.0f && dAlt.abs() < 0.8f) {
                // Stationary -> decay stale grade to 0% instead of freezing +8% at crosswalk/crest!
                mLiveGradePct = 0.0f;
            }
        }
        mAltHist[mHistHead] = alt;
        mDistHist[mHistHead] = dist;
        mHistHead = (mHistHead + 1) % GRADE_WIN;
        if (mHistCount < GRADE_WIN) {
            mHistCount += 1;
        }
        return vamMps;
    }

    // --- Sports-Science Auto-Hill Max HR Calibration Engine ---

    // --- 4-Phase Relative Terrain Hill Detector (AT BOTTOM -> ASCENDING -> AT TOP -> DESCENDING) ---
    // Works across out-and-back hills, up-and-over ridges with completely different bottom elevations,
    // and stepped climbs, with 5s post-crest cardiac-lag single-chirp evaluation (zero multi-buzz thrash).

    private function stepHillCalibration(
        hrTrusted as Boolean,
        altMeters as Float?,
        dist as Float,
        speedMps as Float?,
        vamMps as Float,
        emitMaxChirp as Boolean
    ) as Number {
        mHrLostActive = !hrTrusted;
        var cue = IntervalAudio.CUE_NONE;

        // Evaluate single post-crest cardiac-lag chirp 4s after cresting (~6-8s after last uphill stride, once per climb!)
        if (mPendingCrestChirp) {
            mPostCrestEvalSec += 1;
            if (mPostCrestEvalSec >= 4) {
                mPendingCrestChirp = false;
                if (emitMaxChirp && mSustainedPeakHr > mPreClimbBest15s && mSustainedPeakHr >= 120) {
                    mPreClimbBest15s = mSustainedPeakHr;
                    cue = (mSustainedPeakHr >= mMaxHr)
                        ? IntervalAudio.CUE_R2D2_LOCK_IN
                        : IntervalAudio.CUE_CLIMB_BANKED;
                }
            }
        }

        if (altMeters == null) {
            return cue;
        }
        var alt = altMeters as Float;
        var grade = (mLiveGradePct != null) ? (mLiveGradePct as Float) : 0.0f;
        var spd = (speedMps != null) ? (speedMps as Float) : 0.0f;
        var isMoving = (spd >= 0.8f || vamMps >= 0.12f || mShortVamMps >= 0.12f);

        if (mValleyAltM == null) {
            mValleyAltM = alt;
            mValleyDistM = dist;
            mClimbPeakAltM = alt;
            mClimbPeakDistM = dist;
        }

        // ---------------- PHASE 0: AT BOTTOM ----------------
        if (mCalState == CAL_BOTTOM) {
            if (alt <= (mValleyAltM as Float)) {
                mValleyAltM = alt;
                mValleyDistM = dist;
                mFlatCruiseSec = 0;
            }
            if (alt > mClimbPeakAltM) {
                mClimbPeakAltM = alt;
                mClimbPeakDistM = dist;
            }
            var gainFromValley = alt - (mValleyAltM as Float);
            var distFromValley = dist - mValleyDistM;
            var valleyGrade = (distFromValley >= 2.8f && gainFromValley > 0.0f)
                ? Fmt.clampFloat((gainFromValley / distFromValley) * 100.0f, 0.0f, 35.0f)
                : 0.0f;

            // Gentle valley-floor drift adaptation (never runs during active climb or descent)
            if (grade > -1.2f && grade < 1.2f && mShortGradePct > -1.5f && mShortGradePct < 1.5f
                && gainFromValley < 0.7f && mLastStepAltDeltaM.abs() <= 0.12f) {
                mFlatCruiseSec += 1;
                if (mFlatCruiseSec >= 15) {
                    mValleyAltM = alt;
                    mValleyDistM = dist;
                    mClimbPeakAltM = alt;
                    mClimbPeakDistM = dist;
                    mFlatCruiseSec = 0;
                }
            } else {
                mFlatCruiseSec = 0;
            }

            // Transition AT BOTTOM -> ASCENDING
            var earlyRising = isMoving && gainFromValley >= 0.25f
                && (valleyGrade >= 2.4f || mShortGradePct >= 2.4f || grade >= 2.6f || mLastStepAltDeltaM >= 0.12f);
            var confirmedUphill = (valleyGrade >= 2.8f || mShortGradePct >= 2.8f || grade >= 2.8f || vamMps >= 0.14f || mShortVamMps >= 0.14f);
            if (earlyRising) {
                mUphillEntrySec += 1;
                if (mUphillEntrySec >= 2 && gainFromValley >= 0.95f && confirmedUphill) {
                    return beginNewAscent(alt, dist, 4, cue);
                }
            } else {
                mUphillEntrySec = 0;
            }

            // Transition AT BOTTOM -> DESCENDING (if runner started on a hilltop and ran downhill first)
            var dropFromHigh = mClimbPeakAltM - alt;
            if (isMoving && dropFromHigh >= 1.2f && (mShortGradePct <= -2.5f || grade <= -2.5f)) {
                mDownhillEntrySec += 1;
                if (mDownhillEntrySec >= 2) {
                    mCalState = CAL_DESCENDING;
                    mValleyAltM = alt;
                    mValleyDistM = dist;
                    mPhaseHoldSec = 0;
                    mDownhillEntrySec = 0;
                }
            } else {
                mDownhillEntrySec = 0;
            }
            return cue;
        }

        // ---------------- PHASE 1: ASCENDING ----------------
        if (mCalState == CAL_ASCENDING) {
            if (isMoving) {
                mClimbSec += 1;
            }
            if (alt >= mClimbPeakAltM + 0.35f) {
                mClimbPeakAltM = alt;
                mClimbPeakDistM = dist;
                mPhaseHoldSec = 0;
            } else {
                if (alt > mClimbPeakAltM) {
                    mClimbPeakAltM = alt;
                    mClimbPeakDistM = dist;
                }
                if (mShortGradePct < 1.8f && mLastStepAltDeltaM < 0.15f) {
                    mPhaseHoldSec += 1;
                } else {
                    mPhaseHoldSec = 0;
                }
            }

            var climbGain = mClimbPeakAltM - mClimbStartAltM;
            if (!mCurrentClimbCounted && mClimbSec >= 6 && climbGain >= 2.0f) {
                mValidClimbs += 1;
                mCurrentClimbCounted = true;
            }

            var dropFromPeak = mClimbPeakAltM - alt;
            var sharpTurnDown = (dropFromPeak >= 1.2f && (mShortGradePct <= -2.2f || grade <= -2.2f))
                || dropFromPeak >= 1.8f || grade <= -2.8f;

            if (sharpTurnDown) {
                // Knife-edge turnaround straight into DESCENDING
                mCalState = CAL_DESCENDING;
                mValleyAltM = alt;
                mValleyDistM = dist;
                mPhaseHoldSec = 0;
                mUphillEntrySec = 0;
                mPendingCrestChirp = true;
                mPostCrestEvalSec = 0;
                return cue;
            }
            if (mPhaseHoldSec >= 3) {
                // Reached rounded crest / summit plateau -> AT THE TOP (stays here until descending!)
                mCalState = CAL_TOP;
                if (mShortGradePct.abs() < 1.8f) {
                    mLiveGradePct = mShortGradePct;
                }
                mPhaseHoldSec = 0;
                mUphillEntrySec = 0;
                mDownhillEntrySec = 0;
                mPendingCrestChirp = true;
                mPostCrestEvalSec = 0;
            }
            return cue;
        }

        // ---------------- PHASE 2: AT THE TOP ----------------
        if (mCalState == CAL_TOP) {
            mPhaseHoldSec += 1;
            var diffTop = alt - mClimbPeakAltM;
            if (diffTop > 0.0f && diffTop < 0.85f) {
                mClimbPeakAltM = alt;
                mClimbPeakDistM = dist;
            }

            // Exit 1: AT THE TOP -> DESCENDING (down same side OR down far side of hill)
            var dropFromTop = mClimbPeakAltM - alt;
            var distFromTop = dist - mClimbPeakDistM;
            var downGrade = (distFromTop >= 2.8f && dropFromTop > 0.0f)
                ? Fmt.clampFloat(-(dropFromTop / distFromTop) * 100.0f, -35.0f, 0.0f)
                : 0.0f;
            if (dropFromTop >= 0.35f && distFromTop >= 2.8f && distFromTop <= 18.0f && mLastStepAltDeltaM <= 0.0f) {
                mLiveGradePct = downGrade;
                grade = downGrade;
            }
            if ((dropFromTop >= 0.8f && (downGrade <= -2.2f || mShortGradePct <= -2.2f || grade <= -2.2f))
                || dropFromTop >= 1.5f || grade <= -2.5f) {
                mCalState = CAL_DESCENDING;
                mValleyAltM = alt;
                mValleyDistM = dist;
                mPhaseHoldSec = 0;
                mUphillEntrySec = 0;
                return cue;
            }

            // Exit 2: AT THE TOP -> ASCENDING (false summit / stepped climb rising higher without descending)
            if (isMoving && diffTop >= 0.85f && (mShortGradePct >= 2.6f || grade >= 2.6f || mShortVamMps >= 0.14f)) {
                mUphillEntrySec += 1;
                if (mUphillEntrySec >= 2) {
                    if (mPhaseHoldSec < 12) {
                        // Brief mid-hill bench -> resume the same climb seamlessly
                        mCalState = CAL_ASCENDING;
                        mClimbPeakAltM = alt;
                        mClimbPeakDistM = dist;
                        mPhaseHoldSec = 0;
                        mUphillEntrySec = 0;
                        mPendingCrestChirp = false;
                        return cue;
                    }
                    // Wide ridge plateau (>= 12s flat) followed by a distinct second hill climb
                    mValleyAltM = mClimbPeakAltM;
                    mValleyDistM = mClimbPeakDistM;
                    return beginNewAscent(alt, dist, 3, cue);
                }
            } else {
                mUphillEntrySec = 0;
            }
            return cue;
        }

        // ---------------- PHASE 3: DESCENDING ----------------
        if (alt <= (mValleyAltM as Float) - 0.25f) {
            mValleyAltM = alt;
            mValleyDistM = dist;
            mPhaseHoldSec = 0;
        } else {
            if (alt <= (mValleyAltM as Float)) {
                mValleyAltM = alt;
                mValleyDistM = dist;
            }
            if (mShortGradePct > -1.8f && mLastStepAltDeltaM > -0.15f) {
                mPhaseHoldSec += 1;
            } else {
                mPhaseHoldSec = 0;
            }
        }

        var gainFromBottom = alt - (mValleyAltM as Float);
        var distFromBottom = dist - mValleyDistM;
        var turnUpGrade = (distFromBottom >= 2.8f && gainFromBottom > 0.0f)
            ? Fmt.clampFloat((gainFromBottom / distFromBottom) * 100.0f, 0.0f, 35.0f)
            : 0.0f;

        if (gainFromBottom >= 0.35f && distFromBottom >= 2.8f && distFromBottom <= 18.0f && mLastStepAltDeltaM >= 0.0f) {
            mLiveGradePct = turnUpGrade;
            grade = turnUpGrade;
        }

        // Exit 1: DESCENDING -> ASCENDING (sharp V-bottom turnaround right back uphill!)
        var risingFromDescent = isMoving && gainFromBottom >= 0.25f
            && (turnUpGrade >= 2.4f || mShortGradePct >= 2.4f || grade >= 2.6f || mLastStepAltDeltaM >= 0.12f);
        var confirmedRepeatUp = (turnUpGrade >= 2.6f || mShortGradePct >= 2.6f || grade >= 2.8f || mShortVamMps >= 0.14f || vamMps >= 0.14f);
        if (risingFromDescent) {
            mUphillEntrySec += 1;
            if (mUphillEntrySec >= 2 && gainFromBottom >= 0.75f && confirmedRepeatUp) {
                return beginNewAscent(alt, dist, 3, cue);
            }
        } else {
            mUphillEntrySec = 0;
        }

        // Exit 2: DESCENDING -> AT BOTTOM (leveled out at ANY bottom altitude — same side or far side!)
        if (mPhaseHoldSec >= 3 && gainFromBottom < 0.6f) {
            mCalState = CAL_BOTTOM;
            if (mShortGradePct.abs() < 1.8f) {
                mLiveGradePct = mShortGradePct;
            }
            mValleyAltM = alt;
            mValleyDistM = dist;
            mClimbPeakAltM = alt;
            mClimbPeakDistM = dist;
            mPhaseHoldSec = 0;
            mFlatCruiseSec = 0;
            mUphillEntrySec = 0;
        }
        return cue;
    }

    private function beginNewAscent(alt as Float, dist as Float, initSec as Number, pendingCue as Number) as Number {
        if (mPendingCrestChirp) {
            mPendingCrestChirp = false;
            if (mSustainedPeakHr > mPreClimbBest15s && mSustainedPeakHr >= 120) {
                mPreClimbBest15s = mSustainedPeakHr;
            }
        }
        mCalState = CAL_ASCENDING;
        mUphillEntrySec = 0;
        mDownhillEntrySec = 0;
        mAttemptedClimbs += 1;
        mCurrentClimbCounted = false;
        mPreClimbBest15s = mSustainedPeakHr;
        var histMin = minAltInHistory(alt);
        mClimbStartAltM = ((mValleyAltM as Float) < histMin) ? (mValleyAltM as Float) : histMin;
        mClimbPeakAltM = alt;
        mClimbPeakDistM = dist;
        mClimbSec = initSec;
        mPhaseHoldSec = 0;
        mNeedFitLap = true;
        return (pendingCue == IntervalAudio.CUE_R2D2_LOCK_IN) ? pendingCue : IntervalAudio.CUE_CLIMB_START;
    }

    // --- Hill Intervals Cumulative HIIT Mode (16:00 >= 80% HRmax + 25:00 >= 60% HRmax; Zero 4m Timer; Never Auto-Ends) ---

    private function stepHillIntervals(
        liveHr as Number?,
        hrTrusted as Boolean,
        altMeters as Float?,
        dist as Float,
        speedMps as Float?,
        vamMps as Float,
        totalActiveSec as Number
    ) as Number {
        var prevAttempted = mAttemptedClimbs;
        var terrainCue = stepHillCalibration(hrTrusted, altMeters, dist, speedMps, vamMps, false);
        if (mAttemptedClimbs > prevAttempted) {
            // Fresh uphill climb began -> re-arm >= 80% R2-D2 zone confirmation for this hill repeat
            mHillInZoneOnClimb = false;
            mAboveTargetSec = 0;
            mBelowWorkSec = 0;
        }

        if (!hrTrusted || liveHr == null || (liveHr as Number) <= 0) {
            mHrLostActive = true;
            mAboveTargetSec = 0;
            mBelowWorkSec = 0;
            mAboveHighSec = 0;
            mBelowRestSec = 0;
            mTooHighActive = false;
            mTooLowRestActive = false;
            return mHillGoalReached ? IntervalAudio.CUE_NONE : terrainCue;
        }

        var hrNow = liveHr as Number;
        mHrLostActive = false;

        if (hrNow >= mRestLowBpm) {
            mTotalAbove60Sec += 1;
            mWarmedAbove60 = true;
        }
        if (hrNow >= mHillWorkLowBpm) {
            mTotalZoneWorkSec += 1;
        }

        // Redline > 95% HRmax overshoot guard (active across all terrain phases)
        var highCue = IntervalAudio.CUE_NONE;
        if (hrNow > mWorkHighBpm) {
            mAboveHighSec += 1;
            if (mAboveHighSec >= 3) {
                mTooHighActive = true;
                if (mLastHighAlertSec == null || (totalActiveSec - (mLastHighAlertSec as Number)) >= 10) {
                    mLastHighAlertSec = totalActiveSec;
                    highCue = IntervalAudio.CUE_TOO_HIGH;
                }
            }
        } else {
            mAboveHighSec = 0;
            mTooHighActive = false;
        }

        // Dual cumulative goal completion (16:00 @ >= 80% AND 25:00 @ >= 60%) — fires ONCE, never auto-ends!
        if (!mHillGoalReached
            && mTotalZoneWorkSec >= HILL_TARGET_80_SEC
            && mTotalAbove60Sec >= HILL_TARGET_60_SEC) {
            mHillGoalReached = true;
            mHill80Reached = true;
            mTooLowRestActive = false;
            mBelowWorkSec = 0;
            mBelowRestSec = 0;
            return IntervalAudio.CUE_WORKOUT_COMPLETE;
        }

        if (mHillGoalReached) {
            mCooldownSec += 1;
            mTooLowRestActive = false;
            return highCue;
        }

        // Milestone cue when 16:00 @ >= 80% completes first while 25:00 @ >= 60% has remaining cruise minutes
        if (!mHill80Reached && mTotalZoneWorkSec >= HILL_TARGET_80_SEC) {
            mHill80Reached = true;
            mHillInZoneOnClimb = true;
            mBelowWorkSec = 0;
            return IntervalAudio.CUE_REST_START;
        }

        if (highCue != IntervalAudio.CUE_NONE) {
            return highCue;
        }

        // Terrain-aware >= 80% HRmax HIIT zone feedback (purely cumulative — no 4-minute stop timer!)
        if (!mHill80Reached && hrNow >= mHillWorkLowBpm) {
            mBelowWorkSec = 0;
            mBelowRestSec = 0;
            mTooLowRestActive = false;
            if (!mHillInZoneOnClimb) {
                mAboveTargetSec += 1;
                if (mAboveTargetSec >= 2) {
                    mHillInZoneOnClimb = true;
                    mAboveTargetSec = 0;
                    if (mLastLockAudioSec == null || (totalActiveSec - (mLastLockAudioSec as Number)) >= 6) {
                        mLastLockAudioSec = totalActiveSec;
                        return IntervalAudio.CUE_R2D2_LOCK_IN;
                    }
                }
            }
            return terrainCue;
        }

        if (!mHill80Reached && mCalState == CAL_ASCENDING && mHillInZoneOnClimb && hrNow < mHillWorkLowBpm) {
            mAboveTargetSec = 0;
            mBelowWorkSec += 1;
            if (mBelowWorkSec >= 3) {
                mHillInZoneOnClimb = false;
                mBelowWorkSec = 0;
                if (mLastLowAlertSec == null || (totalActiveSec - (mLastLowAlertSec as Number)) >= 10) {
                    mLastLowAlertSec = totalActiveSec;
                    return IntervalAudio.CUE_TOO_LOW;
                }
            }
            return terrainCue;
        }

        if (mWarmedAbove60 && hrNow < mRestLowBpm) {
            mAboveTargetSec = 0;
            mBelowRestSec += 1;
            if (mBelowRestSec >= 4) {
                mTooLowRestActive = true;
                if (mLastLowAlertSec == null || (totalActiveSec - (mLastLowAlertSec as Number)) >= 12) {
                    mLastLowAlertSec = totalActiveSec;
                    return IntervalAudio.CUE_TOO_LOW;
                }
            }
            return terrainCue;
        }

        mAboveTargetSec = 0;
        mBelowRestSec = 0;
        mTooLowRestActive = false;
        if (mCalState == CAL_DESCENDING || mCalState == CAL_BOTTOM) {
            mHillInZoneOnClimb = false;
            mBelowWorkSec = 0;
        }
        return terrainCue;
    }

    // Credit an active hill if the runner hits Stop & Save right at the top before turning downhill!
    public function flushActiveClimbOnSave() as Void {
        if (mMode != MODE_HILL_CAL && mMode != MODE_HILL_INTERVALS) {
            return;
        }
        if (mCalState == CAL_ASCENDING || mCalState == CAL_TOP) {
            var gainNow = mClimbPeakAltM - mClimbStartAltM;
            if (!mCurrentClimbCounted && mClimbSec >= 6 && gainNow >= 2.0f) {
                mValidClimbs += 1;
                mCurrentClimbCounted = true;
            }
        }
    }

    private function minAltInHistory(fallback as Float) as Float {
        if (mHistCount <= 0) {
            return fallback;
        }
        var lo = fallback;
        for (var i = 0; i < mHistCount; i++) {
            if (mAltHist[i] < lo) {
                lo = mAltHist[i];
            }
        }
        return lo;
    }

    private function pushAndGetSustained15sHr(hr as Number) as Number {
        if (mHr15Count == PEAK_WIN_SEC) {
            mHr15Sum -= mHr15Buf[mHr15Head];
        } else {
            mHr15Count += 1;
        }
        mHr15Buf[mHr15Head] = hr;
        mHr15Sum += hr;
        mHr15Head = (mHr15Head + 1) % PEAK_WIN_SEC;
        if (mHr15Count < PEAK_WIN_SEC) {
            return 0;
        }
        return Fmt.round(mHr15Sum.toFloat() / PEAK_WIN_SEC.toFloat());
    }

    private function passesMedianArtifactFilter(rr as Number, medAnchor as Number) as Boolean {
        var rrF = rr.toFloat();
        if (mPrevValidRr != null) {
            var prevF = (mPrevValidRr as Number).toFloat();
            if (rrF < prevF * 0.74f || rrF > prevF * 1.42f) {
                return false;
            }
        }
        if (medAnchor <= 0) {
            return true;
        }
        var medF = medAnchor.toFloat();
        return (rrF >= medF * 0.66f) && (rrF <= medF * 1.58f);
    }

    // Zero-allocation in-place median using pre-allocated mSortTmp[5]
    private function medianOfRecentRr() as Number {
        var n = mRecentCount;
        if (n <= 0) { return 0; }
        for (var i = 0; i < n; i++) {
            mSortTmp[i] = mRecentRr[i];
        }
        for (var a = 1; a < n; a++) {
            var key = mSortTmp[a];
            var b = a - 1;
            while (b >= 0 && mSortTmp[b] > key) {
                mSortTmp[b + 1] = mSortTmp[b];
                b -= 1;
            }
            mSortTmp[b + 1] = key;
        }
        return mSortTmp[n / 2];
    }

    private function pushRecentRr(rr as Number) as Void {
        mRecentRr[mRecentHead] = rr;
        mRecentHead = (mRecentHead + 1) % 5;
        if (mRecentCount < 5) {
            mRecentCount += 1;
        }
    }

    private function pushAndGetMedian3Rr(rr as Number) as Number {
        mMed3Rr[mMed3Head] = rr;
        mMed3Head = (mMed3Head + 1) % 3;
        if (mMed3Count < 3) {
            mMed3Count += 1;
        }
        if (mMed3Count == 1) { return mMed3Rr[0]; }
        if (mMed3Count == 2) { return (mMed3Rr[0] + mMed3Rr[1]) / 2; }
        var a = mMed3Rr[0];
        var b = mMed3Rr[1];
        var c = mMed3Rr[2];
        if (a > b) { var t1 = a; a = b; b = t1; }
        if (b > c) { var t2 = b; b = c; c = t2; }
        if (a > b) { var t3 = a; a = b; b = t3; }
        return b;
    }

    // --- Public Readouts ---

    public function consumeFitLapNeeded() as Boolean {
        var needed = mNeedFitLap;
        mNeedFitLap = false;
        return needed;
    }

    public function hasFreshRrStream(nowMs as Number) as Boolean {
        return mLastRrAtMs != null && Fmt.elapsedMs(nowMs, mLastRrAtMs) <= RR_STALE_MS;
    }

    public function instantaneousBpm(nowMs as Number) as Number? {
        if (!hasFreshRrStream(nowMs)) {
            mInstBpm = null;
            mDisplayBpm = null;
            return null;
        }
        if (mDisplayBpm != null) {
            return Fmt.round(mDisplayBpm as Float);
        }
        return (mInstBpm != null) ? Fmt.round(mInstBpm as Float) : null;
    }

    public function mode() as Number { return mMode; }
    public function maxHr() as Number { return mMaxHr; }
    public function workLowBpm() as Number { return mWorkLowBpm; }
    public function hillWorkLowBpm() as Number { return mHillWorkLowBpm; }
    public function activeWorkLowBpm() as Number {
        return (mMode == MODE_HILL_INTERVALS) ? mHillWorkLowBpm : mWorkLowBpm;
    }
    public function workHighBpm() as Number { return mWorkHighBpm; }
    public function restLowBpm() as Number { return mRestLowBpm; }

    public function state() as Number { return mState; }
    public function rep() as Number { return mRep; }
    public function completedReps() as Number { return mCompletedReps; }
    public function workRemainingSec() as Number { return mWorkRemSec; }
    public function restRemainingSec() as Number { return mRestRemSec; }
    public function cooldownSec() as Number { return mCooldownSec; }
    public function totalZoneWorkSec() as Number { return mTotalZoneWorkSec; }
    public function totalAbove60Sec() as Number { return mTotalAbove60Sec; }
    public function totalAbove70Sec() as Number { return mTotalAbove60Sec; } // Alias
    public function strideConfirmSec() as Number { return mStrideConfirmSec; }
    public function isRunningGait() as Boolean { return mIsRunningGait; }
    public function hasReachedZoneThisRep() as Boolean { return mReachedZoneThisRep; }
    public function isBelowWorkWarnActive() as Boolean { return mBelowWorkWarnActive; }
    public function isHill80Reached() as Boolean { return mHill80Reached; }
    public function isHillGoalReached() as Boolean { return mHillGoalReached; }
    public function isHillLaps85Reached() as Boolean { return mHill80Reached; } // Alias
    public function isHillLapsGoalReached() as Boolean { return mHillGoalReached; } // Alias
    public function frozenTotalSec() as Number { return mFrozenTotalSec; }
    public function isTooHighActive() as Boolean { return mTooHighActive; }
    public function isTooLowRestActive() as Boolean { return mTooLowRestActive; }
    public function isHrLostActive() as Boolean { return mHrLostActive; }

    public function calState() as Number { return mCalState; }
    public function liveGradePct() as Float? { return mLiveGradePct; }
    public function validClimbs() as Number { return mValidClimbs; }
    public function attemptedClimbs() as Number { return mAttemptedClimbs; }
    public function totalAscentFeet() as Number { return Fmt.round(mTotalAscentM * 3.28084f); }

    public function sustainedPeakHr() as Number? {
        return (mSustainedPeakHr > 0) ? mSustainedPeakHr : null;
    }

    public function newMaxHrObserved() as Number? {
        return mNewMaxHrObserved;
    }

    public function avgSessionBpm() as Number? {
        return (mBpmCount > 0) ? Fmt.round(mBpmSum / mBpmCount.toFloat()) : null;
    }

    // Percentage aligned with exact integer ceil(85% / 80% / 60%) and floor(95%) gates so screen NEVER contradicts zone status!
    public function pctOfMax(hr as Number?) as Number? {
        if (hr == null || (hr as Number) <= 0 || mMaxHr <= 0) {
            return null;
        }
        var h = hr as Number;
        var pct = (h * 100) / mMaxHr;
        var wLow = (mMode == MODE_HILL_INTERVALS) ? mHillWorkLowBpm : mWorkLowBpm;
        var wLowPct = (mMode == MODE_HILL_INTERVALS) ? 80 : 85;
        if (h > mWorkHighBpm && pct <= 95) { return 96; }
        if (h < wLow && pct >= wLowPct) { return wLowPct - 1; }
        if (h < mRestLowBpm && pct >= 60) { return 59; }
        return pct;
    }
}
