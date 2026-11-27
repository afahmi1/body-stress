# Body Stress — Oura-style daytime stress on Apple Watch

Prototype 0.3 · November 27, 2026 · Local only. The `ledger/` folder holds derived health data and is git-ignored. See [Watch build and validation](WATCH.md) for the standalone app.

A passive timeline of **when your body showed a stress response during quiet, awake moments**. It uses only what Apple Watch already saves to Health — no workout session, no extra sensor time, no ratings, no questionnaires. You use it after the fact to check a moment you remember against what your physiology was doing at the time.

**Verified so far:** the Python replay runs on your Apple Health export (2026-09-18 → 2026-10-25). The Swift engine matches it exactly: 3,648 bins, 91 episodes, 38 days; `swift test` and the replay self-test pass. The standalone Watch app was exercised on two Watch simulators, and the WidgetKit extension is embedded in the unsigned device build. **Not verified:** signed install, actual Smart Stack behavior, and live HealthKit delivery on the physical Watch.

---

## What it accomplishes

Most stress apps ask you to log how you feel. This one asks the Watch what your body did.

- **Answers "was it my body, or my head?"** — for a moment you remember, it shows whether your quiet HRV and heart rate actually moved outside your own normal range, or stayed there. Both answers are informative.
- **Finds episodes you didn't notice** — sustained runs of stressed windows, graded by how unusual they were, so a bad afternoon shows up as one event instead of 20 disconnected readings.
- **Gives each day a label** — stressful, restored, normal, or not enough data — using the same 25%-of-the-day rule Oura uses.
- **Keeps it private and passive** — scoring runs on the Watch, the timeline stays on the device, and nothing is uploaded, alerted, or written back to Health or the journal.

What it is not: a diagnosis, a measurement of felt stress, or an explanation of a cause. A drop in HRV while you sit still is a physiological fact. Caffeine, a meal, poor sleep, illness, posture and medication all produce the same signature.

## How it works

Six steps, all passive. Every threshold lives in `Config` / `BodyStressConfig` and carries a provenance tag — RE (reverse engineering), P (patent), WP (white paper), API, or A (prototype assumption).

### 1. Read — only saved Watch measurements

| Signal | HealthKit type | Used for |
|---|---|---|
| Recovery HRV as RMSSD | `heartRateVariabilityRMSSD` (watchOS 27, Series 12 / Ultra 4) | the score itself; sampled while still, as often as every 5 minutes[12][13][20] |
| Heart rate + motion context | `heartRate` with the sedentary tag | corroborating signal; untagged samples count as unknown[14] |
| Physical effort | `physicalEffort` in METs | separating movement from stillness[45] |
| Sleep stages | sleep samples, merged into windows | excluding asleep time |
| Workouts | workout samples | excluding workouts, labelling post-workout stress |

Read-only. The app never writes to Health.

### 2. Gate — decide what counts as a quiet reading

A reading is excludable for a stated reason, and each exclusion is reported rather than silently dropped:

- inside a recorded sleep window → `asleep`
- inside a recorded workout → `workout`
- effort above 1.8 MET in the 5 minutes before → `active`
- no effort data at all → `no_effort_data`

Readings that pass are **quiet**. Those with effort above the gate 5–15 minutes earlier are additionally marked **moved**, and are only ever compared with other after-movement readings.

### 3. Bin — 15-minute windows

Quiet readings are grouped into 15-minute windows stepped from local midnight (DST is handled by absolute seconds, not fixed offsets). Each window takes the **median** quiet RMSSD, plus the median quiet heart rate if one exists.

### 4. Compare — against your own history, at the same time of day

This is where the Watch scorer departs from Oura's structure. Oura compares a reading to a single daytime baseline with a neutral zone only 2–4 ms wide — narrower than the Watch's own beat-to-beat noise. Instead:

- the window's median RMSSD is ranked against your **quiet readings from the prior 21 days**,
- within **±90 minutes of the same clock time**,
- in the **same movement stratum** (after movement, or not).

