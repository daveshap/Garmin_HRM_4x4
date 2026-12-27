import Toybox.Lang;
import Toybox.Math;

// Real-Time Chest-Strap R-R DFA Alpha-1 (Rolling 120s Peng / Rogers-Gronwald O(N) Unboxed Float32 Engine
// with Inlined Odd-Reflected Bartlett Macro-Detrending — Zero CIQ VM Double Heap-Boxing) + Unmodified
// Native Firstbeat Respiration Rate Fusion for Video-Game Stamina (100..0%) & Strain (0..100%).
class StaminaEngine {
    public static const DFA_RING_CAP     = 180;
    public static const DFA_WINDOW_MS    = 120000;
    public static const DFA_MIN_BEATS    = 60;
    public static const DFA_RECALC_MS    = 5000;
    public static const RR_FRESH_MS      = 10000;
    public static const MAX_ARTIFACT_PCT = 10;
    private static const QUAL_RING_CAP   = 80;
    private static const BARTLETT_HALF_W = 16;
    private static const DFA_SCALE_COUNT = 5;

    public static const STAM_NO_STRAP = 0;
    public static const STAM_SYNCING  = 1;
    public static const STAM_NOISY    = 2;
    public static const STAM_CRUISE   = 3;
    public static const STAM_SURGE    = 4;
    public static const STAM_DRIFT    = 5;
    public static const STAM_WALL     = 6;

    private var mRecent5 as Array<Number>;
    private var mSort5 as Array<Number>;
    private var mRecent5Count as Number = 0;
    private var mRecent5Pos as Number = 0;
    private var mConsecRejected as Number = 0;
    private var mPendingShortRr as Number? = null;
    private var mPendingShortAtMs as Number? = null;
    private var mConsecutiveRecombines as Number = 0;

    private var mDfaRrRing as Array<Number>;
    private var mDfaTimeRing as Array<Number>;
    private var mDfaHead as Number = 0;
    private var mDfaCount as Number = 0;
    private var mDfaWinBeats as Number = 0;
    private var mDfaAlpha1Val as Float? = null;
    private var mLastDfaCalcAtMs as Number? = null;

    private var mQualRing as Array<Number>;
    private var mQualHead as Number = 0;
    private var mQualCount as Number = 0;
    private var mQualRejectSum as Number = 0;

    private var mDfaScales as Array<Number>;
    private var mDfaLnScales as Array<Float>;
    private var mScratchRaw as Array<Float>;
    private var mScratchPass1 as Array<Float>;
    private var mScratchP1 as Array<Float>;
    private var mScratchP2 as Array<Float>;
    private var mScratchPky as Array<Float>;

    private var mLastAnyRrAtMs as Number? = null;
    private var mLatestTickMs as Number? = null;
    private var mStrapActive as Boolean = false;
    private var mLiveBrpm as Number? = null;
    private var mBrFastEma as Float? = null;
    private var mBrSlowEma as Float? = null;
    private var mLastValidBrAtMs as Number? = null;
    private var mStrainEma as Float? = null;
    private var mStrainPctVal as Number? = null;
    private var mStaminaState as Number = STAM_NO_STRAP;

    public function initialize() {
        mRecent5 = [0, 0, 0, 0, 0] as Array<Number>;
        mSort5 = [0, 0, 0, 0, 0] as Array<Number>;
        mDfaRrRing = new Array<Number>[DFA_RING_CAP];
        mDfaTimeRing = new Array<Number>[DFA_RING_CAP];
        mQualRing = new Array<Number>[QUAL_RING_CAP];

        mDfaScales = [4, 6, 8, 12, 16] as Array<Number>;
        mDfaLnScales = [1.386294f, 1.791759f, 2.079442f, 2.484907f, 2.772589f] as Array<Float>;
        mScratchRaw = new Array<Float>[DFA_RING_CAP + 1];
        mScratchPass1 = new Array<Float>[DFA_RING_CAP];
        mScratchP1 = new Array<Float>[DFA_RING_CAP + 1];
        mScratchP2 = new Array<Float>[DFA_RING_CAP + 1];
        mScratchPky = new Array<Float>[DFA_RING_CAP + 1];
    }

    public function reset() as Void {
        mRecent5Count = 0;
        mRecent5Pos = 0;
        mConsecRejected = 0;
        mPendingShortRr = null;
        mPendingShortAtMs = null;
        mConsecutiveRecombines = 0;

        mDfaHead = 0;
        mDfaCount = 0;
        mDfaWinBeats = 0;
        mDfaAlpha1Val = null;
        mLastDfaCalcAtMs = null;
        mQualHead = 0;
        mQualCount = 0;
        mQualRejectSum = 0;

        mLastAnyRrAtMs = null;
        mLatestTickMs = null;
        mStrapActive = false;
        mLiveBrpm = null;
        mBrFastEma = null;
        mBrSlowEma = null;
        mLastValidBrAtMs = null;
        mStrainEma = null;
        mStrainPctVal = null;
        mStaminaState = STAM_NO_STRAP;
    }

