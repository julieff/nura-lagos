// SPDX-License-Identifier: GPL-2.0-only
/*
 * Text messages of one part, as PDUs (3GPP TS 23.040, alphabet of 23.038).
 * Numbers and texts are shown by sms_read() alone.
 */
#include <poll.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "modem-sms.h"

#define TIME_ANSWER		5
#define TIME_LIST		30
#define TIME_PROMPT		10
#define TIME_SEND		90

#define SEPTETS_MAX		160
#define UCS2_MAX		70
#define DATA_MAX		140	/* bytes */

#define ESCAPE			0x1b
#define SUBSTITUTE		0x1a

/* The alphabet of 7 bits. 0xffff: the way to the second table */
static const uint16_t gsm[128] = {
	'@', 0xa3, '$', 0xa5, 0xe8, 0xe9, 0xf9, 0xec, 0xf2, 0xc7, '\n', 0xd8, 0xf8, '\r', 0xc5, 0xe5,
	0x394, '_', 0x3a6, 0x393, 0x39b, 0x3a9, 0x3a0, 0x3a8, 0x3a3, 0x398, 0x39e, 0xffff, 0xc6, 0xe6, 0xdf, 0xc9,
	' ', '!', '"', '#', 0xa4, '%', '&', '\'', '(', ')', '*', '+', ',', '-', '.', '/',
	'0', '1', '2', '3', '4', '5', '6', '7', '8', '9', ':', ';', '<', '=', '>', '?',
	0xa1, 'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'I', 'J', 'K', 'L', 'M', 'N', 'O',
	'P', 'Q', 'R', 'S', 'T', 'U', 'V', 'W', 'X', 'Y', 'Z', 0xc4, 0xd6, 0xd1, 0xdc, 0xa7,
	0xbf, 'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i', 'j', 'k', 'l', 'm', 'n', 'o',
	'p', 'q', 'r', 's', 't', 'u', 'v', 'w', 'x', 'y', 'z', 0xe4, 0xf6, 0xf1, 0xfc, 0xe0,
};

static const struct { uint8_t code; uint16_t c; } gsm2[] = {
	{ 0x14, '^' }, { 0x28, '{' }, { 0x29, '}' }, { 0x2f, '\\' }, { 0x3c, '[' },
	{ 0x3d, '~' }, { 0x3e, ']' }, { 0x40, '|' }, { 0x65, 0x20ac },
};

/* The next character of UTF-8, or -1 for what is none */
static long utf8_next(const char **p)
{
	const unsigned char *s = (const unsigned char *)*p;
	long c;
	int more, i;

	if (s[0] < 0x80) {
		*p += 1;
		return s[0];
	}
	more = s[0] >= 0xf0 ? 3 : s[0] >= 0xe0 ? 2 : 1;
	if (s[0] < 0xc2 || s[0] > 0xf4)
		return -1;
	c = s[0] & (0x3f >> more);
	for (i = 1; i <= more; i++) {
		if ((s[i] & 0xc0) != 0x80)
			return -1;
		c = c << 6 | (s[i] & 0x3f);
	}
	if ((more == 2 && c < 0x800) || (more == 3 && c < 0x10000) || c > 0x10ffff ||
	    (c >= 0xd800 && c < 0xe000))
		return -1;
	*p += more + 1;
	return c;
}

static size_t utf8_put(char *out, long c)
{
	if (c < 0x80) {
		out[0] = c;
		return 1;
	}
	if (c < 0x800) {
		out[0] = 0xc0 | c >> 6;
		out[1] = 0x80 | (c & 0x3f);
		return 2;
	}
	if (c < 0x10000) {
		out[0] = 0xe0 | c >> 12;
		out[1] = 0x80 | (c >> 6 & 0x3f);
		out[2] = 0x80 | (c & 0x3f);
		return 3;
	}
	out[0] = 0xf0 | c >> 18;
	out[1] = 0x80 | (c >> 12 & 0x3f);
	out[2] = 0x80 | (c >> 6 & 0x3f);
	out[3] = 0x80 | (c & 0x3f);
	return 4;
}