Zones are quartiles of that pool: **Stressed** = your lowest quarter, then Engaged, Relaxed, and Restored = your highest quarter. "Clear" is reserved for the lowest tenth, and HR high is the top quarter of quiet heart rate for that time. A pool needs at least 20 readings across 5 prior days, or the window is left unscored as `history_not_ready`.

The Oura-structure zone is computed alongside as a comparison baseline, using the recency-weighted mean of prior daily medians and the ±3 ms neutral zone.

### 5. Group — episodes

Consecutive stressed windows form an **episode**, bridged across at most one unscored awake window. Every episode is graded:

| Grade | Meaning |
|---|---|
| strong | HRV in your lowest tenth (≥2 readings) **and** high heart rate, while still |
| moderate | one of those two |
| weak | lowest quarter only |
| post-workout | within 3 hours of a recorded workout; shown, not counted as stress evidence (Oura calls this "Post-activity stress")[1] |

### 6. Label the day

A day is **stressful** or **restored** when at least 25% of its captured data falls in that level, following Oura's white paper[2]. The Watch scorer applies that rule to the *clear* tiers only — otherwise quartile zones would put roughly a quarter of any ordinary day in "stressed" by construction. Under 4 scored windows, the day is `insufficient`.

### On the Watch

- **Today** — latest scored window, its time, recent bars, and how many elapsed windows had enough data. A gap is not evidence of calm.
- **Look up a time** — pick a day and time within the past 28 days; see the matching window, nearby windows, or the whole day, with the HRV percentile, quiet heart rate, and movement context.
- **Smart Stack widget** — optional, off by default. Receives derived bands and window start times only, never raw HRV or heart rate, and checks opt-in before loading its cache.
- **Refresh** — foreground refresh plus HealthKit observers with hourly-requested background delivery. watchOS decides when that actually runs, so this is a retrospective timeline, not a real-time alarm.

### Two engines, one answer

The scoring logic exists twice, deliberately:

- `Sources/BodyStressCore/Engine.swift` — pure Swift, runs on the Watch. 38 days of data in 0.06 s. No server.
- `replay/body_stress.py` — the reference implementation for the Mac, run against the local Apple Health SQLite import.

`replay/parity.py` proves they agree. Any engine change must keep both in lockstep and still print `PARITY OK`.

## Reading the result

- **A strong or moderate episode** means your body showed a stress-like autonomic response while you were still. It cannot say why.
- **"No stress response"** means your quiet readings stayed in your usual range. It does not mean the stress was imaginary — felt stress and physiological stress are loosely coupled. Campbell and Ehlert found significant links between cortisol and felt stress in only about 25% of the lab-stress studies they reviewed; a 2025 meta-analysis of 171 studies found cross-domain correlations generally weak.[39][40]
- **Worry is physiological too.** Sustained HRV drops not explained by movement tracked worry and tension in daily life.[38] "In my head" and "in my body" are not opposites.
- **"No verdict" is neither stress nor calm.** The Watch didn't get a usable quiet reading, and the app tells you which gate closed.

## What your data showed

38 days, 08:00–22:00, outside recorded sleep:

- **Coverage:** 396 of 2,087 fifteen-minute windows (19.0%) had a quiet, awake Recovery HRV reading with enough history. Most of the rest had no reading saved (1,203) or showed movement (305).
- **Oura's neutral zone is narrower than the Watch's noise.** Quiet readings taken up to seven minutes apart typically differed by 6.0–9.0 ms (median over each rolling 21-day window). A ±3 ms zone labelled 179 of 396 windows stressed and only 38 neutral.
- **Time of day matters more than one baseline allows.** With a single daytime baseline, 65% of afternoon windows (12:00–18:00) came out "stressed", against 22% in the morning. Ranking each window against your own readings at the same time of day gave 25% and 21%.
- **Movement:** about half the scored windows (197 of 396) came within 15 minutes after movement. The engine compares those only with your other after-movement readings — a simple version of removing the movement-explained part of an HRV drop.[38]
- **Episodes:** 91 stressed runs — 18 strong, 30 moderate, 41 weak, 2 within three hours of a workout. Day labels: 4 stressful, 7 restored, 21 normal, 6 without enough data.

These are counts of physiological readings, not a measure of how stressed you felt.

## Build and run

### Mac replay

