// SPDX-License-Identifier: GPL-2.0-only
/*
 * AT commands for SIM and network. The modem's answers hold the numbers of SIM
 * and subscriber and where the phone is: what is shown is made up here and
 * never copied from an answer.
 */
#include <arpa/inet.h>
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include "modem-at.h"

#define PIN_MIN			4
#define PIN_MAX			8
/* Leave some for the owner of the SIM. */
#define PIN_ATTEMPTS_KEEP	2

/* In seconds */
#define TIME_ANSWER		5
#define TIME_QUIET		3
#define TIME_QUIET_LIMIT	20
#define TIME_EFUN		60
#define TIME_SIM		60
#define TIME_PIN		30
#define TIME_NET		180
#define TIME_REFUSED		45
#define TIME_DATA		60
#define TIME_LINK		10

#define NUMBER_DIGITS		8	/* most that a number may have */
#define EIF_MAX			100000000	/* so +EIF numbers have at most that */

static int is_pin(const char *pin, size_t len)
{
	size_t i;

	if (len < PIN_MIN || len > PIN_MAX)
		return 0;
	for (i = 0; i < len; i++)
		if (pin[i] < '0' || pin[i] > '9')
			return 0;
	return 1;
}

/* The name of an access point: no more than what a host name may have */
#define APN_MAX			100

static int is_apn(const char *apn, size_t len)
{
	size_t i;

	if (len > APN_MAX)
		return 0;
	for (i = 0; i < len; i++)
		if (!isalnum((unsigned char)apn[i]) && apn[i] != '.' && apn[i] != '-')
			return 0;
	return 1;
}

/* Is @cmd like @form? There # is a number of up to 3 digits, and * a name. */
static int is_like(const char *cmd, const char *form)
{
	size_t n;

	for (; *form; form++) {
		if (*form == '#') {
			n = strspn(cmd, "0123456789");
			if (!n || n > NUMBER_DIGITS)
				return 0;
			cmd += n;
		} else if (*form == '*') {
			n = strcspn(cmd, "\"");
			if (!is_apn(cmd, n))
				return 0;
			cmd += n;
		} else if (*cmd++ != *form) {
			return 0;
		}
	}
	return !*cmd;
}

/* Everything else is refused, also when it hides behind one of these. */
int at_allowed(const char *cmd)
{
	static const char *const list[] = {
		"AT", "ATE0", "AT+EFUN=1", "AT+EFUN=0", "AT+CPIN?", "AT+EPINC",
		"AT+CNMI=2,1,0,0,0",
		"AT+CREG=1", "AT+CEREG=1", "AT+CREG?", "AT+CEREG?", "AT+CSQ",
		"AT+EDALLOW=1", "AT+CGCONTRDP", "AT+EAPNACT=1,\"*\",\"default\",0",
		"AT+EAPNACT=0,#,0", "AT+EPDN=#,\"addr\"",
		"AT+EIF=#,\"ifst\",\"up\",#", "AT+EIF=#,\"ifst\",\"down\",0",
		"AT+CGDCONT=1,\"IPV4V6\",\"*\"",
		"AT+EIAAPN=\"*\",0,\"IPV4V6\",\"IPV4V6\",1,\"\",\"\"",
	};
	static const char pin[] = "AT+CPIN=\"";
	size_t i, len = strlen(cmd);

	for (i = 0; i < sizeof(list) / sizeof(*list); i++)
		if (is_like(cmd, list[i]))
			return 1;
	return !strncmp(cmd, pin, sizeof(pin) - 1) && len > sizeof(pin) && cmd[len - 1] == '"' &&
	       is_pin(cmd + sizeof(pin) - 1, len - sizeof(pin));
}

/* A number of at most 5 digits; what follows goes to @end. -1: none */
static int number_of(const char *p, const char **end, int most)
{
	int n = 0, digits = 0;

	*end = p;
	while (*p == ' ')
		p++;
	for (; *p >= '0' && *p <= '9'; p++) {
		if (++digits > most)
			return -1;
		n = 10 * n + *p - '0';
	}
	while (*p == ' ')
		p++;
	*end = p;
	return digits ? n : -1;
}

/* A number that may be shown: too short to be a personal one */
static int number(const char *p, const char **end)
{
	return number_of(p, end, 5);
}