/* Codes for a character: 1, or 2 from the second table, or 0 */
static int gsm_find(long c, uint8_t *code)
{
	size_t i;

	for (i = 0; i < 128; i++)
		if (gsm[i] == c && c != 0xffff) {
			code[0] = i;
			return 1;
		}
	for (i = 0; i < sizeof(gsm2) / sizeof(*gsm2); i++)
		if (gsm2[i].c == c) {
			code[0] = ESCAPE;
			code[1] = gsm2[i].code;
			return 2;
		}
	return 0;
}

static size_t put_byte(char *hex, size_t at, unsigned int byte)
{
	return at + sprintf(hex + at, "%02X", byte & 0xff);
}

static int is_number(const char *number)
{
	size_t len = strlen(number);
	const char *digits = number + (number[0] == '+');

	return len <= SMS_NUMBER_MAX && strlen(digits) >= 3 &&
	       strspn(digits, "0123456789") == strlen(digits);
}

enum sms_error sms_pack(const char *number, const char *text, char *hex, size_t size,
			struct sms_size *info)
{
	uint8_t septets[2 * SEPTETS_MAX], code[2], data[DATA_MAX] = { 0 };
	const char *p, *digits;
	int n7 = 0, n16 = 0, in7 = 1, n, i, bytes;
	uint16_t units[UCS2_MAX];
	size_t at = 0, len;
	long c;

	memset(info, 0, sizeof(*info));
	hex[0] = 0;
	if (!is_number(number))
		return SMS_BAD_NUMBER;
	if (!*text)
		return SMS_EMPTY;
	for (p = text; *p;) {
		c = utf8_next(&p);
		if (c < 0 || (c < 32 && c != '\n') || (c >= 0x7f && c < 0xa0))
			return SMS_BAD_TEXT;
		n = gsm_find(c, code);
		if (!n)
			in7 = 0;
		for (i = 0; i < n; i++, n7++)
			if (n7 < SEPTETS_MAX)
				septets[n7] = code[i];
		if (c >= 0x10000) {
			if (n16 + 1 < UCS2_MAX) {
				units[n16] = 0xd800 + ((c - 0x10000) >> 10);
				units[n16 + 1] = 0xdc00 + ((c - 0x10000) & 0x3ff);
			}
			n16 += 2;
		} else {
			if (n16 < UCS2_MAX)
				units[n16] = c;
			n16++;
		}
	}
	info->used = in7 ? n7 : n16;
	info->max = in7 ? SEPTETS_MAX : UCS2_MAX;
	if (info->used > info->max)
		return SMS_TOO_LONG;
	if (in7) {
		for (i = 0; i < n7; i++) {
			data[i * 7 / 8] |= septets[i] << i * 7 % 8;
			if (i * 7 % 8 > 1)
				data[i * 7 / 8 + 1] |= septets[i] >> (8 - i * 7 % 8);
		}
		bytes = (n7 * 7 + 7) / 8;
	} else {
		for (i = 0; i < n16; i++) {
			data[2 * i] = units[i] >> 8;
			data[2 * i + 1] = units[i] & 0xff;
		}
		bytes = 2 * n16;
	}

	digits = number + (number[0] == '+');
	len = strlen(digits);
	/* centre, kind, reference, address, protocol, alphabet, length */
	if (size < 2 * (size_t)(8 + (len + 1) / 2 + bytes) + 1)
		return SMS_TOO_LONG;
	at = put_byte(hex, at, 0);	/* the service centre that the SIM knows */
	at = put_byte(hex, at, 0x01);	/* to be sent, without a limit of its own */
	at = put_byte(hex, at, 0);
	at = put_byte(hex, at, len);
	at = put_byte(hex, at, number[0] == '+' ? 0x91 : 0x81);
	for (i = 0; i < (int)len; i += 2)
		at = put_byte(hex, at, (i + 1 < (int)len ? digits[i + 1] - '0' : 0xf) << 4 |
			      (digits[i] - '0'));
	at = put_byte(hex, at, 0);
	at = put_byte(hex, at, in7 ? 0x00 : 0x08);
	at = put_byte(hex, at, in7 ? n7 : bytes);
	for (i = 0; i < bytes; i++)
		at = put_byte(hex, at, data[i]);
	info->tpdu = at / 2 - 1;
	return SMS_OK;
}

