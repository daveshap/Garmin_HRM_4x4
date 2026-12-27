# 4x4 HRM — Norwegian 4x4, Auto-Hill Max HR Calibration & Hill Intervals (Garmin Forerunner 965)

> [!IMPORTANT]
> **Repository Consolidated & Archived:** Active development for all HRM-centric Garmin applications is now consolidated in **[daveshap/Garmin_HRM_Apps](https://github.com/daveshap/Garmin_HRM_Apps)** (see [`Garmin_HRM_4x4/`](https://github.com/daveshap/Garmin_HRM_Apps/tree/main/Garmin_HRM_4x4)). This standalone repository is archived as read-only.

A dedicated Connect IQ 5.2 WatchApp for the **Garmin Forerunner 965** (`454x454` AMOLED) paired with an external **Garmin HRM 600** chest strap (Open Mode) and **SatIQ GPS**.

All three modes (**Norwegian 4x4**, **Auto-Hill Max HR Calibration**, and **Hill Intervals**) record as full native `Activity.SPORT_RUNNING` (`SUB_SPORT_GENERIC`) `.FIT` running activities with GPS + HRM 600 so they feed directly into Garmin Connect Weekly Exercise Load, Acute:Chronic Ratio, Training Effect, Recovery Time, and VO2 Max.

## Modes

### 1. Norwegian 4x4 (Clinical NTNU CERG Stride-Triggered)
- **Strict Dual Pre-Start Gate:** Requires both external **HRM 600** lock and usable **GPS** lock before starting.
- **Running-Stride-Triggered `4:00` Interval Clock (`85–95% HRmax`):**
  - Walk or jog out to your start; once the HRM 600 flight-phase detector (`AntPlus.RunningDynamicsData.walkingFlag == false`, with FR965 wrist cadence + SatIQ GPS velocity fallback) confirms **`4` consecutive seconds of running stride**, a crisp **"Interval Timing Started"** double chirp plays and the **`4:00` interval timer starts immediately** (allowing NTNU CERG's natural 1–2 min cardiac ramp inside the 4-minute block).
  - **Target HR Confirmation (`>= 85%`):** When artifact-filtered HRM 600 HR locks `>= 85% HRmax` for 2s, the ascending **R2-D2 whistle + double haptic** confirms you are in the `85–95%` target zone.
  - **Too Low (`< 85%`):** Allows 90s of silent cardiac ramp while actively running; warns with a descending **"TOO LOW"** tone + buzz if you drop back `< 85%` after reaching zone, stop running, or stall `< 85%` past 90s.
  - **Strap Dropout (`NO HRM`):** Freezes the `4:00` timer cleanly until the HRM 600 signal recovers without spamming false "TOO LOW" alerts.
  - **Too High (`> 95%`):** After 3s debounce, plays an urgent high-frequency siren trill **"TOO HIGH"** tone + fast haptic while the timer continues counting.
- **`3:00` Active Recovery (`60–70% HRmax` CERG Band):**
  - Plays `5-4-3-2-1` countdown pips before transitioning into `3:00` rest (zero `.FIT` auto-laps so Garmin Connect Mobile never triggers phone voice callouts).
  - Warns **"JOG UP"** only if HR drops **`< 60% HRmax`** for 4s during Reps 1–3 (Rep 4's final cooldown stays silent so you can walk freely).
- **Auto-End & Auto-Save:** Automatically finishes and saves after the 4th rep's `3:00` recovery cooldown (toggleable in `Tune 4x4`, default `ON`; when `OFF`, enters an open cooldown timer until you press `STOP` to save).
- **Organic Max HR Ratchet:** If any 4x4 run sustains a clean 15-second rolling mean HR above your saved `HRmax`, Page 3 of the saved summary offers a one-press `SET MAX` upgrade.

### 2. Open-Ended 4-Phase Hill Max HR Detector (`HILL MAX HR`)
- **4-Phase Relative Terrain Tracking (`AT BOTTOM` → `ASCEND #N` → `AT THE TOP` → `DESCENDING`):** Uses local slope regime + local extremum hysteresis rather than absolute elevation floors, so out-and-back repeats, up-and-over ridges with completely different bottom elevations on the far side, and stepped climbs all track seamlessly.
- **15-Second Sustained ECG Max HR + Post-Crest Cardiac-Lag Chirp:** Continuously tracks your highest **15-second rolling mean** HRM 600 heart rate (~45 consecutive beats, zero dropouts), stays in `AT THE TOP` at the summit until you head downhill, and evaluates a single celebration chirp 5 seconds post-crest (capturing delayed cardiac-lag peaks without buzzing on `+1 BPM` steps while accelerating).
- **Giant Blocky Binary Choice on Save:** After saving, Page 3 presents two big blocky buttons (`SET MAX <Y>` vs `KEEP <X>`) so you can explicitly accept or reject both upward and downward Max HR recalibrations.
- **Safe Save-Time Commit + Weekly Load:** Saves the run as a native `SPORT_RUNNING` `.FIT` activity (`Max HR Hill Cal`) that counts toward Weekly Load, and commits the calibrated `HRmax` to `Application.Storage` (`calibratedMaxHr`) on Save (discarding a bad run rolls back cleanly; lower calibrations require explicit confirmation on Summary Page 3 rather than silently overwriting a higher saved `HRmax`). Connect IQ `UserProfile` is read-only, so Summary Page 3 displays the exact number to mirror into your watch/Garmin Connect profile.

### 3. Cumulative Hill Intervals (`HILL INTERVALS`)
- **Purely Cumulative Open-Ended Hill HIIT (`16:00` @ `>= 80% HRmax` + `25:00` @ `>= 60% HRmax`, Zero 4-Min Stop Timer):** Run up and down any hill for its natural duration (whether a climb takes 45 seconds or 3 minutes—there is no 4-minute rep clock or stop-at-4-min alert). Accumulates total seconds at **`>= 80% HRmax`** (ACSM / Garmin Z4+Z5 HIIT threshold, target `16:00`) and total active seconds at **`>= 60% HRmax`** (target `25:00`).
- **4-Phase Terrain-Aware Zone Feedback:** Combines the 4-phase relative terrain detector (`AT BOTTOM` / `CLIMB #N` / `AT THE TOP` / `DESCENDING`) with zone cues—playing the R2-D2 confirmation chirp when crossing `80%+` on a climb, warning if HR drops `< 80%` mid-climb or overshoots `> 95%`, and prompting `JOG UP` if HR drops `< 60%` after warmup.
- **Overtraining Alert Without Auto-Ending:** Fires the workout-complete celebration alert once both cumulative `16:00` (`80%+`) and `25:00` (`60%+`) targets are met and switches the banner to `GOAL DONE · COOL`, while continuing to record your cooldown back home until you press `STOP` & `Save`.

## Audio & Haptics (3 Modes)
Choose in `Tune 4x4` or live `Run Options`:
- **`Piezo` (default):** Custom `1950–4200 Hz` FR965 piezo tone melodies (R2-D2 chirp, siren trill, descending too-low, 5..1 pips) + orthogonal pulse-count/duration haptic signatures.
- **`System / BT`:** Uses native `Attention.TONE_*` system alerts so audio routes cleanly through paired Bluetooth running earbuds + orthogonal haptics.
- **`Vibe Only`:** Silent mode with orthogonal pulse-count/duration haptic signatures.

## Controls (5-Button + Single-Detent Touch)
- **Lobby:** `UP` / `DOWN` or tap mode card cycles `NORWEGIAN 4x4` / `HILL MAX HR` / `HILL INTERVALS`; `START` or bottom CTA starts once HRM + GPS lock; tap top-left HRM tile when disconnected to reconnect; `HOLD UP` or tap `MAX HR` pill opens `Tune 4x4` (`Max HR ±1`, `Use Watch Max HR`, `Auto-End`, `Audio`, `Screen Hold`, `Reconnect HRM`).
- **Active Run:** `UP` / `DOWN` or single-detent swipe cycles 4 pages (`Cockpit`, `HR & Target Band`, `Video-Game Stamina Gauge (DFA A1 + BR/MIN)`, `Elevation & Rising Strain Overlay`); `SWIPE_RIGHT` steps backward without pausing; physical `BACK` jumps straight to Page 1 Cockpit; `HOLD UP` opens live `Run Options` (`Audio`, `Screen Hold`, `Reconnect HRM`) without pausing; `START` pauses & opens Pause Menu (`Resume`, `Save Run`, `Reconnect HRM`, `Audio`, `Screen Hold`, `Discard`). While paused on the watch screen, `START` resumes immediately.
- **Saved Summary (0 Hz Radio/GPS Shutdown):** `UP` / `DOWN` or swipe cycles 3 pages; `START` steps through Pages 1–2 and starts a new run from Page 3; on Page 3/3 `HOLD UP` applies an offered Max HR update; `BACK` exits.

## Sideloading to Forerunner 965
Copy `bin\Garmin_HRM_4x4.prg` (or `source\Garmin_HRM_4x4.prg`) to `GARMIN\Apps\` on your Forerunner 965 over USB. See [BUILD_WINDOWS.md](docs/BUILD_WINDOWS.md) for rebuild instructions.

> **Garmin Connect Note:** Native `SPORT_RUNNING` metrics (GPS track, HRM 600 HR, laps, Weekly Load, Training Effect, Recovery Time, VO2 Max) upload identically from a USB-sideloaded `.prg`. Custom `FitContributor` chart labels defined in `resources/fitcontributions/fitcontributions.xml` appear inside Garmin Connect Mobile/Web only when installed through the Connect IQ Store (including a private **Beta App** upload); raw developer fields are still embedded in every `.FIT` file for tools like Runalyze or intervals.icu.
