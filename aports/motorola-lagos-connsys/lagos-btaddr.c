// SPDX-License-Identifier: GPL-3.0-only
/*
 * lagos-btaddr - give the phone's Bluetooth controller its address.
 *
 * The controller has none of its own, and the kernel does not offer it to
 * anyone before one is set. Without an argument the address is the one in
 * /etc/lagos-bt-addr, else one made from the machine id, so it never changes.
 * Waits up to 20 s for the controller. Needs root. Does not print the address.
 *
 * Usage: lagos-btaddr [-i index] [aa:bb:cc:dd:ee:ff]
 *        lagos-btaddr -n machine-id-file	(print what would be derived)
 */
#include <errno.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#define BTPROTO_HCI 1
#define HCI_DEV_NONE 0xffff
#define HCI_CHANNEL_CONTROL 3

#define EV_CMD_COMPLETE 0x0001
#define EV_CMD_STATUS 0x0002
#define OP_READ_INFO 0x0004
#define OP_READ_CONFIG_INFO 0x0037
#define OP_SET_PUBLIC_ADDRESS 0x0039
#define OPTION_PUBLIC_ADDRESS 0x02
#define WAIT_S 20

struct sockaddr_hci { unsigned short hci_family, hci_dev, hci_channel; };

static uint32_t ror(uint32_t x, int n)
{
	return x >> n | x << (32 - n);
}

/* SHA-256 of a text shorter than 56 bytes: a single block */
static int sha256(const char *text, uint8_t out[32])
{
	static const uint32_t k[64] = {
		0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
		0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
		0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
		0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
		0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
		0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
		0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
		0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
	};
	uint32_t h[8] = { 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
			  0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19 };
	uint32_t w[64], s[8];
	uint8_t block[64] = { 0 };
	size_t len = strlen(text);
	int i;

	if (len >= 56)
		return -1;
	memcpy(block, text, len);
	block[len] = 0x80;
	block[62] = len * 8 >> 8;
	block[63] = len * 8;
	for (i = 0; i < 16; i++)
		w[i] = (uint32_t)block[4 * i] << 24 | block[4 * i + 1] << 16 |
		       block[4 * i + 2] << 8 | block[4 * i + 3];
	for (; i < 64; i++)
		w[i] = w[i - 16] + w[i - 7] +
		       (ror(w[i - 15], 7) ^ ror(w[i - 15], 18) ^ w[i - 15] >> 3) +
		       (ror(w[i - 2], 17) ^ ror(w[i - 2], 19) ^ w[i - 2] >> 10);
	memcpy(s, h, sizeof(s));
	for (i = 0; i < 64; i++) {
		uint32_t a = s[0], e = s[4];
		uint32_t t1 = s[7] + (ror(e, 6) ^ ror(e, 11) ^ ror(e, 25)) +
			      ((e & s[5]) ^ (~e & s[6])) + k[i] + w[i];
		uint32_t t2 = (ror(a, 2) ^ ror(a, 13) ^ ror(a, 22)) +
			      ((a & s[1]) ^ (a & s[2]) ^ (s[1] & s[2]));

		memmove(s + 1, s, 7 * sizeof(*s));
		s[0] = t1 + t2;
		s[4] += t1;
	}
	for (i = 0; i < 32; i++)
		out[i] = (h[i / 4] + s[i / 4]) >> (24 - 8 * (i % 4));
	return 0;
}

static int read_line(const char *path, char *buf, size_t size)
{
	FILE *f = fopen(path, "r");

	buf[0] = 0;
	if (!f)
		return -1;
	if (!fgets(buf, size, f))
		buf[0] = 0;
	fclose(f);
	buf[strcspn(buf, "\r\n")] = 0;
	return 0;
}

/* a[] is in the order it is written; the kernel wants it reversed. */
static int parse(const char *text, uint8_t a[6])
{
	uint8_t any = 0;
	int i, end = 0;

	if (sscanf(text, "%2hhx:%2hhx:%2hhx:%2hhx:%2hhx:%2hhx%n", a, a + 1,
		   a + 2, a + 3, a + 4, a + 5, &end) != 6 || end != 17 || text[end])
		return -1;
	for (i = 0; i < 6; i++)
		any |= a[i];
	return any ? 0 : -1;
}

