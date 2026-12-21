/* SPDX-License-Identifier: MIT */
/*
 * wmtdetect - drive /dev/wmtdetect one step at a time.
 *
 * Replaces the first part of MediaTek's Android-only wmt_loader, so each
 * step that touches the connectivity hardware can be run on its own.
 *
 *   wmtdetect hwinit        register the platform driver (reads the device tree)
 *   wmtdetect socid         read the SoC's connectivity chip id
 *   wmtdetect adieid        power up the analog die and read its chip id
 *   wmtdetect setid N       tell the driver which chip it has
 *   wmtdetect moduleinit    register the WMT/STP drivers
 */
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

#define MAGIC 'w'
#define IOCTL_SET_CHIP_ID	_IOW(MAGIC, 1, int)
#define IOCTL_GET_SOC_CHIP_ID	_IOR(MAGIC, 3, int)
#define IOCTL_DO_MODULE_INIT	_IOR(MAGIC, 4, int)
#define IOCTL_GET_ADIE_CHIP_ID	_IOR(MAGIC, 9, int)
#define IOCTL_SOC_HW_INIT	_IOR(MAGIC, 10, int)

int main(int argc, char **argv)
{
	unsigned long cmd, arg = 0;
	int fd, ret;

	if (argc < 2) {
		fprintf(stderr, "usage: wmtdetect hwinit|socid|adieid|setid N|moduleinit [N]\n");
		return 2;
	}
	if (!strcmp(argv[1], "hwinit")) {
		cmd = IOCTL_SOC_HW_INIT;
	} else if (!strcmp(argv[1], "socid")) {
		cmd = IOCTL_GET_SOC_CHIP_ID;
	} else if (!strcmp(argv[1], "adieid")) {
		cmd = IOCTL_GET_ADIE_CHIP_ID;
	} else if (!strcmp(argv[1], "setid") && argc > 2) {
		cmd = IOCTL_SET_CHIP_ID;
		arg = strtoul(argv[2], NULL, 0);
	} else if (!strcmp(argv[1], "moduleinit")) {
		cmd = IOCTL_DO_MODULE_INIT;
		arg = argc > 2 ? strtoul(argv[2], NULL, 0) : 0;
	} else {
		fprintf(stderr, "unknown step: %s\n", argv[1]);
		return 2;
	}

	fd = open("/dev/wmtdetect", O_RDWR);
	if (fd < 0) {
		perror("/dev/wmtdetect");
		return 1;
	}
	ret = ioctl(fd, cmd, arg);
	printf("%s: ioctl returned %d (0x%x)\n", argv[1], ret, ret);
	close(fd);
	return ret < 0;
}
