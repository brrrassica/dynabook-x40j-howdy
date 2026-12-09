#!/usr/bin/env python3
# ir-frame-check.py - brightness validator for IR (GREY) captures.
#
# Reads raw 8-bit greyscale frames and exits 0 only when they are actually
# illuminated by the IR flood emitter. This is how the helper and the camera
# tests tell "emitter strobing" apart from "camera streaming but emitter
# dark".
#
# The X40-J emitter strobes: lit and dark frames alternate (dark ~18/255,
# lit ~38-46/255 measured; a truly unlit stream is a flat ~16/255, see
# research/README.md). The correct metric is therefore the BRIGHTEST frame
# (best_mean), not the worst: a strobing capture always contains lit frames
# while a dark one never rises above the ~16-18 ambient floor.
#
# Usage: ir-frame-check.py FILE WIDTH HEIGHT NFRAMES [BEST_MIN]
#   (BEST_MIN default 25: lit frames measure 33+, dark baseline <= 18)
import sys

def main():
    if len(sys.argv) < 5:
        print("usage: ir-frame-check.py FILE WIDTH HEIGHT NFRAMES [BEST_MIN]", file=sys.stderr)
        return 2
    path, w, h, n = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
    best_min = float(sys.argv[5]) if len(sys.argv) > 5 else 25.0
    size = w * h
    data = open(path, "rb").read()
    if len(data) < size:
        print("capture truncated", file=sys.stderr)
        return 2
    n = min(n, len(data) // size)
    means = []
    for i in range(n):
        chunk = data[i * size:(i + 1) * size]
        means.append(sum(chunk) / size)
    best = max(means)
    worst = min(means)
    print(f"frames={n} best_mean={best:.1f} worst_mean={worst:.1f} threshold={best_min}")
    return 0 if best > best_min else 1

if __name__ == "__main__":
    sys.exit(main())
