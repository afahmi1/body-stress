#!/usr/bin/env python3
"""Body Stress replay: an Oura-style daytime stress timeline from Apple Watch data.

Passive by design: the only inputs are saved Watch measurements (Recovery HRV as
RMSSD, heart rate, physical effort in METs, sleep stages and workouts). It never
reads ratings, tags or moods. Output describes a physiological stress response,
not a feeling, a cause or a diagnosis.

Two scorers run side by side on the same gated readings:
  oura   reverse-engineered Oura structure: RMSSD minus a single daytime baseline
         (weighted daily medians), with a fixed few-ms neutral zone.
  watch  primary: the same reading ranked against your own quiet readings at the
         same time of day over the prior three weeks; zones are quartiles.

Reads the local Apple Health SQLite import read-only and writes a local evidence
ledger next to this script. Nothing leaves the machine.

Commands:
  replay                         rebuild the ledger (samples, bins, episodes, days)
  lookup "YYYY-MM-DD HH:MM"      what the Watch recorded around a remembered moment
  export-inputs PATH             normalized inputs for the Swift parity test
  selftest                       synthetic code checks (not health records)
"""
from __future__ import annotations

import argparse
import bisect
import csv
import json
import os
import sqlite3
import statistics
import sys
from dataclasses import asdict, dataclass
from datetime import date, datetime, timedelta
from pathlib import Path
from zoneinfo import ZoneInfo

# Path to the local Apple Health SQLite import. Resolution order:
#   1. BODY_STRESS_HEALTH_DB environment variable
#   2. replay/local_paths.py (git-ignored, machine-specific)
#   3. ./health.sqlite next to the ledger
try:
    from local_paths import HEALTH_DB as _LOCAL_DB
except ImportError:
    _LOCAL_DB = None

DB = Path(os.environ.get("BODY_STRESS_HEALTH_DB") or _LOCAL_DB
          or (Path(__file__).resolve().parent / "health.sqlite"))
LEDGER = Path(__file__).resolve().parent.parent / "ledger"
ZONES = ("stressed", "engaged", "relaxed", "restored")
ENGINE = "body-stress 0.2"


@dataclass(frozen=True)
class Config:
    """RE = public reverse engineering of Oura's on-device model, P = Oura patent
    application example, WP = Oura white paper, API = Oura API field definitions,
    A = prototype assumption to revisit after validation."""
    tz: str = "America/Los_Angeles"
    met_max: float = 1.8                 # RE: validator rejects ring_met > 1.8
    met_lookback_min: int = 5            # A: effort window before an HRV reading
    settle_min: int = 15                 # A: "moved" = effort >1.8 METs 5–15 min before;
                                         #    such readings are compared only with each other
    post_workout_hours: float = 3.0      # A: flag only, like "Post-activity stress"
    sleep_merge_gap_min: int = 30        # A: join stage samples into a bedtime window
    history_days: int = 21               # P: example baseline window
    min_history_days: int = 5            # WP: minimum five days of data
    day_min_samples: int = 6             # A: quiet readings for a day median (oura scorer)
    oura_neutral_ms: float = 3.0         # RE: 2/3/4 ms by night HRV; lookup table unpublished
    pair_gap_max_min: int = 7            # A: consecutive readings for the noise floor
    tod_window_min: int = 90             # A: same-time-of-day comparison window
    min_pool_readings: int = 20          # A
    quartiles: tuple = (25.0, 50.0, 75.0)  # API: high stress = top quartile
    clear_pct: float = 10.0              # A: "clear" = lower than 90% of your readings
    hr_high_pct: float = 75.0            # A
    min_hr_pool: int = 50                # A
    bin_minutes: int = 15                # WP: updates every 15 minutes
    day_label_share: float = 0.25        # WP: 25% rule for day labels
    day_min_bins: int = 4                # A: no day label from under an hour


# ----------------------------------------------------------------------------- inputs

