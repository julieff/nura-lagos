/* SPDX-License-Identifier: GPL-2.0-only */
/* Runs on any PC: an imitation of the modem on a pseudo terminal. */
#define _GNU_SOURCE
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <pty.h>
#include <stdlib.h>
#include <string.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

#include "modem-sms.h"

static int failed, checks;
#define CHECK(c) do { checks++; if (!(c)) { failed++; \
	fprintf(stderr, "%s:%d: %s\n", __func__, __LINE__, #c); } } while (0)
#define EQ(a, b) do { long long a_ = (a), b_ = (b); checks++; if (a_ != b_) { failed++; \
	fprintf(stderr, "%s:%d: %s is %lld, not %lld\n", __func__, __LINE__, #a, a_, b_); } } while (0)
#define SAME(a, b) do { checks++; if (strcmp(a, b)) { failed++; \
	fprintf(stderr, "%s:%d: '%s' is not '%s'\n", __func__, __LINE__, a, b); } } while (0)

static char *repeat(const char *what, int n)
{
	static char buf[2000];

	for (buf[0] = 0; n; n--)
		strcat(buf, what);
	return buf;
}

static void test_pack(void)
{
	struct sms_size z;
	char hex[SMS_HEX_MAX];

	/* The example that all descriptions of the format use */
	EQ(sms_pack("+46708251358", "hellohello", hex, sizeof(hex), &z), SMS_OK);
	SAME(hex, "0001000B916407281553F800000AE8329BFD4697D9EC37");
	EQ(z.tpdu, 22);
	EQ(z.used, 10);
	EQ(z.max, 160);
	/* a number inside the country, even count of digits */
	EQ(sms_pack("0900123456", "a", hex, sizeof(hex), &z), SMS_OK);
	SAME(hex, "0001000A819000214365000001" "61");
	/* in the alphabet: umlauts, and signs that take two places */
	EQ(sms_pack("0900123456", "\xc3\xa4\xc3\x9f\xe2\x82\xac", hex, sizeof(hex), &z), SMS_OK);
	SAME(hex, "0001000A819000214365000004" "7BCF" "A60C");
	EQ(z.used, 4);
	/* not in it: all of it in 16 bits */
	EQ(sms_pack("0900123456", "\xc5\xa1" "a", hex, sizeof(hex), &z), SMS_OK);
	SAME(hex, "0001000A81900021436500080401610061");
	EQ(z.max, 70);
	EQ(sms_pack("0900123456", "\xf0\x9f\x98\x80", hex, sizeof(hex), &z), SMS_OK);
	SAME(hex, "0001000A8190002143650008" "04D83DDE00");
	EQ(z.used, 2);
	/* lengths */
	EQ(sms_pack("0900123456", repeat("a", 160), hex, sizeof(hex), &z), SMS_OK);
	EQ(z.tpdu, 152);	/* 4 + 5 of the number + 3 + 140 */
	EQ(sms_pack("0900123456", repeat("a", 161), hex, sizeof(hex), &z), SMS_TOO_LONG);
	EQ(z.used, 161);
	EQ(sms_pack("0900123456", repeat("[", 80), hex, sizeof(hex), &z), SMS_OK);
	EQ(sms_pack("0900123456", repeat("[", 81), hex, sizeof(hex), &z), SMS_TOO_LONG);
	EQ(sms_pack("0900123456", repeat("\xc5\xa1", 70), hex, sizeof(hex), &z), SMS_OK);
	EQ(sms_pack("0900123456", repeat("\xc5\xa1", 71), hex, sizeof(hex), &z), SMS_TOO_LONG);
	EQ(sms_pack("0900123456", repeat("\xf0\x9f\x98\x80", 35), hex, sizeof(hex), &z), SMS_OK);
	EQ(sms_pack("0900123456", repeat("\xf0\x9f\x98\x80", 36), hex, sizeof(hex), &z), SMS_TOO_LONG);
	/* nothing to send, not text */
	EQ(sms_pack("0900123456", "", hex, sizeof(hex), &z), SMS_EMPTY);
	EQ(sms_pack("0900123456", "a\xff", hex, sizeof(hex), &z), SMS_BAD_TEXT);
	EQ(sms_pack("0900123456", "a\xc3", hex, sizeof(hex), &z), SMS_BAD_TEXT);
	EQ(sms_pack("0900123456", "\xc0\x80", hex, sizeof(hex), &z), SMS_BAD_TEXT);
	EQ(sms_pack("0900123456", "\xed\xa0\x80", hex, sizeof(hex), &z), SMS_BAD_TEXT);
	EQ(sms_pack("0900123456", "a\x1a", hex, sizeof(hex), &z), SMS_BAD_TEXT);
	EQ(sms_pack("0900123456", "a\x1b", hex, sizeof(hex), &z), SMS_BAD_TEXT);
}

