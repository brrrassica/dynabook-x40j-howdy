#!/bin/sh
# Root helper for the Dynabook X40-J IR camera (called by the PAM module
# with `sudo -n`; a sudoers.d rule grants NOPASSWD for this file only).
#
#   howdy-camera-ir-setup.sh on    -> put the camera in face-authentication
#                                     mode (IR flood emitter strobes) and
#                                     verify by capturing frames
#   howdy-camera-ir-setup.sh off   -> back to plain-stream mode (best effort;
#                                     the emitter only fires while the
#                                     camera is streaming anyway)
#   howdy-camera-ir-setup.sh probe -> diagnostics: control state + capture
#                                     verification (also used by install.sh)
#
# How it works (see research/README.md for the full story): the IR camera
# (/dev/video2, Chicony 04f2:b6f0 "Face Authentic") streams flat ~16/255
# ambient frames until the host selects face-authentication mode through
# Microsoft's camera extension unit (MSXU, unit 14, selector 6, 9-byte
# control). emitter/msxu-faceauth.c does that with UVCIOC_CTRL_QUERY;
# no interface unbind is needed in the normal case.
#
# Fallback: if the camera still captures dark after the mode is set (its
# MSXU state can be lost across power-down), the helper briefly unbinds
# uvcvideo from the IR VideoControl interface and re-applies - verified to
# restore the strobing state on this machine.
set -u

IR_DEV=${HOWDY_IR_DEV:-/dev/video2}
BEST_MIN=${HOWDY_IR_BEST_MIN:-25}

# Resolve helper binaries: installed locations first, then the repo tree
# (built in place for pre-install testing).
find_tool() { # NAME INSTALLED_PATH...
	local name=$1; shift
	for p in "$@" \
		"$(cd "$(dirname "$0")/.." 2>/dev/null && pwd)/scripts/$name" \
		"$(cd "$(dirname "$0")/.." 2>/dev/null && pwd)/emitter/$name"; do
		[ -x "$p" ] && { echo "$p"; return 0; }
	done
	return 1
}
CHECK=$(find_tool ir-frame-check.py /usr/local/bin/howdy-ir-frame-check.py) ||
	{ echo "ir-frame-check.py not found (run install.sh)" >&2; exit 1; }
MSXU=$(find_tool msxu-faceauth /usr/local/bin/msxu-faceauth) ||
	{ echo "msxu-faceauth not found (run install.sh)" >&2; exit 1; }

WORKDIR=$(mktemp -d /tmp/howdy-ir.XXXXXX)
trap 'rm -rf "$WORKDIR"' EXIT

# The sysfs name of the IR VideoControl interface, e.g. 3-6:1.2.
find_iface() {
	local dev
	dev=$(basename "$(readlink -f "/sys/class/video4linux/${IR_DEV#/dev/}/device")") || return 1
	case "$dev" in *:1.*|*:*) echo "$dev" ;; *) return 1 ;; esac
}

# Resolve the current IR capture node by card name (nodes can renumber
# after an unbind/rebind cycle).
find_ir_node() {
	for d in /dev/video*; do
		[ -c "$d" ] || continue
		v4l2-ctl -d "$d" --info 2>/dev/null | grep -q 'Face Authentic' && { echo "$d"; return 0; }
	done
	return 1
}

# Capture a few frames; exit 0 when the emitter strobes (brightest frame
# above BEST_MIN; a dark stream stays flat at ~16-18).
lit_frames() {
	local dev=${1:-$IR_DEV}
	v4l2-ctl -d "$dev" --set-fmt-video=width=640,height=360,pixelformat=GREY \
		--stream-mmap --stream-skip=5 --stream-count=4 \
		--stream-to="$WORKDIR/f.raw" >/dev/null 2>&1 || return 2
	python3 "$CHECK" "$WORKDIR/f.raw" 640 360 4 "$BEST_MIN" >/dev/null 2>&1
}

# Unbind uvcvideo from the IR VC interface, re-apply the mode, rebind.
# The MSXU control is applied while the interface is unowned; the strobing
# state survives the rebind (verified on this machine).
reapply_via_rebind() {
	local iface
	iface=$(find_iface) || { echo "cannot resolve IR VC interface" >&2; return 1; }
	echo "uvcvideo" | {
		# unbind via sysfs (echo target must be the driver dir)
		echo "$iface" > "/sys/bus/usb/drivers/uvcvideo/unbind"
	} 2>/dev/null || true
	sleep 0.3
	"$MSXU" -d "$IR_DEV" on >/dev/null 2>&1 || true
	echo "$iface" > "/sys/bus/usb/drivers/uvcvideo/bind" 2>/dev/null || true
	sleep 0.8
}

do_on() {
	# Fast path: mode already correct + strobing verified (~0.7 s).
	"$MSXU" -d "$IR_DEV" on >/dev/null 2>&1
	if lit_frames; then
		return 0
	fi
	echo "emitter still dark after mode set; retrying via interface rebind..." >&2
	reapply_via_rebind
	local node
	node=$(find_ir_node) || node=$IR_DEV
	if lit_frames "$node"; then
		return 0
	fi
	echo "WARNING: emitter not strobing; face check will fall back to password" >&2
	return 1
}

do_off() {
	# Best effort: plain-stream mode. The emitter hardware only fires while
	# the camera streams, and no stream exists between face checks, so the
	# LED is dark either way.
	"$MSXU" -d "$IR_DEV" off >/dev/null 2>&1 || true
}

do_probe() {
	echo "MSXU control: $("$MSXU" -d "$IR_DEV" get 2>&1)"
	if lit_frames; then
		echo "capture check: emitter STROBING (brightest frame above $BEST_MIN)"
		return 0
	fi
	echo "capture check: dark (no strobe) - try: $0 on"
	return 1
}

case "${1:-on}" in
on) do_on ;;
off) do_off ;;
probe) do_probe ;;
*)
	echo "usage: $0 [on|off|probe]" >&2
	exit 1
	;;
esac
