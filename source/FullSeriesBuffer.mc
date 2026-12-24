import Toybox.Lang;

// Fixed-memory O(1) full-session (0:00 -> now) time-series buffer.
// When 180 slots fill, folds adjacent pairs in place and doubles `mStepSec` (1s -> 2s -> 4s...)
// so start-of-session baseline history is never lost and missing gaps remain distinct.
class FullSeriesBuffer {
    public static const CAPACITY = 180;
    public static const MISSING = -999999;

    private var mValues as Array<Number>;
    private var mCount as Number = 0;
    private var mStepSec as Number = 1;

    private var mPendingSum as Number = 0;
    private var mPendingValid as Number = 0;
    private var mPendingTicks as Number = 0;

    private var mMin as Number = 999999;
    private var mMax as Number = -999999;
    private var mTotalSeconds as Number = 0;

    public function initialize() {
        mValues = new Array<Number>[CAPACITY];
        reset();
    }

    public function reset() as Void {
        for (var i = 0; i < CAPACITY; i++) {
            mValues[i] = MISSING;
        }
        mCount = 0;
        mStepSec = 1;
        mPendingSum = 0;
        mPendingValid = 0;
        mPendingTicks = 0;
        mMin = 999999;
        mMax = -999999;
        mTotalSeconds = 0;
    }

    public function pushSecond(sample as Number?) as Void {
        mTotalSeconds += 1;

        if (mCount >= CAPACITY) {
            compactPairs();
        }

        if (sample != null && sample != MISSING) {
            mPendingSum += sample;
            mPendingValid += 1;
            if (sample < mMin) { mMin = sample; }
            if (sample > mMax) { mMax = sample; }
        }
        mPendingTicks += 1;

        if (mPendingTicks >= mStepSec) {
            var bucketVal = (mPendingValid > 0)
                ? Fmt.round(mPendingSum.toFloat() / mPendingValid.toFloat())
                : MISSING;
            mPendingSum = 0;
            mPendingValid = 0;
            mPendingTicks = 0;
            mValues[mCount] = bucketVal;
            mCount += 1;
        }
    }

    private function compactPairs() as Void {
        var half = CAPACITY / 2;
        for (var i = 0; i < half; i++) {
            var a = mValues[2 * i];
            var b = mValues[2 * i + 1];
            if (a != MISSING && b != MISSING) {
                mValues[i] = Fmt.round((a + b).toFloat() / 2.0f);
            } else if (a != MISSING) {
                mValues[i] = a;
            } else {
                mValues[i] = b;
            }
        }
        for (var j = half; j < CAPACITY; j++) {
            mValues[j] = MISSING;
        }
        mCount = half;
        mStepSec *= 2;
    }

    public function count() as Number {
        return mCount;
    }

    public function stepSeconds() as Number {
        return mStepSec;
    }

    public function totalSeconds() as Number {
        return mTotalSeconds;
    }

    public function values() as Array<Number> {
        return mValues;
    }

    public function hasValidData() as Boolean {
        return mMin <= mMax;
    }

    public function minValue() as Number? {
        return (mMin <= mMax) ? mMin : null;
    }

    public function maxValue() as Number? {
        return (mMin <= mMax) ? mMax : null;
    }
}