static void test_number(void)
{
	static const char *const no[] = { "", "+", "12", "+12", "090012345678901234567", "0900 123456",
		"0900-123", "+421900a23456", "*100#", "09001234+5", "\"0900123456", "0900123456;" };
	static const char *const yes[] = { "123", "0900123456", "+421900123456", "00421900123456" };
	struct sms_size z;
	char hex[SMS_HEX_MAX];
	size_t i;

	for (i = 0; i < sizeof(no) / sizeof(*no); i++)
		EQ(sms_pack(no[i], "a", hex, sizeof(hex), &z), SMS_BAD_NUMBER);
	for (i = 0; i < sizeof(yes) / sizeof(*yes); i++)
		EQ(sms_pack(yes[i], "a", hex, sizeof(hex), &z), SMS_OK);
}

static const char hello_pdu[] = "07911326040000F0040B911346610089F60000208062917314800CC8F71D14969741F977FD07";

static void test_unpack(void)
{
	static const char good[] = "00040B916407281553F800002080629173148" "00AE8329BFD4697D9EC37";
	struct sms m;
	char hex[SMS_HEX_MAX];
	size_t i, n;

	EQ(sms_unpack(hello_pdu, &m), 1);
	SAME(m.from, "+31641600986");
	SAME(m.time, "2002-08-26 19:37:41");
	SAME(m.text, "How are you?");
	EQ(m.parts, 0);
	/* cut off anywhere: refused, not read beyond its end */
	for (i = 0; i < sizeof(good) - 1; i++) {
		memcpy(hex, good, i);
		hex[i] = 0;
		EQ(sms_unpack(hex, &m), 0);
	}
	EQ(sms_unpack(good, &m), 1);
	SAME(m.text, "hellohello");
	/* a sender with a name; in 16 bits, with a pair */
	EQ(sms_unpack("000409D0C8329BFD0600082080629173148006" "00E4D83DDE00", &m), 1);
	SAME(m.from, "Hello");
	SAME(m.text, "\xc3\xa4\xf0\x9f\x98\x80");
	/* half a pair, control characters: nothing that a terminal obeys */
	EQ(sms_unpack("00040B916407281553F80008208062917314800AD83D001B0007009B0041", &m), 1);
	SAME(m.text, "????A");
	/* the second of two parts, 7 bits after a header of 6 bytes */
	EQ(sms_unpack("00440B916407281553F8000020806291731480" "08" "050003420202" "C2", &m), 1);
	EQ(m.part, 2);
	EQ(m.parts, 2);
	SAME(m.text, "a");
	/* a header longer than the message */
	EQ(sms_unpack("00440B916407281553F8000020806291731480" "08" "FF0003420202" "C2", &m), 0);
	/* length beyond what can be, wrong digits, a report instead of a message */
	EQ(sms_unpack("00040B916407281553F800002080629173148" "0FFE8329BFD4697D9EC37", &m), 0);
	EQ(sms_unpack("00040BZZ6407281553F80000208062917314800AE8329BFD4697D9EC37", &m), 0);
	EQ(sms_unpack("0006010B916407281553F8208062917314802080629173148000", &m), 0);
	for (n = 0; n < 20000; n++) {
		size_t len = rand() % (sizeof(hex) - 1);

		for (i = 0; i < len; i++)
			hex[i] = "0123456789ABCDEF"[rand() % 16];
		hex[len] = 0;
		if (n % 2 && len > 6)
			memcpy(hex, "000", 3);
		if (sms_unpack(hex, &m))
			for (i = 0; m.text[i]; i++)
				if ((unsigned char)m.text[i] < 32 && m.text[i] != '\n')
					CHECK(!"control character");
	}
	checks++;
}

static void test_allowed(void)
{
	static const char *const yes[] = { "ATE0", "AT+CMGF=0", "AT+CPMS?", "AT+CMGL=4", "AT+CMGS=22",
		"AT+CNMI?", "AT+CSMS?", "AT+CNMI=2,1,0,0,0", "AT+CMGD=1,1" };
	static const char *const no[] = { "AT", "ATD112;", "AT+CMGD=1,4", "AT+CMGD=1", "AT+CMGD=1,1;D112;", "AT+CMGS=\"0900\"", "AT+CMGS=22\r",
		"AT+CMGS=", "AT+CMGS=1234", "AT+CMSS=1", "AT+CMGW=22", "AT+CSCA?", "AT+CMGL=4;D112;",
		"AT+CMGF=1", "AT+CMMS=2", "AT+EFUN=1" };
	size_t i;

	for (i = 0; i < sizeof(yes) / sizeof(*yes); i++)
		if (!sms_allowed(yes[i])) { failed++; fprintf(stderr, "refused: %s\n", yes[i]); }
	for (i = 0; i < sizeof(no) / sizeof(*no); i++)
		if (sms_allowed(no[i])) { failed++; fprintf(stderr, "allowed: %s\n", no[i]); }
	checks += i;
	/* The other program must not be able to do any of it. */
	CHECK(!at_allowed("AT+CMGS=22") && !at_allowed("AT+CMGF=0") && !at_allowed("AT+CMGL=4"));
}

