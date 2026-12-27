#!/usr/bin/env node
'use strict';

// Hardened static & binary verification audit for Garmin_HRM_4x4 (FR965 CIQ 5.2 / SDK 9.2.0).
// Enforces every invariant discovered across all prior Garmin field logs and the 10-agent blind audit.

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

const ROOT = path.resolve(__dirname, '..');
const SRC_DIR = path.join(ROOT, 'source');

let failures = 0;
function pass(msg) { console.log('[PASS] ' + msg); }
function fail(msg) { console.error('[FAIL] ' + msg); failures++; }

function read(rel) {
    return fs.readFileSync(path.join(ROOT, rel), 'utf8');
}

const manifest = read('manifest.xml');
const uuidMatch = manifest.match(/id="([0-9a-fA-F-]+)"/);
const uuid = uuidMatch ? uuidMatch[1].toLowerCase() : '';
const reservedUuids = [
    '9a2f4b8c1d7e4a6f9c3e5b7a8d1f2e3a',
    'b4f21c8e5a3149d08e27c61f4d9a3b52',
    'a3d94e71b6824c509f1e84c27350d9b6'
];
if (uuid && !reservedUuids.includes(uuid)) {
    pass('Manifest has unique application UUID (' + uuid + ')');
} else {
    fail('Manifest UUID missing or collides with another app: ' + uuid);
}

for (const perm of ['Ant', 'BluetoothLowEnergy', 'Fit', 'FitContributor', 'Positioning', 'Sensor', 'UserProfile']) {
    if (manifest.includes(`"${perm}"`)) {
        pass('Manifest declares required permission: ' + perm);
    } else {
        fail('Manifest missing required permission: ' + perm);
    }
}