    public function onPause() as Void {
        mPendingShortRr = null;
        mPendingShortAtMs = null;
    }

    private function recordBeatQuality(isClean as Boolean) as Void {
        var flag = isClean ? 0 : 1;
        if (mQualCount >= QUAL_RING_CAP) {
            mQualRejectSum -= mQualRing[mQualHead];
        } else {
            mQualCount += 1;
        }
        mQualRing[mQualHead] = flag;
        mQualHead = (mQualHead + 1) % QUAL_RING_CAP;
        mQualRejectSum += flag;
        if (mQualRejectSum < 0) {
            mQualRejectSum = 0;
        }
    }

    public function onRrIntervals(intervals as Array<Number>, strapConnected as Boolean, nowMs as Number) as Void {
        if (!strapConnected) {
            return;
        }
        for (var i = 0; i < intervals.size(); i++) {
            var rr = intervals[i];
            if (rr != null && rr > 0) {
                ingestRawRr(rr, nowMs);
            }
        }
    }

    public function ingestRawRr(rawRr as Number, nowMs as Number) as Void {
        var rr = rawRr;
        if (rr < 140 || rr > 2200) {
            mPendingShortRr = null;
            mPendingShortAtMs = null;
            recordBeatQuality(false);
            return;
        }

        var anchor = (mRecent5Count >= 3) ? medianRecentInPlace() : 0;
        var hasAnchor = (anchor > 0);
        var streamLive = (mLastAnyRrAtMs != null && Fmt.elapsedMs(nowMs, mLastAnyRrAtMs) <= 3500);
        if (mPendingShortRr != null) {
            if (!hasAnchor || mPendingShortAtMs == null || Fmt.elapsedMs(nowMs, mPendingShortAtMs) > 1600) {
                mPendingShortRr = null;
                mPendingShortAtMs = null;
            } else {
                var sumRr = (mPendingShortRr as Number) + rr;
                var ancF = anchor.toFloat();
                if (sumRr.toFloat() < ancF * 0.74f) {
                    mPendingShortRr = sumRr;
                    mPendingShortAtMs = nowMs;
                    return;
                }
                var wasUnphys = ((mPendingShortRr as Number) < 260 || rr < 260);
                mPendingShortRr = null;
                mPendingShortAtMs = null;
                if (sumRr.toFloat() >= ancF * 0.74f && sumRr.toFloat() <= ancF * 1.34f && (wasUnphys || mConsecutiveRecombines < 2)) {
                    rr = sumRr;
                    if (!wasUnphys) {
                        mConsecutiveRecombines += 1;
                    }
                } else if (rr < 260) {
                    recordBeatQuality(false);
                    return;
                }
            }
        } else if (streamLive && hasAnchor && (rr < 260 || mConsecutiveRecombines < 2) && rr.toFloat() < anchor.toFloat() * 0.74f) {
            mPendingShortRr = rr;
            mPendingShortAtMs = nowMs;
            return;
        } else {
            mConsecutiveRecombines = 0;
        }

        if (rr < 260 || rr > 2200) {
            recordBeatQuality(false);
            return;
        }

        if (mRecent5Count >= 5) {
            var med = median5InPlace();
            var diff = (rr - med).abs();
            var limit = (med * 24) / 100;
            if (diff > limit && mConsecRejected < 3) {
                mConsecRejected += 1;
                recordBeatQuality(false);
                return;
            }
        }

        mConsecRejected = 0;
        recordBeatQuality(true);
        mRecent5[mRecent5Pos] = rr;
        mRecent5Pos = (mRecent5Pos + 1) % 5;
        if (mRecent5Count < 5) {
            mRecent5Count += 1;
        }

        mLastAnyRrAtMs = nowMs;
        mLatestTickMs = nowMs;

        mDfaRrRing[mDfaHead] = rr;
        mDfaTimeRing[mDfaHead] = nowMs;
        mDfaHead = (mDfaHead + 1) % DFA_RING_CAP;
        if (mDfaCount < DFA_RING_CAP) {
            mDfaCount += 1;
        }
    }

