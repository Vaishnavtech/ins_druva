"""Replay opt-in ASTRA JSONL recordings through the exact Android C++ estimator.

Build on Windows:
  g++ -std=c++17 -O2 -shared native/astra/astra_api.cpp -o build/astra_replay.dll
Replay:
  python tool/astra_replay.py walk.jsonl --library build/astra_replay.dll --output build/replay.csv

Optional reference CSV: time_s,x,y (map metres), independently measured. This
tool measures reference error; it does not label map feasibility as ground truth
or train/activate an unvalidated RL policy.
"""
import argparse
import csv
import ctypes as ct
import json
import math
from pathlib import Path

FIELDS = ['x', 'y', 'aligned', 'uncertain', 'spread', 'walked', 'phone', 'course',
          'gps_x', 'gps_y', 'gps_accuracy', 'gps_state', 'corrections', 'recovering', 'map_up_true']

class NativeEngine:
    def __init__(self, library, config):
        self.lib = ct.CDLL(str(Path(library).resolve()))
        self.lib.astra_create.argtypes = [ct.POINTER(ct.c_double), ct.c_int]
        self.lib.astra_create.restype = ct.c_void_p
        self.lib.astra_event.argtypes = [ct.c_void_p, ct.c_int, ct.POINTER(ct.c_double), ct.c_int, ct.POINTER(ct.c_double)]
        self.lib.astra_event.restype = ct.c_int
        self.lib.astra_destroy.argtypes = [ct.c_void_p]
        self.handle = self.lib.astra_create(self.array(config), len(config))
        if not self.handle:
            raise ValueError('Invalid ASTRA recording configuration')

    @staticmethod
    def array(values):
        return (ct.c_double * len(values))(*[math.nan if v is None else v for v in values])

    def event(self, kind, values):
        out = (ct.c_double * len(FIELDS))()
        if self.lib.astra_event(self.handle, kind, self.array(values), len(values), out) != len(FIELDS):
            raise ValueError(f'Invalid event {kind}')
        return list(out)

    def close(self):
        if self.handle:
            self.lib.astra_destroy(self.handle)
            self.handle = None

def replay(path, library):
    rows = []
    engine = None
    time = 0.0
    try:
        with Path(path).open(encoding='utf-8') as stream:
            for line in stream:
                event = json.loads(line)
                if event['kind'] == 'config':
                    if engine:
                        raise ValueError('Unexpected second configuration')
                    engine = NativeEngine(library, event['values'])
                    continue
                if not engine:
                    raise ValueError('Recording must start with its map configuration')
                kind, values = int(event['kind']), event['values']
                if kind == 0:
                    time = values[0]
                rows.append([time, kind, *engine.event(kind, values)])
    finally:
        if engine:
            engine.close()
    return rows

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('walk')
    parser.add_argument('--library', required=True)
    parser.add_argument('--output', required=True)
    parser.add_argument('--reference')
    args = parser.parse_args()
    rows = replay(args.walk, args.library)
    with Path(args.output).open('w', newline='', encoding='utf-8') as stream:
        writer = csv.writer(stream)
        writer.writerow(['time_s', 'event', *FIELDS])
        writer.writerows(rows)
    report = {'events': len(rows), 'rl_policy': 'unavailable', 'uncertainty': 'qualitative'}
    if args.reference and rows:
        with Path(args.reference).open(encoding='utf-8') as stream:
            refs = list(csv.DictReader(stream))
        errors = []
        for ref in refs:
            time = float(ref['time_s'])
            # Use a past output only; never grade a retrospective correction as live accuracy.
            past = [r for r in rows if r[0] <= time]
            if past and time-past[-1][0] <= .25:
                errors.append(math.hypot(past[-1][2]-float(ref['x']), past[-1][3]-float(ref['y'])))
        report['matched_reference_points'] = len(errors)
        if errors:
            report['mean_reference_error_m'] = sum(errors)/len(errors)
    print(json.dumps(report, indent=2))

if __name__ == '__main__':
    main()