static int derive(const char *id_file, uint8_t a[6])
{
	char id[45], text[64];
	uint8_t hash[32];

	read_line(id_file, id, sizeof(id));	/* without one: as if empty */
	snprintf(text, sizeof(text), "lagos-bt-%s", id);
	if (sha256(text, hash))
		return -1;
	a[0] = 0x02;
	memcpy(a + 1, hash, 5);
	return 0;
}

/* Returns the status, or -1. The answer, if any, goes to out. */
static int ask(int s, uint16_t op, uint16_t index, const void *par, uint16_t len,
	       uint8_t *out, size_t size)
{
	uint16_t req[3 + 32] = { op, index, len };	/* little endian, as we are */
	uint8_t b[1024];
	int i, n;

	memcpy(req + 3, par, len);
	/* Returns 0, not the length, if the answer is an error */
	if (write(s, req, 6 + len) < 0) {
		perror("management command");
		return -1;
	}
	for (i = 0; i < 100; i++) {
		struct pollfd p = { .fd = s, .events = POLLIN };
		uint16_t h[4];

		if (poll(&p, 1, 5000) <= 0)
			break;
		n = read(s, b, sizeof(b));
		if (n < 9)
			continue;
		memcpy(h, b, sizeof(h));
		if (h[1] != index || h[3] != op ||
		    (h[0] != EV_CMD_COMPLETE && h[0] != EV_CMD_STATUS))
			continue;
		if (!b[8] && (h[0] != EV_CMD_COMPLETE || n < 9 + (int)size))
			break;
		if (!b[8])
			memcpy(out, b + 9, size);
		return b[8];
	}
	fprintf(stderr, "no answer to management command 0x%04x\n", op);
	return -1;
}

int main(int argc, char **argv)
{
	struct sockaddr_hci sa = { AF_BLUETOOTH, HCI_DEV_NONE, HCI_CHANNEL_CONTROL };
	uint8_t a[6], rev[6], config[10], info[6], missing[4];
	const char *print = NULL;
	int s, i, opt, st, index = 0, set = 0;
	char line[32];
	time_t end;

	while ((opt = getopt(argc, argv, "i:n:")) != -1) {
		if (opt == 'i')
			index = atoi(optarg);
		else if (opt == 'n')
			print = optarg;
		else
			return 2;
	}
	if (print) {
		if (derive(print, a))
			return 1;
		printf("%02x:%02x:%02x:%02x:%02x:%02x\n", a[0], a[1], a[2], a[3], a[4], a[5]);
		return 0;
	}
	if (optind < argc)
		st = parse(argv[optind], a);
	else if (!read_line("/etc/lagos-bt-addr", line, sizeof(line)))
		st = parse(line, a);
	else
		st = derive("/etc/machine-id", a);
	if (st) {
		fprintf(stderr, "not a usable address\n");
		return 2;
	}
	for (i = 0; i < 6; i++)
		rev[i] = a[5 - i];

	s = socket(AF_BLUETOOTH, SOCK_RAW | SOCK_CLOEXEC, BTPROTO_HCI);
	if (s < 0 || bind(s, (struct sockaddr *)&sa, sizeof(sa)) < 0) {
		perror("Bluetooth management socket");
		return 1;
	}
	for (end = time(NULL) + WAIT_S; time(NULL) < end; usleep(200000)) {
		/* Refused while there is no controller, or it is being set up */
		st = ask(s, OP_READ_CONFIG_INFO, index, NULL, 0, config, sizeof(config));
		if (st < 0)
			return 1;
		if (st)
			continue;
		memcpy(missing, config + 6, sizeof(missing));
		if (missing[0] & OPTION_PUBLIC_ADDRESS) {
			if (set)
				continue;
			st = ask(s, OP_SET_PUBLIC_ADDRESS, index, rev, 6, missing, sizeof(missing));
			if (st) {
				fprintf(stderr, "the address was refused (%d)\n", st);
				return 1;
			}
			set = 1;
			continue;
		}
		st = ask(s, OP_READ_INFO, index, NULL, 0, info, sizeof(info));
		if (st < 0)
			return 1;
		if (st)
			continue;
		if (!memcmp(info, rev, 6))
			return 0;
		fprintf(stderr, "the controller has another address\n");
		return 1;
	}
	fprintf(stderr, set ? "the controller did not start with the address\n" :
			"no controller\n");
	return 1;
}