static const char *after(const char *line, const char *start)
{
	size_t n = strlen(start);

	return strncmp(line, start, n) ? NULL : line + n;
}

static enum at_kind parse_reg(const char *p, int lte, struct at_event *e)
{
	const char *end;
	int first = number(p, &end), second;

	if (first < 0 || (*end && *end != ','))
		return AT_OTHER;
	e->value = first;
	/* An answer has the mode before the state. A message has no mode, and the
	 * area behind the state is in quotes.
	 */
	if (*end == ',' && end[1 + strspn(end + 1, " ")] != '"') {
		second = number(end + 1, &end);
		if (second < 0 || (*end && *end != ','))
			return AT_OTHER;
		e->value = second;
	}
	if (e->value > 10)
		return AT_OTHER;
	e->lte = lte;
	return AT_REG;
}

enum at_kind at_parse(const char *line, struct at_event *e)
{
	const char *p, *end;
	size_t n;

	memset(e, 0, sizeof(*e));
	e->kind = AT_OTHER;
	/* The name of a message: a plus sign and capital letters */
	if (line[0] == '+') {
		for (n = 1; n < sizeof(e->name) - 1 && line[n] >= 'A' && line[n] <= 'Z'; n++)
			;
		if (n > 1 && line[n] == ':')
			memcpy(e->name, line, n);
	}

	if (!strcmp(line, "OK")) {
		e->kind = AT_OK;
	} else if (!strcmp(line, "ERROR")) {
		e->kind = AT_ERROR;
		e->value = -1;
	} else if ((p = after(line, "+CME ERROR:")) || (p = after(line, "+CMS ERROR:"))) {
		e->kind = AT_ERROR;
		e->value = number(p, &end);
		if (*end)
			e->value = -1;
	} else if ((p = after(line, "+CPIN: "))) {
		e->kind = AT_PIN;
		e->value = !strcmp(p, "READY") ? PIN_READY : !strcmp(p, "SIM PIN") ? PIN_NEEDED :
			   !strcmp(p, "SIM PUK") ? PIN_PUK : PIN_OTHER_LOCK;
	} else if ((p = after(line, "+EPINC:"))) {
		n = number(p, &end);
		if ((int)n >= 0 && n <= 10 && *end == ',') {
			e->kind = AT_PINS_LEFT;
			e->value = n;
		}
	} else if ((p = after(line, "+CREG:"))) {
		e->kind = parse_reg(p, 0, e);
	} else if ((p = after(line, "+CEREG:"))) {
		e->kind = parse_reg(p, 1, e);
	} else if ((p = after(line, "+CSQ:"))) {
		n = number(p, &end);
		if ((int)n >= 0 && *end == ',') {
			e->kind = AT_SIGNAL;
			e->value = n > 31 ? -1 : n >= 24 ? 4 : n >= 16 ? 3 : n >= 9 ? 2 : n >= 3 ? 1 : 0;
		}
	}
	return e->kind;
}

const char *at_public(const struct at_event *e)
{
	static const char *const reg[] = {
		"not registered", "registered", "searching", "refused by the network",
		"no coverage", "registered abroad (roaming)",
	};
	static char text[80];

	switch (e->kind) {
	case AT_OK:
		return "ok";
	case AT_ERROR:
		if (e->value == 10)
			return "no SIM";
		snprintf(text, sizeof(text), e->value < 0 ? "error" : "error %d", e->value);
		return text;
	case AT_PIN:
		return e->value == PIN_READY ? "SIM: ready" : e->value == PIN_NEEDED ? "SIM: needs its PIN" :
		       e->value == PIN_PUK ? "SIM: blocked, needs its PUK" : "SIM: locked another way";
	case AT_PINS_LEFT:
		snprintf(text, sizeof(text), "%d attempts left", e->value);
		return text;
	case AT_REG:
		snprintf(text, sizeof(text), "%s: %s", e->lte ? "LTE" : "2G/3G",
			 e->value < 6 ? reg[e->value] : "registered for some services");
		return text;
	case AT_SIGNAL:
		if (e->value < 0)
			return "signal: unknown";
		snprintf(text, sizeof(text), "signal: %d of 4", e->value);
		return text;
	default:
		snprintf(text, sizeof(text), "%s", e->name[0] ? e->name : "(another message)");
		return text;
	}
}

