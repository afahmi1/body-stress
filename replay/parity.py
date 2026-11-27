#!/usr/bin/env python3
"""Compare the Swift engine with the Python replay on the same exported inputs.

Usage: parity.py INPUTS.json SWIFT_OUTPUT.json
Prints only counts and mismatch totals, never health values.
"""
import json
import math
import sys

import body_stress as bs

inputs = json.load(open(sys.argv[1]))
swift = json.load(open(sys.argv[2]))
py = bs.compute(inputs)

BIN_FIELDS = {"start": "start", "zone": "zone", "oura_zone": "ouraZone", "reason": "reason",
              "hrv_rank": "hrvRank", "hr_rank": "hrRank", "moved": "moved", "clear": "clear",
              "n_quiet": "nQuiet", "pool_n": "poolN", "rmssd_ms": "rmssdMs",
              "oura_intensity_ms": "ouraIntensityMs", "post_workout_min": "postWorkoutMin"}
EP_FIELDS = {"start": "start", "end": "end", "grade": "grade", "stressed_bins": "stressedBins"}
DAY_FIELDS = {"day": "day", "label": "label", "oura_label": "ouraLabel", "scored_bins": "scoredBins"}


def same(a, b):
    if isinstance(a, float) or isinstance(b, float):
        return a is not None and b is not None and math.isclose(a, b, rel_tol=1e-9, abs_tol=1e-9)
    return a == b


def compare(name, pyrows, swrows, fields):
    if len(pyrows) != len(swrows):
        print(f"{name}: COUNT MISMATCH python {len(pyrows)} swift {len(swrows)}")
        return False
    bad = {}
    for p, s in zip(pyrows, swrows):
        for pk, sk in fields.items():
            if not same(p.get(pk), s.get(sk)):
                bad[pk] = bad.get(pk, 0) + 1
    print(f"{name}: {len(pyrows)} compared, mismatching fields: {bad or 'none'}")
    return not bad


ok = all([compare("bins", py["bins"], swift["bins"], BIN_FIELDS),
          compare("episodes", py["episodes"], swift["episodes"], EP_FIELDS),
          compare("days", py["days"], swift["days"], DAY_FIELDS)])
print("PARITY OK" if ok else "PARITY FAILED")
sys.exit(0 if ok else 1)
