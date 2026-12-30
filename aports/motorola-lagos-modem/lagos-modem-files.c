// SPDX-License-Identifier: GPL-2.0-only
/*
 * Gives the modem its files. The modem runs as long as this program does.
 *
 * Usage: lagos-modem-files DIR [DEVICE]
 * DIR has a directory for each of the modem's drives: Z, V, X, Y and so on;
 * lagos-modem-copy makes it. Names of files are logged, contents never.
 *
 * SIGTERM ends it between two requests, never within one, with 0. It ends with 1
 * when the modem stops.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include "modem-files.h"

static struct assembly assemblies[BUFFERS];
static struct reply reply;
static volatile sig_atomic_t stop;

static void on_term(int sig)
{
	(void)sig;
	stop = 1;
}

/* Wait for a message; SIGTERM only arrives in here. Returns 0 to end. */
static int wait_message(int dev, const sigset_t *open_mask)
{
	static const struct timespec now;
	struct pollfd p = { .fd = dev, .events = POLLIN };

	/* First only look: with a message there, ppoll() would not let it in. */
	if (ppoll(NULL, 0, &now, open_mask) < 0 && errno != EINTR)
		return 0;
	while (!stop) {
		if (ppoll(&p, 1, NULL, open_mask) > 0)
			return 1;	/* read() tells what happened */
		if (errno != EINTR)
			return 0;
	}
	return 0;
}

static int send_reply(int dev, const uint8_t *header)
{
	uint8_t msg[MESSAGE_MAX];
	size_t len, pos = 0;

	while ((len = reply_part(&reply, header, &pos, msg))) {
		if (write(dev, msg, len) != (ssize_t)len) {
			perror("cannot reply to the modem");
			return -1;
		}
	}
	return 0;
}

static int handle_message(int dev, const uint8_t *msg, size_t len)
{
	uint32_t buffer;
	struct assembly *a;
	struct request q;
	char log[640];
	int ret;

	if (len < HEADER_LEN + 4) {
		fprintf(stderr, "a message of %zu bytes\n", len);
		return 0;
	}
	/* The modem has several requests at a time, each with its own number. */
	buffer = get32(msg + 12);
	if (buffer >= BUFFERS) {
		fprintf(stderr, "a request from buffer %u\n", buffer);
		return 0;
	}
	a = &assemblies[buffer];
	ret = proto_collect(a, msg, len);
	if (!ret)
		return 0;
	if (ret < 0 || proto_parse(a->body, a->len, &q)) {
		fprintf(stderr, "a request that makes no sense, operation 0x%x\n",
			get32(msg + HEADER_LEN));
		reply_begin(&reply, get32(msg + HEADER_LEN));
		reply_word(&reply, FS_BAD_PARAM);
	} else {
		files_handle(&q, &reply, log, sizeof(log));
		fprintf(stderr, "%s\n", log);
	}
	a->len = 0;
	return send_reply(dev, msg);
}

int main(int argc, char **argv)
{
	const char *device = argc > 2 ? argv[2] : "/dev/mtk_ccci_files";
	struct sigaction action = { .sa_handler = on_term };
	uint8_t msg[4096];
	sigset_t term, open_mask;
	ssize_t len = 1;
	int dev;

	if (argc < 2 || argc > 3) {
		fprintf(stderr, "usage: %s DIR [DEVICE]\n", argv[0]);
		return 2;
	}
	umask(077);
	setvbuf(stderr, NULL, _IOLBF, 0);
	if (files_init(argv[1])) {
		fprintf(stderr, "%s has no directory Z: run lagos-modem-copy first\n", argv[1]);
		return 1;
	}
	sigemptyset(&term);
	sigaddset(&term, SIGTERM);
	sigprocmask(SIG_BLOCK, &term, &open_mask);
	sigdelset(&open_mask, SIGTERM);
	sigaction(SIGTERM, &action, NULL);
	/* This starts the modem. */
	dev = open(device, O_RDWR | O_CLOEXEC);
	if (dev < 0) {
		fprintf(stderr, "%s: %s\n", device, strerror(errno));
		return 1;
	}
	while (wait_message(dev, &open_mask) && (len = read(dev, msg, sizeof(msg))) > 0)
		if (handle_message(dev, msg, len))
			break;
	if (len < 0) {
		perror(device);
	} else if (!len) {
		fprintf(stderr, "the modem has stopped\n");
	}
	files_close_all();
	return !stop;
}
