/* SPDX-License-Identifier: GPL-2.0-only */
/* The modem's file messages: taking requests apart, putting replies together. */
#ifndef MODEM_PROTO_H
#define MODEM_PROTO_H

#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>

#define HEADER_LEN	16
#define PIECES_MAX	6
/* Operation, count and pieces */
#define BODY_MAX	0x40c8
/* One message on the device: header, operation, and a part of the rest */
#define PART_MAX	0xd80
#define MESSAGE_MAX	(HEADER_LEN + 4 + PART_MAX)
/* The modem numbers its requests from 0. */
#define BUFFERS		5

/* Results, as the modem knows them */
enum {
	FS_OK = 0,
	FS_BAD_PARAM = -2,
	FS_NO_DRIVE = -4,
	FS_TOO_MANY = -5,
	FS_NO_MORE = -6,
	FS_NOT_FOUND = -9,
	FS_BAD_HANDLE = -10,
	FS_DENIED = -16,
	FS_FAILED = -18,
	FS_PATH_TOO_LONG = -49,
};

struct piece {
	const uint8_t *data;
	uint32_t len;
};

struct request {
	uint32_t op;
	uint32_t count;
	struct piece piece[PIECES_MAX];
};

/* A request that may arrive in parts, one for each of the modem's buffers */
struct assembly {
	uint8_t body[BODY_MAX];
	size_t len;
};

struct reply {
	uint8_t body[BODY_MAX];
	size_t len;
	int full;
};

uint32_t get32(const void *p);
void put32(void *p, uint32_t v);

int proto_collect(struct assembly *a, const uint8_t *msg, size_t len);
int proto_parse(const uint8_t *body, size_t len, struct request *r);
int proto_path(const struct piece *p, char *drive, char *path, size_t size);

void reply_begin(struct reply *r, uint32_t op);
void *reply_piece(struct reply *r, uint32_t len);
void reply_word(struct reply *r, uint32_t value);
size_t reply_part(const struct reply *r, const uint8_t *header, size_t *pos, uint8_t *msg);

#endif
