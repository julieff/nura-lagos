// SPDX-License-Identifier: GPL-3.0-only
/*
 * bt-scan-test - check that the Bluetooth radio hears something.
 *
 * Opens hci0 as a raw HCI socket, runs a passive LE scan for a few seconds and
 * prints how many advertising reports came in and their strongest signal.
 * Addresses are not printed. Needs the controller up (BlueZ or the kernel has
 * done the initial setup) and root.
 * Usage: bt-scan-test [seconds]
 *        bt-scan-test up|down|state	(switch hci0, or tell how it is)
 */
#include <errno.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#define BTPROTO_HCI 1
#define SOL_HCI 0
#define HCI_FILTER 2
#define HCIDEVUP 0x400448c9	/* _IOW('H', 201, int) */
#define HCIDEVDOWN 0x400448ca	/* _IOW('H', 202, int) */
#define HCIGETDEVINFO 0x800448d3	/* _IOR('H', 211, int) */

struct sockaddr_hci { unsigned short hci_family, hci_dev, hci_channel; };
struct hci_filter { uint32_t type_mask, event_mask[2]; uint16_t opcode; };

static int cmd(int s, uint16_t op, const void *p, int n)
{
	uint8_t b[64] = { 1, op & 0xff, op >> 8, n };

	memcpy(b + 4, p, n);
	n = write(s, b, 4 + n);
	if (n < 0)
		perror("write command");
	return n;
}

/* up or down; raw means that it has no address yet */
static int switch_or_tell(int s, const char *what)
{
	union { uint16_t dev_id; uint8_t raw[256]; } di = { 0 };
	uint32_t flags;

	if (!strcmp(what, "up") && ioctl(s, HCIDEVUP, 0) < 0 && errno != EALREADY) {
		perror("bring hci0 up");
		return 1;
	}
	if (!strcmp(what, "down") && ioctl(s, HCIDEVDOWN, 0) < 0) {
		perror("bring hci0 down");
		return 1;
	}
	if (ioctl(s, HCIGETDEVINFO, &di) < 0) {
		perror("hci0");
		return 1;
	}
	memcpy(&flags, di.raw + 16, 4);	/* after the id, the name and the address */
	printf("%s%s\n", flags & 1 ? "up" : "down", flags & 1 << 8 ? " raw" : "");
	return 0;
}

int main(int argc, char **argv)
{
	int secs = argc > 1 ? atoi(argv[1]) : 8, s, reports = 0, best = -128;
	struct sockaddr_hci a = { AF_BLUETOOTH, 0, 0 };
	struct hci_filter f = { .type_mask = 1 << 4, .event_mask = { 0xffffffff, 0xffffffff } };
	uint8_t par[7] = { 0, 0x10, 0, 0x10, 0, 0, 0 }, en[2] = { 1, 0 };
	time_t end;

	s = socket(AF_BLUETOOTH, 3 /* SOCK_RAW */, BTPROTO_HCI);
	if (s < 0) { perror("socket"); return 1; }
	if (argc > 1 && (argv[1][0] < '0' || argv[1][0] > '9'))
		return switch_or_tell(s, argv[1]);
	if (bind(s, (struct sockaddr *)&a, sizeof(a)) < 0) { perror("bind hci0"); return 1; }
	if (ioctl(s, HCIDEVUP, 0) < 0 && errno != EALREADY)
		perror("bring hci0 up");
	setsockopt(s, SOL_HCI, HCI_FILTER, &f, sizeof(f));
	/* The kernel only unmasks the LE events it needs itself. */
	cmd(s, 0x2001, (uint8_t[]){ 0xff, 0xff, 0x1f, 0, 0, 0, 0, 0 }, 8);
	cmd(s, 0x200c, (uint8_t[]){ 0, 0 }, 2);	/* scan off, in case */
	cmd(s, 0x200b, par, sizeof(par));
	cmd(s, 0x200c, en, 2);
	end = time(NULL) + secs;
	while (time(NULL) < end) {
		struct pollfd p = { .fd = s, .events = POLLIN };
		uint8_t b[260];
		int n;

		if (poll(&p, 1, 500) <= 0)
			continue;
		n = read(s, b, sizeof(b));
		if (n >= 7 && b[0] == 4 && b[1] == 0x0e)	/* command complete */
			printf("command 0x%04x -> status 0x%02x\n", b[4] | b[5] << 8, b[6]);
		else if (n >= 7 && b[0] == 4 && b[1] == 0x0f)	/* command status */
			printf("command 0x%04x status 0x%02x\n", b[5] | b[6] << 8, b[3]);
		if (n > 5 && b[0] == 4 && b[1] == 0x3e && b[3] == 0x02) {	/* LE advertising report */
			int num = b[4], off = 5, i;

			for (i = 0; i < num && off + 9 <= n; i++) {
				int dl = b[off + 8];

				if (off + 9 + dl + 1 > n)
					break;
				reports++;
				if ((int8_t)b[off + 9 + dl] > best && b[off + 9 + dl] != 127)
					best = (int8_t)b[off + 9 + dl];
				off += 9 + dl + 1;
			}
		}
	}
	cmd(s, 0x200c, (uint8_t[]){ 0, 0 }, 2);
	printf("%d advertising reports in %d s, strongest %d dBm\n", reports, secs, reports ? best : 0);
	return reports ? 0 : 3;
}
