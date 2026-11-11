"""Replay one uninterrupted Android walk capture against a measured reversal."""
import argparse
from pathlib import Path

import numpy as np
import torch
from executorch.runtime import Runtime


def quaternion(rows, ticks):
    """Shortest-arc normalized linear interpolation, in Android xyzw order."""
    times = rows["t_ns"]
    hi = np.clip(np.searchsorted(times, ticks), 1, len(times) - 1)
    lo = hi - 1
    dt = times[hi] - times[lo]
    valid = (ticks >= times[lo]) & (ticks <= times[hi]) & (dt > 0) & (dt <= 150_000_000)
    values = np.column_stack([rows[k] for k in ("x", "y", "z", "w")])
    a, b = values[lo], values[hi]
    b = np.where(np.sum(a*b, axis=1, keepdims=True) < 0, -b, b)
    f = np.clip((ticks-times[lo]) / np.maximum(dt, 1), 0, 1)[:, None]
    q = a + f*(b-a)
    norm = np.linalg.norm(q, axis=1)
    return q / np.maximum(norm[:, None], 1e-12), valid & (norm > 0.5)


def rotate(q, v):
    u = q[:, :3]
    return v + 2*np.cross(u, np.cross(u, v) + q[:, 3:]*v)


def report(label, t, velocity, turn):
    dt = np.diff(t, prepend=t[0])
    steps = velocity * dt[:, None]
    out = t <= turn
    net = steps[out].sum(axis=0)
    length = np.linalg.norm(net)
    direction = net / max(length, 1e-9)
    backwards = (velocity @ direction < -0.18) & ~out
    # Require 0.25 s of evidence to avoid declaring one noisy sample a reversal.
    since = np.maximum.accumulate(np.where(backwards, 0, np.arange(len(t))))
    sustained = np.flatnonzero(backwards & (t-t[since] >= .25))
    delay = f"{t[since[sustained[0]]+1]-turn:.2f}s" if sustained.size and length > .3 else "unresolved"
    dist = np.linalg.norm(steps, axis=1)
    print(f"{label:20} out {dist[out].sum():6.2f} m   return {dist[~out].sum():6.2f} m"
          f"   end {np.linalg.norm(steps.sum(axis=0)):6.2f} m   reversal {delay}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("segment", type=Path, help="folder containing samples.csv and sensors.csv")
    parser.add_argument("--turn", type=float, required=True, help="seconds after first synchronized sample when return begins")
    parser.add_argument("--still", nargs=2, type=float, metavar=("START", "END"), help="known stationary interval in seconds")
    args = parser.parse_args()
    def read(name):
        return np.atleast_1d(np.genfromtxt(args.segment/name, delimiter=",", names=True))
    samples, raw = read("samples.csv"), read("sensors.csv")
    if len(samples) < 201 or len(np.unique(samples["epoch"])) != 1:
        parser.error("Use one uninterrupted segment with more than one second of data.")
    ticks = samples["t_ns"]
    secs = (ticks-ticks[0])/1e9
    if not 1 <= args.turn < secs[-1]:
        parser.error("--turn must fall after warm-up and before the segment ends.")
    native = np.column_stack([samples[k] for k in ("gx","gy","gz","ax","ay","az")])
    live = np.column_stack([samples["vx"],samples["vy"]])
    valid = np.isfinite(live).all(axis=1)
    if valid.any():
        report("Recorded", secs[valid], live[valid], args.turn)
    if {"raw_vx", "raw_vy"}.issubset(samples.dtype.names):
        original = np.column_stack([samples["raw_vx"], samples["raw_vy"]])
        both = valid & np.isfinite(original).all(axis=1)
        if both.any():
            report("Raw ResNet", secs[both], original[both], args.turn)
    settings = dict(line.split("=") for line in (args.segment/"settings.txt").read_text().splitlines())
    primary = int(settings["rotationType"])
    orientations = {}
    for sensor in (11,15):
        rows = raw[raw["type"] == sensor]
        if len(rows) < 2:
            continue
        q, good = quaternion(rows, ticks)
        orientations[sensor] = q, good
        if args.still:
            # Relative yaw of the full rotation (works with phone upside down).
            mask = good & (secs >= args.still[0]) & (secs <= args.still[1])
            if mask.sum() > 1:
                start, end = q[mask][[0,-1]]
                axes = np.eye(3)
                relative = rotate(np.tile(end,(3,1)), rotate(np.tile(start*[-1,-1,-1,1],(3,1)), axes))
                print(f"Orientation {sensor}: stationary net yaw {np.degrees(np.arctan2(relative[0,1], relative[0,0])):.2f}°")
    sources = {f"Android {primary}":native}
    for sensor,(alt,good) in orientations.items():
        if sensor == primary or primary not in orientations:
            continue
        base, ok = orientations[primary]
        inverse = base*[-1,-1,-1,1]
        transformed = np.column_stack([rotate(alt, rotate(inverse, v)) for v in np.hsplit(native,2)])
        transformed[~(ok & good)] = np.nan
        sources[f"Android {sensor}"] = transformed
    file = Path(__file__).resolve().parents[1]/"android/app/src/main/assets/ronin_resnet.pte"
    program = Runtime.get().load_program(str(file))
    model = program.load_method("forward")
    ends = np.arange(199,len(ticks),5)
    # Use shared valid windows and a common time origin across orientation sources.
    usable = np.logical_and.reduce([np.isfinite(v).all(axis=1) for v in sources.values()])
    common = np.array([usable[i-199:i+1].all() for i in ends])
    for name, features in sources.items():
        tensor = torch.from_numpy(features.astype(np.float32))
        estimates = np.full((len(ends),2),np.nan)
        for j in np.flatnonzero(common):
            i = ends[j]
            frame = tensor[i-199:i+1].T.contiguous()[None]
            estimates[j] = model.execute((frame,))[0].numpy()[0]
        for hz in (10,20,40):
            stride = 40//hz
            indices = np.flatnonzero(common & (np.arange(len(ends))%stride==0))
            if len(indices)<2 or np.any(np.diff(indices)!=stride):
                print(f"{name} {hz} Hz: insufficient continuous orientation coverage")
                continue
            report(f"{name} {hz} Hz", secs[ends[indices]], estimates[indices], args.turn)


if __name__ == "__main__":
    main()