static int nibble(char c)
{
	return c >= '0' && c <= '9' ? c - '0' : c >= 'A' && c <= 'F' ? c - 'A' + 10 :
	       c >= 'a' && c <= 'f' ? c - 'a' + 10 : -1;
}

/* What a terminal would obey, or cannot show, becomes a question mark. */
static size_t put_text(char *out, size_t at, size_t size, long c)
{
	if ((c < 32 && c != '\n') || (c >= 0x7f && c < 0xa0) || (c >= 0xd800 && c < 0xe000) ||
	    (c >= 0x2028 && c <= 0x202e) || (c >= 0x2066 && c <= 0x2069) || c == 0xfeff)
		c = '?';
	if (at + 4 < size)
		at += utf8_put(out + at, c);
	out[at] = 0;
	return at;
}

static int septet(const uint8_t *data, int i)
{
	int bit = i * 7, v = data[bit / 8] >> bit % 8;

	if (bit % 8 > 1)
		v |= data[bit / 8 + 1] << (8 - bit % 8);
	return v & 0x7f;
}

static void unpack7(const uint8_t *data, int from, int count, char *out, size_t size)
{
	size_t at = 0, j;
	int i, v;

	out[0] = 0;
	for (i = from; i < count; i++) {
		v = septet(data, i);
		if (v != ESCAPE) {
			at = put_text(out, at, size, gsm[v]);
			continue;
		}
		if (++i >= count)
			break;
		v = septet(data, i);
		for (j = 0; j < sizeof(gsm2) / sizeof(*gsm2) && gsm2[j].code != v; j++)
			;
		at = put_text(out, at, size, j < sizeof(gsm2) / sizeof(*gsm2) ? gsm2[j].c : gsm[v]);
	}
}

