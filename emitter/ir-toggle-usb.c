/*
 * ir-toggle-usb.c - DIAGNOSTIC ONLY: send raw USB class requests
 * (GET_LEN / GET_CUR / SET_CUR) through usbfs to the Dynabook PORTEGE
 * X40-J "Face Authentic" camera (Chicony 04f2:b6f0).
 *
 * NOT the production emitter tool - use msxu-faceauth.c. Findings from
 * this tool (see research/README.md for the full story):
 *   - while uvcvideo claims the IR interface, usbfs refuses class
 *     requests to it with EBUSY (kernel check_ctrlrecip)
 *   - after unbinding uvcvideo, this firmware STALLs (EPIPE)
 *     GET_INFO / GET_LEN / SET_CUR on the descriptor-declared
 *     selectors (unit 14 sel 3/5, unit 10 sel 1/2) at every length
 *   - the one selector that works everywhere is unit 14 selector 6 -
 *     undeclared in bmControls - which msxu-faceauth.c reaches
 *     through UVCIOC_CTRL_QUERY without any unbinding
 * The -l option forces the transfer length, needed because GET_LEN
 * stalls on the same selectors.
 *
 * Hardware facts (from `lsusb -v -d 04f2:b6f0`, see research/):
 *   - the IR camera is USB interface 2 of the composite device,
 *     its VideoControl interface is bInterfaceNumber 2
 *   - extension unit 14 (0x0e), GUID {0f3f95dc-2632-4c4e-92c9-a04782f43bc8},
 *     declares a SET-only control 3 and a GET-only control 5
 *   - extension unit 10, GUID {1229a78c-47b4-4094-b0ce-db07386fb938}
 *     (same GUID as the RGB camera's unit 4), declares controls 5 and 6
 *   - extension unit 11 declares no controls
 *
 * Build: gcc ir-toggle-usb.c -o ir-toggle-usb
 *
 * Usage:
 *   ir-toggle-usb -B /dev/bus/usb/003/005 -i 2 -u 14 -s 3 len
 *   ir-toggle-usb -B /dev/bus/usb/003/005 -i 2 -u 14 -s 3 set 0219
 *   ir-toggle-usb -B /dev/bus/usb/003/005 -i 2 -u 14 -s 3 get
 *   ir-toggle-usb -B /dev/bus/usb/003/005 -i 2 -u 14 -s 3 info
 * (payload is hex, padded/truncated to the control's reported size)
 *
 * The usbfs ioctls require superuser privileges.
 */
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include <linux/usbdevice_fs.h>

#define UVC_SET_CUR 0x01
#define UVC_GET_CUR 0x81
#define UVC_GET_LEN 0x85
#define UVC_GET_INFO 0x86

#define RT_SET 0x21 /* host-to-device, class, interface */
#define RT_GET 0xa1 /* device-to-host, class, interface */

static const char *usage =
	"Usage: ir-toggle-usb -B USBDEV -i IRVCIFACE -u UNIT -s SELECTOR <len|get|set HEX|info>\n"
	"  -B  /dev/bus/usb/BBB/DDD device node of the composite camera\n"
	"  -i  bInterfaceNumber of the IR camera's VideoControl interface\n"
	"  -u  extension unit ID (decimal or 0x-prefixed hex)\n"
	"  -s  control selector within the unit\n";

static int xfer(int fd, __u8 rt, __u8 req, __u16 val, __u16 idx,
		unsigned len, unsigned char *data)
{
	struct usbdevfs_ctrltransfer c = {
		.bRequestType = rt,
		.bRequest = req,
		.wValue = val,
		.wIndex = idx,
		.wLength = len,
		.timeout = 1000, /* ms */
		.data = data,
	};
	return ioctl(fd, USBDEVFS_CONTROL, &c);
}

static unsigned char hexval(char c)
{
	if (c >= '0' && c <= '9') return c - '0';
	if (c >= 'a' && c <= 'f') return c - 'a' + 10;
	if (c >= 'A' && c <= 'F') return c - 'A' + 10;
	return 0xff;
}

static int parse_hex(const char *s, unsigned char *out, unsigned max)
{
	size_t n = strlen(s), i;
	if (n % 2)
		return -1;
	if (n / 2 > max)
		return -1;
	for (i = 0; i < n; i += 2) {
		unsigned char hi = hexval(s[i]), lo = hexval(s[i + 1]);
		if (hi == 0xff || lo == 0xff)
			return -1;
		out[i / 2] = (hi << 4) | lo;
	}
	return n / 2;
}

