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
| **14 (0x0e)** | `{0f3f95dc-2632-4c4e-92c9-a04782f43bc8}` | declared: control 3 (SET-only), control 5 (get-only); **selector 6 works although undeclared** |

Unit 14's GUID is Microsoft's **camera extension unit** ("IR Microsoft
Extended Controls Unit" in the iFunction string) — the same XU Windows
Hello drives, documented in "Microsoft Extensions to USB Video Class
1.5" (`MS_CAMERA_CONTROL_XU`). Unit 14 also declares an input-terminal
style ROI control (CT-22) on terminal 9, which uvcvideo initializes
successfully — proof that interface 2 answers class requests in
principle.

### 2.2 The routes that fail (measured, with kernel-source explanation)

1. **`chicony-ir-toggle`** (PetePriority, MIT): hardcoded selector
   `0x0e` does not exist on this camera. Vendored as
   `emitter/chicony-ir-toggle.c` for reference only.
2. **Raw usbfs** (`USBDEVFS_CONTROL`, `emitter/ir-toggle-usb.c`):
   while `uvcvideo` claims interface 2, the kernel refuses class
   requests aimed at it with **EBUSY** (`check_ctrlrecip`); after a
   sysfs unbind, the firmware **STALLs (EPIPE)** `GET_INFO`/`GET_LEN`/
   `SET_CUR` on every descriptor-declared selector (unit 14 sel 3/5,
   unit 10 sel 1/2) at every length 1–32. Dead end on this firmware.
3. **`UVCIOC_CTRL_QUERY` on the declared selectors**: fails with
   **ENOENT** even as root. Kernel mechanism (checked against
   torvalds/master `uvc_ctrl.c`): `uvc_xu_ctrl_query` runs delayed XU
   init via `uvc_ctrl_fill_xu_info`, which issues `GET_LEN` +
   `GET_INFO`; on this firmware those stall, the init fails, and the
   error is masked as ENOENT. `UVCIOC_CTRL_MAP` (deprecated `_IOWR
   'u' 0x20` on this kernel) dies the same way. So *declared* XU
   controls are structurally unreachable through uvcvideo here.
4. **`linux-enable-ir-emitter`** (EmixamPP): its brute-force strategy
   would cover selector 6 in principle, but the targeted tool below
   makes it unnecessary on this machine.

### 2.3 The solution: MSXU face-authentication mode (selector 6)

Selector 6 is **absent from bmControls** — the kernel never tries to
initialize it, so `UVCIOC_CTRL_QUERY` reaches the firmware directly
and works (root required):

```
unit 14, selector 6, 9 bytes:  01 03 <mode> 00 00 00 00 00 00
  byte 0: version (1)
  byte 1: supported modes bitmask (0x03 = plain IR + authentication)
  byte 2: current mode: 1 = plain IR stream, 2 = authentication
```

This matches the reference implementations: OpenHello
(`openhelloproject/openhello`, `src/openhello/backends/face/ir/msxu.py`
— selector 6, 9 bytes, mode 2 = authentication) and the Microsoft XU
spec. **The IR flood emitter strobes only in (or after) mode 2.**
Linux never selects it, which is why the stream was flat ambient IR.

- `emitter/msxu-faceauth.c` implements get/set/on/off via
  `UVCIOC_CTRL_QUERY` on `/dev/video2`.
- Strobe pattern (LED-confirmed by watching the camera's dim red LED
  during on/off capture bursts): lit and dark frames alternate —
  dark ~18/255 (floor 16), lit ~38–46/255 with peaks at 235
  (~2.2:1). That is exactly the Windows Hello alternating pattern
  OpenHello documents. A truly unlit stream is flat ~16–18.
- The strobing state survives USB autosuspend (`power/control=auto`,
  2000 ms delay) and uvcvideo unbind/rebind cycles.
- Quirk: once strobing has been engaged, byte 2 does not reliably
  gate it any more (mode read back as 1 while the stream still
  strobed). The practical contract is therefore "verify by capture",
  which is what the root helper does — including a fallback that
  unbinds the IR VC interface (`3-6:1.2`), re-applies the mode while
  the interface is unowned, and rebinds (verified to restore strobing).
- What booted the camera into the original flat-dark state is
  unknown (it was dark before any successful SET); the capture-verify
  + rebind fallback covers that state regardless of cause.

Validation metric: `scripts/ir-frame-check.py` — brightest-frame mean
> 25 (lit frames measure 33+, the dark floor is ≤ 18).

## 3. How the final auth pipeline works (this repo)

```
┌───────────────┐  PAM: sudo / omarchy-lock-password
│ sudo (or lock)│────────────────────────────────────────────┐
└───────────────┘                                            ▼
                                     howdy/pam.py (pam_python3.so)
                                       │ on:  sudo -n howdy-camera-ir-setup.sh on
                                       │      (NOPASSWD rule, one script only)
                                       ▼
                              MSXU face-auth mode (unit 14 sel 6) + capture-verified strobe
                                       │
                                       ▼
┌──────────────┐  plain UVC   ┌──────────────┐  OpenCV   ┌────────────┐
│ Chicony IR   │─────────────▶│ /dev/video2  │──────────▶│ compare.py │
│ "Face        │  GREY 8-bit  │ (uvcvideo)   │  YuNet +  │ (Howdy)    │
│  Authentic"  │  640x360@15  │              │  dlib     └─────┬──────┘
└──────────────┘              └──────────────┘                 │
                                       ▲                       │ match?
                                       │ strobing lit/dark frames ◀┘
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
| patched ov7251 kernel module (STROBE pad) | none — MSXU face-auth control (uvcvideo ioctl) |
| root helper enables media graph + strobe | root helper sets MSXU mode + capture-verify |
| warm-up ~3 s per auth | warm-up ~0.5 s per auth |
| kernel patches to rebuild after every kernel update | none |

Everything else (pam.py lifecycle, status codes, sudoers NOPASSWD
scope, enroll wrapper, YuNet, per-user config, PAM file backups,
lock-screen wiring, uninstall restore) is carried over as-is.

## 5. Resources

- OpenHello reference implementation (MSXU selector 6, mode 2):
  https://github.com/openhelloproject/openhello —
  `src/openhello/backends/face/ir/msxu.py`, `docs/HARDWARE.md`
- Microsoft spec: "Microsoft Extensions to USB Video Class 1.5"
  (MS_CAMERA_CONTROL_XU, GUID 0f3f95dc-…)
  https://learn.microsoft.com/en-us/windows-hardware/drivers/stream/uvc-extensions-1-5
- Vendor tool: https://github.com/PetePriority/chicony-ir-toggle (MIT)
- General tool: https://github.com/EmixamPP/linux-enable-ir-emitter (MIT)
- Background thread: https://github.com/boltgolt/howdy/issues/269
- Howdy: https://github.com/boltgolt/howdy and the ArchWiki page
  https://wiki.archlinux.org/title/Howdy
- YuNet detector model: opencv_zoo `face_detection_yunet_2023mar.onnx`
- Reference implementation (UX baseline): `~/projects/surface-howdy`
- On-machine evidence: `probe-output.txt` in this directory
