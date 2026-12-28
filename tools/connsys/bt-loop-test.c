// SPDX-License-Identifier: GPL-3.0-only
/*
 * bt-loop-test - send data to the Bluetooth controller and back.
 *
 * Takes hci0 for itself, puts the controller in local loopback, sends numbered
 * packets as fast as it takes them and checks what returns. If the controller
 * cannot do that, commands are sent one after the other instead.
 * Usage: bt-loop-test seconds
 * Prints one line: mode, kbit/s, sent, lost, damaged. Exit 0 if all came back.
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
#define HCI_CHANNEL_USER 1
#define HCIDEVDOWN 0x400448ca	/* _IOW('H', 202, int) */

#define OP_RESET 0x0c03
#define OP_READ_BUFFER_SIZE 0x1005
#define OP_READ_BD_ADDR 0x1009
#define OP_WRITE_LOOPBACK 0x1802

struct sockaddr_hci { unsigned short hci_family, hci_dev, hci_channel; };

static int s, handle = -1, credits;
static unsigned long sent, received, damaged, bytes;
static uint32_t expect;

static double now(void)
{
	struct timespec t;

	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec + t.tv_nsec / 1e9;
}

static uint8_t pattern(uint32_t seq, int i)
{
	return seq * 31 + i * 7 + (i >> 8);
}

static void got_data(const uint8_t *b, int n)
{
	int i, len = n >= 5 ? b[3] | b[4] << 8 : 0;
	uint32_t seq;

	received++;
	if (len < 4 || n != 5 + len) {
		damaged++;
		return;
	}
	memcpy(&seq, b + 5, 4);
	for (i = 4; i < len && b[5 + i] == pattern(seq, i); i++)
		;
	if (i < len || seq != expect)
		damaged++;
	expect = seq + 1;
	bytes += len;
}

/* Returns the packet's length, 0 if none came in time. Ends if hci0 is gone. */
static int get(uint8_t *b, int size, int ms)
{
	struct pollfd p = { .fd = s, .events = POLLIN };
	int i, n;

	if (poll(&p, 1, ms) <= 0)
		return 0;
	n = read(s, b, size);
	if (n <= 0) {
		fprintf(stderr, "hci0 is gone\n");
		exit(4);
	}
	if (b[0] == 2) {
		got_data(b, n);
	} else if (b[0] == 4 && b[1] == 0x03 && n >= 14 && !b[3] && b[12] == 1) {
		handle = b[4] | (b[5] & 0x0f) << 8;	/* connection complete, ACL */
	} else if (b[0] == 4 && b[1] == 0x13 && n >= 4) {
		for (i = 0; i < b[3] && 4 + 4 * i + 4 <= n; i++)	/* completed packets */
			credits += b[6 + 4 * i] | b[7 + 4 * i] << 8;
	}
	return n;
}

/* Returns the status, or -1 without an answer. */
static int cmd(uint16_t op, const uint8_t *par, int len, uint8_t *out, int size)
{
	uint8_t b[2048] = { 1, op & 0xff, op >> 8, len };
	double end = now() + 3;
	int n;

	if (len)
		memcpy(b + 4, par, len);
	if (write(s, b, 4 + len) != 4 + len) {
		perror("send a command");
		exit(4);
	}
	while (now() < end) {
		n = get(b, sizeof(b), 500);
		if (n >= 7 && b[0] == 4 && b[1] == 0x0f && (b[5] | b[6] << 8) == op && b[3])
			return b[3];
		if (n < 7 || b[0] != 4 || b[1] != 0x0e || (b[4] | b[5] << 8) != op)
			continue;
		if (out && n >= 7 + size)
			memcpy(out, b + 7, size);
		return b[6];
	}
	return -1;
}

static int report(const char *mode, double t)
{
	unsigned long lost = sent > received ? sent - received : 0;

	printf("mode %s kbit/s %.0f sent %lu lost %lu damaged %lu\n", mode,
	       bytes * 8 / 1000.0 / t, sent, lost, damaged);
	return sent && !lost && !damaged ? 0 : 3;
}

static int commands(double secs)
{
	double start = now();
	uint8_t addr[6];

	while (now() < start + secs) {
		sent++;
		if (cmd(OP_READ_BD_ADDR, NULL, 0, addr, 6) == 0) {
			received++;
			bytes += 6;
		}
	}
	return report("commands", now() - start);
}

int main(int argc, char **argv)
{
	struct sockaddr_hci a = { AF_BLUETOOTH, 0, HCI_CHANNEL_USER };
	double secs = argc > 1 ? atof(argv[1]) : 5, start, end;
	uint8_t size[7] = { 0 }, b[2048];
	int i, st, len, max;

	s = socket(AF_BLUETOOTH, SOCK_RAW, BTPROTO_HCI);
	if (s < 0) { perror("socket"); return 1; }
	ioctl(s, HCIDEVDOWN, 0);	/* fails if it is down */
	if (bind(s, (struct sockaddr *)&a, sizeof(a)) < 0) { perror("take hci0"); return 1; }
	i = 1 << 20;
	setsockopt(s, SOL_SOCKET, SO_RCVBUF, &i, sizeof(i));

	if (cmd(OP_RESET, NULL, 0, NULL, 0) || cmd(OP_READ_BUFFER_SIZE, NULL, 0, size, 7)) {
		fprintf(stderr, "the controller does not answer\n");
		return 1;
	}
	len = size[0] | size[1] << 8;
	max = size[3] | size[4] << 8;
	printf("%d packets of %d bytes\n", max, len);
	if (len > (int)sizeof(b) - 5)
		len = sizeof(b) - 5;

	st = cmd(OP_WRITE_LOOPBACK, (uint8_t[]){ 1 }, 1, NULL, 0);
	for (i = 0; !st && handle < 0 && i < 10; i++)
		get(b, sizeof(b), 200);
	if (st || handle < 0 || len < 4 || !max) {
		printf("no loopback: status %d, %s connection\n", st, handle < 0 ? "no" : "a");
		cmd(OP_RESET, NULL, 0, NULL, 0);
		return commands(secs);
	}

	credits = max;
	start = now();
	end = start + secs;
	while (now() < end) {
		if (!credits) {
			get(b, sizeof(b), 100);
			continue;
		}
		b[0] = 2;
		b[1] = handle;
		b[2] = handle >> 8 | 0x20;
		b[3] = len;
		b[4] = len >> 8;
		memcpy(b + 5, &(uint32_t){ sent }, 4);
		for (i = 4; i < len; i++)
			b[5 + i] = pattern(sent, i);
		if (write(s, b, 5 + len) != 5 + len) {
			perror("send data");
			return 4;
		}
		sent++;
		credits--;
		while (get(b, sizeof(b), 0))
			;
	}
	while (received < sent && get(b, sizeof(b), 2000))
		;
	st = report("loopback", secs);
	cmd(OP_RESET, NULL, 0, NULL, 0);
	return st;
}
