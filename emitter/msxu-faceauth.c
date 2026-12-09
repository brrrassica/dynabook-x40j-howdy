/*
 * msxu-faceauth.c - drive the face-authentication mode of the Dynabook
 * PORTEGE X40-J IR camera (Chicony 04f2:b6f0 "Face Authentic") through
 * Microsoft's camera extension unit (MSXU).
 *
 * The camera's IR flood emitter only strobes (lit/dark alternating frames)
 * once the host selects face-authentication mode through the Microsoft-XU
 * (GUID {0f3f95dc-2632-4c4e-92c9-a04782f43bc8}). Windows does this for
 * Windows Hello; Linux does not, so the camera streams constant ~16/255
 * ambient frames out of the box.
 *
 * Control layout (unit 14, selector 6, 9 bytes - confirmed on this camera):
 *   byte 0  version (1)
 *   byte 1  supported modes bitmask (0x03 = plain IR + authentication)
 *   byte 2  current mode: 1 = plain IR stream, 2 = authentication (strobing)
 *   bytes 3-8  zero
 * The setting is volatile: it can be lost when the camera powers down
 * (USB reset/suspend edge cases), so callers should verify with a capture
 * and re-apply as needed (the root helper does).
 *
 * Implementation: UVCIOC_CTRL_QUERY on the V4L2 node (root required).
 * Why not usbfs (see ir-toggle-usb.c / research/README.md): usbfs refuses
 * class requests to an interface claimed by uvcvideo (EBUSY), and after
 * unbinding, this firmware stalls GET_INFO/GET_LEN/SET_CUR on the
 * descriptor-declared selectors. The MSXU selector 6 works through
 * uvcvideo directly - no unbind, no node churn, no driver state.
 *
 * Build: gcc msxu-faceauth.c -o msxu-faceauth
 * Usage: msxu-faceauth [-d /dev/video2] <on|off|get>
 *   on   select authentication mode (byte 2 = 2)
 *   off  select plain-stream mode (byte 2 = 1)
 *   get  print the current 9-byte control payload
 */
#include <fcntl.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include <linux/usb/video.h>
#include <linux/uvcvideo.h>

#define MSXU_UNIT 14
#define MSXU_SELECTOR_FACE_AUTH 6
#define MSXU_SIZE 9
#define MODE_PLAIN 1
#define MODE_AUTHENTICATION 2

static const char *usage =
	"Usage: msxu-faceauth [-d /dev/video2] <on|off|get>\n"
	"  Microsoft camera XU (unit 14, selector 6, 9 bytes) of the\n"
	"  Dynabook X40-J IR camera. Requires root (UVCIOC_CTRL_QUERY).\n";

static int query(int fd, __u8 request, unsigned char *buf)
{
	struct uvc_xu_control_query q = {
		.unit = MSXU_UNIT,
		.selector = MSXU_SELECTOR_FACE_AUTH,
		.query = request,
		.size = MSXU_SIZE,
		.data = buf,
	};
	return ioctl(fd, UVCIOC_CTRL_QUERY, &q);
}

int main(int argc, char **argv)
{
	const char *dev = "/dev/video2";
	const char *cmd;
	int opt, fd;

	while ((opt = getopt(argc, argv, "d:")) != -1) {
		switch (opt) {
		case 'd': dev = optarg; break;
		default:
			fprintf(stderr, usage, argv[0]);
			return 1;
		}
	}
	if (optind >= argc) {
		fprintf(stderr, usage, argv[0]);
		return 1;
	}
	cmd = argv[optind];

	unsigned char cur[MSXU_SIZE] = {0}, next[MSXU_SIZE] = {0};
	fd = open(dev, O_RDWR);
	if (fd < 0) {
		perror("open video device");
		return 1;
	}

	if (query(fd, UVC_GET_CUR, cur) < 0) {
		fprintf(stderr, "GET_CUR failed: %s\n", strerror(errno));
		close(fd);
		return 1;
	}

	if (!strcmp(cmd, "get")) {
		printf("cur:");
		for (int i = 0; i < MSXU_SIZE; i++)
			printf(" %02x", cur[i]);
		printf("\n");
	} else if (!strcmp(cmd, "on") || !strcmp(cmd, "off")) {
		memcpy(next, cur, MSXU_SIZE);
		next[2] = !strcmp(cmd, "on") ? MODE_AUTHENTICATION : MODE_PLAIN;
		if (!memcmp(cur, next, MSXU_SIZE)) {
			printf("already mode %u\n", cur[2]);
			close(fd);
			return 0;
		}
		if (query(fd, UVC_SET_CUR, next) < 0) {
			fprintf(stderr, "SET_CUR failed: %s\n", strerror(errno));
			close(fd);
			return 1;
		}
		memset(cur, 0, MSXU_SIZE);
		if (query(fd, UVC_GET_CUR, cur) < 0 || cur[2] != next[2]) {
			fprintf(stderr, "mode did not stick (read %u, wanted %u)\n",
				cur[2], next[2]);
			close(fd);
			return 1;
		}
		printf("mode %u set\n", cur[2]);
	} else {
		fprintf(stderr, "unknown command: %s\n%s", cmd, usage);
		close(fd);
		return 1;
	}

	close(fd);
	return 0;
}
