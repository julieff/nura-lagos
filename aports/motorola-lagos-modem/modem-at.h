/* SPDX-License-Identifier: GPL-2.0-only */
/* Speaks AT with the modem, and never shows what is personal. */
#ifndef MODEM_AT_H
#define MODEM_AT_H

#include <stddef.h>
#include <stdio.h>

enum at_kind {
	AT_OTHER,	/* anything else; only its name may be shown */
	AT_OK,
	AT_ERROR,	/* value: the number, or -1 */
	AT_PIN,		/* value: enum at_pin */
	AT_PINS_LEFT,	/* value */
	AT_REG,		/* value: state as in +CREG; lte */
	AT_SIGNAL,	/* value: bars 0 to 4, or -1 */
};

enum at_pin { PIN_READY, PIN_NEEDED, PIN_PUK, PIN_OTHER_LOCK };

struct at_event {
	enum at_kind kind;
	int value;
	int lte;
	char name[16];
};

/* Exit codes */
enum {
	AT_DONE = 0,
	AT_FAILED = 1,
	AT_NO_SIM = 3,
	AT_NEEDS_PIN = 4,
	AT_PIN_REFUSED = 5,
	AT_NEEDS_PUK = 6,
	AT_NET_REFUSED = 7,
};

struct at_session {
	int fd;
	int pin_fd;
	FILE *out;
	const char *data_file;	/* where the addresses of a connection go */
	/* Finds or makes the network interface of a link; 0, or an error. */
	int (*interface)(struct at_session *s, int link, char *name, size_t size);
	int second;		/* in ms; shorter in tests */
	/* private */
	char line[512];
	size_t len;
	int skip;
	int prompt;
	int (*allowed)(const char *cmd);	/* NULL: at_allowed() */
	/* Sees every line. What is in it is not to be shown. */
	void (*on_line)(struct at_session *s, const char *line);
	void *data;
};

/* Results of a command, besides the kinds AT_OK and AT_ERROR */
#define AT_GONE		-1	/* no answer, or no modem */

long at_now_ms(void);
int at_hello(struct at_session *s);
int at_next_line(struct at_session *s, long ms, struct at_event *e);
int at_command(struct at_session *s, const char *cmd, int seconds, enum at_kind want,
	       struct at_event *found);

int at_allowed(const char *cmd);
enum at_kind at_parse(const char *line, struct at_event *e);
const char *at_public(const struct at_event *e);

int at_sim(struct at_session *s);
int at_pin(struct at_session *s);
int at_net(struct at_session *s);
int at_off(struct at_session *s);
int at_apn(struct at_session *s);
int at_data_on(struct at_session *s);
int at_data_off(struct at_session *s);

#endif