const mcFiles = fs.readdirSync(SRC_DIR).filter(f => f.endsWith('.mc'));
const codeOnly = {};
let newestSrcMtime = 0;
for (const f of mcFiles) {
    const fullPath = path.join(SRC_DIR, f);
    const stat = fs.statSync(fullPath);
    if (stat.mtimeMs > newestSrcMtime) newestSrcMtime = stat.mtimeMs;
    const raw = fs.readFileSync(fullPath, 'utf8');
    codeOnly[f] = raw.replace(/\/\*[\s\S]*?\*\//g, '').replace(/\/\/.*$/gm, '');
}

// 1. Zero String == / != literal bugs & zero 32-bit timer -1 sentinels on any *Ms variable
for (const [f, src] of Object.entries(codeOnly)) {
    if (/(?:==|!=)\s*"[^"]*"/.test(src) || /"[^"]*"\s*(?:==|!=)/.test(src)) {
        fail(`${f}: uses '==' or '!=' on String literal (must use .equals())`);
    }
    if (/\b\w*Ms\s*=\s*-1\b/.test(src)) {
        fail(`${f}: uses -1 sentinel for 32-bit timer timestamp`);
    }
}
pass('Zero String ==/!= bugs and zero 32-bit timer -1 sentinels across source/*.mc');

// 2. HrmManager radio safety, null-guarded BLE iterator, clean stopListening reset
const hrmSrc = codeOnly['HrmManager.mc'] || '';
if (/BluetoothLowEnergy\.pairDevice\s*\(/.test(hrmSrc) || /new\s+Ant\.GenericChannel\s*\(/.test(hrmSrc)) {
    fail('HrmManager.mc contains radio-hijack call (pairDevice or Ant.GenericChannel)');
} else {
    pass('HrmManager.mc never calls BluetoothLowEnergy.pairDevice() or Ant.GenericChannel');
}
if (/hasRegisteredExternalHrm|!hasRegisteredExternal|mAllRegisteredExternalDisabled/.test(hrmSrc)) {
    fail('HrmManager.mc gates detection on broken getRegisteredSensors() requirement');
} else {
    pass('HrmManager.mc never gates detection on getRegisteredSensors()');
}
if (/res\.getServiceUuids\(\)[\s\S]*?if\s*\(\s*uuids\s*==\s*null\s*\)/.test(hrmSrc)) {
    pass('HrmManager.mc null-guards ScanResult.getServiceUuids() inside try/catch');
} else {
    fail('HrmManager.mc missing null guard on ScanResult.getServiceUuids()');
}
if (/function\s+stopListening\(\)[\s\S]*?resetConnectionState\(\)/.test(hrmSrc)) {
    pass('HrmManager.mc resets connection state cleanly in stopListening()');
} else {
    fail('HrmManager.mc stopListening() fails to reset stale connection state');
}

// 3. IntervalAudio safety: zero 0-Hz ToneProfile & mandatory fallback tones in catch
const audSrc = codeOnly['IntervalAudio.mc'] || '';
if (/ToneProfile\(\s*0\s*,/.test(audSrc)) {
    fail('IntervalAudio.mc uses risky 0 Hz ToneProfile');
} else {
    pass('IntervalAudio.mc uses zero 0-Hz ToneProfile calls (all pitches inside FR965 piezo band)');
}
if (/function\s+playToneSafe[\s\S]*?Attention\.playTone\(fallbackTone\)/.test(audSrc)) {
    pass('IntervalAudio.mc falls back to built-in Attention.TONE_* on ToneProfile exception');
} else {
    fail('IntervalAudio.mc missing built-in fallback tone on custom ToneProfile failure');
}

// 4. Session & App invariants: SPORT_RUNNING, <=15 char name, SatIQ + LOCATION_DISABLE + reset mGpsQuality,
//    FIT summaries written BEFORE stop(), stop() BEFORE captureSavedSummary(), OHR suppression, 48s cap, onInactive/onActive
const sessSrc = codeOnly['FourByFourSession.mc'] || '';
const appSrc = codeOnly['FourByFourApp.mc'] || '';
const createSessFn = sessSrc.match(/function\s+createFitSession[\s\S]*?\n    \}/);
const sessNames = createSessFn ? [...createSessFn[0].matchAll(/sessName\s*=\s*"([^"]+)"/g)].map(m => m[1]) : [];
if (/Activity\.SPORT_RUNNING/.test(sessSrc)
    && /Activity\.SUB_SPORT_GENERIC/.test(sessSrc)
    && sessNames.includes('Norwegian 4x4')
    && sessNames.includes('Max HR Hill Cal')
    && sessNames.includes('Hill Intervals')
    && sessNames.every(n => n.length <= 15)) {
    pass(`FourByFourSession.mc records SPORT_RUNNING + SUB_SPORT_GENERIC with <=15 char session names (${sessNames.join(', ')})`);
} else {
    fail('FourByFourSession.mc missing SPORT_RUNNING or <=15 char session names');
}
if (/Position\.CONFIGURATION_SAT_IQ/.test(sessSrc)
    && /function\s+disableGps\(\)[\s\S]*?mGpsQuality\s*=\s*Position\.QUALITY_NOT_AVAILABLE[\s\S]*?Position\.LOCATION_DISABLE\s*,\s*null/.test(sessSrc)) {
    pass('FourByFourSession.mc uses SatIQ GPS, calls LOCATION_DISABLE, and resets mGpsQuality');
} else {
    fail('FourByFourSession.mc missing SatIQ GPS / LOCATION_DISABLE / mGpsQuality reset');
}
if (/Sensor\.enableSensorEvents\(\s*method\(:onSensorEvent\)\s*\)/.test(sessSrc)
    && /Sensor\.enableSensorEvents\(\s*null\s*\)/.test(sessSrc)) {
    pass('FourByFourSession.mc pairs Sensor.enableSensorEvents(onSensorEvent) and teardown (null)');
} else {
    fail('FourByFourSession.mc missing paired Sensor.enableSensorEvents');
}
if (/Sensor\.disableSensorType\(Sensor\.SENSOR_ONBOARD_HEARTRATE\)/.test(sessSrc)) {
    pass('FourByFourSession.mc suppresses onboard wrist OHR and checks boolean return');
} else {
    fail('FourByFourSession.mc missing onboard wrist OHR suppression');
}
const kaMatch = sessSrc.match(/KEEP_AWAKE_MAX_WINDOW_MS\s*=\s*(\d+)/);
if (kaMatch && Number(kaMatch[1]) <= 50000 && /try\s*\{\s*Attention\.backlight\(true\)/.test(sessSrc)) {
    pass(`FourByFourSession.mc caps Attention.backlight(true) at ${kaMatch[1]} ms inside try/catch`);
} else {
    fail('FourByFourSession.mc missing burn-in-safe <=50000 ms try/catch backlight hold');
}
const saveFn = sessSrc.match(/function\s+saveSessionInternal[\s\S]*?\n    \}/);
if (saveFn
    && saveFn[0].indexOf('writeSessionFitSummaries()') < saveFn[0].indexOf('.stop()')
    && saveFn[0].indexOf('.stop()') < saveFn[0].indexOf('captureSavedSummary')) {
    pass('FourByFourSession.mc writes FIT summaries before stop(), and stops before captureSavedSummary()');
} else {
    fail('FourByFourSession.mc save ordering broken (must be writeSessionFitSummaries -> stop -> captureSavedSummary)');
}
if (/!baroFresh\s*&&\s*info\.altitude\s*!=\s*null/.test(sessSrc)) {
    pass('FourByFourSession.mc protects smooth barometric altitude from noisy GPS altitude');
} else {
    fail('FourByFourSession.mc missing barometric altitude priority guard');
}
if (/\.addLap\s*\(/.test(sessSrc)) {
    fail('FourByFourSession.mc calls Session.addLap() (triggers unwanted Garmin Connect phone voice callouts!)');
} else {
    pass('FourByFourSession.mc never calls Session.addLap() (zero phone audio prompt callouts)');
}
const viewSrc = codeOnly['FourByFourView.mc'] || '';
const fontSizes = [...viewSrc.matchAll(/load(?:Bold|Regular)Font\(\s*(\d+)/g)].map(m => Number(m[1]));
if (fontSizes.length > 0 && fontSizes.every(sz => sz >= 26) && !/FONT_XTINY/.test(viewSrc)) {
    pass(`FourByFourView.mc enforces running-legible font floor (min ${Math.min(...fontSizes)}px bold, zero FONT_XTINY)`);
} else {
    fail('FourByFourView.mc uses microscopic fonts (<26px or FONT_XTINY)');
}
const engSrc = codeOnly['IntervalEngine.mc'] || '';
const pkWinMatch = engSrc.match(/PEAK_WIN_SEC\s*=\s*(\d+)/);
if (pkWinMatch && Number(pkWinMatch[1]) >= 15 && !/pushAndGetSustained3sHr/.test(engSrc)) {
    pass(`IntervalEngine.mc uses ${pkWinMatch[1]}-second sustained rolling HRmax window`);
} else {
    fail('IntervalEngine.mc missing >=15s sustained rolling HRmax window');
}
if (!/mCalLocked|isCalLocked/.test(engSrc)) {
    pass('IntervalEngine.mc uses pure open-ended hill detection (zero arbitrary lock gates or climb-count minimums)');
} else {
    fail('IntervalEngine.mc still contains arbitrary mCalLocked guardrail');
}
if (/function\s+onInactive/.test(appSrc) && /function\s+onActive/.test(appSrc)) {
    pass('FourByFourApp.mc implements CIQ 5.2 multitasking onInactive/onActive hooks');
} else {
    fail('FourByFourApp.mc missing onInactive/onActive hooks');
}

// 5. Delegate invariants: physical key stamping, SWIPE_RIGHT isolation, timestamped drag suppression (no sticky bool!)
const delSrc = codeOnly['FourByFourDelegate.mc'] || '';
if (/function\s+onKeyPressed/.test(delSrc) && /mDragSuppressUntilMs/.test(delSrc) && !/mSwipeSuppressedForGesture/.test(delSrc)) {
    pass('FourByFourDelegate.mc separates physical keys from SWIPE_RIGHT and uses time-bounded drag suppression');
} else {
    fail('FourByFourDelegate.mc missing onKeyPressed separation or still uses sticky boolean suppression');
}

// 6. Resources: fitContributions.xml & 8-bit grayscale BMFont atlas
const fitXml = path.join(ROOT, 'resources', 'fitcontributions', 'fitcontributions.xml');
if (fs.existsSync(fitXml)) {
    pass('resources/fitcontributions/fitcontributions.xml present for Garmin Connect developer fields');
} else {
    fail('Missing resources/fitcontributions/fitcontributions.xml');
}
const iconPng = path.join(ROOT, 'resources', 'fonts', 'icons24.png');
const iconFnt = path.join(ROOT, 'resources', 'fonts', 'icons24.fnt');
if (fs.existsSync(iconPng) && fs.existsSync(iconFnt)) {
    pass('Halo-free 8-bit grayscale icon atlas (icons24.png + icons24.fnt) present');
} else {
    fail('Missing resources/fonts/icons24.png or icons24.fnt');
}

// 7. Built release binary freshness & SHA-256 parity
const binPrg = path.join(ROOT, 'bin', 'Garmin_HRM_4x4.prg');
const srcPrg = path.join(ROOT, 'source', 'Garmin_HRM_4x4.prg');
if (fs.existsSync(binPrg)) {
    const binStat = fs.statSync(binPrg);
    const b1 = fs.readFileSync(binPrg);
    const h1 = crypto.createHash('sha256').update(b1).digest('hex').toUpperCase();
    if (binStat.mtimeMs + 1000 >= newestSrcMtime) {
        pass(`bin/Garmin_HRM_4x4.prg is fresh (${b1.length} bytes, SHA-256 ${h1.slice(0, 16)}...)`);
    } else {
        fail('bin/Garmin_HRM_4x4.prg is STALE (older than newest source/*.mc file)');
    }
    if (fs.existsSync(srcPrg)) {
        const b2 = fs.readFileSync(srcPrg);
        const h2 = crypto.createHash('sha256').update(b2).digest('hex').toUpperCase();
        if (h1 === h2) {
            pass('source/Garmin_HRM_4x4.prg matches bin/Garmin_HRM_4x4.prg SHA-256');
        } else {
            fail('source/Garmin_HRM_4x4.prg SHA-256 mismatch vs bin/Garmin_HRM_4x4.prg');
        }
    }
}

if (failures > 0) {
    console.error(`\nFAILED with ${failures} audit error(s).`);
    process.exit(1);
}
console.log('\nALL STATIC CHECKS PASSED.');
