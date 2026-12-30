// SPDX-License-Identifier: GPL-2.0-only
/*
 * Text messages. lagos-modem-files has to run, and the SIM has to be on.
 *
 * Usage: lagos-modem-sms [-d DEVICE] count|read|delete|send
 * count: how many are stored; read: show them; delete: those that read has
 * shown, not the new ones; send: one message, with the number and the text as
 * two lines from standard input. It is sent once, and never again by itself.
 * Exit code of send: 0 sent, 1 not sent, 2 refused, 8 it may have been sent.
 */
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <sys/file.h>
#include <unistd.h>

#include "modem-sms.h"

int main(int argc, char **argv)
{
	static const struct { const char *name; int (*run)(struct at_session *s); } what[] = {
		{ "count", sms_count }, { "read", sms_read }, { "delete", sms_delete },
		{ "send", sms_send },
	};
	struct at_session s = { .pin_fd = STDIN_FILENO, .out = stdout, .second = 1000 };
	const char *device = "/dev/wwan0at0";
	size_t i;
	int c;

	while ((c = getopt(argc, argv, "d:")) == 'd')
		device = optarg;
	if (c == -1 && optind == argc - 1) {
		for (i = 0; i < sizeof(what) / sizeof(*what); i++) {
			if (strcmp(argv[optind], what[i].name))
				continue;
			setvbuf(stdout, NULL, _IOLBF, 0);
			s.fd = open(device, O_RDWR | O_NONBLOCK | O_NOCTTY | O_CLOEXEC);
			if (s.fd < 0) {
				fprintf(stderr, "%s: %s\n", device, strerror(errno));
				return SMS_FAILED;
			}
			if (flock(s.fd, LOCK_EX | LOCK_NB)) {
				fprintf(stderr, "another program uses the modem\n");
				return SMS_FAILED;
			}
			return what[i].run(&s);
		}
	}
	fprintf(stderr, "usage: lagos-modem-sms [-d DEVICE] count|read|delete|send\n");
	return 64;
}