/* ---- the imitation ---- */
enum how { SENDS, REFUSES, SILENT, NO_PROMPT, ERROR_FIRST, GOES };

struct fake {
	int fd;
	enum how how;
	int stop;
	/* what happened */
	int sent, escaped, asked;
	char pdu[512];
	int gone, no_delete;	/* how many a deletion takes */
	const char *error;	/* the answer to a message */
	int no_keep;		/* does not store messages */
	int keeps;
};

static void say(struct fake *f, const char *text)
{
	char buf[600];
	int n = snprintf(buf, sizeof(buf), "\r\n%s\r\n", text), i;

	for (i = 0; i < n; i += 7)
		if (write(f->fd, buf + i, n - i < 7 ? n - i : 7) < 0)
			return;
}

static void *fake_modem(void *arg)
{
	struct fake *f = arg;
	char cmd[512];
	size_t len = 0;
	int pdu = 0;
	char c;

	while (!f->stop) {
		struct pollfd p = { .fd = f->fd, .events = POLLIN };

		if (poll(&p, 1, 3) <= 0)
			continue;
		if (read(f->fd, &c, 1) != 1)
			break;
		if (pdu && c == 0x1b) {
			f->escaped++;
			pdu = 0;
			len = 0;
			say(f, "OK");
			continue;
		}
		if (c != (pdu ? 0x1a : '\r')) {
			if (c == 0x1b)
				f->escaped++;
			else if (len < sizeof(cmd) - 1)
				cmd[len++] = c;
			continue;
		}
		cmd[len] = 0;
		len = 0;
		if (pdu) {
			pdu = 0;
			f->sent++;
			strcpy(f->pdu, cmd);
			if (f->how == GOES) {
				close(f->fd);
				f->stop = 1;
				break;
			}
			if (f->how == SILENT)
				continue;
			if (f->how == SENDS) {
				say(f, "+CMGS: 17");
				say(f, "OK");
			} else {
				say(f, f->error ? f->error : "+CMS ERROR: 38");
			}
		} else if (!strncmp(cmd, "AT+CMGS=", 8)) {
			f->asked = atoi(cmd + 8);
			if (f->how == NO_PROMPT)
				continue;
			if (f->how == ERROR_FIRST) {
				say(f, "+CMS ERROR: 302");
				continue;
			}
			pdu = 1;
			if (write(f->fd, "\r\n> ", 4) != 4)
				break;
		} else if (!strcmp(cmd, "AT+CNMI=2,1,0,0,0")) {
			f->keeps = 1;
			say(f, f->no_keep ? "+CMS ERROR: 303" : "OK");
		} else if (!strcmp(cmd, "AT+CMGD=1,1")) {
			f->gone = !f->no_delete;
			say(f, f->no_delete ? "+CMS ERROR: 302" : "OK");
		} else if (!strcmp(cmd, "AT+CPMS?")) {
			CHECK(f->keeps);
			char stored[80];

			snprintf(stored, sizeof(stored), "+CPMS: \"SM_P\", %d, 30, \"SM_P\", 2, 30, \"SM_P\", 2, 30",
				 2 - f->gone);
			say(f, stored);
			say(f, "OK");
		} else if (!strcmp(cmd, "AT+CMGL=4")) {
			char line[600];

			say(f, "+CMGL: 1,1,,30");
			say(f, hello_pdu);
			say(f, "+CMGL: 2,1,,30");
			snprintf(line, sizeof(line), "%.40s", hello_pdu);
			say(f, line);
			say(f, "OK");
		} else {
			say(f, "OK");
		}
	}
	return NULL;
}

static char output[8192];

static int run(struct fake *f, int (*what)(struct at_session *), const char *in)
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
	if (in && write(pins[1], in, strlen(in)) < 0)
		abort();
	close(pins[1]);
	memset(output, 0, sizeof(output));
	out = fmemopen(output, sizeof(output) - 1, "w");
	s.fd = slave;
	s.pin_fd = pins[0];
	s.out = out;
	pthread_create(&thread, NULL, fake_modem, f);
	ret = what(&s);
	f->stop = 1;
	pthread_join(thread, NULL);
	fclose(out);
	close(slave);
	close(pins[0]);
	if (f->how != GOES)
		close(f->fd);
	return ret;
}

