#!/bin/sh
# Root helper for the Dynabook X40-J IR camera (called by the PAM module
# with `sudo -n`; a sudoers.d rule grants NOPASSWD for this file only).
#
#   howdy-camera-ir-setup.sh on    -> light the IR flood emitter
#   howdy-camera-ir-setup.sh off   -> extinguish it (LED off between auths)
#   howdy-camera-ir-setup.sh probe -> re-run emitter control discovery
#
# The IR camera (/dev/video2, Chicony 04f2:b6f0 "Face Authentic") streams
# GREY 8-bit frames out of the box, but the 940 nm flood emitter is OFF
# by default (frames come out constant ~16/255, see research/). The
# emitter is driven by a vendor extension-unit control; which unit/
# selector works was probed with emitter/ir-toggle-usb.c and is cached
# in /etc/howdy-camera-ir-emitter.conf.
set -u

TOGGLE=/usr/local/bin/ir-toggle-usb
IR_DEV=${HOWDY_IR_DEV:-/dev/video2}
STATE=/etc/howdy-camera-ir-emitter.conf
CHECK=/usr/local/bin/howdy-ir-frame-check.py
WORKDIR=$(mktemp -d /tmp/howdy-ir.XXXXXX)
trap 'rm -rf "$WORKDIR"' EXIT

# Resolve the usbfs node of the composite camera that owns IR_DEV,
# e.g. /dev/video2 -> /dev/bus/usb/003/005.
find_usb_node() {
	local sysdir busnum devnum
	sysdir=$(readlink -f "/sys/class/video4linux/${IR_DEV#/dev/}/device") || return 1
	# walk up to the USB *device* directory (interface dirs are below it)
	while [ -n "$sysdir" ] && [ "$sysdir" != "/" ]; do
		if [ -e "$sysdir/busnum" ]; then break; fi
		sysdir=$(dirname "$sysdir")
	done
	[ -e "$sysdir/busnum" ] || return 1
	busnum=$(cat "$sysdir/busnum")
	devnum=$(cat "$sysdir/devnum")
	printf '/dev/bus/usb/%03d/%03d\n' "$busnum" "$devnum"
}

USB_NODE=$(find_usb_node) || { echo "cannot resolve USB node for $IR_DEV" >&2; exit 1; }

# Apply (unit, selector, payload) via the usbfs toggle.
apply_control() {
	"$TOGGLE" -B "$USB_NODE" -i 2 -u "$1" -s "$2" set "$3" >/dev/null
}

# Candidate controls, in discovery order, taken from the USB descriptor
# (see research/README.md):
#   unit 14 selector 3 - declared SET-only ("Face Authentic" vendor unit)
#   unit 10 selector 5 - declared GET+SET (GUID shared with RGB unit 4)
# Candidate "on" payloads, chicony-ir-toggle magic first:
#   0219 (Lenovo Chicony magic), then small integer heuristics.
CANDIDATE_CONTROLS="14:3 10:5"
CANDIDATE_PAYLOADS="0219 0101 0100 0200 0001"

# Capture a few frames and check they are actually illuminated.
lit_frames() {
	v4l2-ctl -d "$IR_DEV" --set-fmt-video=width=640,height=360,pixelformat=GREY \
		--stream-mmap --stream-skip=5 --stream-count=4 \
		--stream-to="$WORKDIR/f.raw" >/dev/null 2>&1 || return 2
	python3 "$CHECK" "$WORKDIR/f.raw" 640 360 4 >/dev/null 2>&1
}

do_probe() {
	local spec unit sel payload
	for spec in $CANDIDATE_CONTROLS; do
		unit=${spec%%:*}; sel=${spec##*:}
		"$TOGGLE" -B "$USB_NODE" -i 2 -u "$unit" -s "$sel" info >/dev/null 2>&1 || continue
		for payload in $CANDIDATE_PAYLOADS; do
			if apply_control "$unit" "$sel" "$payload" && lit_frames; then
				cat >"$STATE" <<EOF
# Written by howdy-camera-ir-setup.sh probe - verified control that
# lights the IR flood emitter of the $IR_DEV camera. Delete this file
# to force re-discovery (or run the helper with 'probe').
UNIT=$unit
SELECTOR=$sel
PAYLOAD_ON=$payload
EOF
				echo "found: unit $unit selector $sel payload $payload"
				return 0
			fi
		done
	done
	echo "no working emitter control found - see research/README.md" >&2
	return 1
}

load_state() {
	[ -f "$STATE" ] || return 1
	. "$STATE"
	[ -n "${UNIT:-}" ] && [ -n "${SELECTOR:-}" ] && [ -n "${PAYLOAD_ON:-}" ]
}

case "${1:-on}" in
on)
	if load_state; then
		apply_control "$UNIT" "$SELECTOR" "$PAYLOAD_ON" || exit 1
	else
		# First run (or stale state): discover, which also leaves the
		# emitter lit - exactly what the caller wants from 'on'.
		do_probe || exit 1
	fi
	# The emitter on some Chicony firmware only lights while the control
	# is (re-)applied after streaming has started. Nudge it once more
	# right after the first frames are flowing; cheap and harmless.
	;;
off)
	if load_state; then
		# 'off' = zero payload of the same size (the toggle zero-pads)
		apply_control "$UNIT" "$SELECTOR" "00" || true
	elif [ "$2" != "--quiet" ]; then
		echo "warning: no discovered emitter control; nothing to turn off" >&2
	fi
	;;
probe)
	do_probe ;;
*)
	echo "usage: $0 [on|off|probe]" >&2
	exit 1
	;;
esac