def load_inputs(db_path: Path = DB, *, watch_sleep_stages: bool = False) -> dict:
    """Normalized epoch-second inputs. HRV and HR must come from Watch hardware."""
    db = sqlite3.connect(db_path.as_uri() + "?mode=ro", uri=True)
    ep = lambda s: datetime.fromisoformat(s).timestamp()
    rmssd = []
    for s, e, v, payload in db.execute(
            "SELECT start_date,end_date,value,payload_json FROM health_items WHERE "
            "event_type='HKQuantityTypeIdentifierHeartRateVariabilityRMSSD' ORDER BY start_date"):
        if "hardware:Watch" in json.loads(payload)["attributes"].get("device", ""):
            rmssd.append([ep(s), ep(e), float(v)])
    if not rmssd:
        sys.exit("No Watch RMSSD samples in the import.")
    since = datetime.fromtimestamp(rmssd[0][0] - 30 * 86400).astimezone().isoformat()
    hr = []
    for s, v, payload in db.execute(
            "SELECT start_date,value,payload_json FROM health_items WHERE "
            "event_type='HKQuantityTypeIdentifierHeartRate' AND start_date>=? ORDER BY start_date", (since,)):
        rec = json.loads(payload)
        if "hardware:Watch" not in rec["attributes"].get("device", ""):
            continue
        motion = 0
        for child in rec.get("children", []):
            a = child.get("attributes", {})
            if a.get("key") == "HKMetadataKeyHeartRateMotionContext":
                motion = int(a.get("value", 0))
        hr.append([ep(s), float(v), motion])
    q = lambda sql: db.execute(sql, (since,))
    effort = [[ep(s), ep(e), float(v)] for s, e, v in q(
        "SELECT start_date,end_date,value FROM health_items WHERE "
        "event_type='HKQuantityTypeIdentifierPhysicalEffort' AND start_date>=? ORDER BY start_date")]
    asleep_values = {f"HKCategoryValueSleepAnalysis{x}" for x in
                     ("Asleep", "AsleepUnspecified", "AsleepCore", "AsleepDeep", "AsleepREM")}
    sleep = [[ep(s), ep(e)] for s, e, stage in q(
        "SELECT start_date,end_date,value FROM health_items WHERE "
        "event_type='HKCategoryTypeIdentifierSleepAnalysis' AND start_date>=? ORDER BY start_date")
             if not watch_sleep_stages or stage in asleep_values]
    workouts = [[ep(s), ep(e)] for s, e in q(
        "SELECT start_date,end_date FROM health_items WHERE element='Workout' AND start_date>=? "
        "ORDER BY start_date")]
    db.close()
    return {"rmssd": rmssd, "hr": hr, "effort": effort, "sleep": sleep, "workouts": workouts}


# ----------------------------------------------------------------------------- helpers

class Intervals:
    def __init__(self, items, merge_gap: float | None = None):
        items = sorted((float(a), float(b)) for a, b, *_ in items)
        if merge_gap is not None:
            merged: list[list[float]] = []
            for a, b in items:
                if merged and a - merged[-1][1] <= merge_gap:
                    merged[-1][1] = max(merged[-1][1], b)
                else:
                    merged.append([a, b])
            items = [(a, b) for a, b in merged]
        self.items = items
        self.starts = [a for a, _ in items]
        self.longest = max((b - a for a, b in items), default=0.0)

    def overlaps(self, a: float, b: float) -> bool:
        i = bisect.bisect_left(self.starts, a - self.longest)
        while i < len(self.items) and self.items[i][0] <= b:
            if self.items[i][1] >= a:
                return True
            i += 1
        return False

    def last_end_before(self, t: float):
        i = bisect.bisect_right(self.starts, t)
        ends = [b for _, b in self.items[max(0, i - 50):i] if b <= t]
        return max(ends) if ends else None


class Effort:
    def __init__(self, rows):
        self.rows = sorted((float(a), float(b), float(v)) for a, b, v in rows)
        self.starts = [r[0] for r in self.rows]
        self.longest = max((b - a for a, b, _ in self.rows), default=0.0)

    def max_in(self, a: float, b: float):
        i = bisect.bisect_left(self.starts, a - self.longest)
        best = None
        while i < len(self.rows) and self.rows[i][0] <= b:
            s, e, v = self.rows[i]
            if e >= a:
                best = v if best is None else max(best, v)
            i += 1
        return best


def median(xs):
    return statistics.median(xs) if xs else None


