// SPDX-License-Identifier: MIT
/*
 * wmtlaunch - stand-in for Android's wmt_launcher on the MT6768 (lagos).
 *
 * The vendor WMT driver asks user space for firmware information through
 * /dev/stpwmt: it raises a command string ("srh_patch", "srh_rom_patch", ...),
 * the launcher reads it, answers the question with ioctls and writes "ok".
 * The firmware blobs themselves are loaded by the kernel through
 * request_firmware(), so only their names, download addresses and types are
 * handed over here.
 *
 * Usage: wmtlaunch [-d firmware-dir] [-h hold-seconds] [-n]
 *   Sets the transport (BTIF), answers driver requests, powers the chip on
 *   (function "loopback", the lightest one), prints the chip info, holds for
 *   hold-seconds (default 5) and powers it off again.  -n skips the power-on
 *   (only serve requests).  A negative hold-seconds keeps the chip on until
 *   SIGTERM or SIGINT, and tells systemd (NOTIFY_SOCKET) when it is on: this
 *   is how the lagos-connsys service runs it.
 *
 * The header layout and the address encoding were taken from the stock
 * launcher: at file offset 0x18 sits {seq/count byte, addr[1..3]} followed by
 * a big-endian type word; the driver wants addr[0] = 0.
 */
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

#define WMT_IOC_MAGIC 0xa0
#define IOCTL_SET_STP_MODE _IOW(WMT_IOC_MAGIC, 5, int)
#define IOCTL_LPBK_POWER_CTRL _IOW(WMT_IOC_MAGIC, 7, int)
#define IOCTL_GET_CHIP_INFO _IOR(WMT_IOC_MAGIC, 12, int)
#define IOCTL_SET_PATCH_NUM _IOW(WMT_IOC_MAGIC, 14, int)
#define IOCTL_SET_PATCH_INFO _IOW(WMT_IOC_MAGIC, 15, char *)
#define IOCTL_SET_ROM_PATCH_INFO _IOW(WMT_IOC_MAGIC, 31, char *)

#define STP_BTIF_FULL 0x03
#define WMT_FM_COMM 2

struct patch_info {		/* WMT_PATCH_INFO in the driver */
	uint32_t seq;
	uint8_t addr[4];
	char name[256];
};

struct rom_patch_info {		/* struct wmt_rom_patch_info */
	uint32_t type;
	uint8_t addr[4];
	char name[256];
};

static const char *fwdir = "/lib/firmware";
static int fd = -1;
static volatile int power_done;
static volatile sig_atomic_t stop_requested;

static void on_signal(int sig)
{
	(void)sig;
	stop_requested = 1;
}

/* Tell systemd the chip is on (sd_notify "READY=1", without libsystemd). */
static void notify_ready(void)
{
	const char *path = getenv("NOTIFY_SOCKET");
	struct sockaddr_un sa = { .sun_family = AF_UNIX };
	int s;

	if (!path || !*path || strlen(path) >= sizeof(sa.sun_path))
		return;
	strcpy(sa.sun_path, path);
	if (path[0] == '@')
		sa.sun_path[0] = 0;
	s = socket(AF_UNIX, SOCK_DGRAM | SOCK_CLOEXEC, 0);
	if (s < 0)
		return;
	if (sendto(s, "READY=1", 7, 0, (struct sockaddr *)&sa,
		   offsetof(struct sockaddr_un, sun_path) + strlen(path)) < 0)
		perror("notify systemd");
	close(s);
}

/* find the first file in fwdir that starts with prefix */
static int find_fw(const char *prefix, char *out, size_t len)
{
	DIR *d = opendir(fwdir);
	struct dirent *e;
	int ret = -1;

	if (!d)
		return -1;
	while ((e = readdir(d))) {
		if (!strncmp(e->d_name, prefix, strlen(prefix))) {
			snprintf(out, len, "%s", e->d_name);
			ret = 0;
			break;
		}
	}
	closedir(d);
	return ret;
}

/* read the 8 bytes at offset 0x18 of a firmware file header */
static int read_hdr(const char *name, uint8_t hdr[8])
{
	char path[512];
	FILE *f;
	int ok;

	snprintf(path, sizeof(path), "%s/%s", fwdir, name);
	f = fopen(path, "rb");
	if (!f)
		return -1;
	ok = fseek(f, 0x18, SEEK_SET) == 0 && fread(hdr, 1, 8, f) == 8;
	fclose(f);
	return ok ? 0 : -1;
}

