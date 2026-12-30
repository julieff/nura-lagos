/* SPDX-License-Identifier: GPL-2.0-only */
/* Runs on any PC: make test. "test-modem-files SECONDS" sends random requests. */
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include "modem-files.h"

static int failed, checks;

#define CHECK(cond) do { \
	checks++; \
	if (!(cond)) { \
		failed++; \
		fprintf(stderr, "%s:%d: %s\n", __func__, __LINE__, #cond); \
	} \
} while (0)

#define EQ(a, b) do { \
	long long a_ = (a), b_ = (b); \
	checks++; \
	if (a_ != b_) { \
		failed++; \
		fprintf(stderr, "%s:%d: %s is %lld, not %lld\n", __func__, __LINE__, #a, a_, b_); \
	} \
} while (0)

static uint8_t body[BODY_MAX];
static size_t body_len;
static struct reply reply;
static char logline[512];

static void begin(uint32_t op)
{
	memset(body, 0, sizeof(body));
	put32(body, op);
	body_len = 8;
}

static void add(const void *data, size_t len)
{
	put32(body + 4, get32(body + 4) + 1);
	put32(body + body_len, len);
	memcpy(body + body_len + 4, data, len);
	body_len += 4 + ((len + 3) & ~3u);
}

static void word(uint32_t v)
{
	uint8_t w[4];

	put32(w, v);
	add(w, 4);
}

static size_t utf16(const char *s, uint8_t *out)
{
	size_t i;

	for (i = 0; ; i++) {
		out[2 * i] = s[i];
		out[2 * i + 1] = 0;
		if (!s[i])
			return 2 * i + 2;
	}
}

static void path(const char *s)
{
	uint8_t wide[1024];

	add(wide, utf16(s, wide));
}

/* Piece @n of the reply; its length in @len */
static const uint8_t *piece(uint32_t n, uint32_t *len)
{
	size_t off = 8;

	if (n >= get32(reply.body + 4)) {
		*len = 0;
		return NULL;
	}
	while (n--)
		off += 4 + ((get32(reply.body + off) + 3) & ~3u);
	*len = get32(reply.body + off);
	return reply.body + off + 4;
}

static int32_t value(uint32_t n)
{
	uint32_t len;
	const uint8_t *p = piece(n, &len);

	return p && len >= 4 ? (int32_t)get32(p) : -9999;
}

static int32_t call(void)
{
	struct request q;

	if (proto_parse(body, body_len, &q)) {
		CHECK(!"request does not parse");
		return -9999;
	}
	files_handle(&q, &reply, logline, sizeof(logline));
	EQ(get32(reply.body), q.op | 0xffff0000);
	CHECK(!reply.full);
	return value(0);
}

static int32_t do_open(const char *name, uint32_t flags)
{
	begin(0x1001);
	path(name);
	word(flags);
	return call();
}

static int32_t one_path(uint32_t op, const char *name)
{
	begin(op);
	path(name);
	word(0);
	return call();
}

static int32_t do_close(int32_t handle)
{
	begin(0x1005);
	word(handle);
	return call();
}

static void make_file(const char *name, const void *data, size_t len)
{
	FILE *f = fopen(name, "w");

	if (!f || fwrite(data, 1, len, f) != len)
		abort();
	fclose(f);
}

