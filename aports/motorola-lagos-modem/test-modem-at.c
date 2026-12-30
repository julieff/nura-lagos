/* SPDX-License-Identifier: GPL-2.0-only */
/* Runs on any PC: an imitation of the modem on a pseudo terminal. */
#define _GNU_SOURCE
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <pty.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

#include "modem-at.h"

static int failed, checks;
#define CHECK(c) do { checks++; if (!(c)) { failed++; \
	fprintf(stderr, "%s:%d: %s\n", __func__, __LINE__, #c); } } while (0)
#define EQ(a, b) do { long long a_ = (a), b_ = (b); checks++; if (a_ != b_) { failed++; \
	fprintf(stderr, "%s:%d: %s is %lld, not %lld\n", __func__, __LINE__, #a, a_, b_); } } while (0)

static void test_allowed(void)
{
	static const char *const yes[] = { "AT", "ATE0", "AT+EFUN=1", "AT+EFUN=0", "AT+CPIN?",
		"AT+EPINC", "AT+CPIN=\"1234\"", "AT+CPIN=\"12345678\"", "AT+CREG=1", "AT+CEREG=1",
		"AT+CREG?", "AT+CEREG?", "AT+CSQ",
		"AT+EDALLOW=1", "AT+CGCONTRDP", "AT+EAPNACT=1,\"\",\"default\",0",
		"AT+EAPNACT=1,\"internet.example-1\",\"default\",0", "AT+EAPNACT=0,3,0",
		"AT+EPDN=3,\"addr\"", "AT+EIF=100,\"ifst\",\"up\",3", "AT+EIF=0,\"ifst\",\"down\",0",
		"AT+CGDCONT=1,\"IPV4V6\",\"web.example\"",
		"AT+EIAAPN=\"web.example\",0,\"IPV4V6\",\"IPV4V6\",1,\"\",\"\"" };
	static const char *const no[] = { "", "AT+CIMI", "AT+CCID", "AT+ICCID", "AT+CGSN", "AT+CNUM",
		"ATD112;", "ATD*100#", "AT+CMGS=1", "AT+CMGL=4", "AT+CLCK=\"SC\",0,\"1234\"",
		"AT+CPWD=\"SC\",\"1\",\"2\"", "AT+EGMR=1,7", "AT+CPIN=\"123\"", "AT+CPIN=\"123456789\"",
		"AT+CPIN=\"12a4\"", "AT+CPIN=\"1234\",\"5678\"", "AT+CPIN=\"1234\";+CIMI",
		"AT+CSQ;+CIMI", "AT+CSQ\rAT+CIMI", "AT\nAT+CIMI", "AT+CSQ ", "at+cimi", "AT+EFUN=2",
		"AT+CPIN=1234", "AT+CPIN=\"1234\"\r", "AT+EDALLOW=0", "AT+CGCONTRDP=1",
		"AT+EAPNACT=1,\"a\"b\",\"default\",0", "AT+EAPNACT=1,\"a;b\",\"default\",0",
		"AT+EAPNACT=1,\"a\",\"default\",0;+CIMI", "AT+EAPNACT=1,\"a\",\"ims\",0",
		"AT+EAPNACT=1,\"a\rATD112;\",\"default\",0", "AT+EAPNACT=0,,0", "AT+EAPNACT=0,3,1",
		"AT+EPDN=3,\"addr\";+CIMI", "AT+EPDN=\"addr\"", "AT+EIF=1,\"ifst\",\"up\",3;+CIMI",
		"AT+EIF=1,\"ifst\",\"up\"", "AT+EROAM=1", "AT+CGACT=1",
		"AT+CGDCONT=2,\"IPV4V6\",\"a\"", "AT+CGDCONT=1,\"IPV4V6\",\"a\";+CIMI" };
	size_t i;

	for (i = 0; i < sizeof(yes) / sizeof(*yes); i++)
		if (!at_allowed(yes[i])) { failed++; fprintf(stderr, "refused: %s\n", yes[i]); }
	for (i = 0; i < sizeof(no) / sizeof(*no); i++)
		if (at_allowed(no[i])) { failed++; fprintf(stderr, "allowed: %s\n", no[i]); }
	checks += i;
}

static void test_parse(void)
{
	static const struct { const char *line; enum at_kind kind; int value, lte; } want[] = {
		{ "OK", AT_OK, 0, 0 },
		{ "ERROR", AT_ERROR, -1, 0 },
		{ "+CME ERROR: 10", AT_ERROR, 10, 0 },
		{ "+CME ERROR: 65535", AT_ERROR, 65535, 0 },
		{ "+CME ERROR: 1234567", AT_ERROR, -1, 0 },
		{ "+CME ERROR:", AT_ERROR, -1, 0 },
		{ "+CPIN: READY", AT_PIN, PIN_READY, 0 },
		{ "+CPIN: SIM PIN", AT_PIN, PIN_NEEDED, 0 },
		{ "+CPIN: SIM PUK", AT_PIN, PIN_PUK, 0 },
		{ "+CPIN: PH-NET PIN", AT_PIN, PIN_OTHER_LOCK, 0 },
		{ "+CPIN: SIM PIN2", AT_PIN, PIN_OTHER_LOCK, 0 },
		{ "+EPINC: 3, 3, 10, 10", AT_PINS_LEFT, 3, 0 },
		{ "+EPINC: 1,3,10,10", AT_PINS_LEFT, 1, 0 },
		{ "+CREG: 1,2", AT_REG, 2, 0 },
		{ "+CREG: 1", AT_REG, 1, 0 },
		{ "+CEREG: 1,1", AT_REG, 1, 1 },
		{ "+CEREG: 2,5,\"1A2B\",\"01234567\",7", AT_REG, 5, 1 },
		{ "+CEREG: 1,\"1A2B\",\"01234567\",7", AT_REG, 1, 1 },
		{ "+CSQ: 99, 99", AT_SIGNAL, -1, 0 },
		{ "+CSQ: 0,0", AT_SIGNAL, 0, 0 },
		{ "+CSQ: 31, 99", AT_SIGNAL, 4, 0 },
		{ "+CREG: x", AT_OTHER, 0, 0 },
		{ "+EPINC: ", AT_OTHER, 0, 0 },
		{ "OKAY", AT_OTHER, 0, 0 },
		{ "", AT_OTHER, 0, 0 },
	};
	/* Made up, but of the right form */
	static const char *const secret[] = { "001010123456789", "+EUSIM: 8942101234567890123",
		"+CNUM: ,\"+421900123456\",145", "+COPS: 0,0,\"Example Mobile\",7",
		"+ECELL: 1,7,30583465,4321", "+CREG: 1,\"1A2B\",\"01234567\",7", "AT+CPIN=\"4711\"",
		"+CME ERROR: SIM 001010123456789", "+CPIN: 4711", "+EPINC: 001010123456789",
		"+001010123456789: 1", "+CMT: \"+421900123456\"", "Example Mobile" };
	static const char *const never[] = { "0010101", "8942101", "421900", "Example", "3058346",
		"1A2B", "0123456", "4711", "4321" };
	struct at_event e;
	char longline[10001];
	size_t i, j;

	for (i = 0; i < sizeof(want) / sizeof(*want); i++) {
		at_parse(want[i].line, &e);
		if (e.kind != want[i].kind || (e.kind != AT_OTHER && (e.value != want[i].value ||
		    (e.kind == AT_REG && e.lte != want[i].lte)))) {
			failed++;
			fprintf(stderr, "%s: kind %d value %d lte %d\n", want[i].line, e.kind, e.value, e.lte);
		}
		checks++;
	}
	for (i = 0; i < sizeof(secret) / sizeof(*secret); i++) {
		at_parse(secret[i], &e);
		for (j = 0; j < sizeof(never) / sizeof(*never); j++)
			CHECK(!strstr(at_public(&e), never[j]));
	}
	memset(longline, '7', 10000);
	longline[10000] = 0;
	at_parse(longline, &e);
	CHECK(strlen(at_public(&e)) < 80);
}

/* ---- the imitation ---- */
struct fake {
	int fd;
	/* how it behaves */
	int sim;		/* 0: none, 1: ready, 2: PIN, 3: PUK */
	int left;
	const char *pin;
	int dead, dies, reg;
	int noisy_ms, efun_ms;
	int efun_error, pin_silent;
	int data;		/* 1: allowed; see answer_data() */
	int bound, late, both, two, no_addr, falls, link;
	/* what went wrong or happened */
	int crashed, efun, pins, asked, stop, keeps, busy;
	char seen[4096];
};

static long now_ms(void)
{
	struct timespec t;

	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

static void say(struct fake *f, const char *text)
{
	char buf[256];
	size_t i, n = snprintf(buf, sizeof(buf), "\r\n%s\r\n", text);

	/* in pieces, as the real one does */
	for (i = 0; i < n; i += 7)
		if (write(f->fd, buf + i, n - i < 7 ? n - i : 7) < 0)
			return;
}

/* Its addresses are from the ranges for documentation. */
static int answer_data(struct fake *f, const char *cmd)
{
	char buf[256];

	if (!strcmp(cmd, "AT+CGCONTRDP")) {
		if (f->two)
			say(f, "+CGCONTRDP: 1,6,\"ims.MNC001.MCC001.GPRS\",\"\",\"\",\"198.51.100.9\"");
		if (f->bound) {
			say(f, "+CGCONTRDP: 3,5,\"web.example.MNC001.MCC001.GPRS\",\"192.0.2.7.255.255.255.0\",\"\",\"198.51.100.1\",\"198.51.100.2\"");
			if (f->both)
				say(f, "+CGCONTRDP: 3,5,\"web.example.MNC001.MCC001.GPRS\",\"\",\"\",\"32.1.13.184.0.0.0.0.0.0.0.0.0.0.0.83\"");
		}
		say(f, "OK");
	} else if (!strncmp(cmd, "AT+EAPNACT=1,", 13)) {
		if (f->bound || f->data != 1) {	/* released first, or refused */
			say(f, "+CME ERROR: 3843");
			return 1;
		}
		f->bound = 1;
		if (f->late)
			say(f, "OK");
		snprintf(buf, sizeof(buf), "+EIF: %d, ifup, 3, 1500", 100 + f->link);
		say(f, buf);
		if (!f->late)
			say(f, "OK");
		if (f->falls)
			say(f, "+EIF: 100, ifdown, 0");
	} else if (!strncmp(cmd, "AT+EAPNACT=0,", 13)) {
		CHECK(!strcmp(cmd, "AT+EAPNACT=0,3,0"));
		f->bound = 0;
		say(f, "OK");
		snprintf(buf, sizeof(buf), "+EIF: %d, ifdown, 0", 100 + f->link);
		say(f, buf);
	} else if (!strcmp(cmd, "AT+EPDN=3,\"addr\"")) {
		if (!f->no_addr)
			say(f, "+EPDN: 3, \"addr\", 1, \"192.0.2.7\"");
		if (f->both)
			say(f, "+EPDN: 3, \"addr\", 2, \"fe80::1234:5678\"");
		say(f, "OK");
	} else {
		return 0;
	}
	return 1;
}

static void answer(struct fake *f, const char *cmd, long start)
{
	struct pollfd p = { .fd = f->fd, .events = POLLIN };
	char want[32];

	strncat(f->seen, cmd, sizeof(f->seen) - strlen(f->seen) - 2);
	strcat(f->seen, "|");
	if (f->dead)
		return;
	if (answer_data(f, cmd))
		return;
	if (!strcmp(cmd, "AT+EFUN=1")) {
		f->efun++;
		if (now_ms() - start < f->noisy_ms) {
			f->crashed = 1;		/* it was still starting */
			return;
		}
		/* any byte now stops it */
		if (poll(&p, 1, f->efun_ms) > 0) {
			f->crashed = 2;
			return;
		}
		if (f->dies) {
			close(f->fd);
			f->stop = 1;
			return;
		}
		say(f, "+EIND: 32");
		say(f, f->efun_error ? "ERROR" : "OK");
	} else if (!strcmp(cmd, "AT+CPIN?")) {
		say(f, f->sim == 0 ? "+CME ERROR: 10" : f->sim == 1 ? "+CPIN: READY" :
		    f->sim == 2 ? "+CPIN: SIM PIN" : "+CPIN: SIM PUK");
		if (f->sim)
			say(f, "OK");
	} else if (!strcmp(cmd, "AT+CNMI=2,1,0,0,0")) {
		/* It reads the messages on the SIM first. */
		f->keeps = f->sim == 1 && --f->busy < 0;
		say(f, f->keeps ? "OK" : "+CMS ERROR: 302");
	} else if (!strcmp(cmd, "AT+EPINC")) {
		snprintf(want, sizeof(want), "+EPINC: %d, 3, 10, 10", f->left);
		say(f, want);
		say(f, "OK");
	} else if (!strncmp(cmd, "AT+CPIN=", 8)) {
		f->pins++;
		snprintf(want, sizeof(want), "AT+CPIN=\"%s\"", f->pin);
		if (f->pin_silent) {
			f->seen[0] = 0;
		} else if (!strcmp(cmd, want)) {
			f->sim = 1;
			say(f, "OK");
		} else {
			f->left--;
			say(f, "+CME ERROR: 16");
		}
	} else if (!f->sim && strstr(cmd, "REG?")) {
		say(f, "+CME ERROR: 10");
	} else if (!strcmp(cmd, "AT+CEREG?")) {
		if (f->reg == 1 && ++f->asked > 1)
			say(f, "+CEREG: 1,1,\"1A2B\",\"01234567\",7");
		else
			say(f, f->reg == 3 ? "+CEREG: 1,3" : f->reg == 5 ? "+CEREG: 1,5" : "+CEREG: 1,2");
		say(f, "OK");
	} else if (!strcmp(cmd, "AT+CREG?")) {
		say(f, f->reg == 3 ? "+CREG: 1,3" : "+CREG: 1,2");
		say(f, "OK");
	} else if (!strcmp(cmd, "AT+CSQ")) {
		say(f, "+CSQ: 22, 99");
		say(f, "OK");
	} else {
		say(f, "OK");
	}
}

static void *fake_modem(void *arg)
{
	struct fake *f = arg;
	long start = now_ms(), last = 0;
	char cmd[128];
	size_t len = 0;
	char c;

	while (!f->stop) {
		struct pollfd p = { .fd = f->fd, .events = POLLIN };

		if (!f->dead && now_ms() - start < f->noisy_ms && now_ms() - last > 10) {
			say(f, "+EIND: 64");
			last = now_ms();
		}
		if (poll(&p, 1, 3) <= 0)
			continue;
		if (read(f->fd, &c, 1) != 1)
			break;
		if (c != '\r') {
			if (len < sizeof(cmd) - 1)
				cmd[len++] = c;
			continue;
		}
		cmd[len] = 0;
		len = 0;
		answer(f, cmd, start);
	}
	return NULL;
}

static char output[8192];
static char data_file[64];
static int interface_fails;

static int fake_interface(struct at_session *s, int link, char *name, size_t size)
{
	(void)s;
	snprintf(name, size, "net%d", link);
	return interface_fails;
}

static int run(struct fake *f, int (*what)(struct at_session *), const char *pin)
{
	struct at_session s = { .second = 20 };
	int slave, pins[2], ret;
	struct termios t;
	pthread_t thread;
	FILE *out;

	if (openpty(&f->fd, &slave, NULL, NULL, NULL) || pipe(pins))
		abort();
	tcgetattr(slave, &t);
	cfmakeraw(&t);
	tcsetattr(slave, TCSANOW, &t);
	fcntl(slave, F_SETFL, O_NONBLOCK);
	if (pin && write(pins[1], pin, strlen(pin)) < 0)
		abort();
	close(pins[1]);
	memset(output, 0, sizeof(output));
	out = fmemopen(output, sizeof(output) - 1, "w");
	s.fd = slave;
	s.pin_fd = pins[0];
	s.out = out;
	s.data_file = data_file;
	s.interface = fake_interface;
	pthread_create(&thread, NULL, fake_modem, f);
	ret = what(&s);
	f->stop = 1;
	pthread_join(thread, NULL);
	fclose(out);
	close(slave);
	close(pins[0]);
	if (!f->dies)
		close(f->fd);
	return ret;
}

static void test_sim(void)
{
	struct fake f = { .sim = 1, .noisy_ms = 100, .efun_ms = 200 };

	EQ(run(&f, at_sim, NULL), AT_DONE);
	EQ(f.crashed, 0);
	EQ(f.efun, 1);
	CHECK(strstr(output, "SIM: ready"));
	/* Messages may be waiting in the network. */
	EQ(f.keeps, 1);
	f = (struct fake){ .sim = 1, .efun_ms = 20, .busy = 3 };
	EQ(run(&f, at_sim, NULL), AT_DONE);
	EQ(f.keeps, 1);
	f = (struct fake){ .sim = 1, .efun_ms = 20, .busy = 100 };
	EQ(run(&f, at_sim, NULL), AT_DONE);
	CHECK(strstr(output, "does not keep new messages"));
	f = (struct fake){ .sim = 2, .noisy_ms = 100, .efun_ms = 200 };
	EQ(run(&f, at_sim, NULL), AT_NEEDS_PIN);
	EQ(f.pins, 0);
	f = (struct fake){ .sim = 3, .efun_ms = 20 };
	EQ(run(&f, at_sim, NULL), AT_NEEDS_PUK);
	f = (struct fake){ .sim = 0, .efun_ms = 20 };
	EQ(run(&f, at_sim, NULL), AT_NO_SIM);
	f = (struct fake){ .dead = 1 };
	EQ(run(&f, at_sim, NULL), AT_FAILED);
	EQ(f.efun, 0);
	f = (struct fake){ .sim = 1, .dies = 1, .efun_ms = 20 };
	EQ(run(&f, at_sim, NULL), AT_FAILED);
	/* refused: then the SIM may answer all the same */
	f = (struct fake){ .sim = 1, .efun_ms = 20, .efun_error = 1 };
	EQ(run(&f, at_sim, NULL), AT_FAILED);
	CHECK(!strstr(output, "ready"));
	/* never quiet: not switched on */
	f = (struct fake){ .sim = 1, .noisy_ms = 100000 };
	EQ(run(&f, at_sim, NULL), AT_FAILED);
	EQ(f.efun, 0);
}

static void test_pin(void)
{
	struct fake f = { .sim = 2, .left = 3, .pin = "4711" };

	EQ(run(&f, at_pin, "4711\n"), AT_DONE);
	EQ(f.pins, 1);
	EQ(f.keeps, 1);
	CHECK(!strstr(output, "4711"));
	f = (struct fake){ .sim = 2, .left = 3, .pin = "4711" };
	EQ(run(&f, at_pin, "1234\n"), AT_PIN_REFUSED);
	EQ(f.pins, 1);
	CHECK(!strstr(output, "1234"));
	CHECK(strstr(output, "2 attempts left"));
	f = (struct fake){ .sim = 2, .left = 2, .pin = "4711" };
	EQ(run(&f, at_pin, "4711\n"), AT_PIN_REFUSED);
	EQ(f.pins, 0);
	f = (struct fake){ .sim = 3, .left = 0, .pin = "4711" };
	EQ(run(&f, at_pin, "4711\n"), AT_NEEDS_PUK);
	EQ(f.pins, 0);
	f = (struct fake){ .sim = 1, .left = 3, .pin = "4711" };
	EQ(run(&f, at_pin, "4711\n"), AT_DONE);
	EQ(f.pins, 0);
	/* asked for only when it will be used */
	CHECK(!strstr(output, "enter the PIN"));
	f = (struct fake){ .sim = 2, .left = 2, .pin = "4711" };
	run(&f, at_pin, "4711\n");
	CHECK(!strstr(output, "enter the PIN"));
	/* no answer: it may have been accepted, so nothing more is sent */
	f = (struct fake){ .sim = 2, .left = 3, .pin = "4711", .pin_silent = 1 };
	EQ(run(&f, at_pin, "4711\n"), AT_FAILED);
	EQ(f.pins, 1);
	CHECK(!f.seen[0]);
	CHECK(strstr(output, "enter the PIN") && !strstr(output, "not accepted"));
	/* cut off: not the whole PIN */
	f = (struct fake){ .sim = 2, .left = 3, .pin = "4711" };
	EQ(run(&f, at_pin, "4711"), AT_FAILED);
	EQ(f.pins, 0);
	/* not a PIN: nothing is sent */
	f = (struct fake){ .sim = 2, .left = 3, .pin = "4711" };
	EQ(run(&f, at_pin, "47\"1;\n"), AT_FAILED);
	EQ(f.pins, 0);
	f = (struct fake){ .sim = 2, .left = 3, .pin = "4711" };
	EQ(run(&f, at_pin, ""), AT_FAILED);
	EQ(f.pins, 0);
}

static void test_net(void)
{
	struct fake f = { .sim = 1, .reg = 1 };

	EQ(run(&f, at_net, NULL), AT_DONE);
	CHECK(strstr(output, "registered"));
	CHECK(strstr(output, "signal: 3 of 4"));
	CHECK(!strstr(output, "1A2B") && !strstr(output, "01234567"));
	f = (struct fake){ .sim = 1, .reg = 3 };
	EQ(run(&f, at_net, NULL), AT_NET_REFUSED);
	f = (struct fake){ .sim = 1, .reg = 5 };
	EQ(run(&f, at_net, NULL), AT_NET_REFUSED);
	CHECK(strstr(output, "abroad"));
	f = (struct fake){ .sim = 1, .reg = 2 };
	EQ(run(&f, at_net, NULL), AT_FAILED);
	/* no SIM, or a locked one, is not a matter of the network */
	f = (struct fake){ .sim = 0 };
	EQ(run(&f, at_net, NULL), AT_NO_SIM);
	CHECK(strstr(output, "no SIM"));
	f = (struct fake){ .sim = 2 };
	EQ(run(&f, at_net, NULL), AT_NEEDS_PIN);
	f = (struct fake){ .sim = 3 };
	EQ(run(&f, at_net, NULL), AT_NEEDS_PUK);
	f = (struct fake){ .sim = 1 };
	EQ(run(&f, at_off, NULL), AT_DONE);
	CHECK(strstr(f.seen, "AT+EFUN=0|"));
}

static char data[1024];

static int read_data(void)
{
	FILE *in = fopen(data_file, "r");

	memset(data, 0, sizeof(data));
	if (!in)
		return 0;
	if (!fread(data, 1, sizeof(data) - 1, in))
		data[0] = 0;
	fclose(in);
	return 1;
}

static void nothing_shown(void)
{
	static const char *const never[] = { "192.0.2", "198.51", "2001:db8", "fe80", "example", "MNC", "32.1" };
	size_t i;

	for (i = 0; i < sizeof(never) / sizeof(*never); i++)
		CHECK(!strstr(output, never[i]));
}

#define CONNECTED .sim = 1, .reg = 1, .asked = 1, .data = 1

static void test_apn(void)
{
	struct fake f = { .sim = 0 };

	EQ(run(&f, at_apn, "web.example\n"), AT_DONE);
	CHECK(strstr(f.seen, "AT+CGDCONT=1,\"IPV4V6\",\"web.example\"|"
			     "AT+EIAAPN=\"web.example\",0,\"IPV4V6\",\"IPV4V6\",1,\"\",\"\"|"));
	nothing_shown();
	/* It answers before it has started: wait, as for the SIM. */
	f = (struct fake){ .noisy_ms = 100000 };
	EQ(run(&f, at_apn, "web.example\n"), AT_FAILED);
	CHECK(!strstr(f.seen, "EIAAPN"));
	f = (struct fake){ .sim = 0 };
	EQ(run(&f, at_apn, "a\";+CIMI\n"), AT_FAILED);
	CHECK(!f.seen[0]);
	f = (struct fake){ .sim = 0 };
	EQ(run(&f, at_apn, "\n"), AT_FAILED);
	CHECK(!f.seen[0]);
}

static void test_data(void)
{
	struct fake f = { CONNECTED };
	struct stat st;

	snprintf(data_file, sizeof(data_file), "/tmp/test-modem-at.%d", (int)getpid());
	unlink(data_file);
	EQ(run(&f, at_data_on, "web.example\n"), AT_DONE);
	CHECK(strstr(output, "data on: link 0, IPv4"));
	CHECK(!strstr(output, "IPv6"));
	nothing_shown();
	CHECK(strstr(f.seen, "|AT+EAPNACT=1,\"web.example\",\"default\",0|AT+EIF=100,\"ifst\",\"up\",3|"));
	CHECK(read_data());
	CHECK(!strcmp(data, "link=0\ninterface=net0\naid=3\nipv4=192.0.2.7\ndns=198.51.100.1\ndns=198.51.100.2\n"));
	EQ(stat(data_file, &st), 0);
	EQ(st.st_mode & 0777, 0600);

	/* once more: the old one is released, and its link confirmed */
	f = (struct fake){ CONNECTED, .bound = 1 };
	EQ(run(&f, at_data_on, "web.example\n"), AT_DONE);
	CHECK(strstr(f.seen, "AT+EAPNACT=0,3,0|AT+EIF=100,\"ifst\",\"down\",0|AT+EDALLOW=1|AT+EAPNACT=1"));

	/* off, twice */
	f = (struct fake){ CONNECTED, .bound = 1 };
	EQ(run(&f, at_data_off, NULL), AT_DONE);
	CHECK(strstr(f.seen, "AT+EAPNACT=0,3,0|AT+EIF=100,\"ifst\",\"down\",0|"));
	CHECK(!read_data());
	EQ(f.bound, 0);
	f = (struct fake){ CONNECTED };
	EQ(run(&f, at_data_off, NULL), AT_DONE);
	CHECK(!strstr(f.seen, "EAPNACT"));

	/* no name: left to the modem. Its answer comes late, with two families,
	 * beside a connection for calls that is none of our business.
	 */
	f = (struct fake){ CONNECTED, .late = 1, .both = 1, .two = 1, .link = 2 };
	EQ(run(&f, at_data_on, "\n"), AT_DONE);
	CHECK(strstr(f.seen, "AT+EAPNACT=1,\"\",\"default\",0|AT+EIF=102,\"ifst\",\"up\",3|"));
	CHECK(!strstr(f.seen, "AT+EAPNACT=0"));
	CHECK(strstr(output, "data on: link 2, IPv4, IPv6"));
	nothing_shown();
	CHECK(read_data());
	CHECK(!strcmp(data, "link=2\ninterface=net2\naid=3\nipv4=192.0.2.7\nipv6=fe80::1234:5678\n"
			    "dns=198.51.100.1\ndns=198.51.100.2\ndns=2001:db8::53\n"));

	/* Above the link the number counts the connections since the start. */
	f = (struct fake){ CONNECTED, .link = 123411 };
	EQ(run(&f, at_data_on, "\n"), AT_DONE);
	CHECK(strstr(f.seen, "|AT+EIF=123511,\"ifst\",\"up\",3|"));
	CHECK(strstr(output, "data on: link 11, IPv4"));
	f = (struct fake){ CONNECTED, .link = 123411, .bound = 1 };
	EQ(run(&f, at_data_off, ""), AT_DONE);
	CHECK(strstr(f.seen, "|AT+EIF=123511,\"ifst\",\"down\",0|"));

	/* refused by the network */
	f = (struct fake){ CONNECTED };
	f.data = 2;
	EQ(run(&f, at_data_on, "web.example\n"), AT_FAILED);
	CHECK(strstr(output, "error 3843"));
	CHECK(!read_data());
	/* taken down again at once */
	f = (struct fake){ CONNECTED, .falls = 1 };
	EQ(run(&f, at_data_on, "web.example\n"), AT_FAILED);
	CHECK(strstr(output, "taken down"));
	CHECK(strstr(f.seen, "\"down\",0|"));
	CHECK(!read_data());
	/* without an address: not left on */
	f = (struct fake){ CONNECTED, .no_addr = 1 };
	EQ(run(&f, at_data_on, "web.example\n"), AT_FAILED);
	EQ(f.bound, 0);
	CHECK(!read_data());
	/* a name that is none: nothing sent */
	f = (struct fake){ CONNECTED };
	EQ(run(&f, at_data_on, "a\";+CIMI\n"), AT_FAILED);
	CHECK(!strstr(f.seen, "EDALLOW") && !strstr(f.seen, "EAPNACT"));
	/* cut off */
	f = (struct fake){ CONNECTED };
	EQ(run(&f, at_data_on, "web"), AT_FAILED);
	CHECK(!strstr(f.seen, "EAPNACT"));
	/* abroad, not registered, no SIM: never */
	f = (struct fake){ .sim = 1, .reg = 5, .data = 1 };
	EQ(run(&f, at_data_on, "\n"), AT_NET_REFUSED);
	CHECK(!strstr(f.seen, "EDALLOW") && !strstr(f.seen, "EAPNACT"));
	f = (struct fake){ .sim = 1, .reg = 2, .data = 1 };
	EQ(run(&f, at_data_on, "\n"), AT_FAILED);
	CHECK(!strstr(f.seen, "EAPNACT"));
	f = (struct fake){ .sim = 0, .data = 1 };
	EQ(run(&f, at_data_on, "\n"), AT_NO_SIM);
	/* Connected, but nobody could use it. */
	f = (struct fake){ CONNECTED };
	interface_fails = 1;
	EQ(run(&f, at_data_on, "\n"), AT_FAILED);
	CHECK(strstr(f.seen, "AT+EAPNACT=0,"));
	EQ(access(data_file, F_OK), -1);
	interface_fails = 0;
	unlink(data_file);
}

int main(int argc, char **argv)
{
	time_t end;

	test_allowed();
	test_parse();
	test_sim();
	test_pin();
	test_net();
	test_apn();
	test_data();
	if (argc > 1) {
		static const char *const start[] = { "+CPIN: ", "+EPINC: ", "+CREG: ", "+CEREG: ",
			"+CSQ: ", "+CME ERROR: ", "+", "" };
		struct at_event e;
		char line[300];
		unsigned long n = 0;
		size_t len, i;

		srand(1);
		for (end = time(NULL) + atoi(argv[1]); time(NULL) < end; n++) {
			strcpy(line, start[rand() % 8]);
			len = strlen(line);
			for (i = rand() % 200; i; i--)
				line[len++] = rand() % 2 ? "0123456789,\" "[rand() % 13] : rand() % 255 + 1;
			line[len] = 0;
			at_parse(line, &e);
			if (strlen(at_public(&e)) > 79)
				CHECK(!"long");
		}
		printf("%lu random lines\n", n);
	}
	printf("%d checks, %d failed\n", checks, failed);
	return failed != 0;
}