    private function medianRecentInPlace() as Number {
        var n = mRecent5Count;
        if (n <= 0) {
            return 0;
        }
        for (var k = 0; k < n; k++) {
            mSort5[k] = mRecent5[k];
        }
        for (var i = 1; i < n; i++) {
            var key = mSort5[i];
            var j = i - 1;
            while (j >= 0 && mSort5[j] > key) {
                mSort5[j + 1] = mSort5[j];
                j -= 1;
            }
            mSort5[j + 1] = key;
        }
        return mSort5[n / 2];
    }

    private function median5InPlace() as Number {
        mSort5[0] = mRecent5[0];
        mSort5[1] = mRecent5[1];
        mSort5[2] = mRecent5[2];
        mSort5[3] = mRecent5[3];
        mSort5[4] = mRecent5[4];
        for (var i = 1; i < 5; i++) {
            var key = mSort5[i];
            var j = i - 1;
            while (j >= 0 && mSort5[j] > key) {
                mSort5[j + 1] = mSort5[j];
                j -= 1;
            }
            mSort5[j + 1] = key;
        }
        return mSort5[2];
    }

    private function countWindowBeats(nowMs as Number) as Number {
        if (mDfaCount <= 0) {
            return 0;
        }
        var valid = 0;
        for (var i = 0; i < mDfaCount; i++) {
            var ringIdx = (mDfaHead - 1 - i + DFA_RING_CAP) % DFA_RING_CAP;
            var dt = Fmt.elapsedMs(nowMs, mDfaTimeRing[ringIdx]);
            if (dt >= 0 && dt <= DFA_WINDOW_MS) {
                valid += 1;
            } else {
                break;
            }
        }
        return valid;
    }

    private function recomputeDfaAlpha1(nowMs as Number) as Void {
        var nBeats = countWindowBeats(nowMs);
        mDfaWinBeats = nBeats;
        if (nBeats < DFA_MIN_BEATS) {
            mDfaAlpha1Val = null;
            return;
        }

        var rawP = mScratchRaw;
        var det = mScratchPass1;
        var p1 = mScratchP1;
        var p2 = mScratchP2;
        var pky = mScratchPky;

        var startOff = (mDfaHead - nBeats + DFA_RING_CAP) % DFA_RING_CAP;
        var r0 = mDfaRrRing[startOff].toFloat();
        var rLast = (mDfaRrRing[(startOff + nBeats - 1) % DFA_RING_CAP].toFloat()) - r0;
        rawP[0] = 0.0f;
        for (var i = 0; i < nBeats; i++) {
            var v = mDfaRrRing[(startOff + i) % DFA_RING_CAP].toFloat() - r0;
            rawP[i + 1] = rawP[i] + v;
            det[i] = v;
        }

        var w = BARTLETT_HALF_W;
        var invSpan = 1.0f / 33.0f;
        var p1Val = rawP[1];
        var pN = rawP[nBeats];
        var pNm1 = rawP[nBeats - 1];
        var meanDet = 0.0f;
        for (var m = 0; m < nBeats; m++) {
            var lo = m - w;
            var hi = m + w + 1;
            var pLo = (lo >= 0) ? rawP[lo] : (rawP[1 - lo] - p1Val);
            var pHi = (hi <= nBeats)
                ? rawP[hi]
                : (pN + ((hi - nBeats).toFloat() * 2.0f * rLast) - (pNm1 - rawP[nBeats - 1 - (hi - nBeats)]));
            var d = det[m] - ((pHi - pLo) * invSpan);
            det[m] = d;
            meanDet += d;
        }
        meanDet /= nBeats.toFloat();

        p1[0] = 0.0f;
        p2[0] = 0.0f;
        pky[0] = 0.0f;
        var y = 0.0f;
        for (var j = 0; j < nBeats; j++) {
            y += (det[j] - meanDet) * 0.01f;
            var kIdx = j + 1;
            p1[kIdx] = p1[kIdx - 1] + y;
            p2[kIdx] = p2[kIdx - 1] + (y * y);
            pky[kIdx] = pky[kIdx - 1] + (kIdx.toFloat() * y);
        }

        var sumLx = 0.0f;
        var sumLy = 0.0f;
        var sumLxx = 0.0f;
        var sumLxy = 0.0f;
        var scaleCnt = 0;

        for (var si = 0; si < DFA_SCALE_COUNT; si++) {
            var n = mDfaScales[si];
            var nBoxes = nBeats / n;
            if (nBoxes < 2) {
                continue;
            }
            var nf = n.toFloat();
            var invN = 1.0f / nf;
            var xBar = 0.5f * (nf - 1.0f);
            var invSxx = 12.0f / (nf * (nf * nf - 1.0f));
            var totalSse = 0.0f;
            var totalPts = 0;

            for (var b = 0; b < nBoxes; b++) {
                var a = b * n;
                var eIdx = a + n;
                var sy = p1[eIdx] - p1[a];
                var syy = p2[eIdx] - p2[a];
                var sky = pky[eIdx] - pky[a];
                var cxy = (sky - ((a + 1).toFloat() * sy)) - (xBar * sy);
                var sse = (syy - (sy * sy * invN)) - (cxy * cxy * invSxx);
                if (sse > 0.0f) {
                    totalSse += sse;
                }
                totalPts += n;
            }
            if ((nBeats - nBoxes * n) > 0) {
                for (var rb = 0; rb < nBoxes; rb++) {
                    var ar = nBeats - (rb + 1) * n;
                    var er = ar + n;
                    var syR = p1[er] - p1[ar];
                    var syyR = p2[er] - p2[ar];
                    var skyR = pky[er] - pky[ar];
                    var cxyR = (skyR - ((ar + 1).toFloat() * syR)) - (xBar * syR);
                    var sseR = (syyR - (syR * syR * invN)) - (cxyR * cxyR * invSxx);
                    if (sseR > 0.0f) {
                        totalSse += sseR;
                    }
                    totalPts += n;
                }
            }
            var mse = totalSse / totalPts.toFloat();
            if (mse > 1.0e-10f) {
                var lx = mDfaLnScales[si];
                var ly = 0.5f * Math.ln(mse).toFloat();
                sumLx += lx;
                sumLy += ly;
                sumLxx += lx * lx;
                sumLxy += lx * ly;
                scaleCnt += 1;
            }
        }

        if (scaleCnt < 4) {
            mDfaAlpha1Val = null;
            return;
        }
        var cntF = scaleCnt.toFloat();
        var denom = cntF * sumLxx - sumLx * sumLx;
        if (denom <= 1.0e-7f) {
            mDfaAlpha1Val = null;
            return;
        }
        var slope = (cntF * sumLxy - sumLx * sumLy) / denom;
        mDfaAlpha1Val = Fmt.clampFloat(slope, 0.15f, 1.65f);
        mLastDfaCalcAtMs = nowMs;
    }

