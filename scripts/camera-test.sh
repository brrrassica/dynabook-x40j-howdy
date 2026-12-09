#!/usr/bin/env bash
# camera-test.sh: live exercises for the camera stack camera-probe.sh inventories.
#
# Subcommands:
#   ir            Enable face-authentication mode (emitter strobes), stream
#                 /dev/video2 (GREY), verify the lit/dark alternating
#                 pattern, save the brightest frame as a PNG. This is the
#                 end-to-end proof that the IR flood emitter fires.
#   probe         Diagnostics: MSXU control state + capture verification
#                 (same as the root helper's probe, from the user side).
#   rgb           Sanity capture from the RGB camera (/dev/video0).
#
# ir and probe need root (the MSXU control is UVCIOC_CTRL_QUERY, root
# only). rgb works as a normal user.
# Usage: sudo ./camera-test.sh [ir|probe|rgb]
set -uo pipefail

OUTDIR=${OUTDIR:-/tmp/camtest}
IR_FRAMES=${IR_FRAMES:-6}
IR_DEV=${HOWDY_IR_DEV:-/dev/video2}
RGB_DEV=${HOWDY_RGB_DEV:-/dev/video0}
BEST_MIN=${BEST_MIN:-25}
REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"

mkdir -p "$OUTDIR"

find_helper() {
	for h in /usr/local/bin/howdy-camera-ir-setup.sh "$REPO_DIR/bridge/howdy-camera-ir-setup.sh"; do
		[ -x "$h" ] && { echo "$h"; return 0; }
	done
	return 1
}

find_check() {
	for h in /usr/local/bin/howdy-ir-frame-check.py "$REPO_DIR/scripts/ir-frame-check.py"; do
		[ -x "$h" ] && { echo "$h"; return 0; }
	done
	return 1
}

capture() { # DEV OUT FRAMES
	v4l2-ctl -d "$1" --set-fmt-video=width=640,height=360,pixelformat=GREY \
		--stream-mmap --stream-skip=5 --stream-count="$3" \
		--stream-to="$2" >/dev/null 2>&1
}

# ------------------------------------------------------------- IR end-to-end
test_ir() {
	local HELPER CHECK
	HELPER=$(find_helper) || { echo "helper not installed; run install.sh" >&2; return 1; }
	CHECK=$(find_check) || { echo "ir-frame-check.py not found" >&2; return 1; }

	echo ">> face-authentication mode ON (emitter strobes while streaming)"
	"$HELPER" on || { echo "emitter 'on' failed" >&2; return 1; }
	capture "$IR_DEV" "$OUTDIR/ir-on.raw" "$IR_FRAMES"
	python3 "$CHECK" "$OUTDIR/ir-on.raw" 640 360 "$IR_FRAMES" "$BEST_MIN" \
		&& echo ">> emitter STROBING" \
		|| { echo ">> FAILED: stream stayed dark (see research/README.md)" >&2; return 1; }

	# The strobe pattern is lit/dark alternating; save the brightest frame
	# as a PNG for eyeballing (the emitter itself is 940 nm, invisible).
	python3 - "$OUTDIR" <<'PY'
import sys, os
from PIL import Image
outdir = sys.argv[1]
size = 640 * 360
raw = open(os.path.join(outdir, "ir-on.raw"), "rb").read()
n = min(6, len(raw) // size)
frames = [(sum(raw[i*size:(i+1)*size]) / size, raw[i*size:(i+1)*size]) for i in range(n)]
means = " ".join(f"{m:.0f}" for m, _ in frames)
best = max(frames, key=lambda t: t[0])
print(f">> per-frame mean brightness: {means}")
print(">> lit/dark alternation is the strobe; darkest-floor ~16-18 is ambient IR")
Image.frombytes("L", (640, 360), best[1]).save(os.path.join(outdir, "ir-on.png"))
print(f">> saved {outdir}/ir-on.png")
PY
}

# ---------------------------------------------------------------- diagnostics
probe() {
	local HELPER
	HELPER=$(find_helper) || { echo "helper not installed; run install.sh" >&2; return 1; }
	"$HELPER" probe
}

# ------------------------------------------------------------- RGB capture
test_rgb() {
	# RGB node is YUYV/MJPG; grab 3 YUYV frames for a quick look
	v4l2-ctl -d "$RGB_DEV" --set-fmt-video=width=640,height=360,pixelformat=YUYV \
		--stream-mmap --stream-skip=5 --stream-count=3 \
		--stream-to="$OUTDIR/rgb.raw" >/dev/null 2>&1 || \
		{ echo "RGB capture failed" >&2; return 1; }
	python3 - "$OUTDIR" <<'PY'
import sys, os
from PIL import Image
outdir = sys.argv[1]
raw = open(os.path.join(outdir, "rgb.raw"), "rb").read()
size = 640 * 360 * 2  # YUYV
f = raw[:size]
y = bytes(f[i] for i in range(0, size, 2))  # Y sample every 2 bytes
print(f"rgb Y mean={sum(y) / (640 * 360):.1f} min={min(y)} max={max(y)}")
Image.frombytes("L", (640, 360), y).save(os.path.join(outdir, "rgb.png"))
print(f"saved {outdir}/rgb.png")
PY
}

case "${1:-ir}" in
	ir) test_ir ;;
	probe) probe ;;
	rgb) test_rgb ;;
	*) echo "usage: $0 [ir|probe|rgb]" >&2; exit 1 ;;
esac
