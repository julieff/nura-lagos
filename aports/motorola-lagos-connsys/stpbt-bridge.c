// SPDX-License-Identifier: MIT
/*
 * stpbt-bridge - connect the MT6768 Bluetooth character device to BlueZ.
 *
 * MediaTek's bt_drv_connac1x exposes the controller as /dev/stpbt: HCI packets
 * with the H4 type byte go in by write(), and a stream of H4 packets comes out
 * of read() (several packets, or part of one, per read). Android's Bluetooth
 * HAL is its only user. Here the packets are forwarded to a virtual HCI device
 * (/dev/vhci), which makes BlueZ see an ordinary controller.
 *
 * Usage: stpbt-bridge [-d /dev/stpbt] [-a aa:bb:cc:dd:ee:ff] [-v]
 * -a sets the controller's Bluetooth address (it has none of its own without
 * the NVRAM data of Android) with MediaTek's vendor command 0xFC1A.
 * Runs until SIGTERM or SIGINT; closing /dev/stpbt switches the chip's
 * Bluetooth function off.
 */
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define HCI_COMMAND_PKT 0x01
#define HCI_ACLDATA_PKT 0x02
#define HCI_SCODATA_PKT 0x03
#define HCI_EVENT_PKT 0x04
#define HCI_ISODATA_PKT 0x05
#define HCI_VENDOR_PKT 0xff
#define HCI_PRIMARY 0x00

static volatile sig_atomic_t stop;
static int verbose;

static void on_signal(int sig)
{
	(void)sig;
	stop = 1;
}

/*
 * The controller says in its extended features (page 2) that it can do
 * synchronization trains, but answers "unknown command" to Read Sync Train
 * Parameters, which makes the kernel's controller set-up fail. A phone has no
 * use for connectionless broadcast, so the features are hidden here.
 */
static void fix_features(uint8_t *p, size_t n)
{
	/* Command Complete (04 0e len ncmd op-lo op-hi) of Read Local Extended
	 * Features (0x1004): status, page, max page, 8 bytes of features. */
	if (n >= 17 && p[0] == HCI_EVENT_PKT && p[1] == 0x0e &&
	    p[4] == 0x04 && p[5] == 0x10 && p[6] == 0 && p[7] == 2)
		p[9] &= ~0x05;	/* CSB master, synchronization train */
}

static void dump(const char *dir, const uint8_t *p, size_t n)
{
	size_t i;

	if (!verbose)
		return;
	fprintf(stderr, "%s %3zu:", dir, n);
	for (i = 0; i < n && i < 24; i++)
		fprintf(stderr, " %02x", p[i]);
	fputc('\n', stderr);
}

/* Bytes still needed to complete the packet that starts at p (n bytes there);
 * 0 when it is complete, -1 when the type byte is unknown. */
static int packet_missing(const uint8_t *p, size_t n, size_t *total)
{
	size_t hdr, len;

	switch (p[0]) {
	case HCI_EVENT_PKT:
		hdr = 3;
		if (n < hdr)
			return 1;
		len = hdr + p[2];
		break;
	case HCI_ACLDATA_PKT:
		hdr = 5;
		if (n < hdr)
			return 1;
		len = hdr + (p[3] | p[4] << 8);
		break;
	case HCI_SCODATA_PKT:
		hdr = 4;
		if (n < hdr)
			return 1;
		len = hdr + p[3];
		break;
	case HCI_ISODATA_PKT:
		hdr = 5;
		if (n < hdr)
			return 1;
		len = hdr + ((p[3] | p[4] << 8) & 0x3fff);
		break;
	default:
		return -1;
	}
	*total = len;
	return n >= len ? 0 : (int)(len - n);
}