def pct_rank(pool_sorted: list[float], v: float) -> float:
    """Percent of the pool below v, counting ties as half (same in the Swift engine)."""
    lo = bisect.bisect_left(pool_sorted, v)
    hi = bisect.bisect_right(pool_sorted, v)
    return 100.0 * (lo + 0.5 * (hi - lo)) / len(pool_sorted)


def oura_zone(x: float, neutral: float) -> str:
    if x <= -neutral:
        return "stressed"
    if x < 0:
        return "engaged"
    if x < neutral:
        return "relaxed"
    return "restored"


def watch_zone(hrv_rank: float, q=(25.0, 50.0, 75.0)) -> str:
    if hrv_rank <= q[0]:
        return "stressed"
    if hrv_rank <= q[1]:
        return "engaged"
    if hrv_rank <= q[2]:
        return "relaxed"
    return "restored"


def tod_pool(by_day: dict, days: list[str], tod: float, window: float) -> tuple[list[float], int]:
    """Values from the given days within ±window minutes of tod; also count distinct days."""
    vals, used = [], 0
    for d in days:
        rows = by_day.get(d)
        if not rows:
            continue
        tods, values = rows
        i, j = bisect.bisect_left(tods, tod - window), bisect.bisect_right(tods, tod + window)
        if j > i:
            vals.extend(values[i:j])
            used += 1
    return sorted(vals), used


# ----------------------------------------------------------------------------- engine