#define ADDR_MAX		INET6_ADDRSTRLEN
#define DNS_MAX			4

/* The connection. All of this is personal. */
struct at_data {
	int aid;		/* the connection's number, or -1 */
	int link;		/* the number that +EIF gave it, or -1 */
	int type;
	int down;		/* a link that waits to be confirmed as down, or -1 */
	char ipv4[ADDR_MAX];
	char ipv6[ADDR_MAX];
	char dns[DNS_MAX][ADDR_MAX];
	int dns_count;
};

/* The next field of an answer, without quotes and spaces. NULL: no more */
static char *field(char **rest)
{
	char *p = *rest, *end;

	if (!p)
		return NULL;
	p += strspn(p, " ");
	if (*p == '"') {
		end = strchr(++p, '"');
		if (!end) {
			*rest = NULL;
			return NULL;
		}
		*end++ = 0;
		end = strchr(end, ',');
	} else {
		end = strchr(p, ',');
	}
	*rest = end ? end + 1 : NULL;
	if (end)
		*end = 0;
	return p;
}

/* A small number, or -1 */
static int field_number(char **rest)
{
	char *p = field(rest);
	const char *end;
	int n;

	if (!p)
		return -1;
	n = number_of(p, &end, NUMBER_DIGITS);
	return *end ? -1 : n;
}

/*
 * An address is written as usual, or as 4 or 16 numbers with dots between them,
 * where a mask of the same length may follow. Returns the family, or 0.
 */
static int address(const char *p, char *out)
{
	unsigned char bytes[32];
	const char *end;
	int n = 0, value;

	if (inet_pton(AF_INET6, p, bytes) == 1)
		return inet_ntop(AF_INET6, bytes, out, ADDR_MAX) ? AF_INET6 : 0;
	for (;;) {
		value = number(p, &end);
		if (value < 0 || value > 255 || n == sizeof(bytes))
			return 0;
		bytes[n++] = value;
		if (!*end)
			break;
		if (*end != '.')
			return 0;
		p = end + 1;
	}
	if (n == 4 || n == 8)
		value = AF_INET;
	else if (n == 16 || n == 32)
		value = AF_INET6;
	else
		return 0;
	/* All zero: none */
	for (n = 0; !bytes[n]; n++)
		if (n == (value == AF_INET ? 3 : 15))
			return 0;
	return inet_ntop(value, bytes, out, ADDR_MAX) ? value : 0;
}

static void data_line(struct at_session *s, const char *line)
{
	struct at_data *d = s->data;
	char buf[512], addr[ADDR_MAX], *rest = buf, *p;
	int id, family, i, j;

	snprintf(buf, sizeof(buf), "%s", line);
	if (after(buf, "+EIF:")) {
		rest += strlen("+EIF:");
		id = field_number(&rest);
		p = field(&rest);
		if (id < 0 || id >= EIF_MAX || !p)
			return;
		if (!strcmp(p, "ifup")) {
			d->link = id;
			i = field_number(&rest);
			d->type = i < 0 || i > 999 ? 3 : i;
		} else if (!strcmp(p, "ifdown")) {
			d->down = id;
		}
	} else if (after(buf, "+CGCONTRDP:")) {
		rest += strlen("+CGCONTRDP:");
		id = field_number(&rest);
		field(&rest);
		p = field(&rest);
		/* That one is for calls. */
		if (id < 0 || id > 255 || !p || !strncasecmp(p, "ims", 3) ||
		    (d->aid >= 0 && d->aid != id))
			return;
		d->aid = id;
		field(&rest);
		field(&rest);
		for (i = 0; i < 2 && (p = field(&rest)); i++) {
			if (!address(p, addr))
				continue;
			for (j = 0; j < d->dns_count && strcmp(d->dns[j], addr); j++)
				;
			if (j == d->dns_count && j < DNS_MAX)
				strcpy(d->dns[d->dns_count++], addr);
		}
	} else if (after(buf, "+EPDN:")) {
		rest += strlen("+EPDN:");
		id = field_number(&rest);
		p = field(&rest);
		if (id < 0 || id != d->aid || !p || strcmp(p, "addr"))
			return;
		field(&rest);
		p = field(&rest);
		family = p ? address(p, addr) : 0;
		if (family == AF_INET && !d->ipv4[0])
			strcpy(d->ipv4, addr);
		else if (family == AF_INET6 && !d->ipv6[0])
			strcpy(d->ipv6, addr);
	}
}