    public static function autonomicLoadFromAlpha1(a1 as Float) as Float {
        if (a1 >= 1.05f) {
            return 0.0f;
        }
        if (a1 >= 0.75f) {
            return ((1.05f - a1) / 0.30f) * 0.45f;
        }
        if (a1 >= 0.50f) {
            return 0.45f + ((0.75f - a1) / 0.25f) * 0.37f;
        }
        var hi = 0.82f + ((0.50f - a1) / 0.18f) * 0.18f;
        return (hi > 1.0f) ? 1.0f : hi;
    }

    public static function ventilatoryLoadFromBrpm(brF as Float) as Float {
        if (brF <= 18.0f) {
            return 0.0f;
        }
        if (brF <= 30.0f) {
            return ((brF - 18.0f) / 12.0f) * 0.45f;
        }
        if (brF <= 42.0f) {
            return 0.45f + ((brF - 30.0f) / 12.0f) * 0.37f;
        }
        var hi = 0.82f + ((brF - 42.0f) / 12.0f) * 0.18f;
        return (hi > 1.0f) ? 1.0f : hi;
    }

    public function onSecondTick(
        nowMs as Number,
        isActive as Boolean,
        strapConnected as Boolean,
        sysRespBrpm as Number?
    ) as Void {
        mLatestTickMs = nowMs;
        mStrapActive = strapConnected;

        if (!strapConnected) {
            mLiveBrpm = null;
            mBrFastEma = null;
            mBrSlowEma = null;
            mLastValidBrAtMs = null;
        } else if (sysRespBrpm != null && (sysRespBrpm as Number) > 0) {
            var brNum = sysRespBrpm as Number;
            mLiveBrpm = brNum;
            mLastValidBrAtMs = nowMs;
            var brF = brNum.toFloat();
            if (mBrFastEma == null) {
                mBrFastEma = brF;
                mBrSlowEma = brF;
            } else {
                mBrFastEma = (mBrFastEma as Float) * 0.86f + brF * 0.14f;
                mBrSlowEma = (mBrSlowEma as Float) * 0.96f + brF * 0.04f;
            }
        } else {
            mLiveBrpm = null;
        }

        if (!strapConnected || mLastAnyRrAtMs == null || Fmt.elapsedMs(nowMs, mLastAnyRrAtMs) > RR_FRESH_MS) {
            mDfaWinBeats = countWindowBeats(nowMs);
            mStrainPctVal = null;
            mStaminaState = STAM_NO_STRAP;
            return;
        }

        if (isArtifactRateHigh()) {
            mDfaWinBeats = countWindowBeats(nowMs);
            mStrainPctVal = null;
            mStaminaState = STAM_NOISY;
            return;
        }

        var winBeats = countWindowBeats(nowMs);
        mDfaWinBeats = winBeats;
        if (winBeats < DFA_MIN_BEATS) {
            mDfaAlpha1Val = null;
            mStrainPctVal = null;
            mStaminaState = STAM_SYNCING;
            return;
        }

        var needCalc = (mDfaAlpha1Val == null)
            || (mLastDfaCalcAtMs == null)
            || (Fmt.elapsedMs(nowMs, mLastDfaCalcAtMs) >= DFA_RECALC_MS);
        if (isActive && needCalc) {
            recomputeDfaAlpha1(nowMs);
        }

        if (mDfaAlpha1Val == null) {
            mStrainPctVal = null;
            mStaminaState = STAM_SYNCING;
            return;
        }

        var a1 = mDfaAlpha1Val as Float;
        var loadAlpha = autonomicLoadFromAlpha1(a1);
        var hasFreshBr = (mBrFastEma != null && mLastValidBrAtMs != null && Fmt.elapsedMs(nowMs, mLastValidBrAtMs) <= 10000);

        var rawStrain = loadAlpha;
        var brSpike = false;
        if (hasFreshBr) {
            var brFast = mBrFastEma as Float;
            var loadBr = ventilatoryLoadFromBrpm(brFast);
            var blended = 0.60f * loadAlpha + 0.40f * loadBr;
            var maxPart = (loadAlpha > loadBr) ? loadAlpha : loadBr;
            var peakGuard = 0.86f * maxPart;
            rawStrain = (blended > peakGuard) ? blended : peakGuard;
            if (mBrSlowEma != null && (brFast - (mBrSlowEma as Float)) >= 4.5f && brFast >= 29.0f) {
                brSpike = true;
            } else if (brFast >= 33.0f) {
                brSpike = true;
            }
        }

        if (mStrainEma == null) {
            mStrainEma = rawStrain;
        } else {
            mStrainEma = (mStrainEma as Float) * 0.65f + rawStrain * 0.35f;
        }

        var sPct = Fmt.clampInt(Fmt.round((mStrainEma as Float) * 100.0f), 0, 100);
        mStrainPctVal = sPct;

        if (a1 < 0.50f || sPct >= 82) {
            mStaminaState = STAM_WALL;
        } else if (a1 < 0.68f) {
            mStaminaState = STAM_DRIFT;
        } else if (hasFreshBr && (brSpike || sPct >= 45)) {
            mStaminaState = STAM_SURGE;
        } else {
            mStaminaState = STAM_CRUISE;
        }
    }

