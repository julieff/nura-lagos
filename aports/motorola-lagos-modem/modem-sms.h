/* SPDX-License-Identifier: GPL-2.0-only */
/* Text messages of one part. */
#ifndef MODEM_SMS_H
#define MODEM_SMS_H

#include <stddef.h>

#include "modem-at.h"

#define SMS_HEX_MAX		400
#define SMS_TEXT_MAX		640	/* bytes of UTF-8 for 160 characters */
#define SMS_NUMBER_MAX		20

enum sms_error { SMS_OK, SMS_BAD_NUMBER, SMS_EMPTY, SMS_BAD_TEXT, SMS_TOO_LONG };

struct sms_size {
	int used, max;		/* in characters of the alphabet that it needs */
	int tpdu;		/* bytes without the service centre */
};

struct sms {
	char from[SMS_NUMBER_MAX * 4 + 2];
	char time[24];
	char text[SMS_TEXT_MAX + 1];
	int part, parts;	/* 0: not a part of a longer one */
};

/* Exit codes besides those of modem-at.h */
enum { SMS_SENT = 0, SMS_FAILED = 1, SMS_REFUSED = 2, SMS_UNKNOWN = 8 };

enum sms_error sms_pack(const char *number, const char *text, char *hex, size_t size,
			struct sms_size *info);
int sms_unpack(const char *hex, struct sms *sms);
int sms_allowed(const char *cmd);

int sms_count(struct at_session *s);
int sms_read(struct at_session *s);
/* Only those that sms_read() has shown; new ones stay. */
int sms_delete(struct at_session *s);
/* Number and text are two lines from s->pin_fd. */
int sms_send(struct at_session *s);

#endif