static void test_open(void)
{
	int32_t h;

	h = do_open("Z:\\NVRAM\\A_1", 0x100);
	CHECK(h > 0);
	EQ(do_close(h), 0);
	EQ(do_close(h), FS_BAD_HANDLE);
	EQ(do_close(0), FS_BAD_HANDLE);
	EQ(do_close(-1), FS_BAD_HANDLE);
	EQ(do_open("Z:\\NVRAM\\MISSING", 0x100), FS_NOT_FOUND);
	EQ(do_open("Z:\\MISSING\\A", 0x10000), FS_NOT_FOUND);
	h = do_open("Z:\\NVRAM\\NEW", 0x10000);
	CHECK(h > 0);
	EQ(do_close(h), 0);
	EQ(access("Z/NVRAM/NEW", F_OK), 0);
	/* The modem opens a directory to see whether it is there. */
	h = do_open("Z:\\NVRAM", 0x100);
	CHECK(h > 0);
	begin(0x1003);
	word(h);
	word(4);
	CHECK(call() < 0);
	EQ(do_close(h), 0);
	EQ(do_open("Z:\\NVRAM", 0), FS_FAILED);
	EQ(do_open("Z:\\NODIR", 0x100), FS_NOT_FOUND);
	/* create and empty */
	h = do_open("Z:\\NVRAM\\B_1", 0x20000);
	begin(0x1009);
	word(h);
	EQ(call(), 0);
	EQ(value(1), 0);
	EQ(do_close(h), 0);
	unlink("Z/NVRAM/NEW");
}

static void test_confined(void)
{
	static const struct { const char *name; int32_t result; } bad[] = {
		{ "Z:\\..\\secret", FS_DENIED },
		{ "Z:\\NVRAM\\..\\..\\secret", FS_DENIED },
		{ "Z:\\NVRAM\\..\\NVRAM\\A_1", FS_DENIED },
		{ "Z:..\\secret", FS_DENIED },
		{ "Z:/../secret", FS_DENIED },
		{ "Z:\\link", FS_FAILED },
		{ "Z:\\linkdir\\secret", FS_FAILED },
		{ "O:\\secret", FS_NO_DRIVE },
		{ "C:\\secret", FS_NO_DRIVE },
		{ "z:\\NVRAM\\A_1", FS_NO_DRIVE },
		{ "\\NVRAM\\A_1", FS_NO_DRIVE },
		{ "/etc/passwd", FS_NO_DRIVE },
		{ "", FS_NO_DRIVE },
		{ "Z", FS_NO_DRIVE },
	};
	static const uint32_t ops[] = { 0x1007, 0x1008, 0x100f, 0x1010, 0x1018, 0x100d, 0x100a };
	uint8_t wide[8] = { 'Z', 0, ':', 0, 'A', 0, 'B', 0 };
	char longname[1200] = "Z:\\";
	size_t i, j;

	for (i = 0; i < sizeof(bad) / sizeof(*bad); i++) {
		EQ(do_open(bad[i].name, 0x10000), bad[i].result);
		for (j = 0; j < sizeof(ops) / sizeof(*ops); j++)
			CHECK(one_path(ops[j], bad[i].name) < 0 || strstr(bad[i].name, "link"));
		begin(0x100b);
		path("Z:\\NVRAM\\A_1");
		path(bad[i].name);
		if (!strstr(bad[i].name, "Z:\\link") || strstr(bad[i].name, "linkdir"))
			CHECK(call() < 0);
	}
	EQ(access("../secret", F_OK), 0);
	EQ(access("secret", F_OK), 0);
	/* No end, an odd length, a letter that is not in ASCII, much too long */
	begin(0x1001);
	add(wide, sizeof(wide));
	word(0);
	EQ(call(), FS_BAD_PARAM);
	begin(0x1001);
	add(wide, 7);
	word(0);
	EQ(call(), FS_BAD_PARAM);
	wide[5] = 1;
	wide[6] = 0;
	begin(0x1001);
	add(wide, sizeof(wide));
	word(0);
	EQ(call(), FS_BAD_PARAM);
	/* Names go into the log: nothing there that a terminal acts on. */
	EQ(do_open("Z:\\A\nB", 0x10000), FS_BAD_PARAM);
	EQ(do_open("Z:\\A\033[2J", 0x10000), FS_BAD_PARAM);
	memset(longname + 3, 'a', 500);
	EQ(do_open(longname, 0), FS_PATH_TOO_LONG);
}

