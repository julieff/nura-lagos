// SPDX-License-Identifier: GPL-2.0-only
/*
 * The modem's file operations, carried out below one directory. Paths cannot
 * leave it: no "..", no symbolic links, and the kernel checks once more.
 */
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <fnmatch.h>
#include <linux/openat2.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <sys/syscall.h>
#include <unistd.h>

#include "modem-files.h"

#define HANDLES			128
#define PATH_LEN		512

enum {
	OP_OPEN = 0x1001,
	OP_SEEK,
	OP_READ,
	OP_WRITE,
	OP_CLOSE,
	OP_CLOSE_ALL,
	OP_MKDIR,
	OP_RMDIR,
	OP_SIZE,
	OP_FOLDER_SIZE,
	OP_RENAME,
	OP_MOVE,
	OP_COUNT,
	OP_DISK_INFO,
	OP_DELETE,
	OP_ATTRIBUTES,
	OP_OPEN_HINT,
	OP_FIND_FIRST,
	OP_FIND_NEXT,
	OP_FIND_CLOSE,
	OP_LOCK,
	OP_UNLOCK_ALL,
	OP_CLEAR_DISK_FLAG = 0x1019,
	OP_GET_DRIVE,
	OP_SET_DISK_FLAG = 0x101c,
	OP_FULL_READ = 0x1022,
	OP_FULL_WRITE = 0x1024,
	OP_FULL_READ_KEEP = 0x1026,
};

/* Flags of open */
#define OPEN_READ_ONLY		0x100
#define OPEN_CREATE		0x10000
#define OPEN_CREATE_ALWAYS	0x20000

/* What the combined operations do, in this order */
#define DO_OPEN			0x01
#define DO_SIZE			0x02
#define DO_SEEK			0x04
#define DO_READ			0x08
#define DO_CLOSE		0x10
#define DO_WRITE		0x20

#define ATTR_READ_ONLY		0x01
#define ATTR_DIR		0x10

/* An entry of a directory: 32 bytes as in FAT, and 20 more */
#define ENTRY_LEN		52
#define ENTRY_ATTR		11
#define ENTRY_SIZE		28

struct handle {
	int fd;			/* -1: free */
	int written;
	DIR *dir;		/* for a search */
	char pattern[PATH_LEN];
};

int (*files_sync)(int fd) = fsync;

static struct handle handles[HANDLES + 1];	/* 0 is not used */
static int drives[26];

static int read_only(char drive)
{
	return drive == 'R' || drive == 'T' || drive == 'W';
}

static int result_of(int err)
{
	switch (err) {
	case ENOENT:
		return FS_NOT_FOUND;
	case EACCES:
	case EROFS:
		return FS_DENIED;
	case EMFILE:
	case ENFILE:
		return FS_TOO_MANY;
	case ENAMETOOLONG:
		return FS_PATH_TOO_LONG;
	default:
		return FS_FAILED;
	}
}

static int open_below(int dir, const char *path, uint64_t flags)
{
	struct open_how how = {
		.flags = flags | O_CLOEXEC,
		.mode = flags & O_CREAT ? 0600 : 0,
		.resolve = RESOLVE_BENEATH | RESOLVE_NO_SYMLINKS,
	};

	return syscall(SYS_openat2, dir, path, &how, sizeof(how));
}