```sh
cd replay
python3 body_stress.py replay                       # rebuild the ledger after a new Health import
python3 body_stress.py lookup "2026-10-09 16:30"    # ±60 min around a moment you remember
python3 body_stress.py selftest                     # synthetic code checks
```

`replay` reads a local Apple Health SQLite import read-only and writes the ledger next to the script: `samples.csv`, `bins.csv`, `episodes.csv`, `days.csv`. Point it at your database with `BODY_STRESS_HEALTH_DB=/path/to/health.sqlite`, or drop a git-ignored `replay/local_paths.py` containing `HEALTH_DB = "…"`. `lookup` prints each window around the moment — reading, how unusual it was for that time of day, HR, prior movement, the Oura-structure verdict, and a one-line read.

### Watch app

Requires Xcode with a watchOS 27 SDK (tested on 27.2), XcodeGen 2.46+, and a watchOS 27 simulator.

```sh
xcodegen generate --spec project.yml
swift test
xcodebuild -project BodyStressWatch.xcodeproj -scheme 'Body Stress' \
  -destination 'generic/platform=watchOS Simulator' \
  -derivedDataPath .build/watch-simulator build CODE_SIGNING_ALLOWED=NO
```

A signed device build needs a team, matching profiles for app and widget, and the same App Group registered for both IDs. Full signing notes, the app-only fallback spec, and the physical-Watch acceptance checklist are in [WATCH.md](WATCH.md).

### Parity

```sh
python3 replay/body_stress.py export-inputs ledger/inputs.json
swift build -c release --product body-stress-parity
.build/release/body-stress-parity ledger/inputs.json ledger/parity-swift.json
python3 replay/parity.py ledger/inputs.json ledger/parity-swift.json
```

Must print `PARITY OK`.

## Limits

- Not yet checked against ECG or known stressors. Apple Watch PPG is consumer-grade, and daytime RMSSD is noisier than overnight HRV.[33][46]
- Quiet moments are not random, so the timeline mostly covers desk, couch, and commute stillness.
- Twenty-one days of history is short; time-of-day pools near midnight and on DST days are thinner.
- This is a wellness record, not a diagnosis. Persistent symptoms or anything that feels medically wrong belong with a clinician.

## Research map

| Source | Use here |
|---|---|
| open_oura / open_health (MIT)[34][35][36] | Oura's on-device stress model structure: gate, intensity, neutral zone, pipeline dependencies. Proprietary models not used. |
| Oura patent application and white paper[2][3] | Baseline method, expected variation, imputation, zones, day labels. It is a published application; check its status before distributing anything. |
| Verkuil et al. 2016[38] | Separating movement-driven from non-metabolic HRV drops; sustained-episode idea. |
| cStress (MD2K, BSD-2)[41][42] | Activity-confound handling; 72% median field accuracy against self-reports, using ECG and respiration, not PPG. |
| Sarker et al. 2016[43] | Finding stress episodes in discontinuous data. |
| Firstbeat (Garmin) white paper[44] | The same split between physical activity and stress, from another vendor. |
| Guo et al. 2026[33] | Lab study of rings and watches: HRV less consistent than HR against ECG; Oura's RMSSD limits of agreement about −22 to +21 ms. |
| Altini 2023[46] | Why daytime HRV is noisy: cleanest at rest, far from stressors. |

## Files

- `replay/body_stress.py` — reference engine, ledger, lookup, self-test
- `replay/parity.py` — Swift vs Python comparison (prints counts only)
- `Sources/BodyStressCore/Engine.swift` — native engine
- `Sources/BodyStressHealthKit/WatchSignalSource.swift` — HealthKit adapter (watchOS/iOS)
- `Sources/BodyStressTimeline/Timeline.swift` — windows, day rolls, widget snapshot
- `Tests/` — synthetic scenario tests
- `ledger/` — your derived timeline (`bins.csv`, `episodes.csv`, `days.csv`); local only, git-ignored

## Sources

