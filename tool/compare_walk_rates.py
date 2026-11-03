"""Compare Android-style velocity integration on synchronized RoNIN reference data.

Input is an npz containing pos [N,2] (metres), rv and game_rv [N,6] (gyro,
acceleration rotated into the reference frame), sampled at 200 Hz.
"""
import argparse
from pathlib import Path

import numpy as np
import torch
from executorch.runtime import Runtime


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("recording", type=Path)
    args = parser.parse_args()
    data = np.load(args.recording)
    asset = Path(__file__).resolve().parents[1] / "android/app/src/main/assets/ronin_resnet.pte"
    program = Runtime.get().load_program(str(asset))
    predict = program.load_method("forward")
    ticks = np.arange(199, len(data["pos"]), 5)
    truth = data["pos"][ticks].astype(float)
    truth -= truth[0].copy()
    print("source Hz   RMS(m)   endpoint(m)   path length(m)", flush=True)
    for name in ("rv", "game_rv"):
        trace = torch.from_numpy(data[name])
        velocities = np.stack([predict.execute((trace[t-199:t+1].T.contiguous()[None],))[0].numpy().copy()[0] for t in ticks])
        for hz in (10,20,40):
            stride = 40//hz
            steps = velocities[stride::stride] / hz
            path = np.vstack([np.zeros(2), np.cumsum(steps, axis=0)])
            common = path[::hz//10] - truth[::4]
            print(name,hz,round(np.sqrt(np.mean(np.sum(common**2,axis=1))),3),
                  round(np.linalg.norm(common[-1]),3), round(np.linalg.norm(steps,axis=1).sum(),2),flush=True)


if __name__ == "__main__":
    main()