/* A received message. Returns 0 if it is none, or damaged. */
int sms_unpack(const char *hex, struct sms *m)
{
	uint8_t b[256];
	size_t len = strlen(hex), at, n, i, bytes, header = 0, out = 0;
	int first, digits, type, dcs, udl, hi, lo, alphabet;
	const uint8_t *d;
	long c, low;

	memset(m, 0, sizeof(*m));
	if (len % 2 || len / 2 > sizeof(b))
		return 0;
	len /= 2;
	for (i = 0; i < len; i++) {
		hi = nibble(hex[2 * i]);
		lo = nibble(hex[2 * i + 1]);
		if (hi < 0 || lo < 0)
			return 0;
		b[i] = hi << 4 | lo;
	}
	if (len < 1)
		return 0;
	at = 1 + b[0];
	if (at + 3 > len)
		return 0;
	first = b[at++];
	if (first & 3)		/* a report, or one that was sent */
		return 0;
	digits = b[at++];
	type = b[at++];
	n = (digits + 1) / 2;
	/* sender, protocol, alphabet, time, length */
	if (digits > SMS_NUMBER_MAX || at + n + 10 > len)
		return 0;
	if ((type & 0x70) == 0x50) {
		unpack7(b + at, 0, digits * 4 / 7, m->from, sizeof(m->from));
	} else {
		if ((type & 0x70) == 0x10)
			m->from[out++] = '+';
		for (i = 0; i < (size_t)digits; i++)
			m->from[out++] = "0123456789*#abc?"[b[at + i / 2] >> (i % 2 * 4) & 0xf];
		m->from[out] = 0;
	}
	at += n + 1;
	dcs = b[at++];
	d = b + at;
	/* Swapped digits: year, month, day, hour, minute, second */
	for (i = 0; i < 6; i++)
		sprintf(m->time + strlen(m->time), "%s%d%d", i == 0 ? "20" : i < 3 ? "-" : i == 3 ? " " : ":",
			(d[i] & 0xf) % 10, (d[i] >> 4) % 10);
	at += 7;
	udl = b[at++];
	d = b + at;

	alphabet = (dcs & 0xc0) == 0 ? dcs >> 2 & 3 : (dcs & 0xf0) == 0xe0 ? 2 :
		   (dcs & 0xf0) == 0xf0 ? dcs >> 2 & 1 : 0;
	if (dcs & 0x20 && (dcs & 0xc0) == 0)
		return 0;	/* compressed */
	bytes = alphabet == 0 ? (udl * 7 + 7) / 8 : udl;
	if (bytes > DATA_MAX || at + bytes > len)
		return 0;
	if (first & 0x40) {
		if (!bytes || (header = d[0] + 1) > bytes)
			return 0;
		for (i = 1; i + 1 < header; i += 2 + d[i + 1]) {
			if (i + 2 + d[i + 1] > header)
				return 0;
			if (d[i] == 0 && d[i + 1] == 3) {
				m->parts = d[i + 3];
				m->part = d[i + 4];
			} else if (d[i] == 8 && d[i + 1] == 4) {
				m->parts = d[i + 4];
				m->part = d[i + 5];
			}
		}
	}
	if (alphabet == 0) {
		unpack7(d, (header * 8 + 6) / 7, udl, m->text, sizeof(m->text));
	} else if (alphabet == 2) {
		for (i = header, out = 0; i + 1 < bytes; i += 2) {
			c = d[i] << 8 | d[i + 1];
			if (c >= 0xd800 && c < 0xdc00 && i + 3 < bytes) {
				low = d[i + 2] << 8 | d[i + 3];
				if (low >= 0xdc00 && low < 0xe000) {
					c = 0x10000 + ((c - 0xd800) << 10) + (low - 0xdc00);
					i += 2;
				}
			}
			out = put_text(m->text, out, sizeof(m->text), c);
		}
	} else {
		snprintf(m->text, sizeof(m->text), "(%zu bytes that are not text)", bytes - header);
	}
	return 1;
}

int sms_allowed(const char *cmd)
{
	static const char *const list[] = { "ATE0", "AT+CMGF=0", "AT+CPMS?", "AT+CMGL=4",
		"AT+CNMI?", "AT+CSMS?", "AT+CNMI=2,1,0,0,0",
		"AT+CMGD=1,1" };
	size_t i, n;

	for (i = 0; i < sizeof(list) / sizeof(*list); i++)
		if (!strcmp(cmd, list[i]))
			return 1;
	if (strncmp(cmd, "AT+CMGS=", 8))
		return 0;
	n = strspn(cmd + 8, "0123456789");
	return n >= 1 && n <= 3 && !cmd[8 + n];
}

static int begin(struct at_session *s)
{
	s->allowed = sms_allowed;
	if (!at_hello(s))
		return 0;
	if (at_command(s, "AT+CMGF=0", TIME_ANSWER, AT_OK, NULL) != AT_OK) {
		fprintf(s->out, "the modem takes no messages\n");
		return 0;
	}
	/* Otherwise it only reports new messages here, and they are lost. */
	if (at_command(s, "AT+CNMI=2,1,0,0,0", TIME_ANSWER, AT_OK, NULL) != AT_OK) {
		fprintf(s->out, "the modem does not keep new messages\n");
		return 0;
	}
	return 1;
}

struct list {
	int count, max;		/* -1: unknown */
	int next;		/* the next line is a message */
	int shown;
};

