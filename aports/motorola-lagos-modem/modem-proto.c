// SPDX-License-Identifier: GPL-2.0-only
/*
 * The modem's file messages. Behind a header of 16 bytes they have an
 * operation, a count, and that many pieces: a length and data, padded to 4
 * bytes. Long ones come in parts that repeat the header and the operation.
 * Nothing that the modem sends is trusted.
 */
#include <string.h>

#include "modem-proto.h"

#define MORE		0x80000000u	/* in the first word: another part follows */

static size_t padded(size_t len)
{
	return (len + 3) & ~(size_t)3;
}

uint32_t get32(const void *p)
{
	const uint8_t *b = p;

	return b[0] | b[1] << 8 | b[2] << 16 | (uint32_t)b[3] << 24;
}

void put32(void *p, uint32_t v)
{
	uint8_t *b = p;

	b[0] = v;
	b[1] = v >> 8;
	b[2] = v >> 16;
	b[3] = v >> 24;
}

/* Add a message. Returns 1 if the request is complete, 0 if more has to come,
 * -1 if it makes no sense. @a starts afresh with the message after that.
 */
int proto_collect(struct assembly *a, const uint8_t *msg, size_t len)
{
	size_t skip = HEADER_LEN + (a->len ? 4 : 0);

	if (len < HEADER_LEN + 4 || (a->len && get32(msg + HEADER_LEN) != get32(a->body)) ||
	    len - skip > sizeof(a->body) - a->len) {
		a->len = 0;
		return -1;
	}
	memcpy(a->body + a->len, msg + skip, len - skip);
	a->len += len - skip;
	return !(get32(msg) & MORE);
}

int proto_parse(const uint8_t *body, size_t len, struct request *r)
{
	size_t off = 8;
	uint32_t i;

	memset(r, 0, sizeof(*r));
	if (len < 8)
		return -1;
	r->op = get32(body);
	r->count = get32(body + 4);
	if (r->count > PIECES_MAX)
		return -1;
	for (i = 0; i < r->count; i++) {
		if (off > len || len - off < 4)
			return -1;
		r->piece[i].len = get32(body + off);
		off += 4;
		if (r->piece[i].len > len - off)
			return -1;
		r->piece[i].data = body + off;
		off += padded(r->piece[i].len);
	}
	return 0;
}

/*
 * Turn "Z:\DIR\FILE" in UTF-16 into the drive's letter and a path below it.
 * Anything with ".." is refused, as MediaTek's program does.
 */
int proto_path(const struct piece *p, char *drive, char *path, size_t size)
{
	char name[512];
	const char *rest;
	size_t i, n = p->len / 2;

	if (!p->data || p->len % 2)
		return FS_BAD_PARAM;
	for (i = 0; ; i++) {
		if (i == n)
			return FS_BAD_PARAM;
		if (i >= sizeof(name))
			return FS_PATH_TOO_LONG;
		if (p->data[2 * i + 1] || p->data[2 * i] > 0x7e ||
		    (p->data[2 * i] && p->data[2 * i] < 0x20))
			return FS_BAD_PARAM;
		name[i] = p->data[2 * i] == '\\' ? '/' : p->data[2 * i];
		if (!name[i])
			break;
	}
	if (name[0] < 'A' || name[0] > 'Z' || name[1] != ':')
		return FS_NO_DRIVE;
	if (strstr(name, ".."))
		return FS_DENIED;
	*drive = name[0];
	rest = name + 2 + strspn(name + 2, "/");
	if (!*rest)
		rest = ".";
	if (strlen(rest) >= size)
		return FS_PATH_TOO_LONG;
	strcpy(path, rest);
	return FS_OK;
}

void reply_begin(struct reply *r, uint32_t op)
{
	put32(r->body, op | 0xffff0000);
	put32(r->body + 4, 0);
	r->len = 8;
	r->full = 0;
}

/* Room for a piece, all zero, or NULL if the reply would get too long */
void *reply_piece(struct reply *r, uint32_t len)
{
	uint8_t *p = r->body + r->len;

	if (sizeof(r->body) - r->len < 4 || padded(len) > sizeof(r->body) - r->len - 4) {
		r->full = 1;
		return NULL;
	}
	put32(p, len);
	memset(p + 4, 0, padded(len));
	r->len += 4 + padded(len);
	put32(r->body + 4, get32(r->body + 4) + 1);
	return p + 4;
}

void reply_word(struct reply *r, uint32_t value)
{
	void *p = reply_piece(r, 4);

	if (p)
		put32(p, value);
}

/*
 * Write the next message of a reply into @msg, which has room for MESSAGE_MAX.
 * @header is that of the request; @pos starts at 0. Returns the length, or 0
 * after the last one.
 */
size_t reply_part(const struct reply *r, const uint8_t *header, size_t *pos, uint8_t *msg)
{
	size_t n;

	if (!*pos)
		*pos = 4;	/* the operation, which is in every part */
	if (*pos >= r->len)
		return 0;
	n = r->len - *pos;
	if (n > PART_MAX)
		n = PART_MAX;
	memcpy(msg, header, HEADER_LEN);
	memcpy(msg + HEADER_LEN, r->body, 4);
	memcpy(msg + HEADER_LEN + 4, r->body + *pos, n);
	*pos += n;
	put32(msg, (get32(header) & ~MORE) | (*pos < r->len ? MORE : 0));
	put32(msg + 4, HEADER_LEN + 4 + n);
	return HEADER_LEN + 4 + n;
}