    public function dfaWindowBeats() as Number {
        return mDfaWinBeats;
    }

    public function artifactPct() as Number {
        if (mQualCount <= 0) {
            return 0;
        }
        return (mQualRejectSum * 100) / mQualCount;
    }

    public function isArtifactRateHigh() as Boolean {
        return mQualCount >= 20 && artifactPct() > MAX_ARTIFACT_PCT;
    }

    public function dfaAlpha1() as Float? {
        if (!mStrapActive || mDfaAlpha1Val == null || mLastAnyRrAtMs == null || isArtifactRateHigh()) {
            return null;
        }
        if (mLatestTickMs != null && Fmt.elapsedMs(mLatestTickMs as Number, mLastAnyRrAtMs) > RR_FRESH_MS) {
            return null;
        }
        return mDfaAlpha1Val;
    }

    public function strainPct() as Number? {
        if (dfaAlpha1() == null || mStrainPctVal == null) {
            return null;
        }
        return mStrainPctVal;
    }

    public function staminaPct() as Number? {
        var st = strainPct();
        if (st == null) {
            return null;
        }
        return 100 - (st as Number);
    }

    public function staminaState() as Number {
        if (!mStrapActive) {
            return STAM_NO_STRAP;
        }
        if (mLastAnyRrAtMs == null || (mLatestTickMs != null && Fmt.elapsedMs(mLatestTickMs as Number, mLastAnyRrAtMs) > RR_FRESH_MS)) {
            return (mDfaWinBeats > 0) ? STAM_SYNCING : STAM_NO_STRAP;
        }
        return mStaminaState;
    }

    public function breathingRateBrpm() as Number? {
        if (!mStrapActive || mLiveBrpm == null || (mLiveBrpm as Number) <= 0) {
            return null;
        }
        return mLiveBrpm;
    }
}
