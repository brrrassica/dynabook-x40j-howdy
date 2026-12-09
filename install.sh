#!/usr/bin/env bash
# Install passwordless (face-based) sudo via Howdy on the Dynabook
# PORTEGE X40-J (Windows Hello IR camera, Chicony 04f2:b6f0).
#
# What it does:
#   1. Installs required packages (repo + AUR)
#   2. Builds and installs the IR emitter tool (MSXU) + root helper
#   3. Verifies the emitter by capture (probe)
#   4. Installs the Python-3 PAM module (on-demand emitter + camera) into Howdy
#   5. Wires Howdy into /etc/pam.d/sudo (face first, password fallback)
#
# After install: run `sudo howdy-enroll` to enroll your face, then test with
# `sudo -k && sudo -v`.
#
# Unlike surface-howdy there is no v4l2loopback bridge, no ffmpeg, no
# systemd user unit and no kernel patches: the IR camera is a plain UVC
# GREY device (/dev/video2) that Howdy reads directly. The only hardware
# quirk is the vendor-controlled flood emitter (see bridge/ and research/).
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
	echo "Run with sudo." >&2
	exit 1
fi

REAL_USER="${SUDO_USER:-$(id -un 1000 2>/dev/null || echo '')}"
[ -n "$REAL_USER" ] || { echo "Cannot determine invoking user (SUDO_USER)."; exit 1; }
REAL_HOME=$(getent passwd "$REAL_USER" | cut -d: -f6)
# A failed lookup (SSSD/LDAP hiccup, unknown uid) would otherwise leave
# REAL_HOME empty and silently create root-owned paths outside any home.
[ -n "$REAL_HOME" ] || { echo "Cannot determine home directory for user: $REAL_USER" >&2; exit 1; }
REPO_DIR="$(cd "$(dirname "$0")" && pwd)"
TS=$(date +%Y%m%d-%H%M%S)

echo ">> User: $REAL_USER ($REAL_HOME)"

# ------------------------------------------------------- packages
echo ">> Installing packages..."
# makepkg (and thus yay/omarchy pkg aur) refuses to run as root; run the
# AUR helper as the invoking desktop user. It calls sudo internally for
# the final pacman install, so no interaction is needed.
aur_install() {
	sudo -H -u "$REAL_USER" omarchy pkg aur add "$@"
}
pacman -Q howdy &>/dev/null || aur_install howdy || {
	echo "howdy not installed; install it (AUR) plus python-dlib and re-run." >&2
	exit 1
}
pacman -Q pam-python-git &>/dev/null || aur_install pam-python-git
pacman -Q python-dlib &>/dev/null || aur_install python-dlib
pacman -Q python-opencv &>/dev/null || pacman -S --noconfirm --needed python-opencv
pacman -Q v4l-utils &>/dev/null || pacman -S --noconfirm --needed v4l-utils
pacman -Q gcc &>/dev/null || pacman -S --noconfirm --needed gcc

# ------------------------------------------------------- emitter tools
echo ">> Building and installing the IR emitter tool (MSXU)..."
install -Dm755 "$REPO_DIR/bridge/howdy-camera-ir-setup.sh" /usr/local/bin/howdy-camera-ir-setup.sh
install -Dm755 "$REPO_DIR/scripts/ir-frame-check.py"       /usr/local/bin/howdy-ir-frame-check.py
install -Dm755 "$REPO_DIR/bridge/howdy-enroll.sh"          /usr/local/bin/howdy-enroll
gcc "$REPO_DIR/emitter/msxu-faceauth.c" -o /usr/local/bin/msxu-faceauth
chmod 755 /usr/local/bin/msxu-faceauth

# The user-unit/PAM flow invokes the root helper without a password
# prompt (PAM can't interact). Rule is limited to this script and the
# installing user.
install -d -m755 /etc/sudoers.d
printf '%s ALL=(root) NOPASSWD: /usr/local/bin/howdy-camera-ir-setup.sh\n' "$REAL_USER" \
	> /etc/sudoers.d/howdy-camera-ir-setup
