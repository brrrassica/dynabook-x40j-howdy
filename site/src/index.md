# dynabook-x40j-howdy

Passwordless `sudo` — and lock-screen unlock — via **facial recognition**
on the Dynabook PORTEGE X40-J, using its built-in Windows Hello IR
camera, on Omarchy/Arch.

- Look at the screen, run `sudo`, and you're in. No password prompt.
- The IR camera + flood emitter run **only during the check** — nothing
  streams, lights or runs in the background between authentications.
- **Password fallback is always preserved.** If the face check fails,
  times out or the camera is unavailable, you get the normal password
  prompt. The PAM line is `sufficient`: removing or reordering it can
  never lock you out. Backups of every modified file are kept.
- **Fingerprint takes precedence** when `pam_fprintd` is installed
  (e.g. via [dynabook-x40j-fprintd](https://github.com/brrrassica/dynabook-x40j-fprintd)):
  the reader gets a 5-second window, and the IR camera only engages
  after it expires without a match.
- The RGB camera stays fully free for video calls etc. — authentication
  only ever touches the IR node (`/dev/video2`).

## Requirements

- Omarchy/Arch (uses the `omarchy` AUR helper)
- AUR: `howdy`, `pam-python-git`, `python-dlib` (installed for you)
- repo packages: `python-opencv`, `v4l-utils`, `gcc` (installed for you)
- no v4l2loopback, no ffmpeg, no kernel patches

## Install

```bash
git clone https://github.com/brrrassica/dynabook-x40j-howdy.git
cd dynabook-x40j-howdy
sudo ./install.sh
sudo howdy-enroll          # look at the camera; repeat 2–3x, vary distance
sudo -k && sudo -v         # test it: your face should unlock sudo
```

`install.sh` does the rest: installs the packages, wires PAM for sudo +
the Omarchy lock screen, points Howdy at the IR camera, verifies the IR
emitter strobing (with an automatic recovery if the camera booted into
its dark state), and keeps a backup of every file it touches.

`howdy-enroll` is a wrapper around `sudo howdy add` — use it instead of
plain `howdy add` (plain enrollment races with the emitter lifecycle
and captures black frames).

## Everyday use

Nothing to do. `sudo` just works while your face is visible; repeat
`sudo` calls within the 5-minute timestamp window don't even touch the
camera. The Omarchy lock screen (system → lock) also offers the face
check before falling back to the password.

### Authentication flow

This project is one half of the X40-J biometric setup; its counterpart
is [dynabook-x40j-fprintd](https://github.com/brrrassica/dynabook-x40j-fprintd)
(the Synaptics SecurePad fingerprint reader). When both are installed,
`install.sh` wires a combined PAM stack into `/etc/pam.d/sudo` and
`/etc/pam.d/omarchy-lock-password`:

```text
auth  sufficient  pam_fprintd.so max-tries=1 timeout=5     ← fingerprint
auth  sufficient  pam_python3.so /usr/lib/security/howdy/pam.py  ← face
auth  include     system-auth / pam_unix                  ← password
```

The decided flow, end to end:

```text
1. fingerprint   reader gets a 5 s window (max-tries=1)
                 ├─ touch within 5 s → authenticated, camera never engages
                 └─ window expires without a match → fall through
2. IR face check  emitter strobes on, camera streams only while scanning
                 ├─ face matched → authenticated
                 └─ no match / timeout / no camera → fall through
3. password      always available as the last resort
```

- The first `sufficient` success wins; everything after it is skipped.
- The camera + emitter **never** run while the fingerprint window is
  open — verified: zero camera-helper events when a finger is placed.
- Without the fprintd project installed (`pam_fprintd.so` absent) step 1
  is simply not wired, and the flow starts at the face check.
- The fprintd installer inserts/normalizes the same fingerprint line,
  so re-running either installer converges on this same stack.

## Tuning

**Per-user settings** live in `~/.config/howdy/config.ini` — no root
needed; they apply to *your* face checks only (sudo + lock screen). The
installer drops a starter file:

```ini
[video]
dark_threshold = 85   # % of fully-black pixels a frame may have
# certainty = 7.0     # matching strictness (lower = stricter)
# timeout = 10        # seconds to scan before password fallback
```

System-wide settings remain in `/etc/howdy/config.ini`
(`sudo howdy config`). Useful:

```bash
sudo howdy-enroll       # add another model (different distance/light)
sudo howdy test         # live preview window — use this to tune
sudo howdy list         # enrolled models
journalctl -t "[HOWDY]" # auth log
```

## Troubleshooting

- **Face check never starts / password asked instantly** — is the PAM
  line present? `grep howdy /etc/pam.d/sudo`. If an Omarchy update
  rewrote the PAM file, re-run `sudo ./install.sh`.
- **Check runs but always fails** — verify the emitter and see a live
  preview:
  ```bash
  sudo scripts/camera-test.sh probe    # MSXU state + capture check
  sudo scripts/camera-test.sh ir       # strobe proof, saves a PNG
  sudo howdy test                      # what Howdy actually sees
  ```
  Then re-enroll if the preview looks dark (`sudo howdy-enroll`).
- **Locked out of testing / want to undo just PAM** — restore a backup:
  ```bash
  sudo cp -a /etc/pam.d/sudo.bak.* /etc/pam.d/sudo
  ```
- **Full uninstall**:
  ```bash
  sudo ./uninstall.sh    # restores all backups, removes helper + configs
  ```

## Related projects: the rest of the X40-J biometric stack

This repo is one of three that together turn the Dynabook Portégé
X40-J into a fully biometric Linux laptop:

- [dynabook-x40j-fprintd](https://github.com/brrrassica/dynabook-x40j-fprintd)
  — the **Synaptics SecurePad fingerprint reader** (`06cb:00d4`),
  which needs a forked `libfprint`/`fprintd` to work at all. It takes
  precedence in the auth flow: a touch within its 5-second window
  authenticates instantly and this camera never engages. Both
  installers wire and normalize the same combined stack, so you can
  run them in any order (or re-run either after an Omarchy update).
  Installing only this project gives face → password as before.
- [vpasskey-btw](https://github.com/brrrassica/vpasskey-btw) — a
  **TPM-backed virtual FIDO2 passkey** for the browser: every WebAuthn
  prompt is approved by a fingerprint scan (via `fprintd`) or a face
  check (via the polkit stack that `pam_fprintd`/howdy feed). It needs
  exactly what the other two repos provide: a working sensor behind
  `fprintd` and `pam_fprintd.so` in the polkit stack.
