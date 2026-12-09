# /lib/security/howdy/pam.py - Python 3 PAM interface for Howdy,
# extended for the Dynabook PORTEGE X40-J IR camera.
#
# howdy 3.x ships a native PAM module (pam_howdy.so) that spawns
# compare.py; this file replaces that entry point (loaded via
# pam_python3.so) because the emitter lifecycle has to wrap the whole
# face check: the 940 nm flood emitter only strobes once the host
# selects face-authentication mode (MSXU control, see
# research/README.md), so the root helper
# (`howdy-camera-ir-setup.sh on`) sets the mode - capture verified,
# with a rebind fallback - just before the face check, and returns the
# camera to plain-stream mode (`off`) right after. The emitter
# hardware only fires while the camera streams, so nothing is visible
# between auths regardless of mode.
# The camera itself is a plain UVC GREY device (/dev/video2) that Howdy
# reads directly - no loopback bridge needed (unlike surface-howdy) -
# and it only streams while compare.py holds it open, so the camera is
# active only during actual authentication either way.
#
# howdy 3.x layout (Arch/AUR package):
#  * config:   /etc/howdy/config.ini (paths.py)
#  * compare:  /usr/lib/howdy/compare.py
#
# NOTES:
#  * `pamh` is provided by pam-python as an argument to each pam_sm_*
#    function; do NOT import it at module level.
#  * `__file__` is unreliable inside pam-python, so the howdy directory
#    is hardcoded below (matches the Arch/AUR package layout).
#
# This file is derived from howdy (https://github.com/boltgolt/howdy),
# which is licensed AGPL-3.0-or-later.

import os
import glob
import syslog
import subprocess
import pwd

import configparser

HOWDY_DIR = '/usr/lib/howdy'
SYSTEM_CONFIG = '/etc/howdy/config.ini'
HELPER = '/usr/local/bin/howdy-camera-ir-setup.sh'

# Read config from disk (__file__ is unreliable inside pam-python)
config = configparser.ConfigParser()
config.read(SYSTEM_CONFIG)