static void test_read_write(void)
{
	static uint8_t data[10000];
	uint32_t len, done = 0, n;
	const uint8_t *p;
	int32_t h;
	size_t i;

	for (i = 0; i < sizeof(data); i++)
		data[i] = i * 7;
	h = do_open("Z:\\NVRAM\\BIG", 0x10000);
	CHECK(h > 0);
	begin(0x1004);
	word(h);
	add(data, sizeof(data));
	word(sizeof(data));
	EQ(call(), 0);
	EQ(value(1), 10000);
	/* longer than what is there */
	begin(0x1004);
	word(h);
	add(data, 8);
	word(9);
	EQ(call(), FS_BAD_PARAM);
	begin(0x1002);
	word(h);
	word(0);
	word(0);
	EQ(call(), 0);
	while (done < sizeof(data)) {
		begin(0x1003);
		word(h);
		word(4096);
		EQ(call(), 0);
		n = value(1);
		p = piece(2, &len);
		EQ(len, n);
		if (!n || n > 4096 || done + n > sizeof(data)) {
			CHECK(!"wrong count");
			break;
		}
		CHECK(!memcmp(p, data + done, n));
		done += n;
	}
	/* at the end, then back from the end, and a seek that makes no sense */
	begin(0x1003);
	word(h);
	word(10);
	EQ(call(), 0);
	EQ(value(1), 0);
	begin(0x1002);
	word(h);
	word(-10);
	word(2);
	EQ(call(), 9990);
	begin(0x1002);
	word(h);
	word(0);
	word(3);
	EQ(call(), FS_BAD_PARAM);
	/* more than fits into a reply */
	begin(0x1003);
	word(h);
	word(0x7fffffff);
	EQ(call(), FS_BAD_PARAM);
	begin(0x1003);
	word(h);
	word(-1);
	EQ(call(), FS_BAD_PARAM);
	EQ(do_close(h), 0);
	unlink("Z/NVRAM/BIG");
}

static void combined(uint32_t op, const char *name, const uint32_t *w, size_t count,
		     const void *data, size_t len)
{
	uint8_t info[44] = {};
	size_t i;

	for (i = 0; i < count; i++)
		put32(info + 4 * i, w[i]);
	begin(op);
	path(name);
	add(info, sizeof(info));
	if (data)
		add(data, len);
}

static int32_t second_word(uint32_t n)
{
	uint32_t len;
	const uint8_t *p = piece(n, &len);

	return p && len == 8 ? (int32_t)get32(p + 4) : -9999;
}

static void test_combined(void)
{
	uint32_t rd[11] = { 0x1f, 0, 0, 0x100, 0, 2, 0, 0, 3 };
	uint32_t wr[9] = { 0x35, 0, 0, 0x10000, 4, 0, 0, 3 };
	const uint8_t *p;
	uint32_t len;
	char buf[16];
	int fd;

	/* open, size, seek to 2, read 3, close */
	combined(0x1022, "Z:\\NVRAM\\A_1", rd, 11, NULL, 0);
	EQ(call(), 0x1f);
	EQ(second_word(0), 0);
	EQ(value(1), 10);
	EQ(value(2), 3);
	p = piece(3, &len);
	EQ(len, 3);
	CHECK(p && !memcmp(p, "234", 3));
	EQ(get32(reply.body + 4), 4);

	combined(0x1022, "Z:\\NVRAM\\MISSING", rd, 11, NULL, 0);
	EQ(call(), 0);
	EQ(second_word(0), FS_NOT_FOUND);
	EQ(value(2), 0);
	rd[0] = 0x8;	/* without opening */
	combined(0x1022, "Z:\\NVRAM\\A_1", rd, 11, NULL, 0);
	EQ(call(), 0);
	CHECK(second_word(0) < 0);
	rd[0] = 0x9;
	rd[8] = 0x10000;
	combined(0x1022, "Z:\\NVRAM\\A_1", rd, 11, NULL, 0);
	EQ(call(), 1);
	CHECK(second_word(0) < 0);

	/* open and create, seek to 4, write 3, close */
	combined(0x1024, "Z:\\NVRAM\\C", wr, 9, "xyz", 3);
	EQ(call(), 0x35);
	EQ(second_word(0), 0);
	EQ(value(2), 3);
	fd = open("Z/NVRAM/C", O_RDONLY);
	EQ(read(fd, buf, sizeof(buf)), 7);
	CHECK(!memcmp(buf, "\0\0\0\0xyz", 7));
	close(fd);
	wr[7] = 4;	/* more than what is there */
	combined(0x1024, "Z:\\NVRAM\\C", wr, 9, "xyz", 3);
	EQ(call(), 5);
	CHECK(second_word(0) < 0);
	unlink("Z/NVRAM/C");

	/* the handle stays open and is used again */
	memset(rd, 0, sizeof(rd));
	rd[0] = 0x9;
	rd[3] = 0x100;
	rd[8] = 4;
	combined(0x1026, "Z:\\NVRAM\\A_1", rd, 11, NULL, 0);
	EQ(call(), 9);
	EQ(get32(reply.body + 4), 5);
	rd[10] = value(4);
	CHECK((int32_t)rd[10] > 0);
	rd[0] = 0x18;
	combined(0x1026, "Z:\\NVRAM\\A_1", rd, 11, NULL, 0);
	EQ(call(), 0x18);
	p = piece(3, &len);
	CHECK(p && len == 4 && !memcmp(p, "4567", 4));
	EQ(do_close(rd[10]), FS_BAD_HANDLE);
}