chmod 440 /etc/sudoers.d/howdy-camera-ir-setup
visudo -c -f /etc/sudoers.d/howdy-camera-ir-setup || {
	echo "sudoers validation failed; removing." >&2
	rm -f /etc/sudoers.d/howdy-camera-ir-setup
	exit 1
}
# Manual testing runs as the user (a logind ACL already grants access to
# the video nodes, but keep the group membership for robustness).
id -nG "$REAL_USER" | grep -qw video || usermod -aG video "$REAL_USER"

# Record the installed mode so uninstall.sh knows which artifacts to remove.
printf '%s\n' "ir" > /etc/howdy-camera-mode

# ------------------------------------------------- emitter verification
echo ">> Verifying the IR emitter (MSXU probe)..."
if ! /usr/local/bin/howdy-camera-ir-setup.sh probe; then
	echo ">> WARNING: emitter not strobing after probe. See research/README.md" >&2
	echo "   (the helper's rebind fallback ran; a reboot may also clear it)." >&2
	echo "   Install proceeds, but face checks would be dark until fixed." >&2
	sleep 2
fi

# --------------------------------------------------------- howdy pam module
# howdy 3.x ships a native PAM module (pam_howdy.so) that spawns
# compare.py; the Python parts live in /usr/lib/howdy. We bypass the
# native module and keep the Python PAM interface (pam.py loaded via
# pam_python3.so) because the IR emitter lifecycle has to wrap the whole
# face check (see research/README.md). pam.py also sets HOWDY_USER_CONFIG
# so each user can tune dark_threshold/certainty/timeout without root.
echo ">> Installing Python-3 PAM module..."
install -Dm644 "$REPO_DIR/howdy/pam.py" /usr/lib/security/howdy/pam.py

# Patch howdy's compare.py: per-user override config (HOWDY_USER_CONFIG)
# plus the YuNet face detector. Inline patch with template assertions so
# a howdy update that changed the file is reported instead of corrupting it.
echo ">> Patching /usr/lib/howdy/compare.py (per-user config + YuNet)..."
COMPARE_PY=/usr/lib/howdy/compare.py
if ! grep -q HOWDY_USER_CONFIG "$COMPARE_PY"; then
	cp -a "$COMPARE_PY" "$COMPARE_PY.bak.$TS"
	if ! python3 - "$COMPARE_PY" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
old = """# Read config from disk
config = configparser.ConfigParser()
config.read(paths_factory.config_file_path())"""
new = old + """

# Dynabook X40-J: per-user override config. The PAM layer sets
# HOWDY_USER_CONFIG to ~/.config/howdy/config.ini; later read()
# calls take precedence, so user settings override the system ones.
_ucfg = os.environ.get("HOWDY_USER_CONFIG")
if _ucfg:
	config.read(_ucfg)"""
assert old in s, "compare.py: config template changed"
s = s.replace(old, new)
old2 = """	# Use the CNN detector if enabled
	if use_cnn:
		face_detector = dlib.cnn_face_detection_model_v1(paths_factory.mmod_human_face_detector_path())
	else:
		face_detector = dlib.get_frontal_face_detector()"""
new2 = old2 + """

	# Prefer the fast YuNet (OpenCV DNN) detector when available: dlib
	# HOG never fires on IR frames and the CNN takes 20+ s per frame.
	try:
		from yunet_detector import maybe_create
		yunet = maybe_create(os.path.dirname(paths_factory.dlib_data_dir_path()))
		if yunet is not None:
			face_detector = yunet
	except Exception:
		pass"""
assert old2 in s, "compare.py: detector template changed"
s = s.replace(old2, new2)
old3 = """	# Get all faces from that frame as encodings
	# Upsamples 1 time
	face_locations = face_detector(gsframe, 1)"""