[1] https://support.ouraring.com/hc/en-us/articles/21205822135315-Daytime-Stress — Oura Member Care — Daytime Stress (updated October 14, 2026)
[2] https://ouraring.com/blog/wp-content/uploads/2024/02/Oura_Innovating_Health_White_Paper_v3.pdf — Alikhani, Antikainen, and Iashina — Oura Daytime Stress and Resilience white paper
[3] https://patents.google.com/patent/US20250064331A1/en — Oura patent application US20250064331A1 (published February 27, 2025)
[12] https://support.apple.com/en-us/120277 — Apple Support — Monitor your heart rate (September 14, 2026)
[13] https://developer.apple.com/documentation/healthkit/hkquantitytypeidentifier/heartratevariabilityrmssd — Apple Developer — HealthKit RMSSD (iOS/watchOS 27+)
[14] https://developer.apple.com/documentation/healthkit/hkquantitytypeidentifier/heartrate — Apple Developer — HealthKit heart-rate motion context
[15] https://developer.apple.com/documentation/healthkit/hkquantitytypeidentifier/applesleepingwristtemperature — Apple Developer — HealthKit sleeping wrist temperature
[20] https://www.apple.com/newsroom/2026/09/apple-advances-health-and-fitness-capabilities-using-apple-intelligence — Apple Newsroom — Higher-frequency HRV on Series 12 and Ultra 4 (September 9, 2026)
[27] https://developer.apple.com/documentation/healthkit/hkhealthstore/enablebackgrounddelivery%28for%3Afrequency%3Awithcompletion%3A%29 — Apple Developer — HealthKit background delivery limits
[33] https://biomedeng.jmir.org/2026/1/e101911 — JMIR Biomedical Engineering — Wearable HR/HRV during experimentally induced stress (Nov. 20, 2026)
[34] https://github.com/Th0rgal/open_oura/blob/e57c43ce5fe0cf9a646afa790bda3731be767507/tools/run_stress_model.py — open_oura — reverse-engineered Oura daytime-stress model runner (MIT, commit e57c43c)
[35] https://github.com/Th0rgal/open_oura/blob/e57c43ce5fe0cf9a646afa790bda3731be767507/docs/data-recovery-map.md — open_oura — data recovery map: where Oura computes stress
[36] https://github.com/Th0rgal/open_health/blob/8f616ec5bdf569e7faecbcefa2b8eff6f69ae2bc/docs/model-runners.md — open_health — running Oura on-device models locally (MIT, commit 8f616ec)
[37] https://cloud.ouraring.com/v2/static/json/openapi-1.43.json — Oura API v2 OpenAPI spec 1.43 — PublicDailyStress fields
[38] https://pubmed.ncbi.nlm.nih.gov/27150960 — Verkuil et al. — Prolonged non-metabolic HRV reduction as a marker of stress in daily life, Ann Behav Med (2016)
[39] https://pubmed.ncbi.nlm.nih.gov/22260938 — Campbell & Ehlert — Does the emotional stress response correspond with physiological responses? Psychoneuroendocrinology (2012)
[40] https://pubmed.ncbi.nlm.nih.gov/40834642 — Gu et al. — Physiological and psychological responses to acute stress: meta-analysis of 171 TSST studies, Psychoneuroendocrinology (2025)
[41] https://pmc.ncbi.nlm.nih.gov/articles/PMC4631393 — Hovsepian et al. — cStress: continuous stress assessment in the mobile environment, UbiComp (2015)
[42] https://github.com/MD2Korg/cStress-model — MD2Korg/cStress-model — model training and evaluation code (BSD-2-Clause)
[43] https://pubmed.ncbi.nlm.nih.gov/28058409 — Sarker et al. — Significant stress episodes in discontinuous mobile sensor data, CHI (2016)
[44] https://www.firstbeat.com/wp-content/uploads/2015/10/Stress-and-recovery_white-paper_20145.pdf — Firstbeat — Stress and recovery analysis method based on 24-hour HRV (white paper, 2014)
[45] https://developer.apple.com/documentation/healthkit/hkquantitytypeidentifier/physicaleffort — Apple Developer — HealthKit physicalEffort (METs)
[46] https://marcoaltini.substack.com/p/a-quick-note-on-continuous-heart — Altini — A quick note on continuous heart rate variability (Feb 25, 2023)
