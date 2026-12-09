#!/usr/bin/env bash
# camera-probe.sh: read-only inventory of the camera stack (anatomy report).
#
# Dynabook PORTEGE X40-J: one composite USB camera (Chicony 04f2:b6f0) with
# two UVC interfaces:
#   interface 0  RGB "Web Camera - HD"    -> /dev/video0 (+ video1 metadata)
#   interface 2  IR  "Face Authentic"     -> /dev/video2 (+ video3 metadata)
# Both run under plain uvcvideo - no IPU3, no media-ctl sensor graph, no
# kernel patches needed (unlike surface-howdy).
#
# Shows what camera hardware exists and how it is wired up:
#   - USB device / interfaces (extension units with their GUIDs)
#   - V4L2 video nodes (formats, controls, device ACLs)
#   - media-ctl topologies
#   - uvcvideo kernel messages (root only)
#
# Usage: ./camera-probe.sh [output-file]      (default: print to stdout)
set -uo pipefail

OUT=${1:-/dev/stdout}
run() { echo "\$ $*" >&2; "$@" 2>&1; }

sec() {
	{
		echo
		echo "======================================================================="
		echo "== $*"
		echo "======================================================================="
	} >>"$OUT"
}

: >"$OUT"

sec "USB camera device (Chicony composite)"
lsusb 2>/dev/null | grep -i -e 04f2 -e chicony >>"$OUT" || echo "no 04f2 device found" >>"$OUT"

sec "USB descriptors: interfaces and extension units"
# The IR emitter control lives in an extension unit of the IR VideoControl
# interface; GUIDs + control bitmaps are recorded here for future probing.
if command -v lsusb >/dev/null 2>&1; then
	lsusb -v -d 04f2:b6f0 2>/dev/null | grep -E \
		'bInterfaceNumber|EXTENSION_UNIT|bUnitID|guidExtensionCode|bNumControls|bControlSize|bmControls|wTerminalType|wTotalLength' \
		>>"$OUT"
else
	echo "lsusb not available" >>"$OUT"
fi

sec "V4L2 devices"
run v4l2-ctl --list-devices >>"$OUT"

sec "V4L2 nodes: capabilities, formats, controls"
for d in /dev/video*; do
	[ -e "$d" ] || continue
	echo "--- $d" >>"$OUT"
	v4l2-ctl -d "$d" --info 2>/dev/null | grep -E 'Card type|Device Caps|Video Capture|Metadata' | sed 's/^/    /' >>"$OUT" 2>/dev/null
	v4l2-ctl -d "$d" --list-formats-ext 2>/dev/null | head -40 | sed 's/^/    /' >>"$OUT"
	v4l2-ctl -d "$d" --list-ctrls 2>/dev/null | sed 's/^/    ctrl: /' >>"$OUT"
done >>"$OUT"

sec "Device node permissions / ACLs"
for d in /dev/video*; do
	[ -e "$d" ] || continue
	getfacl -p "$d" 2>/dev/null | grep -E '^# file|user:|group:' | sed 's/^/    /' >>"$OUT"
done >>"$OUT"

sec "uvcvideo / usb kernel messages"
if [ "$(id -u)" -eq 0 ]; then
	dmesg | grep -iE 'uvcvideo|04f2|b6f0|usb 3-' | tail -40 >>"$OUT" 2>&1
else
	echo "skipped (not root; re-run with sudo for this section)" >>"$OUT"
fi

for m in /dev/media*; do
	[ -c "$m" ] || continue
	sec "media topology: $m"
	media-ctl -d "$m" -p >>"$OUT" 2>&1
done

sec "IR emitter quick check"
echo "Constant ~16/255 frames from $OUT"'/dev/video2 = camera streams but the' >>"$OUT"
echo "flood emitter is off. Verify with: sudo scripts/camera-test.sh ir" >>"$OUT"
echo "(discovery: sudo scripts/camera-test.sh emitter-probe)" >>"$OUT"

echo "Probe complete: $OUT"
