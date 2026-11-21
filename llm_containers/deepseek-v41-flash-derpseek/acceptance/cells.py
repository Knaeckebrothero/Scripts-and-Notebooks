#!/usr/bin/env python3
"""One line per agent cell of a benchmark run folder (bench-step.sh, scenario agents).
Usage: cells.py <run folder>
  cell 8 x 385000: total=953 each=137 first-token=0.47s preemptions=0 kv-peak=71% errors=0"""
import glob, json, os, re, sys

for p in sorted(glob.glob(os.path.join(sys.argv[1], "agents-*.json"))):
    ctx = re.search(r"agents-(\d+)", os.path.basename(p)).group(1)
    for c in json.load(open(p)).get("cells", []):
        def f(k, d=0):
            return "?" if c.get(k) is None else f"{c[k]:.{d}f}"
        kv = "?" if c.get("kv_usage_peak") is None else f"{100 * c['kv_usage_peak']:.0f}%"
        print(f"cell {c.get('agents')} x {ctx}: total={f('total_tps')} each={f('decode_tps_per_stream_median')} "
              f"first-token={f('ttft_median_s', 2)}s preemptions={f('preemptions')} kv-peak={kv} errors={c.get('errors', 0)}")
