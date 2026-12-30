// SPDX-License-Identifier: GPL-2.0-only
/*
 * Network interfaces for the links of the modem. The kernel makes one for link
 * 0; the modem changes between 0 and 1 from one connection to the next.
 */
#include <errno.h>
#include <linux/if_link.h>
#include <linux/rtnetlink.h>
#include <linux/wwan.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>

#include "modem-link.h"

#define LINKS 32	/* of the driver */

int link_parent(const char *port, char *parent, size_t size)
{
	const char *s = strrchr(port, '/');
	size_t digits;

	s = s ? s + 1 : port;
	if (strncmp(s, "wwan", 4))
		return 0;
	digits = strspn(s + 4, "0123456789");
	if (!digits || strncmp(s + 4 + digits, "at", 2) || 4 + digits >= size)
		return 0;
	memcpy(parent, s, 4 + digits);
	parent[4 + digits] = 0;
	return 1;
}

int link_name(const char *parent, int link, char *name, size_t size)
{
	int n;

	if (link < 0 || link >= LINKS)
		return 0;
	n = link ? snprintf(name, size, "%s.%d", parent, link) : snprintf(name, size, "%s", parent);
	return n > 0 && (size_t)n < size;
}

/* Add an attribute at the end; NULL if there is no room. */
static struct rtattr *add(struct nlmsghdr *h, size_t size, int type, const void *data, size_t len)
{
	struct rtattr *a = (void *)((char *)h + NLMSG_ALIGN(h->nlmsg_len));

	if (NLMSG_ALIGN(h->nlmsg_len) + RTA_SPACE(len) > size)
		return NULL;
	a->rta_type = type;
	a->rta_len = RTA_LENGTH(len);
	if (len)
		memcpy(RTA_DATA(a), data, len);
	h->nlmsg_len = NLMSG_ALIGN(h->nlmsg_len) + RTA_SPACE(len);
	return a;
}

size_t link_request(void *buf, size_t size, const char *parent, const char *name, int link)
{
	struct nlmsghdr *h = buf;
	struct rtattr *info, *data;
	__u32 id = link;

	if (size < NLMSG_SPACE(sizeof(struct ifinfomsg)))
		return 0;
	memset(buf, 0, size);
	h->nlmsg_len = NLMSG_LENGTH(sizeof(struct ifinfomsg));
	h->nlmsg_type = RTM_NEWLINK;
	h->nlmsg_flags = NLM_F_REQUEST | NLM_F_ACK | NLM_F_CREATE | NLM_F_EXCL;
	if (!add(h, size, IFLA_IFNAME, name, strlen(name) + 1) ||
	    !add(h, size, IFLA_PARENT_DEV_NAME, parent, strlen(parent) + 1))
		return 0;
	info = add(h, size, IFLA_LINKINFO, NULL, 0);
	if (!info || !add(h, size, IFLA_INFO_KIND, "wwan", 5))
		return 0;
	data = add(h, size, IFLA_INFO_DATA, NULL, 0);
	if (!data || !add(h, size, IFLA_WWAN_LINK_ID, &id, sizeof(id)))
		return 0;
	data->rta_len = (char *)h + h->nlmsg_len - (char *)data;
	info->rta_len = (char *)h + h->nlmsg_len - (char *)info;
	return h->nlmsg_len;
}

int link_make(const char *parent, const char *name, int link)
{
	struct { struct nlmsghdr h; struct nlmsgerr e; char rest[512]; } answer;
	struct timeval wait = { .tv_sec = 5 };
	_Alignas(NLMSG_ALIGNTO) char buf[256];
	size_t len = link_request(buf, sizeof(buf), parent, name, link);
	ssize_t got;
	int fd, ret;

	if (!len)
		return EINVAL;
	fd = socket(AF_NETLINK, SOCK_RAW | SOCK_CLOEXEC, NETLINK_ROUTE);
	if (fd < 0)
		return errno;
	if (setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, sizeof(wait)) ||
	    send(fd, buf, len, 0) != (ssize_t)len) {
		ret = errno ? errno : EIO;
	} else {
		got = recv(fd, &answer, sizeof(answer), 0);
		if (got < 0)
			ret = errno;
		else if (got < (ssize_t)NLMSG_LENGTH(sizeof(answer.e)) ||
			 answer.h.nlmsg_type != NLMSG_ERROR)
			ret = EIO;
		else
			ret = -answer.e.error;
	}
	close(fd);
	return ret == EEXIST ? 0 : ret;
}