static void count_line(struct at_session *s, const char *line)
{
	struct list *l = s->data;
	int count, max;

	if (sscanf(line, "+CPMS: \"%*4[A-Z_]\" , %4d , %4d", &count, &max) == 2) {
		l->count = count;
		l->max = max;
	}
}

static struct list stored(struct at_session *s)
{
	struct list l = { .count = -1 };

	s->data = &l;
	s->on_line = count_line;
	at_command(s, "AT+CPMS?", TIME_ANSWER, AT_OK, NULL);
	s->on_line = NULL;
	s->data = NULL;
	return l;
}

int sms_count(struct at_session *s)
{
	struct list l;

	if (!begin(s))
		return AT_FAILED;
	l = stored(s);
	if (l.count < 0) {
		fprintf(s->out, "the modem does not say how many\n");
		return AT_FAILED;
	}
	fprintf(s->out, "%d messages, space for %d\n", l.count, l.max);
	return AT_DONE;
}

static void read_line(struct at_session *s, const char *line)
{
	struct list *l = s->data;
	struct sms m;

	if (!strncmp(line, "+CMGL:", 6)) {
		l->next = 1;
		return;
	}
	if (!l->next)
		return;
	l->next = 0;
	l->shown++;
	if (!sms_unpack(line, &m)) {
		fprintf(s->out, "--- a message that cannot be read, or was sent from here\n");
		return;
	}
	fprintf(s->out, "--- from %s, %s", m.from, m.time);
	if (m.parts)
		fprintf(s->out, ", part %d of %d", m.part, m.parts);
	fprintf(s->out, "\n%s\n", m.text);
	explicit_bzero(&m, sizeof(m));
}

int sms_read(struct at_session *s)
{
	struct list l = { 0 };
	int ret;

	if (!begin(s))
		return AT_FAILED;
	s->data = &l;
	s->on_line = read_line;
	ret = at_command(s, "AT+CMGL=4", TIME_LIST, AT_OK, NULL);
	s->on_line = NULL;
	explicit_bzero(s->line, sizeof(s->line));
	if (!l.shown && ret == AT_OK)
		fprintf(s->out, "no messages\n");
	return ret == AT_OK ? AT_DONE : AT_FAILED;
}

/* One line. 0: too long, or cut off before its end */
static int take_line(int fd, char *buf, size_t size)
{
	size_t len = 0;
	char c;

	while (read(fd, &c, 1) == 1) {
		if (c == '\n') {
			buf[len] = 0;
			return 1;
		}
		if (len == size - 1)
			break;
		buf[len++] = c;
	}
	buf[0] = 0;
	return 0;
}

/* The modem may still wait for a text: end that without sending. */
static void give_up(struct at_session *s)
{
	static const char escape = ESCAPE;
	struct at_event e;

	if (write(s->fd, &escape, 1) == 1)
		while (at_next_line(s, s->second, &e) == 1)
			;
}

static int wait_prompt(struct at_session *s, const char *cmd)
{
	long end = at_now_ms() + (long)TIME_PROMPT * s->second, left;
	int ret, len = strlen(cmd);
	struct at_event e;

	if (!sms_allowed(cmd) || write(s->fd, cmd, len) != len || write(s->fd, "\r", 1) != 1)
		return 0;
	s->prompt = 1;
	while ((left = end - at_now_ms()) > 0) {
		ret = at_next_line(s, left, &e);
		if (ret == 2) {
			s->prompt = 0;
			return 1;
		}
		if (ret <= 0 || e.kind == AT_ERROR)
			break;
	}
	s->prompt = 0;
	return 0;
}

/* Sends once. Whatever happens, there is no second try. */
/* The 1 at the end: all that have been read, and no others */
int sms_delete(struct at_session *s)
{
	int before, after, ret;

	if (!begin(s))
		return AT_FAILED;
	before = stored(s).count;
	ret = at_command(s, "AT+CMGD=1,1", TIME_LIST, AT_OK, NULL);
	after = stored(s).count;
	if (before < 0 || after < 0) {
		fprintf(s->out, "the modem does not say how many are left\n");
		return AT_FAILED;
	}
	/* A new one may have arrived meanwhile. */
	fprintf(s->out, "%d deleted, %d left\n", before > after ? before - after : 0, after);
	return ret == AT_OK ? AT_DONE : AT_FAILED;
}

