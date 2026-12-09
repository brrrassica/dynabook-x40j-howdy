#!/usr/bin/env python3
# ir-frame-check.py - brightness validator for IR (GREY) captures.
#
# Reads raw 8-bit greyscale frames and exits 0 only when they are
# actually illuminated (i.e. the IR flood emitter is on). This is how
# the emitter discovery and the camera tests tell "emitter lit" apart
# from "camera streaming but emitter dark" - an unlit stream here is a
# constant ~16/255 (see research/README.md).
#
# Usage: ir-frame-check.py FILE WIDTH HEIGHT NFRAMES [MEAN_MIN]
#   (MEAN_MIN default 40; a lit face scene is typically well above 100)
import sys

def main():
    if len(sys.argv) < 5:
        print("usage: ir-frame-check.py FILE WIDTH HEIGHT NFRAMES [MEAN_MIN]", file=sys.stderr)
        return 2
    path, w, h, n = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
    mean_min = float(sys.argv[5]) if len(sys.argv) > 5 else 40.0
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
    worst = min(means)
    print(f"frames={n} worst_mean={worst:.1f} threshold={mean_min}")
    return 0 if worst > mean_min else 1

if __name__ == "__main__":
    sys.exit(main())
