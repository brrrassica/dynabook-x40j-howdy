/*
 * chicony-ir-toggle.c - control the IR emitters of Windows Hello enabled
 * (Chicony) IR cameras under Linux.
 *
 * Vendored from https://github.com/PetePriority/chicony-ir-toggle
 * (commit used as of 2026-12, MIT license, see LICENSE).
 *
 * Sending a single UVC extension-unit control query enables/disables the
 * emitter on the Chicony cameras it was written for (Lenovo Thinkpad
 * T490s / X1 Yoga gen4 / Yoga S740 ...). See boltgolt/howdy#269 for the
 * background.
 *
 * NOTE (dynabook PORTEGE X40-J): the IR camera here (Chicony 04f2:b6f0,
 * "Face Authentic") declares extension unit 0x0e with GUID
 * {0f3f95dc-2632-4c4e-92c9-a04782f43bc8}, but its control bitmap only has
 * a set-only control 3 and a get-only control 5 - selector 0x0e is NOT a
 * valid control on this unit. The working unit/selector/payload on this
 * hardware was found with emitter/ir-toggle-usb.c (raw-usbfs probe) and
 * is driven by emitter/msxu-faceauth.c; this tool is kept as the
 * known-good baseline.
 *
 * Build: gcc chicony-ir-toggle.c -o chicony-ir-toggle
 * Usage: chicony-ir-toggle [-d DEVICE] <on|off>
 *   (default DEVICE is /dev/video2 - exactly this laptop's IR node)
 *
 * The UVCIOC_CTRL_QUERY ioctl requires superuser privileges.
 */
#include <sys/types.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <errno.h>
#include <unistd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <linux/videodev2.h>
#include <linux/uvcvideo.h>
#include <linux/usb/video.h>

#include <sys/ioctl.h>

const char* usage = "Usage: %s [-d DEVICE] <on|off>\n";

int main(int argc, char *argv[]) {
    const char * device = "/dev/video2";
    int opt;
    while ((opt = getopt(argc, argv, "d:")) != -1) {
        switch(opt) {
            case 'd':
                device = optarg;
            break;
            case '?':
                fprintf(stderr, usage, argv[0]);
                exit(-1);
        }
    }

    if (optind + 1 > argc) {
        /* need at least one argument */
        fprintf(stderr, usage, argv[0]);
        exit(-1);
    }

    __u8 setbuffer[256] = {};
    if (strcmp(argv[optind], "on") == 0) {
        setbuffer[0] = 0x02;
        setbuffer[1] = 0x19;
    }

    struct uvc_xu_control_query set_query = {
        .unit = 0x0e,
        .selector = 0x0e,
        .query = UVC_SET_CUR,
        .size = 2,
        .data = (__u8*)&setbuffer,
    };

    int result = 0;
    int fd = open(device, O_WRONLY);

    result = ioctl(fd, UVCIOC_CTRL_QUERY, &set_query);
    if (result < 0) {
        printf("Error code: %d, errno: %d, error: %s\n", result, errno, strerror(errno));
        switch(errno) {
           case ENOMEM:
                printf("Not enough memory to perform the operation.\n");
                break;
           case EPERM:
                printf("Insufficient privileges (super user privileges are required).\n");
                break;
           case EINVAL:
                printf("No such UVC control.\n");
                break;
           case EOVERFLOW:
                printf("The requested offset and size would overflow the UVC control.\n");
                break;
           case EEXIST:
                printf("Mapping already exists.\n");
                break;
           case ENOENT:
                printf("The control is not mapped in the driver; run as root\n");
                printf("(root maps it via UVCIOC_CTRL_ADD) or try a different\n");
                printf("unit/selector - see emitter/ir-toggle-usb.c\n");
                printf("(raw-usbfs probe) and emitter/msxu-faceauth.c.\n");
                break;
        }
        return -1;
    }

    close(fd);
    return 0;
}
