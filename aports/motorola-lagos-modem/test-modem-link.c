// SPDX-License-Identifier: GPL-2.0-only
/* Tests of the requests for network interfaces. */
#include <linux/if_link.h>
#include <linux/rtnetlink.h>
#include <linux/wwan.h>
#include <stdio.h>
#include <string.h>

#include "modem-link.h"

static int checks, failed;

#define CHECK(c) do { checks++; if (!(c)) { failed++; printf("%d: %s\n", __LINE__, #c); } } while (0)

static struct rtattr *find(struct rtattr *a, int len, int type)
{
	for (; RTA_OK(a, len); a = RTA_NEXT(a, len))
		if ((a->rta_type & NLA_TYPE_MASK) == type)
			return a;
	return NULL;
}

static void test_names(void)
{
	char s[16];

	CHECK(link_parent("/dev/wwan0at0", s, sizeof(s)) && !strcmp(s, "wwan0"));
	CHECK(link_parent("wwan12at1", s, sizeof(s)) && !strcmp(s, "wwan12"));
	CHECK(!link_parent("/dev/ttyUSB0", s, sizeof(s)));
	CHECK(!link_parent("/dev/wwanat0", s, sizeof(s)));
	CHECK(!link_parent("/dev/wwan0at0", s, 5));
	CHECK(link_name("wwan0", 0, s, sizeof(s)) && !strcmp(s, "wwan0"));
	CHECK(link_name("wwan0", 1, s, sizeof(s)) && !strcmp(s, "wwan0.1"));
	CHECK(link_name("wwan0", 31, s, sizeof(s)) && !strcmp(s, "wwan0.31"));
	CHECK(!link_name("wwan0", 32, s, sizeof(s)));
	CHECK(!link_name("wwan0", -1, s, sizeof(s)));
	CHECK(!link_name("wwan0", 31, s, 8));
}

static void test_request(void)
{
	_Alignas(NLMSG_ALIGNTO) char buf[256];
	struct nlmsghdr *h = (void *)buf;
	struct rtattr *a, *info, *data;
	size_t len = link_request(buf, sizeof(buf), "wwan0", "wwan0.7", 7);
	int left;

	CHECK(len && len == h->nlmsg_len && NLMSG_OK(h, len));
	if (!len)
		return;
	CHECK(h->nlmsg_type == RTM_NEWLINK);
	CHECK(h->nlmsg_flags == (NLM_F_REQUEST | NLM_F_ACK | NLM_F_CREATE | NLM_F_EXCL));
	a = (void *)((char *)NLMSG_DATA(h) + NLMSG_ALIGN(sizeof(struct ifinfomsg)));
	left = NLMSG_PAYLOAD(h, sizeof(struct ifinfomsg));
	CHECK(find(a, left, IFLA_IFNAME) && !strcmp(RTA_DATA(find(a, left, IFLA_IFNAME)), "wwan0.7"));
	CHECK(find(a, left, IFLA_PARENT_DEV_NAME) &&
	      !strcmp(RTA_DATA(find(a, left, IFLA_PARENT_DEV_NAME)), "wwan0"));
	info = find(a, left, IFLA_LINKINFO);
	CHECK(info);
	if (!info)
		return;
	a = find(RTA_DATA(info), RTA_PAYLOAD(info), IFLA_INFO_KIND);
	CHECK(a && !strcmp(RTA_DATA(a), "wwan"));
	data = find(RTA_DATA(info), RTA_PAYLOAD(info), IFLA_INFO_DATA);
	CHECK(data);
	a = data ? find(RTA_DATA(data), RTA_PAYLOAD(data), IFLA_WWAN_LINK_ID) : NULL;
	CHECK(a && RTA_PAYLOAD(a) == 4 && *(unsigned int *)RTA_DATA(a) == 7);
	CHECK(!link_request(buf, 60, "wwan0", "wwan0.7", 7));
}

int main(void)
{
	test_names();
	test_request();
	printf("%d checks, %d failed\n", checks, failed);
	return failed != 0;
}