def _helper(action):
	"""Run the root emitter helper. Under PAM we usually run as root, but
	the lock screen stack can run compare in a user context - `sudo -n`
	covers both (NOPASSWD rule limited to this one script)."""
	for _ in range(3):
		try:
			r = subprocess.run(['sudo', '-n', HELPER, action],
					check=False, timeout=15,
					stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
			if r.returncode == 0:
				return True
		except Exception:
			pass
	syslog.syslog(syslog.LOG_WARNING, "howdy-camera-ir-setup.sh " + action + " failed")


def start_bridge(user):
	"""Select face-authentication mode (emitter strobes) and verify by
	capture - the helper re-applies via an interface rebind if the MSXU
	state was lost. Strobing is active within ~0.7 s in the fast path."""
	_helper('on')
	# compare.py needs to see lit frames within its first reads: the
	# helper already capture-verified strobing, so a short settle for
	# exposure auto-tuning (lit means ramp 33->46 over ~2 s) suffices.
	subprocess.run(['sleep', '0.5'], timeout=5)


def stop_bridge(user):
	"""Back to plain-stream mode (best effort). The emitter hardware only
	fires while the camera streams, so the LED is dark between auths
	either way - this mainly keeps the camera in a defined state."""
	_helper('off')


def doAuth(pamh):
	"""Starts authentication in a separate process"""

	# Abort if Howdy is disabled
	if config.getboolean("core", "disabled", fallback=False):
		return pamh.PAM_AUTHINFO_UNAVAIL

	# Abort if we're in a remote SSH env (renamed abort_if_ssh in howdy 3)
	abort_ssh = config.getboolean(
		"core", "abort_if_ssh",
		fallback=config.getboolean("core", "ignore_ssh", fallback=True))
	if abort_ssh:
		if "SSH_CONNECTION" in os.environ or "SSH_CLIENT" in os.environ or "SSHD_OPTS" in os.environ:
			return pamh.PAM_AUTHINFO_UNAVAIL

	# Abort if lid is closed (renamed abort_if_lid_closed in howdy 3)
	abort_lid = config.getboolean(
		"core", "abort_if_lid_closed",
		fallback=config.getboolean("core", "ignore_closed_lid", fallback=True))
	if abort_lid:
		if any("closed" in open(f).read() for f in glob.glob("/proc/acpi/button/lid/*/state")):
			return pamh.PAM_AUTHINFO_UNAVAIL

	# Alert the user that we are doing face detection
	if config.getboolean("core", "detection_notice", fallback=False):
		pamh.conversation(pamh.Message(pamh.PAM_TEXT_INFO, "Attempting face detection"))

	# Set up syslog
	syslog.openlog("[HOWDY]", 0, syslog.LOG_AUTH)

	user = pamh.get_user()
	syslog.syslog(syslog.LOG_INFO, "Attempting facial authentication for user " + user)

	# Light the emitter only for the duration of the check
	start_bridge(user)

	try:
		# Run compare as a python3 subprocess to circumvent python version
		# and import issues. compare.py takes the username as argv[1] and
		# parses no flags.
		env = os.environ.copy()
		env['PAMPY_SCRIPT'] = 'True'
		# Per-user override config (dark_threshold etc.), if the user has one
		try:
			home = pwd.getpwnam(user).pw_dir
			env['HOWDY_USER_CONFIG'] = os.path.join(home, '.config', 'howdy', 'config.ini')
		except KeyError:
			pass
		status = subprocess.call(
			["/usr/bin/python3", HOWDY_DIR + "/compare.py", user], env=env)
	finally:
		# Always extinguish the emitter again
		stop_bridge(user)

	# Status 10 means we couldn't find any face models
	if status == 10:
		if not config.getboolean("core", "suppress_unknown"):
			pamh.conversation(pamh.Message(pamh.PAM_ERROR_MSG, "No face model known"))

		syslog.syslog(syslog.LOG_NOTICE, "Failure, no face model known")
		syslog.closelog()
		return pamh.PAM_USER_UNKNOWN

	# Status 14 means the face model exists but could not be read/parsed
	elif status == 14:
		if not config.getboolean("core", "suppress_unknown"):
			pamh.conversation(pamh.Message(pamh.PAM_ERROR_MSG, "Corrupt face model, please run: sudo howdy add"))

		syslog.syslog(syslog.LOG_ERR, "Failure, corrupt face model for user " + user)
		syslog.closelog()
		return pamh.PAM_SYSTEM_ERR

	# Status 11 means we exceeded the maximum retry count
	elif status == 11:
		pamh.conversation(pamh.Message(pamh.PAM_ERROR_MSG, "Face detection timeout reached"))
		syslog.syslog(syslog.LOG_INFO, "Failure, timeout reached")
		syslog.closelog()
		return pamh.PAM_AUTH_ERR

	# Status 12 means we aborted
	elif status == 12:
		syslog.syslog(syslog.LOG_INFO, "Failure, general abort")
		syslog.closelog()
		return pamh.PAM_AUTH_ERR

	# Status 13 means the image was too dark
	elif status == 13:
		syslog.syslog(syslog.LOG_INFO, "Failure, image too dark")
		syslog.closelog()
		pamh.conversation(pamh.Message(pamh.PAM_ERROR_MSG, "Face detection image too dark"))
		return pamh.PAM_AUTH_ERR
	# Status 0 is a successful exit
	elif status == 0:
		# Show the success message if it isn't suppressed
		if not config.getboolean("core", "no_confirmation"):
			pamh.conversation(pamh.Message(pamh.PAM_TEXT_INFO, "Identified face as " + user))

		syslog.syslog(syslog.LOG_INFO, "Login approved")
		syslog.closelog()
		return pamh.PAM_SUCCESS

	# Otherwise, we can't describe what happened but it wasn't successful
	pamh.conversation(pamh.Message(pamh.PAM_ERROR_MSG, "Unknown error: " + str(status)))
	syslog.syslog(syslog.LOG_INFO, "Failure, unknown error " + str(status))
	syslog.closelog()
	return pamh.PAM_SYSTEM_ERR


def pam_sm_authenticate(pamh, flags, args):
	"""Called by PAM when the user wants to authenticate, in sudo for example"""
	return doAuth(pamh)


def pam_sm_open_session(pamh, flags, args):
	"""No separate face scan on session open; the auth stack already gated it.
	(Avoids running the camera twice per sudo.)"""
	return pamh.PAM_SUCCESS


def pam_sm_close_session(pamh, flags, argv):
	"""We don't need to clean anything up at the end of a session"""
	return pamh.PAM_SUCCESS


def pam_sm_setcred(pamh, flags, argv):
	"""We don't need to set any credentials, so returns success"""
	return pamh.PAM_SUCCESS
