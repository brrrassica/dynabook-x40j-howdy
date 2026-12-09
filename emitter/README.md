# emitter/

Tools that drive the IR flood emitter of the Chicony 04f2:b6f0
"Face Authentic" camera (see `../research/README.md` for the full
hardware analysis).

- **ir-toggle-usb.c** — the tool this repo actually uses: raw UVC class
  requests (GET_LEN / GET_INFO / SET_CUR) through usbfs, targeting only
  the extension-unit controls the USB descriptor declares settable
  (unit 14 selector 3, unit 10 selector 5). No uvcvideo mapping state,
  no dependencies beyond libc, root required.

- **chicony-ir-toggle.c** — vendored upstream
  (https://github.com/PetePriority/chicony-ir-toggle, MIT) as the
  known-good baseline for Lenovo Chicony cameras. Its hardcoded
  unit/selector (0x0e/0x0e) does not match this camera's descriptors,
  and its `UVCIOC_CTRL_QUERY` route needs a root-only, sticky mapping
  in uvcvideo first. Kept for reference and diffing.

Neither is built by hand; `install.sh` compiles both into
`/usr/local/bin`. The production path is:

    /usr/local/bin/howdy-camera-ir-setup.sh on|off|probe
      (which shells out to ir-toggle-usb)
