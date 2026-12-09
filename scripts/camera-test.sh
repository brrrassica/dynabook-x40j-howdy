#!/usr/bin/env bash
# camera-test.sh: live exercises for the camera stack camera-probe.sh inventories.
#
# Subcommands:
#   ir            Toggle the IR emitter on, stream /dev/video2 (GREY), toggle
#                 it off, stream again - then report both captures. This is
#                 the end-to-end proof: "on" frames must be illuminated,
#                 "off" frames must be the constant-black baseline.
#   emitter-probe One-time discovery of the extension-unit control that
#                 lights the emitter (writes /etc/howdy-camera-ir-emitter.conf).
#   rgb           Sanity capture from the RGB camera (/dev/video0).
#
# ir and emitter-probe need root (the emitter control is a privileged USB
# class request). rgb works as a normal user.
# Usage: sudo ./camera-test.sh [ir|emitter-probe|rgb]
set -uo pipefail

OUTDIR=${OUTDIR:-/tmp/camtest}
IR_FRAMES=${IR_FRAMES:-6}
IR_DEV=${HOWDY_IR_DEV:-/dev/video2}
RGB_DEV=${HOWDY_RGB_DEV:-/dev/video0}
REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"

mkdir -p "$OUTDIR"

find_helper() {
	for h in /usr/local/bin/howdy-camera-ir-setup.sh "$REPO_DIR/bridge/howdy-camera-ir-setup.sh"; do
		[ -x "$h" ] && { echo "$h"; return 0; }
	done
	return 1
}

# Resolve the usbfs node of the camera that owns a video device.
find_usb_node() {
	local sysdir
	sysdir=$(readlink -f "/sys/class/video4linux/${1#/dev/}/device") || return 1
	while [ -n "$sysdir" ] && [ "$sysdir" != "/" ]; do
		[ -e "$sysdir/busnum" ] && break
		sysdir=$(dirname "$sysdir")
	done
	[ -e "$sysdir/busnum" ] || return 1
	printf '/dev/bus/usb/%03d/%03d\n' "$(cat "$sysdir/busnum")" "$(cat "$sysdir/devnum")"
}

capture() { # DEV OUT FRAMES
	v4l2-ctl -d "$1" --set-fmt-video=width=640,height=360,pixelformat=GREY \
		--stream-mmap --stream-skip=5 --stream-count="$3" \
		--stream-to="$2" >/dev/null 2>&1
}

analyze() { # LABEL RAWFILE
	python3 "$REPO_DIR/scripts/ir-frame-check.py" "$2" 640 360 "$IR_FRAMES" 0
}

# ------------------------------------------------------------- IR end-to-end
test_ir() {
	local HELPER
	HELPER=$(find_helper) || { echo "helper not installed; run install.sh" >&2; return 1; }

	echo ">> emitter ON"
	"$HELPER" on || { echo "emitter 'on' failed" >&2; return 1; }
	sleep 0.5
	capture "$IR_DEV" "$OUTDIR/ir-on.raw" "$IR_FRAMES"
	analyze "on" "$OUTDIR/ir-on.raw"

	echo ">> emitter OFF"
	"$HELPER" off || true
	sleep 0.5
	capture "$IR_DEV" "$OUTDIR/ir-off.raw" "$IR_FRAMES"
	analyze "off" "$OUTDIR/ir-off.raw"

	python3 - "$OUTDIR" <<'PY'
import sys, os
import cv2
outdir = sys.argv[1]
size = 640 * 360
for name in ("ir-on", "ir-off"):
    raw = open(os.path.join(outdir, name + ".raw"), "rb").read()
    if len(raw) < size:
        continue
    # brightest frame of the first 6
    n = min(6, len(raw) // size)
    best, bmean = None, -1.0
    for i in range(n):
        f = raw[i*size:(i+1)*size]
        m = sum(f) / size
        if m > bmean:
            best, bmean = f, m
    cv2.imwrite(os.path.join(outdir, name + ".png"), best.reshape(360, 640))
PY
	echo
	echo ">> saved $OUTDIR/ir-on.png and $OUTDIR/ir-off.png"
	echo ">> verdict: ir-on must be BRIGHT (emitter lit), ir-off the dark baseline"
	echo "   (an unlit stream is constant ~16/255; see research/README.md)"
}

# ----------------------------------------------------------- emitter probe
probe_emitter() {
	local HELPER
	HELPER=$(find_helper) || { echo "helper not installed; run install.sh" >&2; return 1; }
	echo ">> discovering the emitter control (one-time, ~30 s)..."
	"$HELPER" probe && echo ">> saved to /etc/howdy-camera-ir-emitter.conf" || return 1
	# leave the system in the dark state
	"$HELPER" off 2>/dev/null || true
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
import cv2
outdir = sys.argv[1]
raw = open(os.path.join(outdir, "rgb.raw"), "rb").read()
size = 640 * 360 * 2  # YUYV
f = raw[:size]
yuyv = __import__("numpy").frombuffer(f, __import__("numpy").uint8).reshape(360, 640, 2)
y = yuyv[:, :, 0].astype(__import__("numpy").uint8)
print(f"rgb Y mean={y.mean():.1f} min={y.min()} max={y.max()}")
cv2.imwrite(os.path.join(outdir, "rgb.png"), y)
print(f"saved {outdir}/rgb.png")
PY
}

case "${1:-ir}" in
	ir) test_ir ;;
	emitter-probe) probe_emitter ;;
	rgb) test_rgb ;;
	*) echo "usage: $0 [ir|emitter-probe|rgb]" >&2; exit 1 ;;
esac
