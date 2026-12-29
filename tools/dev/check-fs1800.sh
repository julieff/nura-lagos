#!/usr/bin/env bash
# Run the FS1800 driver's tuning-file parser on the host, on the real file:
# the header and checksum must be accepted, a corrupted copy refused, and
# every scene must produce register writes.
# Needs work/firmware/spk-fs1800.bin (from the phone's /vendor/firmware).
set -euo pipefail
cd "$(dirname "$0")/../.."
fw=work/firmware/spk-fs1800.bin
[ -f $fw ] || {
    echo "FAIL: $fw is missing" >&2
    exit 1
}

mkdir -p work/fs1800
python3 - "$fw" <<'PY'
import sys
src = open('linux-lagos/sound/soc/codecs/fs1800.c').read()
defs = src[src.index('#define FS1800_DEVID'):src.index('/*\n * The names are the scenes')]
body = src[src.index('/* The bytes at @offset'):src.index('static int fs1800_power_up')]
pre = r'''#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
typedef uint8_t u8; typedef uint16_t u16;
#define GENMASK(h,l) 3
#define EINVAL 22
#define ENOENT 2
#define USEC_PER_MSEC 1000
struct firmware { const u8 *data; size_t size; };
struct fs1800 { const struct firmware *fw; void *regmap; void *dev; const char *fw_name; };
static u16 get_unaligned_le16(const u8 *p) { return p[0] | p[1] << 8; }
static u16 crc16(u16 c, const u8 *p, size_t n)
{
	while (n--) {
		c ^= *p++;
		for (int i = 0; i < 8; i++)
			c = c & 1 ? (c >> 1) ^ 0xa001 : c >> 1;
	}
	return c;
}
#define dev_err(d, ...) printf(__VA_ARGS__)
static struct firmware the_fw;
static int request_firmware(const struct firmware **fw, const char *n, void *d)
{
	*fw = &the_fw;
	return 0;
}
static void release_firmware(const struct firmware *fw) {}
static int writes;
static int regmap_write(void *m, int r, int v) { writes++; return 0; }
static int regmap_update_bits(void *m, int r, int mask, int v) { writes++; return 0; }
static void fsleep(int us) {}
'''
main = r'''
int main(void) {
	static u8 buf[65536];
	FILE *f = fopen("%s", "rb");
	struct firmware fw = { buf, fread(buf, 1, sizeof(buf), f) };
	struct fs1800 a = { 0, 0, 0, "spk-fs1800.bin" };
	const char *names[] = { 0, "RCV_CH1", "TOP_LEFT_CH1", "BOT_RIGHT_CH2", "MUSIC", "VOICE", "VOIP" };
	int bad = 0;
	the_fw = fw;
	if (fs1800_load_firmware(&a)) { puts("FAIL: the real file is not accepted"); return 1; }
	buf[100] ^= 1;
	struct fs1800 b = { 0, 0, 0, "corrupt" };
	if (!fs1800_load_firmware(&b)) { puts("FAIL: a corrupt file is accepted"); return 1; }
	buf[100] ^= 1;
	for (int i = 0; i < 7; i++) {
		writes = 0;
		int ret = fs1800_write_scene(&a, names[i]);
		printf("%%-14s ret %%d, %%d writes\n", names[i] ? names[i] : "(init)", ret, writes);
		bad |= ret || !writes;
	}
	puts(bad ? "FAIL" : "PASS");
	return bad;
}
''' % sys.argv[1]
open('work/fs1800/parser.c', 'w').write(pre + defs + body + main)
PY
tools/in-docker.sh sh -c '
    gcc -Wall -Wno-unused -o work/fs1800/parser work/fs1800/parser.c && work/fs1800/parser'