static void test_directories(void)
{
	uint32_t len;
	const uint8_t *p;
	int32_t h;

	EQ(one_path(0x1007, "Z:\\NEWDIR"), 0);
	EQ(one_path(0x1007, "Z:\\NEWDIR"), FS_FAILED);
	EQ(one_path(0x1010, "Z:\\NEWDIR"), 0x10);
	EQ(one_path(0x1010, "Z:\\"), 0x10);
	EQ(one_path(0x1010, "Z:\\NVRAM\\A_1"), 0);
	EQ(one_path(0x1010, "Z:\\NOTHING"), FS_NOT_FOUND);
	begin(0x100b);
	path("Z:\\NVRAM\\B_1");
	path("Z:\\NEWDIR\\B_2");
	EQ(call(), 0);
	EQ(access("Z/NEWDIR/B_2", F_OK), 0);
	EQ(one_path(0x1008, "Z:\\NEWDIR"), FS_FAILED);
	EQ(one_path(0x100f, "Z:\\NEWDIR\\B_2"), 0);
	EQ(one_path(0x100f, "Z:\\NEWDIR\\B_2"), FS_NOT_FOUND);
	EQ(one_path(0x1008, "Z:\\NEWDIR"), 0);
	/* never the drive itself */
	CHECK(one_path(0x1008, "Z:\\") < 0);
	CHECK(one_path(0x1018, "Z:\\") < 0);

	begin(0x100e);
	path("Z:\\");
	word(3);
	EQ(call(), 0);
	p = piece(1, &len);
	EQ(len, 84);
	if (p) {
		EQ(get32(p + 48), 512);
		CHECK(get32(p + 56) > 0);
	}
	/* find: names that match, one at a time */
	begin(0x1012);
	path("Z:\\NVRAM\\A_*");
	add("\0", 1);
	add("\0", 1);
	word(32);
	h = call();
	CHECK(h > 0);
	p = piece(2, &len);
	EQ(len, 8);
	CHECK(p && !memcmp(p, "A\0_\0" "1\0\0\0", 8));
	p = piece(1, &len);
	EQ(len, 52);
	begin(0x1013);
	word(h);
	word(32);
	EQ(call(), FS_NO_MORE);
	begin(0x1014);
	word(h);
	EQ(call(), 0);
	begin(0x1012);
	path("Z:\\NVRAM\\NO*");
	add("\0", 1);
	add("\0", 1);
	word(32);
	EQ(call(), FS_NO_MORE);
}

static struct { dev_t dev; ino_t ino; } synced[16];
static int sync_count, sync_result;

