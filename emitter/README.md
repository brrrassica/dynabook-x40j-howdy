# emitter/

Tools that drive the IR flood emitter of the Chicony 04f2:b6f0
"Face Authentic" camera. The full hardware analysis lives on the
project site's [technical
page](https://brrrassica.github.io/dynabook-x40j-howdy/technical.html)
and in the site source at `../site/src/technical.md`.

The emitter only strobes (lit/dark alternating frames) once the host
selects face-authentication mode through Microsoft's camera extension
unit — the same mechanism Windows Hello uses. Linux never does this,
so out of the box the camera streams flat ~16/255 ambient IR.

- **msxu-faceauth.c** — the production tool. Selects the face-auth
  mode with `UVCIOC_CTRL_QUERY` on `/dev/video2` (root): unit 14,
  selector 6, 9-byte control `01 03 <mode> …` (byte 2: 1 = plain IR,
  2 = authentication/strobing). Verified get+set on this machine,
  including across USB autosuspend. No usbfs, no driver unbind,
  no node churn.

- **ir-toggle-usb.c** — diagnostic only. Raw UVC class requests
  through usbfs (`-l LEN` forces the transfer length; `GET_LEN`
  stalls on the interesting selectors). Documents why the usbfs
  route is a dead end here: EBUSY while uvcvideo claims the
  interface, EPIPE (firmware stall) on all descriptor-declared
  selectors (unit 14 sel 3/5, unit 10 sel 1/2) after unbind.

- **chicony-ir-toggle.c** — vendored upstream
  (https://github.com/PetePriority/chicony-ir-toggle, MIT) as the
  known-good baseline for Lenovo Chicony cameras. Its hardcoded
  unit/selector (0x0e/0x0e) does not match this camera, and its
  `UVCIOC_CTRL_QUERY` route fails with ENOENT here because the
  kernel-side XU init stalls on `GET_INFO`. Kept for reference.

`install.sh` compiles msxu-faceauth into `/usr/local/bin` (the
diagnostic tools stay in the repo tree). The production path is:

    /usr/local/bin/howdy-camera-ir-setup.sh on|off|probe
      (which shells out to msxu-faceauth, then verifies by capturing)