long at_now_ms(void)
{
	struct timespec t;

	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

/* The next line that is not empty, within @ms. 1: a line, 0: none, -1: the modem
 * has gone, 2: it waits for text, if s->prompt is set
 */
int at_next_line(struct at_session *s, long ms, struct at_event *e)
{
	struct pollfd p = { .fd = s->fd, .events = POLLIN };
	long end = at_now_ms() + ms, left;
	ssize_t n;
	char c;

	for (;;) {
		left = end - at_now_ms();
		if (left < 0)
			left = 0;
		if (poll(&p, 1, left) < 0) {
			if (errno == EINTR)
				continue;
			return -1;
		}
		if (!p.revents)
			return 0;
		n = read(s->fd, &c, 1);
		if (n < 0 && (errno == EAGAIN || errno == EINTR))
			continue;
		if (n <= 0)
			return -1;
		if (c == '>' && !s->len && s->prompt)
			return 2;
		if (c != '\r' && c != '\n') {
			if (s->len < sizeof(s->line) - 1)
				s->line[s->len++] = c;
			else
				s->skip = 1;
			continue;
		}
		if (!s->len)
			continue;
		s->line[s->len] = 0;
		s->len = 0;
		if (s->skip) {	/* longer than anything that we wait for */
			s->skip = 0;
			strcpy(s->line, "?");
		}
		at_parse(s->line, e);
		if (s->on_line)
			s->on_line(s, s->line);
		return 1;
	}
}

/*
 * Send a command and wait for its end. The last answer of kind @want goes to
 * @found. Returns the kind of the end, AT_OK or AT_ERROR, or AT_GONE.
 */
int at_command(struct at_session *s, const char *cmd, int seconds, enum at_kind want,
	       struct at_event *found)
{
	long end = at_now_ms() + (long)seconds * s->second;
	struct at_event e;
	char buf[160];
	int ret, len;

	if (found)
		memset(found, 0, sizeof(*found));
	if (!(s->allowed ? s->allowed : at_allowed)(cmd) || strlen(cmd) > sizeof(buf) - 2)
		return AT_GONE;
	len = snprintf(buf, sizeof(buf), "%s\r", cmd);
	ret = write(s->fd, buf, len) == len;
	memset(buf, 0, sizeof(buf));
	if (!ret)
		return AT_GONE;
	while (at_now_ms() < end) {
		ret = at_next_line(s, end - at_now_ms(), &e);
		if (ret <= 0)
			return AT_GONE;
		if (found && e.kind == want)
			*found = e;
		if (e.kind == AT_ERROR && found && found->kind != want)
			*found = e;
		if (e.kind == AT_OK || e.kind == AT_ERROR)
			return e.kind;
	}
	return AT_GONE;
}

static void pause_seconds(struct at_session *s, int seconds)
{
	usleep(seconds * s->second * 1000);
}

int at_hello(struct at_session *s)
{
	int i;

	for (i = 0; i < 5; i++)
		if (at_command(s, "ATE0", 1, AT_OK, NULL) == AT_OK)
			return 1;
	fprintf(s->out, "the modem does not answer\n");
	return 0;
}

/*
 * The modem answers before it has finished starting. Switching the SIM on too
 * early makes it crash, so wait until it has nothing more to say.
 */
static int wait_quiet(struct at_session *s)
{
	long end = at_now_ms() + (long)TIME_QUIET_LIMIT * s->second;
	struct at_event e;
	int ret;

	while (at_now_ms() < end) {
		ret = at_next_line(s, (long)TIME_QUIET * s->second, &e);
		if (!ret)
			return 1;
		if (ret < 0)
			break;
	}
	fprintf(s->out, "the modem does not finish starting\n");
	return 0;
}

static int sim_state(struct at_session *s, struct at_event *e)
{
	switch (at_command(s, "AT+CPIN?", TIME_ANSWER, AT_PIN, e)) {
	case AT_OK:
		return e->kind == AT_PIN ? 1 : 0;
	case AT_ERROR:
		return 0;
	default:
		return AT_GONE;
	}
}

static int sim_result(struct at_session *s, const struct at_event *e)
{
	fprintf(s->out, "%s\n", at_public(e));
	switch (e->value) {
	case PIN_READY:
		return AT_DONE;
	case PIN_NEEDED:
		return AT_NEEDS_PIN;
	case PIN_PUK:
		return AT_NEEDS_PUK;
	default:
		return AT_FAILED;
	}
}

/* Switch SIM and radio on, and say what the SIM needs. */
/*
 * Have new messages stored on the SIM. Otherwise the modem only reports them
 * here, and they are lost. The network may deliver as soon as it is registered,
 * so this comes right after the SIM is ready, which may take the modem a while.
 */
static void keep_messages(struct at_session *s)
{
	int i;

	for (i = 0; i < 10; i++) {
		if (at_command(s, "AT+CNMI=2,1,0,0,0", TIME_ANSWER, AT_OK, NULL) == AT_OK)
			return;
		pause_seconds(s, 1);
	}
	fprintf(s->out, "the modem does not keep new messages\n");
}

int at_sim(struct at_session *s)
{
	struct at_event e = { 0 };
	long end;
	int ret, none = 0;

	if (!at_hello(s) || !wait_quiet(s))
		return AT_FAILED;
	fprintf(s->out, "switching SIM and radio on\n");
	/* Nothing may be sent until this has been answered: it would stop it. */
	ret = at_command(s, "AT+EFUN=1", TIME_EFUN, AT_OK, NULL);
	if (ret != AT_OK) {
		fprintf(s->out, ret == AT_GONE ? "no answer to that\n" : "the modem refuses\n");
		return AT_FAILED;
	}
	for (end = at_now_ms() + (long)TIME_SIM * s->second; at_now_ms() < end; pause_seconds(s, 2)) {
		ret = sim_state(s, &e);
		if (ret == AT_GONE) {
			fprintf(s->out, "the modem has gone\n");
			return AT_FAILED;
		}
		if (ret && e.value == PIN_READY)
			keep_messages(s);
		if (ret)
			return sim_result(s, &e);
		/* It needs a moment to find the SIM. */
		none = e.kind == AT_ERROR && e.value == 10 ? none + 1 : 0;
		if (none >= 10)
			break;
	}
	fprintf(s->out, "%s\n", none ? "no SIM" : "the SIM does not get ready");
	return none ? AT_NO_SIM : AT_FAILED;
}

/* Enter the PIN, which comes from s->pin_fd: once, and only with attempts to spare. */
int at_pin(struct at_session *s)
{
	char pin[PIN_MAX + 2] = "", cmd[32];
	struct at_event e;
	size_t len = 0;
	int ret;
	char c;

	if (!at_hello(s) || sim_state(s, &e) != 1) {
		fprintf(s->out, "the SIM does not answer\n");
		return AT_FAILED;
	}
	if (e.value != PIN_NEEDED)
		return sim_result(s, &e);
	if (at_command(s, "AT+EPINC", TIME_ANSWER, AT_PINS_LEFT, &e) != AT_OK || e.kind != AT_PINS_LEFT) {
		fprintf(s->out, "cannot tell how many attempts are left: not trying\n");
		return AT_PIN_REFUSED;
	}
	fprintf(s->out, "%s\n", at_public(&e));
	if (e.value <= PIN_ATTEMPTS_KEEP) {
		fprintf(s->out, "too few: not trying\n");
		return AT_PIN_REFUSED;
	}

	/* modem-pin.py waits for these words. Without them it does not ask. */
	fprintf(s->out, "enter the PIN\n");
	fflush(s->out);
	c = 0;
	while (len < sizeof(pin) - 1 && read(s->pin_fd, &c, 1) == 1 && c != '\n' && c != '\r')
		pin[len++] = c;
	/* Without the end of the line it may be the start of a longer one. */
	ret = (c == '\n' || c == '\r') && is_pin(pin, len);
	if (ret)
		snprintf(cmd, sizeof(cmd), "AT+CPIN=\"%s\"", pin);
	explicit_bzero(pin, sizeof(pin));
	if (!ret) {
		fprintf(s->out, "a PIN has 4 to 8 digits: nothing sent\n");
		return AT_FAILED;
	}
	ret = at_command(s, cmd, TIME_PIN, AT_OK, NULL);
	explicit_bzero(cmd, sizeof(cmd));
	if (ret == AT_GONE) {
		fprintf(s->out, "no answer: the PIN may or may not have been accepted\n");
		return AT_FAILED;
	}
	if (ret != AT_OK) {
		fprintf(s->out, "the PIN was not accepted\n");
		if (at_command(s, "AT+EPINC", TIME_ANSWER, AT_PINS_LEFT, &e) == AT_OK &&
		    e.kind == AT_PINS_LEFT)
			fprintf(s->out, "%s\n", at_public(&e));
		return AT_PIN_REFUSED;
	}
	fprintf(s->out, "PIN accepted\n");
	keep_messages(s);
	return AT_DONE;
}

/* Wait until the phone is in its home network. */
int at_net(struct at_session *s)
{
	static const char *const ask[] = { "AT+CEREG?", "AT+CREG?" };
	long start = at_now_ms(), refused = 0;
	int i, ret, none = 0, last[2] = { -1, -1 };
	struct at_event e;

	if (!at_hello(s))
		return AT_FAILED;
	at_command(s, "AT+CEREG=1", TIME_ANSWER, AT_OK, NULL);
	at_command(s, "AT+CREG=1", TIME_ANSWER, AT_OK, NULL);
	while (at_now_ms() - start < (long)TIME_NET * s->second) {
		/* Without its SIM there is no network to wait for. */
		ret = sim_state(s, &e);
		if (ret == 1 && e.value != PIN_READY)
			return sim_result(s, &e);
		none = !ret && e.kind == AT_ERROR && e.value == 10 ? none + 1 : 0;
		if (none >= 5) {
			fprintf(s->out, "no SIM\n");
			return AT_NO_SIM;
		}
		for (i = 0; i < 2; i++) {
			if (at_command(s, ask[i], TIME_ANSWER, AT_REG, &e) == AT_GONE) {
				fprintf(s->out, "the modem has gone\n");
				return AT_FAILED;
			}
			if (e.kind != AT_REG)
				continue;
			if (e.value != last[i])
				fprintf(s->out, "%ld s: %s\n", (at_now_ms() - start) / s->second, at_public(&e));
			last[i] = e.value;
			if (e.value == 1) {
				if (at_command(s, "AT+CSQ", TIME_ANSWER, AT_SIGNAL, &e) == AT_OK &&
				    e.kind == AT_SIGNAL)
					fprintf(s->out, "%s\n", at_public(&e));
				return AT_DONE;
			}
			if (e.value == 5)
				return AT_NET_REFUSED;
		}
		/* A refusal by one kind of network may be followed by another. */
		if (last[0] != 3 && last[1] != 3)
			refused = 0;
		else if (!refused)
			refused = at_now_ms();
		else if (at_now_ms() - refused > (long)TIME_REFUSED * s->second)
			return AT_NET_REFUSED;
		pause_seconds(s, 2);
	}
	fprintf(s->out, "no network in time\n");
	return AT_FAILED;
}

int at_off(struct at_session *s)
{
	if (!at_hello(s) || at_command(s, "AT+EFUN=0", TIME_EFUN, AT_OK, NULL) != AT_OK) {
		fprintf(s->out, "cannot switch SIM and radio off\n");
		return AT_FAILED;
	}
	fprintf(s->out, "SIM and radio are off\n");
	return AT_DONE;
}

/* Until this is said for a link that is down, the modem keeps it reserved. */
static void confirm_down(struct at_session *s, int seconds)
{
	struct at_data *d = s->data;
	long end = at_now_ms() + (long)seconds * s->second, left;
	struct at_event e;
	char cmd[40];

	while (d->down < 0 && (left = end - at_now_ms()) > 0)
		if (at_next_line(s, left, &e) <= 0)
			return;
	if (d->down < 0)
		return;
	snprintf(cmd, sizeof(cmd), "AT+EIF=%d,\"ifst\",\"down\",0", d->down);
	d->down = -1;
	at_command(s, cmd, TIME_ANSWER, AT_OK, NULL);
}

/* Looks for a connection, and gives it back. */
static int release(struct at_session *s)
{
	struct at_data *d = s->data;
	char cmd[40];
	int ret;

	memset(d, 0, sizeof(*d));
	d->aid = d->link = d->down = -1;
	ret = at_command(s, "AT+CGCONTRDP", TIME_ANSWER, AT_OK, NULL);
	if (ret == AT_GONE)
		return AT_GONE;
	if (d->aid >= 0) {
		snprintf(cmd, sizeof(cmd), "AT+EAPNACT=0,%d,0", d->aid);
		ret = at_command(s, cmd, TIME_DATA, AT_OK, NULL);
		if (ret != AT_OK)
			return ret;
		confirm_down(s, TIME_LINK);
	}
	explicit_bzero(d, sizeof(*d));
	d->aid = d->link = d->down = -1;
	return AT_OK;
}

/* Registered at home? Anything else is an exit code. */
static int at_home(struct at_session *s)
{
	static const char *const ask[] = { "AT+CEREG?", "AT+CREG?" };
	int i, ret, home = 0;
	struct at_event e;

	ret = sim_state(s, &e);
	if (ret != 1) {
		ret = e.kind == AT_ERROR && e.value == 10 ? AT_NO_SIM : AT_FAILED;
		fprintf(s->out, ret == AT_NO_SIM ? "no SIM\n" : "the SIM does not answer\n");
		return ret;
	}
	if (e.value != PIN_READY)
		return sim_result(s, &e);
	for (i = 0; i < 2; i++) {
		if (at_command(s, ask[i], TIME_ANSWER, AT_REG, &e) != AT_OK || e.kind != AT_REG)
			continue;
		if (e.value == 5) {
			fprintf(s->out, "%s: no data\n", at_public(&e));
			return AT_NET_REFUSED;
		}
		home |= e.value == 1;
	}
	if (!home) {
		fprintf(s->out, "not registered: no data\n");
		return AT_FAILED;
	}
	return AT_DONE;
}

static int write_data(struct at_session *s, const char *interface)
{
	struct at_data *d = s->data;
	FILE *out;
	int i, fd;

	unlink(s->data_file);
	fd = open(s->data_file, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
	out = fd < 0 ? NULL : fdopen(fd, "w");
	if (!out)
		return 0;
	/* Above the link, the number counts the connections. */
	fprintf(out, "link=%d\ninterface=%s\naid=%d\n", d->link % 100, interface, d->aid);
	if (d->ipv4[0])
		fprintf(out, "ipv4=%s\n", d->ipv4);
	if (d->ipv6[0])
		fprintf(out, "ipv6=%s\n", d->ipv6);
	for (i = 0; i < d->dns_count; i++)
		fprintf(out, "dns=%s\n", d->dns[i]);
	return !fclose(out);
}

static int activate(struct at_session *s, const char *apn)
{
	struct at_data *d = s->data;
	struct at_event e;
	char cmd[160], interface[16];
	long end;
	int ret;

	ret = at_command(s, "AT+EDALLOW=1", TIME_LINK, AT_OK, &e);
	if (ret == AT_ERROR)
		fprintf(s->out, "allowing data: %s\n", at_public(&e));
	snprintf(cmd, sizeof(cmd), "AT+EAPNACT=1,\"%s\",\"default\",0", apn);
	ret = at_command(s, cmd, TIME_DATA, AT_OK, &e);
	explicit_bzero(cmd, sizeof(cmd));
	if (ret != AT_OK) {
		fprintf(s->out, "no connection: %s\n", ret == AT_GONE ? "no answer" : at_public(&e));
		return 0;
	}
	for (end = at_now_ms() + (long)TIME_LINK * s->second; d->link < 0 && at_now_ms() < end;)
		if (at_next_line(s, end - at_now_ms(), &e) <= 0)
			break;
	if (d->link < 0) {
		fprintf(s->out, "the modem names no link\n");
		return 0;
	}
	snprintf(cmd, sizeof(cmd), "AT+EIF=%d,\"ifst\",\"up\",%d", d->link, d->type);
	at_command(s, cmd, TIME_LINK, AT_OK, NULL);
	at_command(s, "AT+CGCONTRDP", TIME_ANSWER, AT_OK, NULL);
	if (d->aid >= 0) {
		snprintf(cmd, sizeof(cmd), "AT+EPDN=%d,\"addr\"", d->aid);
		at_command(s, cmd, TIME_ANSWER, AT_OK, NULL);
	}
	if (d->down >= 0) {
		fprintf(s->out, "the connection was taken down again\n");
		return 0;
	}
	if (!d->ipv4[0] && !d->ipv6[0]) {
		fprintf(s->out, "the connection has no address\n");
		return 0;
	}
	if (s->interface(s, d->link % 100, interface, sizeof(interface))) {
		fprintf(s->out, "no interface for link %d\n", d->link % 100);
		return 0;
	}
	if (!write_data(s, interface)) {
		fprintf(s->out, "cannot write the addresses\n");
		return 0;
	}
	fprintf(s->out, "data on: link %d%s%s\n", d->link % 100, d->ipv4[0] ? ", IPv4" : "",
		d->ipv6[0] ? ", IPv6" : "");
	return 1;
}

/* One line from s->pin_fd */
static int read_apn(struct at_session *s, char *apn)
{
	size_t len = 0;
	char c = 0;

	while (len < APN_MAX + 1 && read(s->pin_fd, &c, 1) == 1 && c != '\n')
		apn[len++] = c;
	apn[len] = 0;
	if (c == '\n' && is_apn(apn, len))
		return 1;
	fprintf(s->out, "not the name of an access point: nothing sent\n");
	return 0;
}

/*
 * Set the access point for the registration: LTE includes a connection, and a
 * network may refuse the phone, or data later, without the right name. So this
 * comes before at_sim().
 */
int at_apn(struct at_session *s)
{
	char apn[APN_MAX + 2], cmd[2][160];
	int i, ret = AT_DONE;

	if (!read_apn(s, apn))
		return AT_FAILED;
	if (!apn[0]) {
		fprintf(s->out, "no name: nothing sent\n");
		return AT_FAILED;
	}
	if (!at_hello(s) || !wait_quiet(s))
		return AT_FAILED;
	snprintf(cmd[0], sizeof(cmd[0]), "AT+CGDCONT=1,\"IPV4V6\",\"%s\"", apn);
	snprintf(cmd[1], sizeof(cmd[1]),
		 "AT+EIAAPN=\"%s\",0,\"IPV4V6\",\"IPV4V6\",1,\"\",\"\"", apn);
	for (i = 0; i < 2 && ret == AT_DONE; i++)
		if (at_command(s, cmd[i], TIME_ANSWER, AT_OK, NULL) != AT_OK)
			ret = AT_FAILED;
	explicit_bzero(apn, sizeof(apn));
	explicit_bzero(cmd, sizeof(cmd));
	fprintf(s->out, ret == AT_DONE ? "access point set\n" : "the modem refuses the access point\n");
	return ret;
}

/*
 * Connect to the access point whose name comes from s->pin_fd, or if the line
 * is empty to the one that modem and network choose. At home only. The
 * addresses go to s->data_file and are not shown.
 */
int at_data_on(struct at_session *s)
{
	struct at_data d = { .aid = -1, .link = -1, .down = -1 };
	char apn[APN_MAX + 2];
	int ret;

	unlink(s->data_file);
	if (!read_apn(s, apn))
		return AT_FAILED;
	if (!at_hello(s))
		return AT_FAILED;
	ret = at_home(s);
	if (ret)
		return ret;
	s->data = &d;
	s->on_line = data_line;
	if (release(s) != AT_OK) {
		fprintf(s->out, "an old connection does not go\n");
		ret = AT_FAILED;
	} else if (!activate(s, apn)) {
		confirm_down(s, 0);
		release(s);
		ret = AT_FAILED;
	}
	explicit_bzero(apn, sizeof(apn));
	explicit_bzero(&d, sizeof(d));
	s->data = NULL;
	s->on_line = NULL;
	return ret;
}

int at_data_off(struct at_session *s)
{
	struct at_data d = { .aid = -1, .link = -1, .down = -1 };
	int ret;

	unlink(s->data_file);
	if (!at_hello(s))
		return AT_FAILED;
	s->data = &d;
	s->on_line = data_line;
	ret = release(s);
	s->data = NULL;
	s->on_line = NULL;
	explicit_bzero(&d, sizeof(d));
	fprintf(s->out, ret == AT_OK ? "data off\n" : "the connection does not go\n");
	return ret == AT_OK ? AT_DONE : AT_FAILED;
}