static int do_srh_patch(void)
{
	struct patch_info pi;
	uint8_t h[8];
	char name[256];
	int r;

	if (find_fw("soc1_0_patch_mcu_", name, sizeof(name)) || read_hdr(name, h)) {
		fprintf(stderr, "srh_patch: no mcu patch in %s\n", fwdir);
		return -1;
	}
	memset(&pi, 0, sizeof(pi));
	pi.seq = h[0] & 0xf;
	pi.addr[1] = h[1];
	pi.addr[2] = h[2];
	pi.addr[3] = h[3];
	snprintf(pi.name, sizeof(pi.name), "%s", name);
	r = ioctl(fd, IOCTL_SET_PATCH_NUM, h[0] >> 4);
	fprintf(stderr, "srh_patch: %s num=%d seq=%u addr=%02x%02x%02x -> num %d\n",
		name, h[0] >> 4, pi.seq, h[3], h[2], h[1], r);
	r = ioctl(fd, IOCTL_SET_PATCH_INFO, &pi);
	fprintf(stderr, "srh_patch: set info -> %d\n", r);
	return r;
}

static int do_srh_rom_patch(void)
{
	static const char *const prefixes[] = {
		"soc1_0_ram_bt_", "soc1_0_ram_wifi_", "soc1_0_ram_mcu_",
	};
	unsigned int i;
	int ret = 0;

	for (i = 0; i < sizeof(prefixes) / sizeof(prefixes[0]); i++) {
		struct rom_patch_info ri;
		uint8_t h[8];
		char name[256];
		int r;

		if (find_fw(prefixes[i], name, sizeof(name)) || read_hdr(name, h)) {
			fprintf(stderr, "srh_rom_patch: %s* missing\n", prefixes[i]);
			ret = -1;
			continue;
		}
		memset(&ri, 0, sizeof(ri));
		ri.type = h[7];
		ri.addr[1] = h[1];
		ri.addr[2] = h[2];
		ri.addr[3] = h[3];
		snprintf(ri.name, sizeof(ri.name), "%s", name);
		r = ioctl(fd, IOCTL_SET_ROM_PATCH_INFO, &ri);
		fprintf(stderr, "srh_rom_patch: %s type=%u addr=%02x%02x%02x -> %d\n",
			name, ri.type, h[3], h[2], h[1], r);
		if (r)
			ret = r;
	}
	return ret;
}

static void answer(const char *cmd)
{
	int ok = 0;

	if (!strcmp(cmd, "srh_patch"))
		ok = do_srh_patch() == 0;
	else if (!strcmp(cmd, "srh_rom_patch"))
		ok = do_srh_rom_patch() == 0;
	else if (!strcmp(cmd, "update_patch_version"))
		ok = 1;	/* stock launcher stores the versions in properties */
	else
		fprintf(stderr, "unhandled request '%s'\n", cmd);

	if (write(fd, ok ? "ok" : "fail", ok ? 2 : 4) < 0)
		perror("write answer");
}

static void *power_thread(void *arg)
{
	int hold = *(int *)arg;
	int r, i;

	sleep(1);
	r = ioctl(fd, IOCTL_LPBK_POWER_CTRL, 2);
	fprintf(stderr, "POWER ON -> %d (errno %d)\n", r, r ? errno : 0);
	if (r == 0) {
		for (i = 0; i < 4; i++) {
			static const char *const n[] = { "chipid", "hwver", "fwver", "ipver" };

			r = ioctl(fd, IOCTL_GET_CHIP_INFO, i);
			fprintf(stderr, "chip info %s = 0x%x\n", n[i], r);
		}
		if (hold < 0) {
			notify_ready();
			while (!stop_requested)
				sleep(1);
		} else {
			sleep(hold);
		}
		r = ioctl(fd, IOCTL_LPBK_POWER_CTRL, 3);
		fprintf(stderr, "POWER OFF -> %d\n", r);
	}
	power_done = 1;
	return NULL;
}

int main(int argc, char **argv)
{
	int hold = 5, no_power = 0, opt, r;
	pthread_t th;

	while ((opt = getopt(argc, argv, "d:h:n")) != -1) {
		if (opt == 'd')
			fwdir = optarg;
		else if (opt == 'h')
			hold = atoi(optarg);
		else if (opt == 'n')
			no_power = 1;
		else
			return 2;
	}

	signal(SIGTERM, on_signal);
	signal(SIGINT, on_signal);

	fd = open("/dev/stpwmt", O_RDWR);
	if (fd < 0) {
		perror("/dev/stpwmt");
		return 1;
	}
	r = ioctl(fd, IOCTL_SET_STP_MODE, STP_BTIF_FULL | (WMT_FM_COMM << 4));
	fprintf(stderr, "set stp mode (BTIF) -> %d\n", r);
	if (r)
		return 1;

	if (!no_power)
		pthread_create(&th, NULL, power_thread, &hold);
	else
		power_done = 0;

	while (!power_done || no_power) {
		struct pollfd p = { .fd = fd, .events = POLLIN };

		if (poll(&p, 1, 200) > 0 && (p.revents & POLLIN)) {
			char buf[256] = "";
			ssize_t n = read(fd, buf, sizeof(buf) - 1);

			if (n > 0) {
				buf[n] = 0;
				fprintf(stderr, "request: %s\n", buf);
				answer(buf);
			}
		}
	}
	close(fd);
	return 0;
}
