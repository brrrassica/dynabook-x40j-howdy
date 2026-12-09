#!/bin/sh
# Root enrollment helper: wraps `howdy add` with the IR emitter lifetime.
#
# Plain `sudo howdy add` cannot work on its own: the PAM sudo stack lights
# the emitter for the face prompt and extinguishes it right after, so
# howdy's CLI then captures constant-black frames (the emitter is off).
# This wrapper owns the emitter for the duration of the enrollment.
set -eu

HELPER=/usr/local/bin/howdy-camera-ir-setup.sh

cleanup() {
	"$HELPER" off 2>/dev/null || true
}
trap cleanup EXIT INT TERM

"$HELPER" on

# The emitter control settles immediately; a short pause lets the first
# frames flow before howdy's capture starts.
sleep 2

howdy add "$@"
