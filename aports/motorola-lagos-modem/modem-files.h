/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef MODEM_FILES_H
#define MODEM_FILES_H

#include "modem-proto.h"

/* DIR has a directory for each of the modem's drives, named by its letter. */
int files_init(const char *dir);
void files_close_all(void);
/* fsync(), or what a test puts in its place */
extern int (*files_sync)(int fd);
/* Carry out a request. Writes one line about it into @log, never contents. */
void files_handle(const struct request *q, struct reply *r, char *log, size_t log_size);

#endif
