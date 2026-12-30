/* SPDX-License-Identifier: GPL-2.0-only */
/* Network interfaces for the links of the modem. */
#ifndef MODEM_LINK_H
#define MODEM_LINK_H

#include <stddef.h>

/* The WWAN device of an AT port: "wwan0" for "/dev/wwan0at0". 0 if it has none. */
int link_parent(const char *port, char *parent, size_t size);
/* Name of the interface for a link: the kernel makes that of link 0 itself. */
int link_name(const char *parent, int link, char *name, size_t size);
/* The request for one more interface; returns its length, 0 if it does not fit. */
size_t link_request(void *buf, size_t size, const char *parent, const char *name, int link);
/* Send it. 0, or an error number; an interface that is there already is fine. */
int link_make(const char *parent, const char *name, int link);

#endif
