# How it works

Technical background for [dynabook-x40j-howdy](index.html). The
user-facing docs live on the [front page](index.html); this page is
the deep dive.

## The camera

The X40-J has one composite USB camera (Chicony **04f2:b6f0**) exposing
two UVC interfaces and four V4L2 nodes, all driven by plain
**`uvcvideo`**:

| USB interface | Nodes | Role | Formats |
|---|---|---|---|
| 0 | `/dev/video0` (+ video1) | user-facing RGB | MJPG + YUYV, up to 1280x720@30 |
| 2 | `/dev/video2` (+ video3) | **IR camera (Windows Hello)** | **GREY 8-bit, 640x360@15fps only** |

Consequences: **no IPU3 raw path, no libcamera, no v4l2loopback, no
ffmpeg repacking, no kernel patches.** Howdy's OpenCV capture reads
`/dev/video2` directly, and the camera is on-demand for free — a UVC
device only streams while a file descriptor holds it.

## The problem: the flood emitter is dark by default

Streaming `/dev/video2` works immediately, but every frame is a
constant ~16/255 — the 940 nm flood illuminator is never powered.
Face recognition is impossible on those frames.

## Routes that fail (and why)

The IR VideoControl interface (bInterfaceNumber 2) declares three
extension units. Unit 14's GUID
`{0f3f95dc-2632-4c4e-92c9-a04782f43bc8}` is **Microsoft's camera
extension unit** (MSXU) — the XU Windows Hello drives.

1. **Raw usbfs** (`USBDEVFS_CONTROL`): while `uvcvideo` claims the
   interface, the kernel refuses class requests to it with EBUSY;
   after a sysfs unbind, this firmware STALLs (EPIPE) GET_LEN/GET_INFO/
   SET_CUR on every descriptor-declared selector. Dead end.
2. **`UVCIOC_CTRL_QUERY` on declared selectors**: fails with ENOENT
   even as root. Kernel mechanism (checked against `uvc_ctrl.c`):
   `uvc_xu_ctrl_query` runs delayed XU init via
   `uvc_ctrl_fill_xu_info`, which issues GET_LEN + GET_INFO; on this
   firmware those stall, init fails, and the error surfaces as ENOENT.
3. **chicony-ir-toggle** (Lenovo tool): its hardcoded selector doesn't
   exist on this camera.

## The solution: MSXU face-authentication mode

Selector 6 is **absent from bmControls** — the kernel never tries to
initialize it, so `UVCIOC_CTRL_QUERY` reaches the firmware directly
and works (root required):

```
unit 14, selector 6, 9 bytes:  01 03 <mode> 00 00 00 00 00 00
  byte 0: version (1)
  byte 1: supported modes bitmask (0x03)
  byte 2: current mode: 1 = plain IR stream, 2 = authentication
```

This matches the reference implementations: OpenHello
(`openhelloproject/openhello`) and Microsoft's "Extensions to USB
Video Class 1.5" spec. **The flood emitter strobes only in (or after)
mode 2** — the same alternating lit/dark pattern Windows Hello uses.

- Strobe pattern (LED-confirmed): dark ~18/255, lit ~38–46/255 with
  peaks at 235 (~2.2:1), alternating every other frame at ~7.5
  flashes/s. A truly unlit stream is flat ~16–18.
- The state survives USB autosuspend and uvcvideo unbind/rebind.
- Quirk: once strobing has been engaged, byte 2 doesn't reliably gate
  it any more — so the helper *verifies by capture* and falls back to
  a brief interface rebind + re-apply when the camera boots dark.

## The authentication pipeline

```
─────  per sudo / lock-screen authentication  ──────────────────────────

┌───────────────┐  PAM: sudo / omarchy-lock-password
│ sudo (or lock)│────────────────────────────────────────────┐
└───────────────┘                                            ▼
                                     howdy/pam.py (pam_python3.so)
                                       │ on:  sudo -n howdy-camera-ir-setup.sh on
                                       │      (NOPASSWD rule, one script only)
                                       ▼
                          MSXU face-auth mode (unit 14 sel 6),
                          capture-verified strobing
                                       │
                                       ▼
┌──────────────┐  plain UVC   ┌──────────────┐  OpenCV   ┌────────────┐
│ Chicony IR   │─────────────▶│ /dev/video2  │──────────▶│ compare.py │
│ "Face        │  GREY 8-bit  │ (uvcvideo)   │  YuNet +  │ (Howdy)    │
│  Authentic"  │  640x360@15  │              │  dlib     └─────┬──────┘
└──────────────┘              └──────────────┘                 │ match?
                                       ▲                       ▼
                                       │ strobing lit/dark frames
                                       └────────────────────────┘
```

1. PAM invokes Howdy's `pam.py` (`auth sufficient pam_python3.so ...`).
2. `pam.py` runs the root helper with `on` — MSXU mode set +
   capture-verified strobing (rebind fallback), then ~0.5 s settle.
3. `compare.py` opens `/dev/video2` directly and matches the live
   stream against the enrolled models (YuNet DNN face detection —
   dlib's HOG never fires on IR frames).
4. `pam.py` runs the helper with `off`; the camera stops streaming the
   moment compare.py exits, and the emitter only fires while
   streaming anyway.
5. Success → authenticated. Failure → password fallback.

The sudoers `NOPASSWD` rule is limited to exactly the one helper
script; the PAM line is `sufficient`, so password fallback is
structurally preserved.

## Differences from surface-howdy (the UX baseline)

| surface-howdy | dynabook-x40j-howdy |
|---|---|
| ov7251 CSI-2 sensor, IPU3 raw path (media-ctl, Y10→GREY unpack) | plain UVC GREY device |
| v4l2loopback + ffmpeg + FIFO pipeline, user systemd unit | none — Howdy reads the device directly |
| patched ov7251 kernel module (STROBE pad) | none — MSXU face-auth control (uvcvideo ioctl) |
| root helper enables media graph + strobe | root helper sets MSXU mode + capture-verify |
| kernel patches to rebuild after every kernel update | none |

Everything else (pam.py lifecycle, sudoers NOPASSWD scope, enroll
wrapper, YuNet, per-user config, PAM backups, lock-screen wiring,
uninstall restore) is carried over from surface-howdy as-is.

## References

- [OpenHello msxu.py](https://github.com/openhelloproject/openhello/blob/main/src/openhello/backends/face/ir/msxu.py) — same XU, selector 6, 9-byte control
- [Microsoft Extensions to USB Video Class 1.5](https://learn.microsoft.com/en-us/windows-hardware/drivers/stream/uvc-extensions-1-5)
- [chicony-ir-toggle](https://github.com/PetePriority/chicony-ir-toggle) (MIT)
- [linux-enable-ir-emitter](https://github.com/EmixamPP/linux-enable-ir-emitter) (MIT)
- [howdy#269](https://github.com/boltgolt/howdy/issues/269) — the same
  dark-emitter issue class on Lenovo Chicony cameras
- Face detection: YuNet (`opencv_zoo` `face_detection_yunet_2023mar.onnx`)
- [howdy](https://github.com/boltgolt/howdy) + [ArchWiki Howdy](https://wiki.archlinux.org/title/Howdy)