static void silent_about_it(void)
{
	CHECK(!strstr(output, "467082") && !strstr(output, "hello") && !strstr(output, "E8329B"));
}

static void test_send(void)
{
	static const char in[] = "+46708251358\nhellohello\n";
	static const struct { enum how how; int code, sent; const char *says; } want[] = {
		{ SENDS, SMS_SENT, 1, "sent" },
		{ REFUSES, SMS_REFUSED, 1, "refused" },
		{ SILENT, SMS_UNKNOWN, 1, "may have been sent" },
		{ GOES, SMS_UNKNOWN, 1, "may have been sent" },
		{ NO_PROMPT, SMS_FAILED, 0, "nothing sent" },
		{ ERROR_FIRST, SMS_FAILED, 0, "nothing sent" },
	};
	static const char *const bad[] = { "", "+46708251358\n", "+46708251358\nhello", "\nhello\n",
		"+46708251358\n\n", "+46708251358 \nhello\n", "+46708251358\nh\x1a" "AT\n" };
	static const struct { const char *line; int code; } errors[] = {
		{ "+CMS ERROR: 1", SMS_REFUSED }, { "+CMS ERROR: 28", SMS_REFUSED },
		{ "+CMS ERROR: 208", SMS_REFUSED }, { "+CMS ERROR: 331", SMS_REFUSED },
		{ "+CMS ERROR: 332", SMS_UNKNOWN }, { "+CMS ERROR: 500", SMS_UNKNOWN },
		{ "+CMS ERROR: 300", SMS_UNKNOWN }, { "+CMS ERROR: 2172", SMS_UNKNOWN },
		{ "+CMS ERROR: 0", SMS_UNKNOWN }, { "+CMS ERROR: x", SMS_UNKNOWN },
		{ "+CME ERROR: 28", SMS_UNKNOWN }, { "ERROR", SMS_UNKNOWN },
	};
	struct fake f;
	size_t i;

	for (i = 0; i < sizeof(want) / sizeof(*want); i++) {
		f = (struct fake){ .how = want[i].how };
		EQ(run(&f, sms_send, in), want[i].code);
		EQ(f.sent, want[i].sent);
		CHECK(strstr(output, want[i].says));
		silent_about_it();
		if (want[i].sent) {
			EQ(f.asked, 22);
			SAME(f.pdu, "0001000B916407281553F800000AE8329BFD4697D9EC37");
		}
	}
	/* Only what says clearly that it did not go is a refusal. */
	for (i = 0; i < sizeof(errors) / sizeof(*errors); i++) {
		f = (struct fake){ .how = REFUSES, .error = errors[i].line };
		EQ(run(&f, sms_send, in), errors[i].code);
		EQ(f.sent, 1);
		CHECK(strstr(output, "may have been sent") || errors[i].code == SMS_REFUSED);
		silent_about_it();
	}
	/* The modem still waits for the text: it must not take the next command for it. */
	f = (struct fake){ .how = NO_PROMPT };
	run(&f, sms_send, in);
	EQ(f.escaped, 1);
	for (i = 0; i < sizeof(bad) / sizeof(*bad); i++) {
		f = (struct fake){ .how = SENDS };
		EQ(run(&f, sms_send, bad[i]), SMS_FAILED);
		EQ(f.sent, 0);
		EQ(f.asked, 0);
		CHECK(strstr(output, "nothing sent"));
	}
}

static void test_receive(void)
{
	struct fake f = { .how = SENDS };

	EQ(run(&f, sms_count, NULL), AT_DONE);
	CHECK(strstr(output, "2 messages, space for 30"));
	f = (struct fake){ .how = SENDS, .no_keep = 1 };
	EQ(run(&f, sms_count, NULL), AT_FAILED);
	CHECK(strstr(output, "does not keep"));
	f = (struct fake){ .how = SENDS };
	EQ(run(&f, sms_read, NULL), AT_DONE);
	CHECK(strstr(output, "+31641600986"));
	CHECK(strstr(output, "How are you?"));
	CHECK(strstr(output, "cannot be read"));
	EQ(f.sent, 0);
	EQ(f.gone, 0);
	f = (struct fake){ .how = SENDS };
	EQ(run(&f, sms_delete, NULL), AT_DONE);
	EQ(f.gone, 1);
	CHECK(strstr(output, "1 deleted, 1 left"));
	f = (struct fake){ .how = SENDS, .no_delete = 1 };
	EQ(run(&f, sms_delete, NULL), AT_FAILED);
	CHECK(strstr(output, "0 deleted, 2 left"));
}

int main(void)
{
	srand(1);
	test_pack();
	test_number();
	test_unpack();
	test_allowed();
	test_send();
	test_receive();
	printf("%d checks, %d failed\n", checks, failed);
	return failed != 0;
}
