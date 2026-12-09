# Research: IR camera on the Dynabook PORTEGE X40-J (this machine)

Goal: make the built-in Windows Hello IR camera usable for Howdy face
authentication (sudo + lock screen) on Linux, following the UX of
`~/projects/surface-howdy`. This file is the collected findings;
`probe-output.txt` holds the raw evidence captured on this machine.

Machine: Dynabook PORTEGE X40-J, model PPH11A-09J002, Omarchy 4.5 (Arch),
kernel 7.3.6-era (`uname -r` per dmesg naming in v4l2 driver version).

## 1. Hardware anatomy (verified on this machine)

A single composite USB camera, vendor Chicony Electronics, id
**04f2:b6f0**, serial 0001, on `usb-0000:00:14.0-6` (xHCI). It exposes
two UVC interfaces and four V4L2 nodes, all driven by the **plain
`uvcvideo`** driver:

| USB interface | Name (Card type) | Nodes | Role | Formats |
|---|---|---|---|---|
| 0 | `Web Camera - HD: Web Camera - H` | /dev/video0 (+ video1 metadata) | user-facing RGB | MJPG + YUYV, up to 1280x720@30 |
| 2 | `Web Camera - HD: Face Authentic` | /dev/video2 (+ video3 metadata) | **IR camera (Windows Hello)** | **GREY 8-bit, 640x360@15fps only** |

Key consequences (the *big* simplification vs. the Surface):

- **No IPU3/CSI-2 path, no libcamera dependency, no kernel patches, no
  v4l2loopback bridge, no ffmpeg repacking.** Howdy's OpenCV capture
  backend reads `/dev/video2` (GREY) directly. The whole surface-howdy
  bridge layer (setup helper enabling the IPU3 raw path, producer →
  unpacker → ffmpeg → loopback, user systemd unit) collapses to "point
  `device_path` at /dev/video2".
- The camera is *on-demand for free*: a UVC device only streams while a
  file descriptor holds it in streaming state. Howdy opens it per face
  check and closes it right after, so the camera is idle between auths
  exactly like the surface-howdy bridge lifecycle, with zero glue.
- Device permissions: the nodes are `root:video 660` **with a logind
  uaccess ACL** granting the active desktop user rw (verified with
  getfacl), so user-level testing works without adding group membership
  (the installer adds `video` anyway for robustness).

## 2. The one real problem: the IR flood emitter is dark by default

