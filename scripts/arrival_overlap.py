"""Check whether received IMU and microphone packets actually overlap on the Mac's arrival clock."""
import argparse
import json
import math
from pathlib import Path


def summarize(times):
    if any(not math.isfinite(t) for series in times.values() for t in series):
        raise ValueError("Invalid packet arrival timestamp")
    if not all(times.values()):
        return {"span_intersection_s":0.0, "records_in_intersection":{k:0 for k in times}, "shared_100ms_bins":0}
    low = max(min(series) for series in times.values())
    high = min(max(series) for series in times.values())
    inside = {k:[t for t in series if low <= t <= high] for k,series in times.items()}
    bins = [{math.floor((t-low)/0.1) for t in s} for s in inside.values()]
    return {"span_intersection_s":max(0.,high-low), "records_in_intersection":{k:len(s) for k,s in inside.items()},
            "shared_100ms_bins":len(set.intersection(*bins))}


def measure(folder):
    times = {"accel":[], "gyro":[], "audio":[]}
    for row in map(json.loads,(folder/"motion.ndjson").read_text().splitlines()):
        times[{115:"accel",122:"gyro"}[row["channel"]]].append(row["receivedUptime"])
    for row in map(json.loads,(folder/"audio.ndjson").read_text().splitlines()):
        if row['units']:
            times["audio"].append(row["receivedUptime"])
    return {"all":summarize(times), **{k + "_and_audio":summarize({k:times[k], "audio":times["audio"]})
                                       for k in ("accel","gyro")}}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('folder',type=Path)
    values = measure(parser.parse_args().folder)
    print(json.dumps(values,indent=2))
    raise SystemExit(0 if values['all']['shared_100ms_bins'] and values['all']['span_intersection_s'] > 0 else 2)
