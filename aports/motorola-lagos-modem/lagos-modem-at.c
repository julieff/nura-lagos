// SPDX-License-Identifier: GPL-2.0-only
/*
 * SIM and network of the modem. lagos-modem-files has to run.
 *
 * Usage: lagos-modem-at [-d DEVICE] apn|sim|pin|net|off|data-on|data-off
 * apn: before sim, set the access point that standard input names; sim: switch
 * SIM and radio on; pin: enter the PIN from standard input; net: wait for the
 * network; off: switch both off; data-on: connect to the access point that
 * standard input names (an empty line: the network chooses), with the addresses
 * in /run/lagos-modem/data; data-off: disconnect.
 * Exit code: 0 done, 1 failed, 3 no SIM, 4 needs its PIN, 5 PIN refused or too
 * few attempts left, 6 needs its PUK, 7 network refused or abroad.
 */
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

#include "modem-at.h"
#include "modem-link.h"

static const char *device = "/dev/wwan0at0";

static int interface(struct at_session *s, int link, char *name, size_t size)
{
	char parent[16];
	int ret;

	if (!link_parent(device, parent, sizeof(parent)) || !link_name(parent, link, name, size))
		return EINVAL;
	/* The kernel has made the one of link 0. */
	ret = link ? link_make(parent, name, link) : 0;
	if (ret)
		fprintf(s->out, "%s: %s\n", name, strerror(ret));
	return ret;
}

int main(int argc, char **argv)
{
	static const struct { const char *name; int (*run)(struct at_session *s); } what[] = {
		{ "sim", at_sim }, { "pin", at_pin }, { "net", at_net }, { "off", at_off },
		{ "apn", at_apn }, { "data-on", at_data_on }, { "data-off", at_data_off },
	};
	struct at_session s = { .pin_fd = STDIN_FILENO, .out = stdout, .second = 1000,
				.data_file = "/run/lagos-modem/data",
				.interface = interface };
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
			mkdir("/run/lagos-modem", 0700);
			return what[i].run(&s);
		}
	}
	fprintf(stderr, "usage: lagos-modem-at [-d DEVICE] apn|sim|pin|net|off|data-on|data-off\n");
	return 2;
}