Streaming `/dev/video2` works immediately, but every frame is a
**constant ~16/255** (measured: mean 16.0, min 16, max 17, zero
variance across frames). That is the classic Windows Hello IR camera
behavior on this class of hardware: the sensor streams fine, but the
**940 nm flood illuminator is never powered by the kernel** — Windows
drives it through a vendor extension-unit control that Linux doesn't
touch. (Same issue class as Lenovo Chicony cameras, see
boltgolt/howdy#269.)

Face recognition is impossible on those frames: Howdy's compare.py
would classify every frame as "too dark" and fall back to the password.

### 2.1 What the USB descriptor tells us (from `lsusb -v -d 04f2:b6f0`)

The IR VideoControl interface is **bInterfaceNumber 2**. It declares
three extension units:

| Unit ID | GUID | Controls (from bmControls bitmap) |
|---|---|---|
| 11 | `{45b5da73-23c1-4a3d-a368-610f078c4397}` | none |
| 10 | `{1229a78c-47b4-4094-b0ce-db07386fb938}` (same GUID as the RGB camera's unit 4) | control 5 (get+set), control 6 (get-only) |
| **14 (0x0e)** | `{0f3f95dc-2632-4c4e-92c9-a04782f43bc8}` | **control 3 (SET-only)**, control 5 (get-only) |

The set-only control 3 on unit 14 is the prime suspect for the emitter
toggle: "set-only" strongly suggests it is a write-only firmware
command (illumination on/off), which cannot be meaningfully *read*.

### 2.2 Tool landscape

1. **`chicony-ir-toggle`** (PetePriority, MIT, ~60 lines C):
   sends a single `UVCIOC_CTRL_QUERY` (unit `0x0e`, selector `0x0e`,
   2-byte payload `02 19` = on / `00 00` = off) on `/dev/video2`.
   Confirmed devices are Lenovo T490s / X1 Yoga gen4 / Yoga S740.
   **Caveat for this laptop:** its hardcoded selector `0x0e` does not
   match the descriptor above (unit 14's only settable control is
   selector 3). Vendored as `emitter/chicony-ir-toggle.c` for
   reference; likely a no-op here (unit exists, control doesn't).
   - The `UVCIOC_CTRL_QUERY` route additionally needs the control
     *mapped* in uvcvideo first (`UVCIOC_CTRL_ADD`, root-only, sticky —
     a wrong size guess wedges the mapping until the module reloads).
     Verified live: as the desktop user the query returns **ENOENT**
     ("control not mapped").

2. **`linux-enable-ir-emitter`** (EmixamPP, MIT, actively maintained,
   AUR package): the general solution. It brute-force-explores every
   UVC control (unit × selector × byte values) while a stream analyzer
   auto-detects when frames light up, then saves the working control to
   `~/.config/linux-enable-ir-emitter.toml` and offers:
   - `linux-enable-ir-emitter run` — apply the saved control
   - `setup-howdy` — wires itself before Howdy in all PAM files
   This is the **documented fallback** if our targeted probe fails.
   It warns that firmware corruption is possible while writing random
   control values (hence its interactive confirmations).

3. **Our targeted probe** (`emitter/ir-toggle-usb.c` +
   `scripts/camera-test.sh emitter-probe`, this repo): a deterministic,
   no-dependency middle path. It sends raw UVC class requests
   (GET_LEN / GET_INFO / SET_CUR) **through usbfs**
   (`USBDEVFS_CONTROL`) directly to the composite device — bypassing
   the uvcvideo mapping problem entirely — but only touches controls
   that the descriptor actually declares settable, in descriptor order,
   with a small payload set (chicony magic `02 19` first). Each
   attempt is validated the same way linux-enable-ir-emitter does it:
   capture GREY frames and measure brightness; a lit scene is >100/255,
   the unlit baseline is a flat 16. The winning control is saved to
   `/etc/howdy-camera-ir-emitter.conf` and reused for fast on/off.

   Raw usbfs works while uvcvideo holds the interface (control
   transfers do not conflict with a claimed interface), requires only
   root, and leaves no sticky driver state behind.

### 2.3 Candidate control/payload matrix (what the probe tests)

- unit 14, selector 3 (set-only): payloads `0219`, `0101`, `0100`,
  `0200`, `0001` (zero-padded to GET_LEN size)
- unit 10, selector 5 (get+set): same payloads
- skipped: get-only selectors (14/5, 10/6) and the control-less unit 11
- "off" = zero payload of the same size on the discovered control

Discovery result is cached in `/etc/howdy-camera-ir-emitter.conf`
(UNIT / SELECTOR / PAYLOAD_ON); delete the file to re-probe, or run
`sudo howdy-camera-ir-setup.sh probe` / `sudo scripts/camera-test.sh
emitter-probe`.

**Status: discovery not yet executed on this machine** — the USB class
requests are root-only and need one interactive `sudo` run:

```bash
sudo ./scripts/camera-test.sh emitter-probe   # one-time (~30 s)
sudo ./scripts/camera-test.sh ir              # end-to-end on/off proof
```

If that fails, the fallback is:
```bash
omarchy pkg aur add linux-enable-ir-emitter   # or the release tarball
sudo linux-enable-ir-emitter configure        # interactive
# then either use its `run` inside howdy-camera-ir-setup.sh, or skip our
# helper and let `sudo linux-enable-ir-emitter setup-howdy` wire PAM.
```

## 3. How the final auth pipeline works (this repo)

```
┌───────────────┐  PAM: sudo / omarchy-lock-password
│ sudo (or lock)│────────────────────────────────────────────┐
└───────────────┘                                            ▼
                                     howdy/pam.py (pam_python3.so)
                                       │ on:  sudo -n howdy-camera-ir-setup.sh on
                                       │      (NOPASSWD rule, one script only)
                                       ▼
                              IR flood emitter lit (unit 14/10 XU control)
                                       │
                                       ▼
┌──────────────┐  plain UVC   ┌──────────────┐  OpenCV   ┌────────────┐
│ Chicony IR   │─────────────▶│ /dev/video2  │──────────▶│ compare.py │
│ "Face        │  GREY 8-bit  │ (uvcvideo)   │  YuNet +  │ (Howdy)    │
│  Authentic"  │  640x360@15  │              │  dlib     └─────┬──────┘
└──────────────┘              └──────────────┘                 │
                                       ▲                       │ match?
                                       │ off: emitter dark again ◀─┘
```

- No loopback device: `device_path = /dev/video2` in Howdy config.
- Camera on-demand for free; emitter on/off through the root helper.
- PAM line is `auth sufficient`, so password fallback is always
  preserved — removing/reordering it can never lock you out.
- Same per-user override (`~/.config/howdy/config.ini`), same YuNet
  detector strategy, same `howdy-enroll` wrapper, same PAM wiring and
  backups as surface-howdy.

## 4. Differences from surface-howdy (implementation delta)

| surface-howdy | dynabook-x40j-howdy |
|---|---|
| ov7251 CSI-2 sensor, IPU3 raw path (`media-ctl`, Y10→GREY unpack) | plain UVC GREY device |
| v4l2loopback + ffmpeg + FIFO pipeline, user systemd unit | none — Howdy reads the device directly |
| patched ov7251 kernel module (STROBE pad) | none — vendor XU control via usbfs |
| root helper enables media graph + strobe | root helper toggles the emitter control |
| warm-up ~3 s per auth | warm-up ~0.5 s per auth |
| kernel patches to rebuild after every kernel update | none |

Everything else (pam.py lifecycle, status codes, sudoers NOPASSWD
scope, enroll wrapper, YuNet, per-user config, PAM file backups,
lock-screen wiring, uninstall restore) is carried over as-is.

## 5. Resources

- Vendor tool: https://github.com/PetePriority/chicony-ir-toggle (MIT)
- General tool: https://github.com/EmixamPP/linux-enable-ir-emitter (MIT)
- Background thread: https://github.com/boltgolt/howdy/issues/269
- Howdy: https://github.com/boltgolt/howdy and the ArchWiki page
  https://wiki.archlinux.org/title/Howdy
- YuNet detector model: opencv_zoo `face_detection_yunet_2023mar.onnx`
- Reference implementation (UX baseline): `~/projects/surface-howdy`
- On-machine evidence: `probe-output.txt` in this directory