def compute(inputs: dict, cfg: Config = Config()) -> dict:
    tz = ZoneInfo(cfg.tz)
    day_of = lambda t: datetime.fromtimestamp(t, tz).date().isoformat()
    midnight = lambda d: datetime(d.year, d.month, d.day, tzinfo=tz).timestamp()
    tod_of = lambda t, d: (t - midnight(date.fromisoformat(d))) / 60.0
    sleep = Intervals(inputs["sleep"], merge_gap=cfg.sleep_merge_gap_min * 60)
    workouts = Intervals(inputs["workouts"])
    effort = Effort(inputs["effort"])

    # 1) Gate each HRV reading: awake, outside workouts, effort at or below 1.8 METs.
    samples = []
    for s, e, ms in sorted(inputs["rmssd"]):
        r = {"start": s, "end": e, "rmssd": ms, "day": day_of(s), "status": "quiet", "met_max": None,
             "post_workout_min": None, "moved": False, "oura_intensity_ms": None}
        if sleep.overlaps(s, e):
            r["status"] = "asleep"
        elif workouts.overlaps(s, e):
            r["status"] = "workout"
        else:
            m = effort.max_in(s - cfg.met_lookback_min * 60, e)
            r["met_max"] = m
            if m is None:
                r["status"] = "no_effort_data"
            elif m > cfg.met_max:
                r["status"] = "active"
            else:
                last = workouts.last_end_before(s)
                if last is not None and s - last <= cfg.post_workout_hours * 3600:
                    r["post_workout_min"] = round((s - last) / 60)
                before = effort.max_in(s - cfg.settle_min * 60, s - cfg.met_lookback_min * 60)
                r["moved"] = before is not None and before > cfg.met_max
        samples.append(r)

    quiet = [r for r in samples if r["status"] == "quiet"]
    quiet_by_day: dict[str, list] = {}
    for r in quiet:
        quiet_by_day.setdefault(r["day"], []).append(r)
    # Comparison pools keyed by day and movement stratum, sorted by time of day.
    rm_tod: dict[str, tuple] = {}
    for d, rows in quiet_by_day.items():
        for r in rows:
            tods, vals = rm_tod.setdefault(f"{d}|{int(r['moved'])}", ([], []))
            tods.append(tod_of(r["start"], d))
            vals.append(r["rmssd"])

    # Quiet HR: sedentary-tagged, awake, outside workouts, low effort; same strata.
    hr_quiet, hr_by_day = [], {}
    for t, bpm, motion in sorted(inputs["hr"]):
        if motion != 1 or sleep.overlaps(t, t) or workouts.overlaps(t, t):
            continue
        m = effort.max_in(t - cfg.met_lookback_min * 60, t)
        if m is None or m > cfg.met_max:
            continue
        d = day_of(t)
        before = effort.max_in(t - cfg.settle_min * 60, t - cfg.met_lookback_min * 60)
        moved = before is not None and before > cfg.met_max
        hr_quiet.append((t, bpm))
        tods, vals = hr_by_day.setdefault(f"{d}|{int(moved)}", ([], []))
        tods.append(tod_of(t, d))
        vals.append(bpm)
    hr_times = [t for t, _ in hr_quiet]

    # Oura-structure daytime baseline: recency-weighted mean of prior daily medians.
    day_median = {d: statistics.median(r["rmssd"] for r in rows)
                  for d, rows in quiet_by_day.items() if len(rows) >= cfg.day_min_samples}
    day_pairs = {d: [abs(b["rmssd"] - a["rmssd"]) for a, b in zip(rows, rows[1:])
                     if b["start"] - a["start"] <= cfg.pair_gap_max_min * 60]
                 for d, rows in quiet_by_day.items()}
    night_by_day: dict[str, list] = {}
    for r in samples:
        if r["status"] == "asleep":
            night_by_day.setdefault(day_of(r["end"]), []).append(r["rmssd"])

    first = date.fromisoformat(min(r["day"] for r in samples))
    last = date.fromisoformat(max(r["day"] for r in samples))
    prior_days = {}
    baselines = {}
    d = first
    while d <= last:
        key = d.isoformat()
        prior = [(d - timedelta(days=k)).isoformat() for k in range(1, cfg.history_days + 1)]
        prior_days[key] = prior
        meds = [(cfg.history_days + 1 - k, day_median[p]) for k, p in enumerate(prior, 1) if p in day_median]
        ready = len(meds) >= cfg.min_history_days
        baselines[key] = {
            "oura_ready": ready,
            "oura_baseline_ms": sum(w * m for w, m in meds) / sum(w for w, _ in meds) if ready else None,
            "noise_floor_ms": median([x for p in prior for x in day_pairs.get(p, [])]),
            "night_baseline_ms": median([x for p in [key] + prior[:13] for x in night_by_day.get(p, [])]),
        }
        d += timedelta(days=1)
    for r in quiet:
        b = baselines[r["day"]]
        if b["oura_ready"]:
            r["oura_intensity_ms"] = r["rmssd"] - b["oura_baseline_ms"]

    # 2) 15-minute bins, stepped in absolute seconds from local midnight.
    step = cfg.bin_minutes * 60
    by_bin: dict[float, list] = {}
    for r in samples:
        m0 = midnight(date.fromisoformat(r["day"]))
        by_bin.setdefault(m0 + (r["start"] - m0) // step * step, []).append(r)
    bins = []
    d = first
    while d <= last:
        key = d.isoformat()
        base = baselines[key]
        a, day_end = midnight(d), midnight(d + timedelta(days=1))
        while a < day_end:
            b_end = a + step
            rows = by_bin.get(a, [])
            qrows = [r for r in rows if r["status"] == "quiet"]
            rec = {"start": a, "end": b_end, "day": key, "n_readings": len(rows), "n_quiet": len(qrows),
                   "zone": None, "reason": None, "rmssd_ms": None, "hrv_rank": None, "pool_n": None,
                   "pool_days": None, "clear": False, "clear_restored": False, "hr_bpm": None,
                   "hr_rank": None, "hr_high": False,
                   "met_max": None, "post_workout_min": None, "moved": False,
                   "oura_zone": None, "oura_intensity_ms": None, "oura_baseline_ms": base["oura_baseline_ms"]}
            if qrows:
                v = statistics.median(r["rmssd"] for r in qrows)
                rec["rmssd_ms"] = v
                rec["met_max"] = max(r["met_max"] for r in qrows)
                pw = [r["post_workout_min"] for r in qrows if r["post_workout_min"] is not None]
                rec["post_workout_min"] = min(pw) if pw else None
                rec["moved"] = any(r["moved"] for r in qrows)
                if base["oura_ready"]:
                    rec["oura_intensity_ms"] = statistics.median(r["oura_intensity_ms"] for r in qrows)
                    rec["oura_zone"] = oura_zone(rec["oura_intensity_ms"], cfg.oura_neutral_ms)
                tod = tod_of(a + step / 2, key)
                keys = [f"{p}|{int(rec['moved'])}" for p in prior_days[key]]
                pool, used = tod_pool(rm_tod, keys, tod, cfg.tod_window_min)
                rec["pool_n"], rec["pool_days"] = len(pool), used
                if len(pool) >= cfg.min_pool_readings and used >= cfg.min_history_days:
                    rk = pct_rank(pool, v)
                    rec["hrv_rank"] = rk
                    rec["zone"] = watch_zone(rk, cfg.quartiles)
                    rec["clear"] = rk <= cfg.clear_pct
                    rec["clear_restored"] = rk >= 100.0 - cfg.clear_pct
                    i, j = bisect.bisect_left(hr_times, a), bisect.bisect_left(hr_times, b_end)
                    hrs = [bpm for _, bpm in hr_quiet[i:j]]
                    if hrs:
                        rec["hr_bpm"] = statistics.median(hrs)
                        hpool, _ = tod_pool(hr_by_day, keys, tod, cfg.tod_window_min)
                        if len(hpool) >= cfg.min_hr_pool:
                            rec["hr_rank"] = pct_rank(hpool, rec["hr_bpm"])
                            rec["hr_high"] = rec["hr_rank"] >= cfg.hr_high_pct
                else:
                    rec["reason"] = "history_not_ready"
            elif rows:
                order = ("asleep", "workout", "active", "no_effort_data")
                rec["reason"] = min((r["status"] for r in rows), key=order.index)
            elif sleep.overlaps(a, b_end - 1):
                rec["reason"] = "asleep"
            elif workouts.overlaps(a, b_end - 1):
                rec["reason"] = "workout"
            else:
                rec["reason"] = "no_hrv_reading"
            bins.append(rec)
            a = b_end
        d += timedelta(days=1)

    # 3) Episodes: runs of stressed bins, bridging at most one unscored bin.
    episodes, run, gap = [], [], 0

    def close():
        if not run:
            return
        quiet_n = sum(b["n_quiet"] for b in run)
        lowest = min(b["hrv_rank"] for b in run)
        clear = lowest <= cfg.clear_pct and quiet_n >= 2
        hr_high = sum(1 for b in run if b["hr_high"])
        post = any(b["post_workout_min"] is not None for b in run)
        # Like Oura's "Post-activity stress": reported, never counted as stress evidence.
        grade = ("post-workout" if post else
                 "strong" if clear and hr_high else
                 "moderate" if clear or hr_high else "weak")
        episodes.append({"start": run[0]["start"], "end": run[-1]["end"], "day": run[0]["day"],
                         "stressed_bins": len(run), "quiet_readings": quiet_n, "lowest_hrv_rank": lowest,
                         "clear": clear, "hr_high_bins": hr_high, "post_workout": post,
                         "moved_bins": sum(1 for b in run if b["moved"]), "grade": grade})

    for b in bins:
        if b["zone"] == "stressed":
            run.append(b)
            gap = 0
        elif b["zone"] is None and b["reason"] != "asleep" and run and gap < 1:
            gap += 1
        else:
            close()
            run, gap = [], 0
    close()

    # 4) Day summaries with the white-paper 25% rule. The Oura-structure scorer applies
    #    it to its zones as published. Quartile zones put ~25% of an ordinary day in
    #    "stressed" by construction, so the watch scorer applies it to the clear tiers
    #    (your lowest/highest tenth for that time of day) instead.
    def label(n_stress, n_restore, n):
        if n < cfg.day_min_bins:
            return "insufficient"
        hi_s = n_stress / n >= cfg.day_label_share
        hi_r = n_restore / n >= cfg.day_label_share
        return "normal" if hi_s == hi_r else ("stressful" if hi_s else "restored")

    days = []
    for key in sorted({b["day"] for b in bins}):
        day_bins = [b for b in bins if b["day"] == key]
        scored = [b for b in day_bins if b["zone"]]
        oscored = [b for b in day_bins if b["oura_zone"]]
        c = {z: sum(1 for b in scored if b["zone"] == z) for z in ZONES}
        oc = {z: sum(1 for b in oscored if b["oura_zone"] == z) for z in ZONES}
        n_clear = sum(1 for b in scored if b["clear"])
        n_clear_r = sum(1 for b in scored if b["clear_restored"])
        days.append({"day": key, "scored_bins": len(scored), **c,
                     "stress_high_min": c["stressed"] * cfg.bin_minutes,
                     "recovery_high_min": c["restored"] * cfg.bin_minutes,
                     "clear_stress_min": n_clear * cfg.bin_minutes,
                     "clear_restored_min": n_clear_r * cfg.bin_minutes,
                     "label": label(n_clear, n_clear_r, len(scored)),
                     "oura_scored_bins": len(oscored), "oura_stressed": oc["stressed"],
                     "oura_restored": oc["restored"],
                     "oura_label": label(oc["stressed"], oc["restored"], len(oscored)),
                     **{k: baselines[key][k] for k in ("oura_baseline_ms", "noise_floor_ms", "night_baseline_ms")}})
    return {"engine": ENGINE, "config": asdict(cfg), "samples": samples, "bins": bins,
            "episodes": episodes, "days": days}


# ----------------------------------------------------------------------------- ledger + CLI

def write_csv(path: Path, rows: list[dict], tz: ZoneInfo):
    keys = list(rows[0].keys()) if rows else []
    with path.open("w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=["local_start"] + keys)
        w.writeheader()
        for r in rows:
            w.writerow({"local_start": datetime.fromtimestamp(r["start"], tz).isoformat() if "start" in r else "",
                        **{k: (round(v, 3) if isinstance(v, float) else v) for k, v in r.items()}})


def replay(_args):
    cfg = Config()
    out = compute(load_inputs(), cfg)
    LEDGER.mkdir(parents=True, exist_ok=True)
    tz = ZoneInfo(cfg.tz)
    for name in ("samples", "bins", "episodes", "days"):
        write_csv(LEDGER / f"{name}.csv", out[name], tz)
    (LEDGER / "run.json").write_text(json.dumps({
        "generated": datetime.now(tz).isoformat(), "engine": ENGINE, "config": out["config"],
        "first_day": out["days"][0]["day"], "last_day": out["days"][-1]["day"]}, indent=2))
    print(f"Ledger written to {LEDGER}")
    summarize(out, cfg)


def summarize(out, cfg):
    tz = ZoneInfo(cfg.tz)
    hour = lambda b: datetime.fromtimestamp(b["start"], tz).hour
    bins, days, eps = out["bins"], out["days"], out["episodes"]
    window = [b for b in bins if 8 <= hour(b) < 22 and b["reason"] != "asleep"]
    scored = [b for b in window if b["zone"]]
    reasons: dict[str, int] = {}
    for b in window:
        if not b["zone"]:
            reasons[b["reason"]] = reasons.get(b["reason"], 0) + 1
    count = lambda rows, k: {z: sum(1 for b in rows if b[k] == z) for z in ZONES}
    print(f"Days with Watch RMSSD: {days[0]['day']} to {days[-1]['day']} ({len(days)} days)")
    print(f"Scored 15-min bins 08:00–22:00 outside recorded sleep: {len(scored)} of {len(window)} "
          f"({100 * len(scored) / max(1, len(window)):.1f}%); unscored:",
          dict(sorted(reasons.items(), key=lambda kv: -kv[1])))
    both = [b for b in scored if b["oura_zone"]]
    print("Watch scorer zones:", count(both, "zone"))
    print("Oura-structure zones:", count(both, "oura_zone"))
    for name, lo, hi in (("08–12", 8, 12), ("12–18", 12, 18), ("18–22", 18, 22)):
        part = [b for b in both if lo <= hour(b) < hi]
        if part:
            share = lambda k: 100 * sum(1 for b in part if b[k] == "stressed") / len(part)
            print(f"  {name}: stressed share watch {share('zone'):.0f}% vs oura-structure "
                  f"{share('oura_zone'):.0f}% (n={len(part)})")
    nf = [d["noise_floor_ms"] for d in days if d["noise_floor_ms"] is not None]
    if nf:
        print(f"Watch reading-to-reading noise floor: {min(nf):.1f}–{max(nf):.1f} ms "
              f"(Oura-structure neutral zone ±{cfg.oura_neutral_ms:g} ms)")
    grades = {g: sum(1 for e in eps if e["grade"] == g) for g in ("strong", "moderate", "weak", "post-workout")}
    moved = [b for b in both if b["moved"]]
    print(f"Scored bins that followed movement within 15 min: {len(moved)} of {len(both)} "
          "(compared only with your other after-movement readings)")
    print(f"Episodes: {len(eps)} {grades}")
    labs: dict[str, int] = {}
    olabs: dict[str, int] = {}
    for d in days:
        labs[d["label"]] = labs.get(d["label"], 0) + 1
        olabs[d["oura_label"]] = olabs.get(d["oura_label"], 0) + 1
    print("Day labels — watch scorer (clear tiers):", labs)
    print("Day labels — Oura-structure:            ", olabs)


def read_ledger():
    if not (LEDGER / "bins.csv").exists():
        sys.exit("No ledger yet. Run: body_stress.py replay")
    with (LEDGER / "bins.csv").open() as f:
        bins = list(csv.DictReader(f))
    with (LEDGER / "days.csv").open() as f:
        days = {r["day"]: r for r in csv.DictReader(f)}
    with (LEDGER / "episodes.csv").open() as f:
        eps = list(csv.DictReader(f))
    return bins, days, eps


REASONS = {"asleep": "asleep (inside a recorded sleep window)",
           "workout": "during a recorded workout",
           "active": "moving (effort above 1.8 METs)",
           "no_effort_data": "no effort sample to confirm you were still",
           "history_not_ready": "not enough history at this time of day yet",
           "no_hrv_reading": "no HRV reading saved (the Watch measures when you're still and wearing it)"}


def explain(b) -> str:
    if not b["zone"]:
        return "no verdict — " + REASONS.get(b["reason"], b["reason"])
    f = lambda k: float(b[k])
    line = (f"{b['zone']:<9} RMSSD {f('rmssd_ms'):.0f} ms, lower than {100 - f('hrv_rank'):.0f}% of your "
            f"quiet readings at this time of day (n={b['pool_n']}) · ≤{f('met_max'):.1f} METs")
    if b["hr_rank"]:
        line += f" · HR {f('hr_bpm'):.0f}, higher than {f('hr_rank'):.0f}% at this time"
    if b["oura_zone"]:
        line += f" · Oura-structure: {b['oura_zone']} ({f('oura_intensity_ms'):+.0f} ms)"
    if b["post_workout_min"]:
        line += f" · {b['post_workout_min']} min after a workout"
    if b["moved"] == "True":
        line += " · moved shortly before (compared with your other after-moving readings)"
    return line


def lookup(args):
    cfg = Config()
    tz = ZoneInfo(cfg.tz)
    t = datetime.strptime(args.when, "%Y-%m-%d %H:%M").replace(tzinfo=tz)
    a, b = (t - timedelta(minutes=args.span)).timestamp(), (t + timedelta(minutes=args.span)).timestamp()
    bins, days, eps = read_ledger()
    hits = [x for x in bins if a <= float(x["start"]) < b]
    if not hits:
        sys.exit("That time is outside the ledger's date range.")
    print(f"{t:%a %Y-%m-%d %H:%M %Z} ±{args.span} min — what the Watch recorded")
    for x in hits:
        print(f"  {datetime.fromtimestamp(float(x['start']), tz):%H:%M}  {explain(x)}")
    near = [e for e in eps if float(e["start"]) < b and float(e["end"]) > a]
    scored = [x for x in hits if x["zone"]]
    if near:
        rank = ("weak", "post-workout", "moderate", "strong")
        e = max(near, key=lambda e: rank.index(e["grade"]))
        s = datetime.fromtimestamp(float(e["start"]), tz)
        f = datetime.fromtimestamp(float(e["end"]), tz)
        notes = {"strong": "HRV unusually low for this time of day and heart rate up, while still",
                 "moderate": "one of: HRV unusually low, or HR up, while still",
                 "weak": "HRV in your lowest quarter for this time of day, without other signs",
                 "post-workout": "within 3 hours of a recorded workout, so it is likely recovery, "
                                 "not evidence of psychological stress"}
        what = "low-HRV period" if e["grade"] == "post-workout" else "physiological stress response"
        print(f"Read: {e['grade']} {what} {s:%H:%M}–{f:%H:%M} — {notes[e['grade']]}.")
    elif scored:
        print(f"Read: no stress response in {len(scored)} scored window(s). Felt stress can still be real; "
              "this only says the Watch's quiet readings stayed in your usual range.")
    else:
        print("Read: no verdict — no quiet, awake readings in this span.")
    day = days.get(t.date().isoformat())
    if day:
        print(f"Day: {day['label']} · {day['scored_bins']} scored bins · stressed {day['stressed']} · "
              f"restored {day['restored']} · Oura-structure label {day['oura_label']}")


def selftest(_args):
    """Synthetic scenarios that check gating and both scorers. Not health records."""
    tz = ZoneInfo(Config().tz)
    base = datetime(2030, 1, 1, tzinfo=tz)
    ts = lambda d, h, m=0: (base + timedelta(days=d, hours=h, minutes=m)).timestamp()
    rmssd, effort, sleep = [], [], []
    for d in range(8):
        sleep.append([ts(d, 0), ts(d, 7)])
        effort.append([ts(d, 7), ts(d, 23, 59), 1.2])
        for h in (10, 15):
            for k in range(6):
                rmssd.append([ts(d, h, 5 * k), ts(d, h, 5 * k + 5), (50.0 if h == 10 else 30.0) + k % 3])
    rmssd += [[ts(8, 15), ts(8, 15, 5), 24.0], [ts(8, 10), ts(8, 10, 5), 36.0],
              [ts(8, 3), ts(8, 3, 5), 30.0], [ts(8, 17), ts(8, 17, 5), 30.0]]
    sleep.append([ts(8, 0), ts(8, 7)])
    effort += [[ts(8, 7), ts(8, 16, 50), 1.2], [ts(8, 16, 58), ts(8, 17, 5), 2.5]]
    # Day 9: same low afternoon reading, but just after light movement.
    rmssd += [[ts(9, 15), ts(9, 15, 5), 24.0], [ts(9, 15, 5), ts(9, 15, 10), 24.0]]
    sleep.append([ts(9, 0), ts(9, 7)])
    effort += [[ts(9, 7), ts(9, 14, 49), 1.2], [ts(9, 14, 50), ts(9, 14, 54), 2.5],
               [ts(9, 14, 55), ts(9, 23, 59), 1.2]]
    out = compute({"rmssd": rmssd, "hr": [], "effort": effort, "sleep": sleep, "workouts": []})
    at = lambda d, h: next(b for b in out["bins"] if b["start"] == ts(d, h))
    checks = {
        "history not ready before 5 prior days": at(3, 10)["reason"] == "history_not_ready",
        "afternoon dip typical for that time is not stressed by watch scorer":
            at(7, 15)["zone"] != "stressed",
        "same dip is stressed by the single-baseline oura scorer": at(7, 15)["oura_zone"] == "stressed",
        "drop below the afternoon norm is stressed and clear": at(8, 15)["zone"] == "stressed" and at(8, 15)["clear"],
        "morning reading low for mornings is stressed": at(8, 10)["zone"] == "stressed",
        "reading in sleep is not scored": at(8, 3)["reason"] == "asleep",
        "reading while moving is not scored": at(8, 17)["reason"] == "active",
        "after-movement reading is compared only with after-movement history":
            at(9, 15)["moved"] and at(9, 15)["reason"] == "history_not_ready",
    }
    for k, ok in checks.items():
        print(("PASS " if ok else "FAIL ") + k)
    sys.exit(0 if all(checks.values()) else 1)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("replay").set_defaults(fn=replay)
    lk = sub.add_parser("lookup")
    lk.add_argument("when")
    lk.add_argument("--span", type=int, default=60)
    lk.set_defaults(fn=lookup)
    ex = sub.add_parser("export-inputs")
    ex.add_argument("path")
    ex.add_argument("--watch-sleep-stages", action="store_true", help="Match the Watch adapter's asleep-only selection")
    ex.set_defaults(fn=lambda a: Path(a.path).write_text(json.dumps(load_inputs(watch_sleep_stages=a.watch_sleep_stages))))
    sub.add_parser("selftest").set_defaults(fn=selftest)
    args = ap.parse_args()
    args.fn(args)


if __name__ == "__main__":
    main()