new3 = """	# Get all faces from that frame as encodings
	# Upsamples 1 time
	# YuNet wants the raw color frame (CLAHE breaks it on IR frames)
	if getattr(face_detector, "is_color", False):
		face_locations = face_detector(frame, 1)
	else:
		face_locations = face_detector(gsframe, 1)"""
assert old3 in s, "compare.py: detection call changed"
s = s.replace(old3, new3)
open(p, 'w').write(s)
PY
	then
		# Patch half-applied (an assert fired): restore the pristine file
		# instead of leaving a broken compare.py behind.
		cp -a "$COMPARE_PY.bak.$TS" "$COMPARE_PY"
		echo ">> WARNING: compare.py template changed; restored backup, skipping patch" >&2
	else
		echo ">> Patched compare.py"
	fi
fi

# YuNet face detector (fast DNN, works on IR frames where dlib fails)
install -m644 "$REPO_DIR/howdy/yunet_detector.py" /usr/lib/howdy/yunet_detector.py
if [ ! -f /usr/share/dlib-data/yunet.onnx ]; then
	# Download to a temp file and move into place only on success: a failed
	# curl must not leave a truncated model that blocks re-download.
	YUNET_TMP=$(mktemp /usr/share/dlib-data/.yunet.XXXXXX)
	if curl -fsSL "https://github.com/opencv/opencv_zoo/raw/main/models/face_detection_yunet/face_detection_yunet_2023mar.onnx" \
		-o "$YUNET_TMP" \
		&& mv "$YUNET_TMP" /usr/share/dlib-data/yunet.onnx \
		&& chmod 644 /usr/share/dlib-data/yunet.onnx; then
		echo ">> Downloaded YuNet face detector model"
	else
		rm -f "$YUNET_TMP"
		echo ">> WARNING: could not download yunet.onnx; falling back to dlib detectors" >&2
	fi
fi

# cli/add.py: same YuNet preference for enrollment (file not vendored, patch inline)
ADD_PY=/usr/lib/howdy/cli/add.py
if [ -f "$ADD_PY" ] && ! grep -q yunet_detector "$ADD_PY"; then
	# Pre-validate the template before touching anything: a Howdy update that
	# changed add.py must not abort the whole install (set -e) after pam.py,
	# yunet_detector.py, bridge and sudoers were already installed.
	if ! grep -qF 'use_cnn = config.getboolean("core", "use_cnn", fallback=False)' "$ADD_PY" \
		|| ! grep -qF 'face_detector = dlib.get_frontal_face_detector()' "$ADD_PY"; then
		echo ">> WARNING: add.py template changed; skipping YuNet enrollment patch" >&2
	else
	cp -a "$ADD_PY" "$ADD_PY.bak.$TS"
	if ! python3 - "$ADD_PY" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
old = """use_cnn = config.getboolean("core", "use_cnn", fallback=False)
if use_cnn:
	face_detector = dlib.cnn_face_detection_model_v1(paths_factory.mmod_human_face_detector_path())
else:
	face_detector = dlib.get_frontal_face_detector()"""
new = old + """

# Prefer the fast YuNet (OpenCV DNN) detector when available: dlib HOG
# never fires on IR frames and the CNN takes 20+ s per frame.
try:
	from yunet_detector import maybe_create
	yunet = maybe_create(os.path.dirname(paths_factory.dlib_data_dir_path()))
	if yunet is not None:
		face_detector = yunet
except Exception:
	pass"""
assert old in s, "add.py template changed"
s = s.replace(old, new)
old2 = """	# Get all faces from that frame as encodings
	face_locations = face_detector(gsframe, 1)"""
new2 = """	# Get all faces from that frame as encodings
	# YuNet wants the raw color frame (CLAHE breaks it on IR frames)
	if getattr(face_detector, "is_color", False):
		face_locations = face_detector(frame, 1)
	else:
		face_locations = face_detector(gsframe, 1)"""