static int note_sync(int fd)
{
	struct stat st;

	if (!fstat(fd, &st) && sync_count < 16) {
		synced[sync_count].dev = st.st_dev;
		synced[sync_count++].ino = st.st_ino;
	}
	return sync_result;
}

/* Was it synced since the last time? */
static int was_synced(const char *name)
{
	struct stat st;
	int i;

	if (stat(name, &st))
		return 0;
	for (i = 0; i < sync_count; i++)
		if (synced[i].dev == st.st_dev && synced[i].ino == st.st_ino)
			return 1;
	return 0;
}

static void test_sync(void)
{
	int32_t h;

	files_sync = note_sync;
	/* a new file: its directory; its own content when it is closed */
	sync_count = 0;
	h = do_open("Z:\\NVRAM\\S_1", 0x10000);
	CHECK(h > 0);
	CHECK(was_synced("Z/NVRAM"));
	EQ(do_close(h), 0);
	/* one that is there and is only opened: nothing */
	sync_count = 0;
	EQ(do_close(do_open("Z:\\NVRAM\\S_1", 0x10000)), 0);
	EQ(sync_count, 0);
	/* emptied, without a write */
	make_file("Z/NVRAM/S_1", "full", 4);
	h = do_open("Z:\\NVRAM\\S_1", 0x20000);
	EQ(do_close(h), 0);
	CHECK(was_synced("Z/NVRAM/S_1"));
	/* directories: the one that has the entry */
	sync_count = 0;
	EQ(one_path(0x1007, "Z:\\NEWDIR"), 0);
	CHECK(was_synced("Z"));
	sync_count = 0;
	begin(0x100b);
	path("Z:\\NVRAM\\S_1");
	path("Z:\\NEWDIR\\S_2");
	EQ(call(), 0);
	CHECK(was_synced("Z/NVRAM"));
	CHECK(was_synced("Z/NEWDIR"));
	sync_count = 0;
	EQ(one_path(0x100f, "Z:\\NEWDIR\\S_2"), 0);
	CHECK(was_synced("Z/NEWDIR"));
	sync_count = 0;
	EQ(one_path(0x1008, "Z:\\NEWDIR"), 0);
	CHECK(was_synced("Z"));
	/* nothing was changed, so nothing is synced */
	sync_count = 0;
	EQ(one_path(0x100f, "Z:\\NEWDIR\\S_2"), FS_NOT_FOUND);
	EQ(sync_count, 0);
	/* the modem hears of a disk that fails */
	sync_result = -1;
	EQ(one_path(0x1007, "Z:\\NEWDIR"), FS_FAILED);
	sync_result = 0;
	EQ(one_path(0x1008, "Z:\\NEWDIR"), 0);
	files_sync = fsync;
}

static void test_refused(void)
{
	static const uint32_t ops[] = { 0x101d, 0x101e, 0x101f, 0x1020, 0x1023, 0x1000, 0x1027, 0 };
	struct request q;
	size_t i;

	for (i = 0; i < sizeof(ops) / sizeof(*ops); i++) {
		begin(ops[i]);
		word(0);
		CHECK(call() < 0);
	}
	/* Every operation without what it needs */
	for (i = 0x1001; i <= 0x1026; i++) {
		begin(i);
		call();
		begin(i);
		add("x", 1);
		add("x", 1);
		add("x", 1);
		add("x", 1);
		call();
	}
	EQ(proto_parse(body, 7, &q), -1);
	begin(0x1005);
	for (i = 0; i < 7; i++)
		word(1);
	EQ(proto_parse(body, body_len, &q), -1);
	begin(0x1005);
	word(1);
	put32(body + 8, 5);
	EQ(proto_parse(body, body_len, &q), -1);
	put32(body + 8, 0xfffffffe);
	EQ(proto_parse(body, body_len, &q), -1);
}

