// SPDX-License-Identifier: GPL-2.0-only
/*
 * SIM and network of the modem. lagos-modem-files has to run.
 *
 * Usage: lagos-modem-at [-d DEVICE] sim|pin|net|off
 * sim: switch SIM and radio on; pin: enter the PIN from standard input;
 * net: wait for the network; off: switch both off.
 * Exit code: 0 done, 1 failed, 3 no SIM, 4 needs its PIN, 5 PIN refused or too
 * few attempts left, 6 needs its PUK, 7 network refused or abroad.
 */
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <sys/file.h>
#include <unistd.h>

#include "modem-at.h"

int main(int argc, char **argv)
{
	static const struct { const char *name; int (*run)(struct at_session *s); } what[] = {
		{ "sim", at_sim }, { "pin", at_pin }, { "net", at_net }, { "off", at_off },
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
				return AT_FAILED;
			}
			/* Another one's command could fall into ours. */
			if (flock(s.fd, LOCK_EX | LOCK_NB)) {
				fprintf(stderr, "lagos-modem-at runs already\n");
				return AT_FAILED;
			}
			return what[i].run(&s);
		}
	}
	fprintf(stderr, "usage: lagos-modem-at [-d DEVICE] sim|pin|net|off\n");
	return 2;
}