assert old2 in s, "add.py detection call changed"
s = s.replace(old2, new2)
open(p, 'w').write(s)
PY
		then
			# Patch half-applied (first replace done, second assert fired):
			# put the pristine template back instead of leaving a broken file.
			cp -a "$ADD_PY.bak.$TS" "$ADD_PY"
			rm -f "$ADD_PY.bak.$TS"
			echo ">> WARNING: add.py template changed mid-patch; restored backup, skipping YuNet enrollment patch" >&2
		else
			echo ">> Patched cli/add.py for YuNet detection"
		fi
	fi
fi

# Default per-user override file (the whole point: user-settable settings
# like dark_threshold without touching root-owned files)
if [ ! -f "$REAL_HOME/.config/howdy/config.ini" ]; then
	install -d -m755 "$REAL_HOME/.config/howdy"
	install -m644 "$REPO_DIR/howdy/user-config.example.ini" \
		"$REAL_HOME/.config/howdy/config.ini"
	chown -R "$REAL_USER":"$REAL_USER" "$REAL_HOME/.config/howdy"
fi

# The lock screen (omarchy-shell) runs PAM as the *user*, so Howdy's
# resources must be readable by non-root. dlib encodings are not
# reversible to images.
echo ">> Loosening Howdy file permissions for user-context PAM (lock screen)..."
install -d -m755 /etc/howdy/models
chmod 755 /usr/lib/howdy /usr/lib/howdy/cli /usr/lib/howdy/recorders \
	/usr/share/dlib-data /etc/howdy/models
