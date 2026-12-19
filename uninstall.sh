#!/usr/bin/env bash
# Uninstall the dynabook-x40j-howdy face-sudo setup and restore backups.
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
	echo "Run with sudo." >&2
	exit 1
fi

REAL_USER="${SUDO_USER:-$(id -un 1000 2>/dev/null || echo '')}"
[ -n "$REAL_USER" ] || { echo "Cannot determine invoking user (SUDO_USER)." >&2; exit 1; }
REAL_HOME=$(getent passwd "$REAL_USER" | cut -d: -f6)
[ -n "$REAL_HOME" ] || { echo "Cannot determine home directory for user: $REAL_USER" >&2; exit 1; }

echo ">> Extinguishing the IR emitter and removing the helper stack..."
/usr/local/bin/howdy-camera-ir-setup.sh off 2>/dev/null || true
rm -f /usr/local/bin/howdy-camera-ir-setup.sh
rm -f /usr/local/bin/howdy-ir-frame-check.py
rm -f /usr/local/bin/ir-toggle-usb
rm -f /usr/local/bin/chicony-ir-toggle
rm -f /usr/local/bin/howdy-enroll
rm -f /usr/local/bin/msxu-faceauth
rm -f /etc/sudoers.d/howdy-camera-ir-setup
rm -f /etc/howdy-camera-ir-emitter.conf
rm -f /etc/howdy-camera-mode
rm -f "$REAL_HOME/.config/howdy/config.ini"
rmdir "$REAL_HOME/.config/howdy" 2>/dev/null || true

echo ">> Restoring /etc/pam.d/sudo from newest backup..."
BAK=$(ls -1t /etc/pam.d/sudo.bak.* 2>/dev/null | head -1 || true)
[ -n "$BAK" ] && cp -a "$BAK" /etc/pam.d/sudo && echo "   restored $BAK"

echo ">> Restoring /etc/pam.d/omarchy-lock-password from newest backup..."
BAK=$(ls -1t /etc/pam.d/omarchy-lock-password.bak.* 2>/dev/null | head -1 || true)
[ -n "$BAK" ] && cp -a "$BAK" /etc/pam.d/omarchy-lock-password && echo "   restored $BAK"
echo "   (the fingerprint line from the combined stack is removed with it;"
echo "    re-add it with dynabook-x40j-fprintd/scripts/pam-fingerprint.sh)"

echo ">> Restoring howdy config.ini from newest backup..."
BAK=$(ls -1t /etc/howdy/config.ini.bak.* 2>/dev/null | head -1 || true)
[ -n "$BAK" ] && cp -a "$BAK" /etc/howdy/config.ini && echo "   restored $BAK"

echo ">> Removing our Python PAM module (howdy 3's native pam_howdy.so stays)..."
rm -rf /usr/lib/security/howdy

echo ">> Restoring packaged compare.py if a backup exists..."
BAK=$(ls -1t /usr/lib/howdy/compare.py.bak.* 2>/dev/null | head -1 || true)
[ -n "$BAK" ] && cp -a "$BAK" /usr/lib/howdy/compare.py && echo "   restored $BAK"

echo ">> Restoring packaged cli/add.py if a backup exists..."
BAK=$(ls -1t /usr/lib/howdy/cli/add.py.bak.* 2>/dev/null | head -1 || true)
[ -n "$BAK" ] && cp -a "$BAK" /usr/lib/howdy/cli/add.py && echo "   restored $BAK"

echo ">> Removing installed YuNet detector and model..."
rm -f /usr/lib/howdy/yunet_detector.py
rm -f /usr/share/dlib-data/yunet.onnx

echo "Done. howdy/pam-python/python-dlib/python-opencv packages remain installed; remove with:"
echo "  omarchy pkg drop howdy python-dlib pam-python-git python-opencv"