int files_init(const char *dir)
{
	char name[2] = "";
	int i, top;

	for (i = 0; i <= HANDLES; i++)
		handles[i].fd = -1;
	top = open(dir, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
	if (top < 0)
		return -1;
	for (i = 0; i < 26; i++) {
		name[0] = 'A' + i;
		drives[i] = openat(top, name, O_PATH | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
	}
	close(top);
	return drives['Z' - 'A'] < 0 ? -1 : 0;
}

/* The drive's directory and the path below it */
static int locate(const struct piece *p, int writes, char *path)
{
	char drive;
	int ret = proto_path(p, &drive, path, PATH_LEN);

	if (ret)
		return ret;
	if (drives[drive - 'A'] < 0)
		return FS_NO_DRIVE;
	if (writes && read_only(drive))
		return FS_DENIED;
	return drives[drive - 'A'];
}

/* The directory that holds something, and its name there */
static int locate_parent(const struct piece *p, int writes, char *path, char **name)
{
	int fd, dir = locate(p, writes, path);
	char *slash;

	if (dir < 0)
		return dir;
	slash = strrchr(path, '/');
	*name = slash ? slash + 1 : path;
	if (!**name || !strcmp(*name, "."))
		return FS_DENIED;
	if (slash)
		*slash = 0;
	/* Not O_PATH: that cannot be synced. */
	fd = open_below(dir, slash ? path : ".", O_RDONLY | O_DIRECTORY);
	return fd < 0 ? result_of(errno) : fd;
}

/* Close a directory. Changed entries have to survive a dead battery too. */
static int close_dir(int dir, int ret)
{
	if (!ret && files_sync(dir))
		ret = FS_FAILED;
	close(dir);
	return ret;
}

static int new_handle(void)
{
	int i;

	for (i = 1; i <= HANDLES; i++)
		if (handles[i].fd < 0 && !handles[i].dir)
			return i;
	return FS_TOO_MANY;
}

static struct handle *get_file(uint32_t n)
{
	return n >= 1 && n <= HANDLES && handles[n].fd >= 0 ? &handles[n] : NULL;
}

static struct handle *get_search(uint32_t n)
{
	return n >= 1 && n <= HANDLES && handles[n].dir ? &handles[n] : NULL;
}

static int file_open(const struct piece *p, uint32_t flags)
{
	int creates = !!(flags & (OPEN_CREATE | OPEN_CREATE_ALWAYS));
	int writes = creates || !(flags & OPEN_READ_ONLY);
	char path[PATH_LEN];
	int fd, dir, n, how, parent, is_new = 0;
	struct stat st;
	char *name;

	dir = locate(p, creates, path);
	if (dir < 0)
		return dir;
	n = new_handle();
	if (n < 0)
		return n;
	/* The read-only drives are opened for reading, whatever was asked for. */
	if (locate(p, writes, path) < 0)
		writes = 0;
	how = writes ? O_RDWR : O_RDONLY;
	if (flags & OPEN_CREATE_ALWAYS)
		how |= O_TRUNC;
	fd = open_below(dir, path, how | O_NONBLOCK | O_NOCTTY);
	if (fd < 0 && errno == ENOENT && creates) {
		fd = open_below(dir, path, how | O_CREAT | O_NONBLOCK | O_NOCTTY);
		is_new = 1;
	}
	if (fd < 0)
		return result_of(errno);
	if (fstat(fd, &st) || !(S_ISREG(st.st_mode) || S_ISDIR(st.st_mode))) {
		close(fd);
		return FS_FAILED;
	}
	if (is_new) {
		parent = locate_parent(p, 1, path, &name);
		if (parent < 0 || close_dir(parent, 0)) {
			close(fd);
			return FS_FAILED;
		}
	}
	handles[n].fd = fd;
	/* Emptying a file changes it as well. */
	handles[n].written = !!(flags & OPEN_CREATE_ALWAYS);
	return n;
}

static int file_close(uint32_t n)
{
	struct handle *h = get_file(n);
	int ret = 0;

	if (!h)
		return FS_BAD_HANDLE;
	/* Calibration and settings: they have to survive a dead battery. */
	if (h->written && files_sync(h->fd))
		ret = FS_FAILED;
	if (close(h->fd))
		ret = FS_FAILED;
	h->fd = -1;
	return ret;
}

static int search_close(uint32_t n)
{
	struct handle *h = get_search(n);

	if (!h)
		return FS_BAD_HANDLE;
	closedir(h->dir);
	h->dir = NULL;
	return 0;
}

void files_close_all(void)
{
	int i;

	for (i = 1; i <= HANDLES; i++) {
		file_close(i);
		search_close(i);
	}
}

static int file_size(uint32_t n, uint32_t *size)
{
	struct handle *h = get_file(n);
	struct stat st;

	if (!h)
		return FS_BAD_HANDLE;
	if (fstat(h->fd, &st))
		return result_of(errno);
	*size = st.st_size;
	return 0;
}

static int file_seek(uint32_t n, int32_t offset, uint32_t whence)
{
	static const int how[] = { SEEK_SET, SEEK_CUR, SEEK_END };
	struct handle *h = get_file(n);
	off_t pos;

	if (!h)
		return FS_BAD_HANDLE;
	if (whence > 2)
		return FS_BAD_PARAM;
	pos = lseek(h->fd, offset, how[whence]);
	return pos < 0 ? result_of(errno) : pos;
}

static int file_read(uint32_t n, uint8_t *buf, uint32_t len, uint32_t *done)
{
	struct handle *h = get_file(n);
	ssize_t ret;

	*done = 0;
	if (!h)
		return FS_BAD_HANDLE;
	while (*done < len) {
		ret = read(h->fd, buf + *done, len - *done);
		if (ret < 0)
			return result_of(errno);
		if (!ret)
			break;
		*done += ret;
	}
	return 0;
}

static int file_write(uint32_t n, const struct piece *data, uint32_t len, uint32_t *done)
{
	struct handle *h = get_file(n);
	ssize_t ret;

	*done = 0;
	if (!h)
		return FS_BAD_HANDLE;
	if (len > data->len)
		return FS_BAD_PARAM;
	h->written = 1;
	while (*done < len) {
		ret = write(h->fd, data->data + *done, len - *done);
		if (ret < 0)
			return errno == EBADF ? FS_DENIED : result_of(errno);
		*done += ret;
	}
	return 0;
}

static int make_dir(const struct piece *p)
{
	char path[PATH_LEN], *name;
	int ret, dir = locate_parent(p, 1, path, &name);

	if (dir < 0)
		return dir;
	ret = mkdirat(dir, name, 0700) ? result_of(errno) : 0;
	return close_dir(dir, ret);
}

static int remove_one(const struct piece *p, int flags)
{
	char path[PATH_LEN], *name;
	int ret, dir = locate_parent(p, 1, path, &name);

	if (dir < 0)
		return dir;
	ret = unlinkat(dir, name, flags) ? result_of(errno) : 0;
	return close_dir(dir, ret);
}

static int rename_one(const struct piece *from, const struct piece *to)
{
	char path1[PATH_LEN], path2[PATH_LEN], *name1, *name2;
	int ret, dir2, dir1 = locate_parent(from, 1, path1, &name1);

	if (dir1 < 0)
		return dir1;
	dir2 = locate_parent(to, 1, path2, &name2);
	if (dir2 < 0) {
		close(dir1);
		return dir2;
	}
	ret = renameat(dir1, name1, dir2, name2) ? result_of(errno) : 0;
	/* The new name first: with a power cut in between there are two, not none. */
	ret = close_dir(dir2, ret);
	return close_dir(dir1, ret);
}

static int attributes(const struct piece *p)
{
	char path[PATH_LEN];
	int fd, dir = locate(p, 0, path);
	struct stat st;

	if (dir < 0)
		return dir;
	fd = open_below(dir, path, O_PATH);
	if (fd < 0)
		return result_of(errno);
	dir = fstat(fd, &st) ? result_of(errno) : 0;
	close(fd);
	if (dir)
		return dir;
	return (S_ISDIR(st.st_mode) ? ATTR_DIR : 0) | (locate(p, 1, path) < 0 ? ATTR_READ_ONLY : 0);
}

static int disk_info(const struct piece *p, uint8_t *info)
{
	char path[PATH_LEN];
	struct statvfs st;
	int dir = locate(p, 0, path);

	if (dir < 0)
		return dir;
	if (fstatvfs(dir, &st))
		return result_of(errno);
	put32(info + 48, 512);
	put32(info + 52, st.f_bsize / 512);
	put32(info + 56, st.f_blocks > INT32_MAX ? INT32_MAX : st.f_blocks);
	put32(info + 64, 512);
	return 0;
}

/* The next match of a search: its entry, and its name in UTF-16 */
static void search_next(struct handle *h, int n, uint32_t max, struct reply *r)
{
	struct dirent *d;
	struct stat st;
	uint8_t *p;
	size_t i, len;

	while ((d = readdir(h->dir))) {
		len = strlen(d->d_name);
		if (d->d_name[0] == '.' || len > max || fnmatch(h->pattern, d->d_name, 0) ||
		    fstatat(dirfd(h->dir), d->d_name, &st, AT_SYMLINK_NOFOLLOW) ||
		    !(S_ISREG(st.st_mode) || S_ISDIR(st.st_mode)))
			continue;
		reply_word(r, n);
		p = reply_piece(r, ENTRY_LEN);
		p[ENTRY_ATTR] = S_ISDIR(st.st_mode) ? ATTR_DIR : 0;
		put32(p + ENTRY_SIZE, st.st_size);
		p = reply_piece(r, 2 * len + 2);
		for (i = 0; i < len; i++)
			p[2 * i] = d->d_name[i];
		return;
	}
	reply_word(r, FS_NO_MORE);
	reply_piece(r, ENTRY_LEN);
	reply_piece(r, 0);
}

static int search_first(const struct piece *p, uint32_t max, struct reply *r)
{
	char path[PATH_LEN], *name;
	int fd, n, dir = locate_parent(p, 0, path, &name);
	struct handle *h;

	if (dir < 0)
		return dir;
	n = new_handle();
	fd = n < 0 ? -1 : openat(dir, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
	close(dir);
	if (n < 0)
		return n;
	h = &handles[n];
	h->dir = fd < 0 ? NULL : fdopendir(fd);
	if (!h->dir) {
		if (fd >= 0)
			close(fd);
		return FS_FAILED;
	}
	strcpy(h->pattern, name);
	search_next(h, n, max, r);
	/* Without a match the modem gets no handle to close. */
	if ((int32_t)get32(r->body + 12) < 0)
		search_close(n);
	return 0;
}

/* Open, get the size, seek, read, close: any of them, with one request */
static int full_read(const struct request *q, struct reply *r)
{
	const uint8_t *w = q->piece[1].data;
	int keep = q->op == OP_FULL_READ_KEEP;
	uint32_t map, done = 0, size = 0, count = 0, len;
	uint8_t *state, *data = NULL;
	size_t data_at, body_len;
	int32_t n = 0, ret = 0;

	if (q->count < 2 || q->piece[1].len < (keep ? 44 : 40))
		return FS_BAD_PARAM;
	map = get32(w);
	len = map & DO_READ ? get32(w + 32) : 0;
	state = reply_piece(r, 8);
	reply_word(r, 0);
	reply_word(r, 0);
	body_len = r->len;
	data_at = body_len + 4;

	if (map & DO_OPEN)
		ret = n = file_open(&q->piece[0], get32(w + 12));
	else if (keep)
		n = get32(w + 40);
	else
		ret = FS_BAD_PARAM;
	if (ret >= 0 && (map & DO_OPEN))
		done |= DO_OPEN;
	if (ret >= 0 && (map & DO_SIZE)) {
		ret = file_size(n, &size);
		if (ret >= 0)
			done |= DO_SIZE;
	}
	if (ret >= 0 && (map & DO_SEEK)) {
		ret = file_seek(n, get32(w + 20), get32(w + 24));
		if (ret >= 0)
			done |= DO_SEEK;
	}
	if (ret >= 0 && (map & DO_READ)) {
		/* Leave room for the handle behind the data. */
		if (len <= sizeof(r->body) && r->len + len + 16 <= sizeof(r->body))
			data = reply_piece(r, len);
		ret = data ? file_read(n, data, len, &count) : FS_BAD_PARAM;
		if (ret >= 0)
			done |= DO_READ;
	}
	/* Whatever went wrong, the modem does not use the handle again. */
	if (ret < 0) {
		file_close(n);
		n = -1;
		count = 0;
	} else if (map & DO_CLOSE) {
		ret = file_close(n);
		if (ret >= 0)
			done |= DO_CLOSE;
	}

	/* The piece is as long as what was read. */
	if (data) {
		put32(r->body + 4, get32(r->body + 4) - 1);
		r->len = body_len;
	}
	put32(r->body + body_len, count);
	memset(r->body + data_at + count, 0, 3);
	r->len = data_at + ((count + 3) & ~3u);
	put32(r->body + 4, get32(r->body + 4) + 1);
	if (keep)
		reply_word(r, n);
	put32(state, done);
	put32(state + 4, ret < 0 ? ret : 0);
	put32(state + 12, size);
	put32(state + 20, count);
	return ret < 0 ? ret : 0;
}

static int full_write(const struct request *q, struct reply *r)
{
	const uint8_t *w = q->piece[1].data;
	uint32_t map, done = 0, count = 0;
	uint8_t *state;
	int32_t n, ret = 0;

	if (q->count < 3 || q->piece[1].len < 36)
		return FS_BAD_PARAM;
	map = get32(w);
	n = get32(w + 32);
	if (n < 0 || (map & DO_OPEN && !get_file(n)))
		ret = n = map & DO_OPEN ? file_open(&q->piece[0], get32(w + 12)) : FS_BAD_PARAM;
	if (ret >= 0 && (map & DO_OPEN))
		done |= DO_OPEN;
	if (ret >= 0 && (map & DO_SEEK)) {
		ret = file_seek(n, get32(w + 16), get32(w + 20));
		if (ret >= 0)
			done |= DO_SEEK;
	}
	if (ret >= 0 && (map & DO_WRITE)) {
		ret = file_write(n, &q->piece[2], get32(w + 28), &count);
		if (ret >= 0)
			done |= DO_WRITE;
	}
	if (ret < 0) {
		file_close(n);
	} else if (map & DO_CLOSE) {
		ret = file_close(n);
		if (ret >= 0)
			done |= DO_CLOSE;
	}
	state = reply_piece(r, 8);
	put32(state, done);
	put32(state + 4, ret < 0 ? ret : 0);
	reply_word(r, n);
	reply_word(r, count);
	return ret < 0 ? ret : 0;
}

/* Which pieces an operation needs: P a path, W a word, B a byte, D any data */
static const struct op {
	uint16_t op;
	const char *name;
	const char *needs;
} ops[] = {
	{ OP_OPEN, "open", "PW" },
	{ OP_SEEK, "seek", "WWW" },
	{ OP_READ, "read", "WW" },
	{ OP_WRITE, "write", "WDW" },
	{ OP_CLOSE, "close", "W" },
	{ OP_CLOSE_ALL, "close all", "" },
	{ OP_MKDIR, "make directory", "P" },
	{ OP_RMDIR, "remove directory", "P" },
	{ OP_SIZE, "size", "W" },
	{ OP_RENAME, "rename", "PP" },
	{ OP_DISK_INFO, "disk info", "P" },
	{ OP_DELETE, "delete", "P" },
	{ OP_ATTRIBUTES, "attributes", "P" },
	{ OP_OPEN_HINT, "open", "PWD" },
	{ OP_FIND_FIRST, "find", "PBBW" },
	{ OP_FIND_NEXT, "find next", "WW" },
	{ OP_FIND_CLOSE, "find close", "W" },
	{ OP_LOCK, "lock", "" },
	{ OP_UNLOCK_ALL, "unlock", "" },
	{ OP_CLEAR_DISK_FLAG, "clear flag", "" },
	{ OP_GET_DRIVE, "get drive", "WWW" },
	{ OP_SET_DISK_FLAG, "set flag", "" },
	{ OP_FULL_READ, "full read", "PD" },
	{ OP_FULL_WRITE, "full write", "PDD" },
	{ OP_FULL_READ_KEEP, "full read", "PD" },
};

static const struct op *find_op(const struct request *q, int *ok)
{
	size_t i, j;

	for (i = 0; i < sizeof(ops) / sizeof(*ops); i++) {
		if (ops[i].op != q->op)
			continue;
		*ok = q->count >= strlen(ops[i].needs);
		for (j = 0; *ok && ops[i].needs[j]; j++)
			*ok = q->piece[j].len >= (ops[i].needs[j] == 'W' ? 4 :
						  ops[i].needs[j] == 'D' ? 0 : 1);
		return &ops[i];
	}
	return NULL;
}

static const char *handle_name(uint32_t n)
{
	static char name[12];

	snprintf(name, sizeof(name), "%d", (int)n);
	return name;
}

void files_handle(const struct request *q, struct reply *r, char *log, size_t log_size)
{
	const struct piece *p = q->piece;
	char path[PATH_LEN] = "", drive = 0;
	uint32_t w[3] = {}, count = 0, i;
	uint8_t *data, *result;
	const struct op *op;
	int32_t ret = FS_OK;
	int ok = 0;

	reply_begin(r, q->op);
	op = find_op(q, &ok);
	for (i = 0; i < q->count && i < 3; i++)
		if (p[i].len >= 4)
			w[i] = get32(p[i].data);

	if (!op) {
		ret = FS_FAILED;
	} else if (!ok) {
		ret = FS_BAD_PARAM;
	} else {
		switch (q->op) {
		case OP_OPEN:
			ret = file_open(&p[0], w[1]);
			break;
		case OP_OPEN_HINT:
			ret = file_open(&p[0], w[1]);
			reply_word(r, ret);
			data = reply_piece(r, 8);
			memcpy(data, p[2].data, p[2].len < 8 ? p[2].len : 8);
			break;
		case OP_SEEK:
			ret = file_seek(w[0], w[1], w[2]);
			break;
		case OP_READ:
			if (w[1] > sizeof(r->body) - r->len - 20) {
				ret = FS_BAD_PARAM;
				break;
			}
			result = reply_piece(r, 4);
			reply_word(r, 0);
			data = reply_piece(r, w[1]);
			ret = file_read(w[0], data, w[1], &count);
			put32(result, ret);
			put32(result + 8, count);
			/* The piece is as long as what was read. */
			put32(data - 4, count);
			r->len = (data - r->body) + ((count + 3) & ~3u);
			break;
		case OP_WRITE:
			ret = file_write(w[0], &p[1], w[2], &count);
			reply_word(r, ret);
			reply_word(r, count);
			break;
		case OP_CLOSE:
			ret = file_close(w[0]);
			break;
		case OP_CLOSE_ALL:
			files_close_all();
			break;
		case OP_MKDIR:
			ret = make_dir(&p[0]);
			break;
		case OP_RMDIR:
			ret = remove_one(&p[0], AT_REMOVEDIR);
			break;
		case OP_DELETE:
			ret = remove_one(&p[0], 0);
			break;
		case OP_RENAME:
			ret = rename_one(&p[0], &p[1]);
			break;
		case OP_SIZE:
			ret = file_size(w[0], &count);
			reply_word(r, ret);
			reply_word(r, count);
			break;
		case OP_DISK_INFO:
			result = reply_piece(r, 4);
			ret = disk_info(&p[0], reply_piece(r, 84));
			put32(result, ret);
			break;
		case OP_ATTRIBUTES:
			ret = attributes(&p[0]);
			break;
		case OP_FIND_FIRST:
			if (p[3].len < 4)
				ret = FS_BAD_PARAM;
			else
				ret = search_first(&p[0], get32(p[3].data), r);
			break;
		case OP_FIND_NEXT:
			if (get_search(w[0]))
				search_next(get_search(w[0]), 0, w[1], r);
			else
				ret = FS_BAD_HANDLE;
			break;
		case OP_FIND_CLOSE:
			ret = search_close(w[0]);
			break;
		case OP_UNLOCK_ALL:
			ret = 1;
			break;
		case OP_GET_DRIVE:
			/* The only one there is: the modem's own files */
			ret = w[0] == 4 ? 'Z' : FS_NO_DRIVE;
			break;
		case OP_FULL_READ:
		case OP_FULL_READ_KEEP:
			ret = full_read(q, r);
			break;
		case OP_FULL_WRITE:
			ret = full_write(q, r);
			break;
		}
	}
	/* Most replies are the result alone, and so is every early error. */
	if (r->len == 8)
		reply_word(r, ret);

	if (q->count && (!op || op->needs[0] == 'P') && proto_path(&p[0], &drive, path, sizeof(path)))
		snprintf(path, sizeof(path), "(bad path)");
	if (op)
		snprintf(log, log_size, "%s %c%s%s: %d", op->name, drive ? drive : '#',
			 drive ? ":" : "", drive || !q->count ? path : handle_name(w[0]), ret);
	else
		snprintf(log, log_size, "unknown operation 0x%x with %u pieces", q->op, q->count);
}
