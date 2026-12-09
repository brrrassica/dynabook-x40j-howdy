# dynabook-x40j-howdy

Passwordless `sudo` via **facial recognition** (Howdy) on the **Dynabook
PORTEGE X40-J** (Chicony 04f2:b6f0 "Web Camera - HD" + "Face Authentic"
Windows Hello camera), Omarchy/Arch. Implementation and UX follow the
companion project `~/projects/surface-howdy` (linux-surface / IPU3);
read its README for the deep background on the bridge lifecycle.

The big difference to the Surface: the X40-J's IR camera is a **plain
UVC GREY device** (`/dev/video2`, 640x360@15, 8-bit greyscale) that
Howdy reads directly. No IPU3 raw path, no v4l2loopback bridge, no
ffmpeg, no user systemd unit, **no kernel patches** — the camera is
on-demand for free (a UVC device only streams while a file descriptor
holds it).

The one hardware quirk that research uncovered: the **940 nm flood
emitter only strobes once the host selects face-authentication mode**
through Microsoft's camera extension unit (MSXU — the same mechanism
Windows Hello uses; Linux never does, so out of the box the camera
streams flat ~16/255 ambient IR). One privileged `UVCIOC_CTRL_QUERY`
on unit 14, selector 6 (an undeclared-but-working 9-byte control) is
what this project adds; everything else is stock Howdy behavior with
surface-howdy's lifecycle. Full story: `research/README.md`.

```
─────  per sudo / lock-screen authentication  ──────────────────────────

┌───────────────┐  PAM: sudo / omarchy-lock-password
│ sudo (or lock)│────────────────────────────────────────────┐
└───────────────┘                                            ▼
                                     howdy/pam.py (pam_python3.so)
                                       │ on:  sudo -n howdy-camera-ir-setup.sh on
                                       │      (NOPASSWD rule, one script only)
                                       ▼
                              IR flood emitter lit (XU control, usbfs)
                                       │
                                       ▼
┌──────────────┐  plain UVC   ┌──────────────┐  OpenCV   ┌────────────┐
│ Chicony IR   │─────────────▶│ /dev/video2  │──────────▶│ compare.py │
│ "Face        │  GREY 8-bit  │ (uvcvideo)   │  YuNet +  │ (Howdy)    │
│  Authentic"  │  640x360@15  │              │  dlib     └─────┬──────┘
└──────────────┘              └──────────────┘                 │ match?
                                       ▲                       ▼
                                       │ off: emitter dark again
                                       └────────────────────────┘
```

## How a `sudo` authentication works

1. PAM invokes Howdy's `pam.py` (`auth sufficient pam_python3.so ...`).
2. `pam.py` runs the root helper with `on` — it selects face-auth mode
   through the MSXU control and capture-verifies the strobe (fallback:
   brief uvcvideo rebind + re-apply), then waits ~0.5 s.
3. `compare.py` opens `/dev/video2` directly (plain UVC — no bridge)
   and matches the live stream against your enrolled models (YuNet
   face detection when available — needed for IR frames).
4. `pam.py` runs the helper with `off` (best-effort plain-stream
   mode); the camera stops streaming the moment compare.py exits, and
   the emitter only fires while streaming anyway — nothing is lit
   between auths.
5. Success → authenticated. Failure → password fallback via `system-auth`.

Subsequent `sudo` calls within the 5-minute timestamp window don't
re-trigger the camera at all.

## Layout

```
emitter/    msxu-faceauth.c       production emitter tool (MSXU control)
            ir-toggle-usb.c       diagnostic usbfs probe for THIS camera
            chicony-ir-toggle.c   vendored upstream tool (MIT, reference)
bridge/     howdy-camera-ir-setup.sh  root helper: on / off / probe
            howdy-enroll.sh       bridge-aware enrollment wrapper
howdy/      pam.py                PAM module (emitter lifecycle)
            compare.py, yunet_detector.py, user-config.example.ini
scripts/    camera-probe.sh       read-only camera-stack inventory
            camera-test.sh        ir / probe / rgb live tests
            ir-frame-check.py     "are the frames illuminated?" validator
research/   README.md             findings, USB descriptor analysis, links
            probe-output.txt      raw evidence from this machine
install.sh / uninstall.sh
```

## Requirements

- Omarchy/Arch with the Omarchy AUR helper (`omarchy pkg aur add`)
- AUR: `howdy`, `pam-python-git`, `python-dlib`
- repo: `python-opencv`, `v4l-utils`, `gcc`
- no v4l2loopback, no gst, no ffmpeg, no kernel patches

Tested on Omarchy 4.5 (Arch), PORTEGE X40-J (PPH11A), Chicony 04f2:b6f0.