chmod 644 /etc/howdy/config.ini /usr/lib/howdy/*.py \
	/usr/lib/howdy/recorders/*.py /usr/lib/howdy/cli/*.py 2>/dev/null || true
chmod 644 /etc/howdy/models/*.dat /usr/share/dlib-data/*.dat 2>/dev/null || true
# cli.py must stay executable: /usr/bin/howdy is a symlink to it, and a
# non-executable target makes `sudo howdy` fail with "command not found"
chmod 755 /usr/lib/howdy/cli.py
rm -rf /usr/lib/howdy/__pycache__ /usr/lib/howdy/cli/__pycache__ \
	/usr/lib/howdy/recorders/__pycache__

# IR tuning: compare.py counts the percentage of fully-black pixels per
# frame; the strobe's lit frames are mostly above the ~16/255 ambient
# floor, so the stock 50 is a reasonable start. Fine-tune after enrollment
# with `sudo howdy test` if frames get skipped as "too dark".
# Snapshot the pristine config before any installer seds touch it, so the
# backup can actually restore the pre-install configuration. Keep the
# FIRST backup only: re-runs (the documented path after Omarchy updates)
# must not overwrite the pristine snapshot with an already-seded config.
ls /etc/howdy/config.ini.bak.* >/dev/null 2>&1 \
	|| cp -a /etc/howdy/config.ini "/etc/howdy/config.ini.bak.$TS"
sed -i 's|^dark_threshold = .*|dark_threshold = 85|' /etc/howdy/config.ini
# dlib encodings on noisy IR frames (5-landmark predictor) have
# intra-person distances around 0.5; the default 3.5 (0.35) can
# never match. 7.0 still leaves impostor distances (0.75+) out.
sed -i 's|^certainty = .*|certainty = 7.0|' /etc/howdy/config.ini
# Detector init (YuNet + dlib resnet import) takes a couple of seconds
# on this CPU; give the scan room above the stock 4 s.
sed -i 's|^timeout = .*|timeout = 10|' /etc/howdy/config.ini

echo ">> Pointing howdy at the IR camera..."
sed -i 's|^device_path = .*|device_path = /dev/video2|' /etc/howdy/config.ini

# --------------------------------------------------------------- auth stacks
# Combined authentication order for sudo and the lock screen:
#   1. fingerprint reader (5 s window)  - only if pam_fprintd is installed
#   2. IR camera face check (our pam.py; emitter lifecycle inside)
#   3. password (system-auth / pam_unix)
# Both biometric lines are 'sufficient': the first success wins. The
# fingerprint reader gets 5 seconds (max-tries=1); the camera only
# engages once that window expires without a match.
pam_add_auth() {
	# pam_add_auth FILE [KEY|LINE]... - insert auth lines right after
	# the #%PAM-1.0 header. A line whose KEY is already present is
	# updated in place when its args differ, so re-runs (and the
	# fprintd repo's own wiring script) converge on the same stack.
	local file=$1; shift
	python3 - "$file" "$@" <<'PY'
import sys
from pathlib import Path

path, items = Path(sys.argv[1]), sys.argv[2:]
text = path.read_text()
head, sep, body = text.partition('\n')
if not text.startswith('#%PAM-1.0'):
	head = ''
for item in items:
	key, line = item.split('|', 1)
	if key not in body:
		body = line + '\n' + body
	elif line not in body:
		body = '\n'.join(line if key in ln else ln
				 for ln in body.split('\n'))
path.write_text(head + '\n' + body if head else body)
PY
}

echo ">> Wiring fingerprint (5 s) + Howdy into /etc/pam.d/sudo..."
# Keep the FIRST backup only: re-runs must not overwrite the
# pristine pre-howdy file with the already-wired one.
ls /etc/pam.d/sudo.bak.* >/dev/null 2>&1 || cp -a /etc/pam.d/sudo "/etc/pam.d/sudo.bak.$TS"
HOWDY_LINE=$'auth\t\tsufficient\tpam_python3.so /usr/lib/security/howdy/pam.py'
FP_LINE=$'auth\t\tsufficient\tpam_fprintd.so max-tries=1 timeout=5'
if [ -f /usr/lib/security/pam_fprintd.so ]; then
	pam_add_auth /etc/pam.d/sudo "pam_fprintd.so|$FP_LINE" "howdy/pam.py|$HOWDY_LINE"
else
	pam_add_auth /etc/pam.d/sudo "howdy/pam.py|$HOWDY_LINE"
fi

# --------------------------------------------------------------- lock screen
echo ">> Wiring fingerprint (5 s) + Howdy into /etc/pam.d/omarchy-lock-password..."
ls /etc/pam.d/omarchy-lock-password.bak.* >/dev/null 2>&1 \
	|| cp -a /etc/pam.d/omarchy-lock-password "/etc/pam.d/omarchy-lock-password.bak.$TS"
HOWDY_LINE_LOCK=$'auth       sufficient                  pam_python3.so /usr/lib/security/howdy/pam.py'
FP_LINE_LOCK=$'auth       sufficient                  pam_fprintd.so max-tries=1 timeout=5'
if [ -f /usr/lib/security/pam_fprintd.so ]; then
	pam_add_auth /etc/pam.d/omarchy-lock-password \
		"pam_fprintd.so|$FP_LINE_LOCK" "howdy/pam.py|$HOWDY_LINE_LOCK"
else
	pam_add_auth /etc/pam.d/omarchy-lock-password "howdy/pam.py|$HOWDY_LINE_LOCK"
fi

cat <<'EOF'

======================================================================
Installed. Next steps:

  1. Enroll your face - do NOT use plain `sudo howdy add` (the PAM
     sudo stack turns the emitter off before the CLI can capture):
         sudo howdy-enroll        # repeat 2-3x, varied distance

  2. Test:
         sudo -k && sudo -v
         Lock the screen (omarchy system lock) and unlock with your face.

  3. Verify the emitter end-to-end anytime:
         sudo scripts/camera-test.sh ir   (from this repo)

  4. Recovery (if anything breaks, as root):
         cp -a /etc/pam.d/sudo.bak.* /etc/pam.d/sudo   # newest backup
         cp -a /etc/pam.d/omarchy-lock-password.bak.* /etc/pam.d/omarchy-lock-password

Authentication order (when the fingerprint reader is set up):
fingerprint (5 s window) -> IR face check -> password. The camera only
engages after the fingerprint window expires; the first success wins.

The camera streams only for the duration of each face check and the
emitter is extinguished right after - nothing runs in the background.
======================================================================
EOF