/* The error for a message, if there was one */
static void error_line(struct at_session *s, const char *line)
{
	if (!strncmp(line, "+CMS ERROR:", 11))
		*(int *)s->data = 1;
}

/*
 * Does the error say clearly that the message did not go? These do: refusals by
 * the network (up to 127) or the message centre (up to 255), and what the modem
 * finds wrong beforehand. A timeout (332) or an unknown error does not: maybe
 * only the receipt was lost.
 */
static int is_refusal(int cms, int error)
{
	return cms && ((error >= 1 && error <= 255) || (error >= 301 && error <= 331));
}

int sms_send(struct at_session *s)
{
	static const char *const why[] = {
		[SMS_BAD_NUMBER] = "that is not a number", [SMS_EMPTY] = "there is no text",
		[SMS_BAD_TEXT] = "the text has characters that cannot be sent",
		[SMS_TOO_LONG] = "the text is too long for one message",
	};
	char number[SMS_NUMBER_MAX + 2], text[SMS_TEXT_MAX + 1], hex[SMS_HEX_MAX + 1], cmd[20];
	long end, left;
	enum sms_error error;
	struct sms_size size;
	struct at_event e;
	int ret, len, sent = 0, cms = 0;

	if (!take_line(s->pin_fd, number, sizeof(number)) ||
	    !take_line(s->pin_fd, text, sizeof(text))) {
		fprintf(s->out, "number or text missing or too long: nothing sent\n");
		return SMS_FAILED;
	}
	error = sms_pack(number, text, hex, SMS_HEX_MAX, &size);
	explicit_bzero(number, sizeof(number));
	explicit_bzero(text, sizeof(text));
	if (error) {
		fprintf(s->out, "%s: nothing sent\n", why[error]);
		return SMS_FAILED;
	}
	if (!begin(s)) {
		fprintf(s->out, "nothing sent\n");
		goto out;
	}
	snprintf(cmd, sizeof(cmd), "AT+CMGS=%d", size.tpdu);
	if (!wait_prompt(s, cmd)) {
		give_up(s);
		fprintf(s->out, "the modem does not take it: nothing sent\n");
		goto out;
	}
	/* This is the moment. What was not written completely is not sent. */
	len = strlen(hex);
	hex[len++] = SUBSTITUTE;
	ret = write(s->fd, hex, len);
	explicit_bzero(hex, sizeof(hex));
	if (ret != len && ret >= 0) {
		give_up(s);
		fprintf(s->out, "the modem takes only a part: nothing sent\n");
		goto out;
	}
	s->data = &cms;
	s->on_line = error_line;
	for (end = at_now_ms() + (long)TIME_SEND * s->second; (left = end - at_now_ms()) > 0;) {
		if (at_next_line(s, left, &e) <= 0)
			break;
		if (!strcmp(e.name, "+CMGS"))
			sent = 1;
		if (e.kind == AT_ERROR && !sent) {
			ret = is_refusal(cms, e.value);
			fprintf(s->out, "%s: %s\n", ret ? "refused" : "it may have been sent",
				at_public(&e));
			ret = ret ? SMS_REFUSED : SMS_UNKNOWN;
			goto done;
		}
		if (sent) {
			fprintf(s->out, "sent\n");
			ret = SMS_SENT;
			goto done;
		}
	}
	fprintf(s->out, "no answer: it may have been sent. Look before you try again.\n");
	ret = SMS_UNKNOWN;
done:
	s->on_line = NULL;
	s->data = NULL;
	return ret;
out:
	explicit_bzero(hex, sizeof(hex));
	return SMS_FAILED;
}