## Install

```bash
git clone <this-repo> dynabook-x40j-howdy
cd dynabook-x40j-howdy
sudo ./install.sh          # installs packages, builds the MSXU emitter
                           # tool, capture-verifies the emitter (probe),
                           # wires PAM for sudo + lock screen
sudo howdy-enroll          # enroll your face — emitter-aware wrapper
                           # (plain `sudo howdy add` races with the PAM
                           #   emitter lifecycle and captures black frames)
sudo -k && sudo -v         # test
```

The installer:
- installs the root helper + a sudoers `NOPASSWD` rule for the
  installing user limited to exactly that script, and adds your user to
  the `video` group
- capture-verifies the emitter strobing (with an automatic rebind
  fallback if the camera booted into its dark state)
- installs the patched `pam.py` (backup kept) and the YuNet face
  detector (`yunet.onnx`, downloaded once — dlib's HOG never fires on
  IR frames)
- points Howdy's `device_path` at `/dev/video2` (config backup kept)
- adds the Howdy line to `/etc/pam.d/sudo` **before** `system-auth`
  (face first, password fallback — backup kept), and to
  `/etc/pam.d/omarchy-lock-password` for the lock screen

## Uninstall

```bash
sudo ./uninstall.sh        # restores all backups, removes helper + configs
```

## Lock screen (after sleep)

The Omarchy lock screen (`omarchy-shell lock`) validates against the PAM
service `omarchy-lock-password`. `install.sh` wires the same Howdy line
in there, so waking from sleep and typing-unlock first attempts a face
check (camera + emitter on for the check only, then off) and falls back
to the password.

Notes:
- Omarchy may rewrite `/etc/pam.d/omarchy-lock-password` on updates — if the
  face check disappears after an update, re-run `sudo ./install.sh`.

## Tuning

**Per-user settings** live in `~/.config/howdy/config.ini` — no root needed.
Values override the system config for *your* face checks only (sudo + lock
screen). The installer drops a starter file:

```ini
[video]
dark_threshold = 60   # % of fully-black pixels a frame may have
# certainty = 3.5     # matching strictness (lower = stricter)
# timeout = 6         # seconds to scan before password fallback
```

System-wide settings remain in `/usr/lib/security/howdy/config.ini`
(`sudo howdy config`):

| key | default | notes |
|-----|---------|-------|
| `timeout` | 10 | seconds to scan before falling back to password |
| `certainty` | 7.0 | lower = stricter (IR frames need headroom, see research) |
| `dark_threshold` | 60 | skip frames darker than this % |
| `no_confirmation` | false | set `true` for silent success |

Add more models for different conditions: `sudo howdy-enroll` (repeat).

Useful:
```bash
sudo howdy-enroll                             # bridge-aware face enrollment
sudo howdy test                               # live preview window
sudo howdy list                               # enrolled models
journalctl -t "[HOWDY]"                       # auth log
sudo scripts/camera-probe.sh                  # full camera-stack inventory
sudo scripts/camera-test.sh ir                # end-to-end strobe proof (saves PNG)
sudo scripts/camera-test.sh probe             # MSXU state + capture check
```

## Notes & caveats

- **Password fallback is always preserved.** If the face check fails,
  times out or the emitter discovery is missing, you get the normal
  password prompt. The PAM line is `sufficient`, so removing/reordering
  it can never lock you out of sudo; backups of every modified file are
  kept next to the original.
- **SSH sessions**: `ignore_ssh = true` skips the face check remotely
  (password fallback applies).
- **RGB camera stays fully free** for normal use (video calls etc.) —
  authentication only ever touches the IR node `/dev/video2`.
- **Emitter off between auths**: the flood emitter only fires while
  the camera streams, and no stream exists between checks — the red
  LED stays dark regardless of the stored mode.
- **Status**: hardware probed and verified end-to-end — the emitter
  strobes (LED-confirmed) under the MSXU control; Howdy itself is not
  yet installed on this machine, so the PAM path is wired but
  unexercised until `sudo ./install.sh` + `sudo howdy-enroll`.
- `howdy/pam.py` is a derivative of Howdy (AGPL-3.0-or-later);
  `emitter/chicony-ir-toggle.c` is vendored MIT; the rest of the repo is
  MIT-licensed (see `LICENSE`).

## License

- `howdy/pam.py`: AGPL-3.0-or-later (derived work from [howdy](https://github.com/boltgolt/howdy))
- `emitter/chicony-ir-toggle.c`: MIT (vendored from [chicony-ir-toggle](https://github.com/PetePriority/chicony-ir-toggle))
- everything else: MIT