static void test_too_many(void)
{
	int32_t h, last = 0;
	int i;

	for (i = 0; i < 128; i++) {
		h = do_open("Z:\\NVRAM\\A_1", 0x100);
		CHECK(h > 0 && h <= 128);
		last = h;
	}
	EQ(do_open("Z:\\NVRAM\\A_1", 0x100), FS_TOO_MANY);
	EQ(do_close(last), 0);
	CHECK(do_open("Z:\\NVRAM\\A_1", 0x100) > 0);
	begin(0x1006);
	call();
	EQ(do_close(last), FS_BAD_HANDLE);
}

static void test_parts(void)
{
	static struct assembly a;
	uint8_t header[16] = {}, msg[MESSAGE_MAX], *p;
	size_t pos = 0, len, off;
	int parts = 0;

	put32(header + 12, 3);
	reply_begin(&reply, 0x1003);
	reply_word(&reply, 0);
	p = reply_piece(&reply, 10000);
	for (off = 0; off < 10000; off++)
		p[off] = off;
	/* What we send in parts, put together again */
	while ((len = reply_part(&reply, header, &pos, msg))) {
		CHECK(len <= MESSAGE_MAX);
		EQ(get32(msg + 12), 3);
		EQ(get32(msg + 16), 0xffff1003);
		parts++;
		EQ(proto_collect(&a, msg, len), pos >= reply.len);
		EQ(get32(msg) >> 31, pos < reply.len);
	}
	EQ(parts, 3);
	EQ(a.len, reply.len);
	CHECK(!memcmp(a.body, reply.body, reply.len));
	/* More than a request can be */
	memset(msg, 0, sizeof(msg));
	msg[3] = 0x80;
	a.len = 0;
	for (parts = 0; parts < 4; parts++)
		EQ(proto_collect(&a, msg, sizeof(msg)), 0);
	EQ(proto_collect(&a, msg, sizeof(msg)), -1);
	EQ(a.len, 0);
	EQ(proto_collect(&a, msg, 19), -1);
}

static void random_requests(int seconds)
{
	time_t end = time(NULL) + seconds;
	static struct assembly a;
	struct request q;
	uint8_t msg[256];
	unsigned long n = 0;
	size_t i;

	srand(1);
	while (time(NULL) < end) {
		begin(0x1000 + rand() % 0x28);
		for (i = rand() % 6; i; i--) {
			if (rand() % 3)
				word(rand() % 4 ? (unsigned int)(rand() % 200) : (unsigned int)rand() * 3u);
			else
				path(rand() % 2 ? "Z:\\NVRAM\\R" : "Z:\\R\\R");
		}
		for (i = rand() % 4; i; i--)
			body[rand() % body_len] = rand();
		if (!proto_parse(body, rand() % 8 ? body_len : rand() % body_len, &q))
			files_handle(&q, &reply, logline, sizeof(logline));
		for (i = 0; i < sizeof(msg); i++)
			msg[i] = rand();
		proto_collect(&a, msg, rand() % sizeof(msg));
		n++;
	}
	printf("%lu random requests\n", n);
}

int main(int argc, char **argv)
{
	char dir[] = "/tmp/modem-test-XXXXXX", cmd[64];

	if (!mkdtemp(dir) || chdir(dir))
		return 2;
	make_file("secret", "s", 1);
	if (mkdir("root", 0700) || chdir("root") || mkdir("Z", 0700) || mkdir("Z/NVRAM", 0700))
		return 2;
	make_file("secret", "s", 1);
	make_file("Z/NVRAM/A_1", "0123456789", 10);
	make_file("Z/NVRAM/B_1", "b", 1);
	if (symlink("../secret", "Z/link") || symlink("..", "Z/linkdir") || files_init("."))
		return 2;

	test_open();
	test_confined();
	test_read_write();
	test_combined();
	test_directories();
	test_sync();
	test_refused();
	test_too_many();
	test_parts();
	if (argc > 1)
		random_requests(atoi(argv[1]));
	files_close_all();
	CHECK(!access("../secret", F_OK) && !access("secret", F_OK));

	snprintf(cmd, sizeof(cmd), "rm -rf %s", dir);
	if (system(cmd))
		return 2;
	printf("%d checks, %d failed\n", checks, failed);
	return failed != 0;
}