int main(int argc, char **argv)
{
	const char *devnode = "/dev/bus/usb/003/005";
	int iface = 2;
	unsigned unit = 0x0e, selector = 0x03;
	const char *cmd = NULL, *hexarg = NULL;
	unsigned forced_len = 0;
	int opt;

	while ((opt = getopt(argc, argv, "B:i:u:s:l:")) != -1) {
		switch (opt) {
		case 'B': devnode = optarg; break;
		case 'i': iface = atoi(optarg); break;
		case 'u': unit = strtoul(optarg, NULL, 0); break;
		case 's': selector = strtoul(optarg, NULL, 0); break;
		case 'l': forced_len = strtoul(optarg, NULL, 0); break;
		default:
			fprintf(stderr, usage, argv[0]);
			return 1;
		}
	}
	if (optind < argc)
		cmd = argv[optind++];
	if (optind < argc)
		hexarg = argv[optind++];
	if (!cmd) {
		fprintf(stderr, usage, argv[0]);
		return 1;
	}

	int fd = open(devnode, O_RDWR);
	if (fd < 0) {
		perror("open usb device");
		return 1;
	}

	/* wValue  = selector << 8 | 0   (class request to a unit control)
	 * wIndex  = unit << 8 | interface
	 */
	__u16 val = (__u16)(selector << 8);
	__u16 idx = (__u16)((unit << 8) | iface);
	int rc = 0;

	if (!strcmp(cmd, "info")) {
		unsigned char info = 0, lenbuf[2] = {0, 0};
		rc = xfer(fd, RT_GET, UVC_GET_INFO, val, idx, 1, &info);
		if (rc >= 0)
			printf("info: 0x%02x (0x01=get,0x02=set)\n", info);
		else
			printf("GET_INFO failed: %s\n", strerror(errno));
		rc = xfer(fd, RT_GET, UVC_GET_LEN, val, idx, 2, lenbuf);
		if (rc >= 0)
			printf("len: %u\n", lenbuf[0] | (lenbuf[1] << 8));
		else
			printf("GET_LEN failed: %s\n", strerror(errno));
	} else if (!strcmp(cmd, "len")) {
		unsigned char lenbuf[2] = {0, 0};
		rc = xfer(fd, RT_GET, UVC_GET_LEN, val, idx, 2, lenbuf);
		if (rc >= 0)
			printf("%u\n", lenbuf[0] | (lenbuf[1] << 8));
		else {
			printf("GET_LEN failed: %s\n", strerror(errno));
			rc = -1;
		}
	} else if (!strcmp(cmd, "get")) {
		unsigned char buf[256] = {0};
		unsigned char lenbuf[2] = {0, 0};
		unsigned len = 2;
		if (xfer(fd, RT_GET, UVC_GET_LEN, val, idx, 2, lenbuf) >= 0)
			len = lenbuf[0] | (lenbuf[1] << 8);
		rc = xfer(fd, RT_GET, UVC_GET_CUR, val, idx, len, buf);
		if (rc >= 0) {
			printf("cur (%u bytes):", len);
			for (unsigned k = 0; k < len; k++)
				printf(" %02x", buf[k]);
			printf("\n");
		} else {
			printf("GET_CUR failed: %s\n", strerror(errno));
			rc = -1;
		}
	} else if (!strcmp(cmd, "set")) {
		unsigned char buf[256] = {0};
		unsigned len = 2;
		if (forced_len) {
			/* GET_LEN stalls on this firmware for the interesting
			 * selectors - allow forcing the control size. */
			len = forced_len;
		} else {
			unsigned char lenbuf[2] = {0, 0};
			if (xfer(fd, RT_GET, UVC_GET_LEN, val, idx, 2, lenbuf) >= 0)
				len = lenbuf[0] | (lenbuf[1] << 8);
		}
		int n = 0;
		if (hexarg) {
			n = parse_hex(hexarg, buf, sizeof(buf));
			if (n < 0) {
				fprintf(stderr, "bad hex payload\n");
				close(fd);
				return 1;
			}
		}
		/* zero-pad / truncate to the control size */
		rc = xfer(fd, RT_SET, UVC_SET_CUR, val, idx, len, buf);
		if (rc >= 0)
			printf("SET_CUR ok (len %u, payload %s)\n", len,
			       hexarg ? hexarg : "00");
		else {
			printf("SET_CUR failed: %s\n", strerror(errno));
			rc = -1;
		}
	} else {
		fprintf(stderr, "unknown command: %s\n", cmd);
		rc = -1;
	}

	close(fd);
	return rc < 0 ? 1 : 0;
}