static int set_bdaddr(int bt, const char *text)
{
	unsigned int a[6];
	uint8_t cmd[10] = { HCI_COMMAND_PKT, 0x1a, 0xfc, 6 }, ev[64];
	int i, tries;

	if (sscanf(text, "%x:%x:%x:%x:%x:%x", &a[0], &a[1], &a[2], &a[3], &a[4], &a[5]) != 6) {
		fprintf(stderr, "bad address '%s'\n", text);
		return -1;
	}
	for (i = 0; i < 6; i++)
		cmd[4 + i] = a[5 - i];	/* little endian on the wire */
	dump("tx", cmd, sizeof(cmd));
	if (write(bt, cmd, sizeof(cmd)) < 0) {
		perror("write address");
		return -1;
	}
	for (tries = 0; tries < 20; tries++) {
		struct pollfd p = { .fd = bt, .events = POLLIN };
		ssize_t n;

		if (poll(&p, 1, 200) <= 0)
			continue;
		n = read(bt, ev, sizeof(ev));
		if (n >= 7 && ev[0] == HCI_EVENT_PKT && ev[1] == 0x0e &&
		    ev[4] == 0x1a && ev[5] == 0xfc) {
			dump("rx", ev, n);
			return ev[6] ? -1 : 0;
		}
	}
	fprintf(stderr, "no answer to the address command\n");
	return -1;
}

int main(int argc, char **argv)
{
	const char *addr = NULL;
	const char *dev = "/dev/stpbt";
	uint8_t acc[4096], buf[2048];
	size_t acc_len = 0;
	int bt, vh, opt;
	uint8_t create[2] = { HCI_VENDOR_PKT, HCI_PRIMARY };
	uint8_t info[4];
	ssize_t n;

	while ((opt = getopt(argc, argv, "d:a:v")) != -1) {
		if (opt == 'd')
			dev = optarg;
		else if (opt == 'a')
			addr = optarg;
		else if (opt == 'v')
			verbose = 1;
		else
			return 2;
	}
	signal(SIGTERM, on_signal);
	signal(SIGINT, on_signal);

	/* Opening it powers the chip's Bluetooth function on. */
	bt = open(dev, O_RDWR);
	if (bt < 0) {
		perror(dev);
		return 1;
	}
	if (addr && set_bdaddr(bt, addr))
		fprintf(stderr, "could not set the address; carrying on\n");
	vh = open("/dev/vhci", O_RDWR);
	if (vh < 0) {
		perror("/dev/vhci");
		return 1;
	}
	if (write(vh, create, sizeof(create)) != sizeof(create)) {
		perror("create the virtual controller");
		return 1;
	}
	n = read(vh, info, sizeof(info));
	if (n == (ssize_t)sizeof(info))
		fprintf(stderr, "hci%d is up\n", info[2] | info[3] << 8);

	while (!stop) {
		struct pollfd p[2] = {
			{ .fd = bt, .events = POLLIN },
			{ .fd = vh, .events = POLLIN },
		};

		if (poll(p, 2, 500) < 0) {
			if (errno == EINTR)
				continue;
			perror("poll");
			break;
		}
		if (p[1].revents & POLLIN) {	/* host -> controller */
			n = read(vh, buf, sizeof(buf));
			if (n > 0) {
				dump("tx", buf, n);
				if (write(bt, buf, n) < 0)
					perror("write stpbt");
			}
		}
		if (p[0].revents & POLLIN) {	/* controller -> host */
			n = read(bt, acc + acc_len, sizeof(acc) - acc_len);
			if (n > 0)
				acc_len += n;
			while (acc_len > 0) {
				size_t total = 0;
				int miss = packet_missing(acc, acc_len, &total);

				if (miss < 0) {
					fprintf(stderr, "lost sync, byte 0x%02x dropped\n", acc[0]);
					memmove(acc, acc + 1, --acc_len);
					continue;
				}
				if (miss > 0)
					break;
				fix_features(acc, total);
				dump("rx", acc, total);
				if (write(vh, acc, total) < 0)
					perror("write vhci");
				memmove(acc, acc + total, acc_len -= total);
			}
		}
	}
	close(vh);
	close(bt);
	return 0;
}
