"""Export both upstream RoNIN checkpoints. See Pretrained_Models/README.md."""
import argparse
import io
import os
import sys
import zipfile
from pathlib import Path

import numpy as np
import torch
from torch import nn
from executorch.backends.xnnpack.partition.xnnpack_partitioner import XnnpackPartitioner
from executorch.exir import to_edge_transform_and_lower
from executorch.runtime import Runtime

ROOT = Path(__file__).resolve().parents[1]
ASSETS = ROOT / "android/app/src/main/assets"


def weights(name):
    with zipfile.ZipFile(ROOT / "Pretrained_Models" / f"ronin_{name}.zip") as archive:
        checkpoint, = [p for p in archive.namelist() if p.endswith(".pt")]
        data = io.BytesIO(archive.read(checkpoint))
    # The original training checkpoint includes a numpy scalar loss.
    scalar = (np._core.multiarray.scalar, "numpy.core.multiarray.scalar")
    with torch.serialization.safe_globals([scalar, np.dtype, type(np.dtype("float64")), type(np.dtype("float32"))]):
        return torch.load(data, map_location="cpu", weights_only=True)["model_state_dict"]


class StreamingHeading(nn.Module):
    """Use the trained recurrent state across successive fixed-length chunks."""
    def __init__(self, network):
        super().__init__()
        self.network = network

    def forward(self, frames, hidden, cell):
        sequence, (hidden, cell) = self.network.lstm(frames, (hidden, cell))
        direction = self.network.linear2(self.network.linear1(sequence[:, -1]))
        return nn.functional.normalize(direction, dim=1), hidden, cell


def export(name, model, example, cases):
    model.eval()
    graph = torch.export.export(model, example)
    edge = to_edge_transform_and_lower(graph, partitioner=[XnnpackPartitioner()])
    program = edge.to_executorch()
    compiled = Runtime.get().load_program(program.buffer).load_method("forward")
    for inputs, expected in cases:
        for result, reference in zip(compiled.execute(inputs), expected, strict=True):
            torch.testing.assert_close(result, reference, atol=1e-4, rtol=1e-4)
    ASSETS.mkdir(parents=True, exist_ok=True)
    (ASSETS / f"ronin_{name}.pte").write_bytes(program.buffer)
    print(f"{name}: exported and checked {len(cases)} windows", flush=True)


@torch.no_grad()
def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("upstream", type=Path, help="Sachini/ronin checkout")
    parser.add_argument("--recording", type=Path, help="Optional float32 .npy [N,6] at 200 Hz, world gyro then accel")
    parser.add_argument("--fixture-only", action="store_true", help="Generate an Android replay fixture from PyTorch")
    parser.add_argument("--heading-only", action="store_true")
    args = parser.parse_args()
    if sys.platform == "win32":
        os.environ.setdefault("FLATC_EXECUTABLE", str(Path(sys.executable).parent / "flatc.exe"))
    sys.path.insert(0, str(args.upstream / "source"))
    from model_resnet1d import ResNet1D, FCOutputModule, BasicBlock1D
    from model_temporal import LSTMSeqNetwork

    torch.set_num_threads(1)
    torch.manual_seed(42)
    trace = torch.randn(1200, 6) if args.recording is None else torch.from_numpy(np.load(args.recording)).float()
    if trace.ndim != 2 or trace.shape[1] != 6 or len(trace) < 200:
        raise ValueError("Expected at least 200 six-axis samples")
    speed = ResNet1D(6, 2, BasicBlock1D, [2, 2, 2, 2], base_plane=64,
                     output_block=FCOutputModule, kernel_size=3, fc_dim=512, in_dim=7, dropout=0.5, trans_planes=128)
    speed.load_state_dict(weights("resnet"))
    speed.eval()
    windows = [trace[i:i+200].T.contiguous()[None] for i in range(0, len(trace)-199, 100)]
    if not args.fixture_only and not args.heading_only:
        export("resnet", speed, (windows[0],), [((w,), (speed(w),)) for w in windows])
    heading = LSTMSeqNetwork(6, 2, 1, "cpu", lstm_size=50, lstm_layers=3)
    heading.load_state_dict({k.removeprefix("network."): v for k, v in weights("body_heading").items()})
    heading.eval()
    streaming = StreamingHeading(heading).eval()
    hidden, cell = heading.init_weights()
    predictions = nn.functional.normalize(heading(trace[None]), dim=2)
    if args.fixture_only:
        dest = ROOT / "build/app/walkReplay"
        dest.mkdir(parents=True, exist_ok=True)
        expected = []
        for end in range(200, len(trace)+1, 20):
            velocity = speed(trace[end-200:end].T.contiguous()[None])
            expected.append(torch.cat([velocity, predictions[:, end-1]], dim=1)[0])
        trace.numpy().astype("<f4").tofile(dest / "motion.bin")
        torch.stack(expected).numpy().astype("<f4").tofile(dest / "expected.bin")
        print(f"Wrote {len(expected)} Android replay predictions")
        return
    for chunk in (5, 10, 20):
        hidden, cell = heading.init_weights()
        cases = []
        for i in range(0, len(trace)-chunk+1, chunk):
            inputs = (trace[None, i:i+chunk].contiguous(), hidden, cell)
            direction, hidden, cell = streaming(*inputs)
            torch.testing.assert_close(direction, predictions[:, i+chunk-1], atol=1e-5, rtol=1e-5)
            cases.append((inputs, (direction, hidden, cell)))
        name = "body_heading" if chunk == 20 else f"body_heading_{chunk}"
        export(name, streaming, cases[0][0], cases)

if __name__ == "__main__":
    main()
