# Mainline Modem Driver, Stages 0 and 1: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A mainline driver reads the bootloader's description of the modem, starts the modem's processor, receives its first message (handshake 1), and can switch it off and on again.

**Architecture:** A platform driver in `drivers/net/wwan/mtk_ccci/`, built as a module so that it can be replaced on a running phone. Parsing and memory layout are hardware-free files with KUnit tests. Power, mailbox and state handling sit on top, controlled through debugfs until stage 2.

**Tech Stack:** Linux kernel C (genpd, clk, regulator, reset, syscon/regmap, SMCCC, debugfs), KUnit, device tree.

**Spec:** `docs/superpowers/specs/2026-12-29-mainline-modem-design.md`

Handshake 1 arrives in the mailbox's own SRAM, so these stages need no CLDMA and do not read or write the message rings. They only lay the rings out, because the modem expects valid ones. Answering handshake 1, the rings' traffic, the file service and WWAN ports belong to stage 2.

## Global Constraints

- Kernel work happens in `linux-lagos/` on a new branch `lagos-modem` from `lagos-7.4`. The kernel package stays pinned where it is.
- Only the first phone. U-Boot's fastboot shows no serial, so ask the owner which phone is connected.
- Test from RAM with `tools/dev/boot-linux.sh`, never a bare `fastboot boot`. Leave the test kernel running; never restart to Nura, never `set_active`.
- Nothing is written to any partition. `nvram`, `nvdata`, `nvcfg`, `protect1`, `protect2`, `persist` and `proinfo` are not even opened.
- No IMEI, IMSI or calibration in logs, commits or messages. The driver logs only the fields this plan names, never raw memory.
- Every wait has a time limit. Modem registers (`0x20000000`–`0x201fffff`) are touched only between "domain on" and "bus swap" in Task 4.
- MediaTek's source under `work/stock-dm/drivers/misc/mediatek/` is the hardware reference. No code is copied from it.
- Kernel commits use `git -c user.name=julieff -c user.email=julieff@users.noreply.github.com` and end with `Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>`. Main-repo commits and any push need the owner's yes.
- Three disproved explanations for one failure: stop and collect evidence.

## Review Focus

1. The bootloader's description is damaged, truncated or loops: the driver refuses to load, reads nothing outside the area, and the phone keeps running (Task 1).
2. The reserved areas are missing, or numbered differently after another boot: found by name ending, or a clear `-ENODEV` (Task 2).
3. The modem sends a wrong or unexpected first message: rejected and counted, never taken for handshake 1 (Task 3).
4. The modem never answers: `-ETIMEDOUT` in bounded time, everything off, and the next start works (Task 5).
5. Someone starts it twice, stops it twice, unloads the module or suspends the phone while it runs: no crash and no register access with the power off (Task 5).

## Files

| File | Responsibility |
|---|---|
| `drivers/net/wwan/mtk_ccci/mtk_ccci_tags.{c,h}` | Reads LK's tag block. No I/O. |
| `drivers/net/wwan/mtk_ccci/mtk_ccci_layout.{c,h}` | Shared memory offsets, ring headers, message check. No I/O. |
| `drivers/net/wwan/mtk_ccci/mtk_ccci_test.c`, `.kunitconfig` | KUnit tests for both |
| `drivers/net/wwan/mtk_ccci/mtk_ccci_shm.c` | Finds, maps and clears the reserved areas |
| `drivers/net/wwan/mtk_ccci/mtk_ccci_power.c` | Clocks, supplies, secure calls, power domain, PLLs, bus protection |
| `drivers/net/wwan/mtk_ccci/mtk_ccci_ccif.c` | Mailbox reset, SRAM, interrupts |
| `drivers/net/wwan/mtk_ccci/mtk_ccci_main.c` | Probe, state, debugfs |
| `drivers/net/wwan/mtk_ccci/mtk_ccci.h` | `struct mtk_ccci` and the functions between these files |
| `Documentation/devicetree/bindings/net/wwan/mediatek,mt6768-ccci.yaml` | Binding |
| `arch/arm64/boot/dts/mediatek/mt6768.dtsi`, `mt6768-motorola-lagos.dts` | Nodes |
| Main repo: `linux/modem.config`, `tools/dev/build-kernel.sh`, `tools/dev/check-kernel.sh`, `tools/dev/check-modem.sh` | Test build and checks |

---

### Task 1: Read the bootloader's description

**Files:** Create `mtk_ccci_tags.{c,h}`, `mtk_ccci_test.c`, `.kunitconfig`, `Kconfig`, `Makefile` in the driver directory; modify `drivers/net/wwan/{Kconfig,Makefile}`.

**Interfaces — produces:**

```c
struct mtk_ccci_tags { const u8 *base; size_t size; int version; int count; };
/* -EINVAL: neither format gives a sound list with hdr_count, hdr_tbl_inf and md1_chk */
int mtk_ccci_tags_init(struct mtk_ccci_tags *tags, const void *base, size_t size);
/* Points into the block. -ENOENT: no such tag; -EMSGSIZE: shorter than min_len */
int mtk_ccci_tag_get(const struct mtk_ccci_tags *tags, const char *name,
		     size_t min_len, const void **data, size_t *len);
/* Name and data length of entry n; NULL past the end */
const char *mtk_ccci_tag_name(const struct mtk_ccci_tags *tags, int n, size_t *len);
```

All fields little-endian. Format 2 entry: `char name[64]; u32 data_offset; u32 data_size; u32 next_tag_offset`. Format 1 is the same with `name[16]`. The first entry is at offset 0; all offsets count from the start of the block. The pointer that says which format is used is not handed to Linux, so try 2, then 1. The list ends at a next offset of 0 or an entry whose name is empty. It is unsound if an entry or its data leaves the block, a name has no terminator or unprintable characters, a next offset does not increase, or there are more than 64 entries.

`MTK_CCCI` is tristate, `depends on ARCH_MEDIATEK && HAVE_ARM_SMCCC && DEBUG_FS`, module name `mtk_ccci`. `MTK_CCCI_KUNIT_TEST` is a bool, `depends on KUNIT=y && MTK_CCCI=n`, and must build under UML. `.kunitconfig` sets `KUNIT`, `NET`, `NETDEVICES`, `WWAN` and `MTK_CCCI_KUNIT_TEST`.

- [ ] **Step 1: Write the failing tests**, building blocks in a 64 KiB test buffer:
  - `tags_v2`: `hdr_count` (u32 1), `hdr_tbl_inf` (24 bytes), `md1_chk` (188 bytes): version 2, count 3, each value read back equal.
  - `tags_v1`: the same entries with 16-byte names: version 1, count 3.
  - `tags_missing_required`: no `md1_chk`: `-EINVAL`.
  - `tags_out_of_bounds`: `data_offset` 0xfff0 with `data_size` 0x20, and `data_offset` 0xffffffff with `data_size` 2: both `-EINVAL`.
  - `tags_loop`: the third entry points back to the first: `-EINVAL`.
  - `tags_unterminated_name`: 64 bytes of `A`: `-EINVAL`.
  - `tags_all_zero`, `tags_all_ones`, `tags_tiny` (size 8): `-EINVAL`.
  - `tag_get_errors`: unknown name gives `-ENOENT`; `hdr_count` with `min_len` 8 gives `-EMSGSIZE`.
- [ ] **Step 2: Run** `tools/in-docker.sh bash -c 'cd linux-lagos && ./tools/testing/kunit/kunit.py run --build_dir=/src/work/kunit-ccci --kunitconfig=drivers/net/wwan/mtk_ccci'` from the main repo. Expected: build failure, functions undefined.
- [ ] **Step 3: Implement** `mtk_ccci_tags.c`. Compare offsets by subtraction so that no sum can overflow.
- [ ] **Step 4: Run again.** Expected: 10 tests pass.
- [ ] **Step 5: Commit** `net: wwan: mtk_ccci: read the bootloader's modem description`.

### Task 2: Stage 0, look at the memory with the modem off

**Files:** Create the binding, `mtk_ccci_layout.{c,h}`, `mtk_ccci_shm.c`, `mtk_ccci_main.c`, `mtk_ccci.h`, `linux/modem.config`, `tools/dev/check-modem.sh`; modify both device tree files, `mtk_ccci_test.c`, `tools/dev/build-kernel.sh`, `tools/dev/check-kernel.sh`.

**Interfaces — consumes** Task 1. **Produces:**

```c
enum mtk_ccci_area_id { MTK_CCCI_TAGS, MTK_CCCI_IMAGE, MTK_CCCI_NC, MTK_CCCI_C, MTK_CCCI_AREAS };
struct mtk_ccci_area { phys_addr_t phys; size_t size; void *virt; };	/* IMAGE is never mapped */
int  mtk_ccci_area_match(const char *node_name);	/* area id, or -ENOENT */
u32  mtk_ccci_nc_modem_addr(phys_addr_t nc_base, u32 offset);
int  mtk_ccci_shm_init(struct mtk_ccci *cc);	/* -ENODEV: an area is missing */
```

**Device tree** (labels `ccci` and `ccci_core`, disabled in `mt6768.dtsi`, enabled in the lagos file):

- `modem@10209000`, `compatible = "mediatek,mt6768-ccci"`. `reg-names`: `ccif-ap` 0x10209000+0x1000, `ccif-md` 0x1020a000+0x1000, `boot-status` 0x1020e300+0x8, `core` 0x20000000+0x1000, `rgu` 0x200f0000+0x1000, `pll` 0x20140000+0x1000, `clksw` 0x20150000+0x1000.
- `interrupts` / `interrupt-names`: SPI 164 `IRQ_TYPE_LEVEL_LOW` `ccif0`; SPI 165 `IRQ_TYPE_LEVEL_LOW` `ccif1`; SPI 75 `IRQ_TYPE_EDGE_FALLING` `wdt`. The stock tree shows the opposite polarity; mainline's sysirq inverts.
- `clocks` / `clock-names`: the infracfg gates `ccif-ap`, `ccif-md`, `ccif1-ap`, `ccif1-md`, `ccif2-ap`, `ccif2-md`; `CLK_TOP_MD_32K` `md-32k`; `CLK_TOP_MD_26M` `md-26m`.
- `resets = <&infracfg_ao MT6768_INFRA_RST3_AP_MD_CCIF_SWRST>`; `mediatek,infracfg = <&infracfg_ao>`; `mediatek,apmixedsys = <&apmixedsys>`; board file: `vmodem-supply = <&mt6358_vmodem_reg>`, `vcore-supply = <&dvfsrc_vcore>`.
- Child node `modem-core` with only `power-domains = <&spm MT6768_POWER_DOMAIN_MD1>`. It is separate on purpose: the platform bus switches on a device's own domain before probe, which would power the modem without its clocks. Task 4 attaches it by hand.

**Areas:** children of `/reserved-memory` whose names end in `-ccci_tag_mem`, `-md_mem_usage`, `-ap_md_nc_smem` or `-ap_md_c_smem`. U-Boot adds them and the number in the name varies. Map tags read-only and the two shared areas write-combined with `memremap`.

**Debugfs:** `/sys/kernel/debug/mtk_ccci/layout`, one `key: value` per line: the four areas; tag format and count; every tag's name and length; `hdr_count`; from `md1_chk` (magic `CHECK_HEADER`, 188 bytes, packed) the header version, `platform`, `build_time`, `build_ver`, `mem_size` and `md_img_size`; `smem_layout` if present (`u64 base; u32 ap_md1_offset, ap_md1_size, …`); `md1_bank4_cache_info` if present (`u64 addr; u32 md_offset, size, count`). Strings are printed only up to their field size and only printable characters. No other tag data is shown.

- [ ] **Step 1: Write the failing tests:** `area_match` (`mblock-18-ccci_tag_mem` and `mblock-7-ccci_tag_mem` give `MTK_CCCI_TAGS`; `mblock-20-ap_md_nc_smem` gives `MTK_CCCI_NC`; `mblock-21-ap_md_c_smem` gives `MTK_CCCI_C`; `ccci_tag_mem_old` and `ramoops@4d010000` give `-ENOENT`) and `nc_modem_addr` (base 0x72000000: offset 0 gives 0x40000000, 0x100000 gives 0x40100000, the pair LK logs; rule: 0x40000000 + base − base rounded down to 32 MiB + offset). `check-kernel.sh`, for `CONNSYS=mainline`: `CONFIG_WWAN=y`, `CONFIG_MTK_CCCI=m`, the node is `okay`, and `modem@10209000` itself has no `power-domains`. Run both; expected: FAIL.
- [ ] **Step 2: Implement** the binding, nodes, `linux/modem.config` (`CONFIG_WWAN=y`, `CONFIG_MTK_CCCI=m`; merged by `build-kernel.sh` for `CONNSYS=mainline` only) and the driver. Probe maps the shared areas and creates debugfs; it does not touch a register, clock, supply or domain.
- [ ] **Step 3: Verify offline.** 12 KUnit tests pass; `dt_binding_check` and `dtbs_check` limited to the new binding report nothing; the kernel builds; `check-kernel.sh` passes.
- [ ] **Step 4: Write** `tools/dev/check-modem.sh layout`, in the style of `check-wifi.sh`. PASS needs: 20 tags; areas 0x9fff0000+0x10000, 0xa2000000+0x10000000, 0x72000000+0x1070000, 0x70000000+0x1620000; `hdr_count` at least 1; a `build_ver` containing `MOLY.LR12A.R3.MP.V367.4.P25`; `md1` shown as `off` in `pm_genpd_summary`. A missing answer is a FAIL.
- [ ] **Step 5: On the phone.** Ask the owner for the first phone in U-Boot's fastboot, check the serial, then `mkboot-linux.sh`, `boot-linux.sh`, `push-module.sh linux-lagos/drivers/net/wwan/mtk_ccci`, `check-modem.sh layout`. Expected: PASS. If the tag count or a value differs, correct this plan from what the phone shows before going on.
- [ ] **Step 6: Confirm the memory protection.** Read `expdb` with `tools/dev/read-part.sh`. After a warm restart from our own kernel, `check_emi_mpu_addr` must list seven areas between 0xa2000000 and 0xa9dfffff. Record the answer in the spec. If the current log has no such restart, leave this open until the next one happens; it does not block Task 3.
- [ ] **Step 7: Commit** `dt-bindings: net: wwan: add MediaTek MT6768 CCCI`, `arm64: dts: mediatek: mt6768: describe the modem`, `net: wwan: mtk_ccci: show the modem's memory layout`.

**Stage 0 is done here.** Report the layout to the owner.

### Task 3: Ring layout and the first message

**Files:** Modify `mtk_ccci_layout.{c,h}`, `mtk_ccci_test.c`.

**Interfaces — produces:**

```c
#define MTK_CCCI_NC_DBG		0x00800	/* 0x2800 bytes; its modem address goes into the mailbox SRAM */
#define MTK_CCCI_NC_RINGS	0x28000	/* 721 KiB */
#define MTK_CCCI_NC_EXP_RINGS	0xdc400	/* 121 KiB */
#define MTK_CCCI_QUEUES		16
#define MTK_CCCI_HS1_LEN	240

struct mtk_ccci_ring_size { u32 rx, tx; };
extern const struct mtk_ccci_ring_size mtk_ccci_rings[MTK_CCCI_QUEUES];
extern const struct mtk_ccci_ring_size mtk_ccci_exp_rings[MTK_CCCI_QUEUES];
/* Clears the region and writes all 16 rings; offs[] gets each ring's offset. -ENOSPC */
int mtk_ccci_rings_init(void *region, size_t size,
			const struct mtk_ccci_ring_size *sizes, u32 *offs);
/* 0: msg is handshake 1. -EBADMSG otherwise */
int mtk_ccci_check_hs1(const void *msg, size_t len);
```

A ring is: 0xEE0000EE twice; rx read, write, length; tx read, write, length (u32 each); rx bytes; tx bytes; 0xFF0000FF twice. Rings follow each other without gaps. Sizes in KiB (rx/tx), queues not listed are 0/0 but still get their 40 bytes:

| Queue | 0 | 1 | 2 | 3 | 4 | 5 | 6 |
|---|---|---|---|---|---|---|---|
| Normal | 80/128 | 80/40 | 40/8 | 80/40 | 20/20 | 20/20 | 64/64 |
| Exception | 12/12 | 32/32 | 8/8 | 0/0 | 0/0 | 0/0 | 8/8 |

Handshake 1 is a 16-byte header (`u32 data[2]; u16 channel; u16 seq:15, assert:1; u32 reserved`) with `data[1]` 0, channel 0 and `reserved` 0x5555FFFF, then `u32 head; u8 features[64]; u32 tail; u8 reserved[152]` with head and tail 0x49434343.

- [ ] **Step 1: Write the failing tests:**
  - `rings_normal`: `offs[1]` 213032, `offs[7]` 721176, `offs[8]` 721216; in ring 0, u32 at 0 and 4 are 0xEE0000EE, at 16 is 81920, at 28 is 131072, at 213024 and 213028 are 0xFF0000FF; read and write positions are 0.
  - `rings_exception`: `offs[1]` 24616; everything fits in 123904 bytes.
  - `rings_no_space`: a 721535-byte region gives `-ENOSPC`, 721536 gives 0.
  - `rings_clears_old_data`: a region filled with 0xa5 has zeros in ring 0's data area.
  - `hs1_ok`: a correct 240-byte message gives 0.
  - `hs1_bad`: each alone gives `-EBADMSG`: length 239, `data[1]` 1, channel 1, `reserved` 0, wrong head, wrong tail, all zeros.
- [ ] **Step 2: Run** the KUnit command from Task 1. Expected: build failure.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run again.** Expected: 18 tests pass.
- [ ] **Step 5: Commit** `net: wwan: mtk_ccci: lay out the message rings`.

### Task 4: Power, mailbox and state

**Files:** Create `mtk_ccci_power.c`, `mtk_ccci_ccif.c`; modify `mtk_ccci_shm.c`, `mtk_ccci_main.c`, `mtk_ccci.h`.

**Interfaces — produces:**

```c
enum mtk_ccci_step { STEP_MAILBOX = 1, STEP_CLOCKS, STEP_DOMAIN, STEP_ISOLATE, STEP_PLL, STEP_BOOT };
int  mtk_ccci_power_init(struct mtk_ccci *cc);	/* gets resources, attaches the domain, powers nothing */
int  mtk_ccci_power_on(struct mtk_ccci *cc, enum mtk_ccci_step last);
void mtk_ccci_power_off(struct mtk_ccci *cc);	/* safe after any partial power_on */
int  mtk_ccci_ccif_init(struct mtk_ccci *cc);	/* requests interrupts, disabled */
void mtk_ccci_ccif_start(struct mtk_ccci *cc);
void mtk_ccci_ccif_stop(struct mtk_ccci *cc);	/* interrupts off and handlers finished */
void mtk_ccci_shm_prepare(struct mtk_ccci *cc);
```

**Debugfs:** `power` (write 1 or 0; the write returns when handshake 1 arrived, or with the error; reads back `off`, `starting`, `handshake1`, `partial`, `failed`) and `status` (last step, boot status words, interrupt counts per mailbox channel, rejected messages, watchdog count, start time in ms). One mutex covers start and stop. **Module parameters:** `last_step` (1–6, default 6) and `hs1_timeout_ms` (default 30000).

**The domain:** `of_platform_device_create()` for `modem-core`, then `of_genpd_add_device()` and `pm_runtime_enable()` on it. No driver ever binds to it, so nothing powers it early.

**Start, in this order.** Any failure runs `mtk_ccci_power_off()`. Before each step log its name at info level, so that `expdb` shows the last one after a reset.

1. `STEP_MAILBOX`: secure call `MTK_SIP_KERNEL_CCCI_CONTROL` with request 14 (mailbox clock on); enable the six mailbox clocks; `shm_prepare`; `ccif_start`.
   - `shm_prepare`: clear 0x0–0x17fff and 0x19000–0x1afff of the uncached area and the first 0x1600000 of the cached one; lay out both ring regions. Leave the rest: LK filled parts of it.
   - `ccif_start`: pulse the reset; write 0 to all 128 SRAM words (offset 0x100) on both sides; on the AP side write 0x7274626E, the modem address of `MTK_CCCI_NC_DBG` and 0x2800 to the last three words; enable `ccif0` and `ccif1`.
2. `STEP_CLOCKS`: `vcore` to at least 800000 uV; `vmodem` to 750000 uV; enable `md-32k` and `md-26m`; infracfg 0xF0C, low byte = 0x21.
3. `STEP_DOMAIN`: secure call 7 with argument 0 (flight mode off); `pm_runtime_resume_and_get()` on the core device.
4. `STEP_ISOLATE`: infracfg 0x370 clear bit 0; write bit 6 to 0x2A8; poll 0x258 until bit 6 is set.
5. `STEP_PLL`, polls marked P:
   - P `pll`+0x0 not 0; apmixedsys+0x0 set bit 1; wait 100 us.
   - `pll`: 0x4=0x02020E93, 0x60=0x801713B1, 0x58=0x80171400, 0x50=0x80229E00, 0x48=0x80204E00, 0x40=0x80213C00; P 0xC00 bit 14 clear; 0x64 clear bit 7; 0x104=0x04C43100.
   - `pll`+0x10=0x00100010, P until it reads back, writing it again every 100 ms.
   - P `clksw`+0x84 bit 15 set; `clksw`+0x24 set 0x3, then set 0x58103FC; +0x28 set 0x10; +0x20=1.
   - `pll`+0x314 and +0x318=0xFFFF; +0xF00=0x62930000.
   - `rgu`+0x100=0x55000030 (modem's own watchdog off).
6. `STEP_BOOT`: `core`+0x24=1. Then the bus swap: write bit 7 to infracfg 0x2A0, P 0x228 bit 7 set; write bit 6 to 0x2AC, P 0x258 bit 6 clear; 0x370 set bit 0. Enable the `wdt` interrupt. Wait for handshake 1. Then drop the `vcore` request to its minimum.

Every poll: 2 s limit, 100 us interval, `-ETIMEDOUT` with the register's name in the log. A secure call that returns non-zero is logged, not fatal; MediaTek's driver ignores it too.

**Stop:** disable `wdt`; `ccif_stop`; `pm_runtime_put_sync_suspend()` on the core device; secure call 7 with argument 1; `md-26m` and `md-32k` off; `vcore` to its minimum; mailbox reset and clocks off; secure call 15. Undo only what the start did. Leave 0xF0C as it is, like MediaTek's driver on this generation.

**Interrupts:** `ccif0` and `ccif1` run the same function under one spinlock: read RCHNUM (0x10), acknowledge exactly the bits read at ACK (0x14), count each channel. MediaTek's two handlers both acknowledge channel 15, so with separate ones either could swallow the other's message. Channel 15 means "message in SRAM": copy 240 bytes from AP SRAM offset 0 with 32-bit reads, `mtk_ccci_check_hs1()`, complete the start. Channels 16–19 are crash reports: during a start they fail it with `-EIO`. `wdt` disables itself, fails a running start with `-EIO` and sets the state to `failed`. Handshake 1 is noted, not answered.

**Suspend and removal:** suspend returns `-EBUSY` while the modem is on. `remove` stops the modem first.

- [ ] **Step 1: Make the check fail first.** Add `check-modem.sh idle`: after loading the module, `power` reads `off`, `md1` is `off` in `pm_genpd_summary`, `md-26m` and `md-32k` have enable count 0 in `clk_summary`, and a second write of 0 succeeds. Run it on the phone still running Task 2's kernel; expected: FAIL, no `power` file.
- [ ] **Step 2: Implement** the three files.
- [ ] **Step 3: Verify offline.** 18 KUnit tests pass; the module builds with `W=1` and no warnings; `sparse` (`C=2`) reports nothing new. Read the diff against the order above line by line.
- [ ] **Step 4: On the phone** (no restart needed): `push-module.sh linux-lagos/drivers/net/wwan/mtk_ccci`, `check-modem.sh idle`. Expected: PASS.
- [ ] **Step 5: Commit** `net: wwan: mtk_ccci: start and stop the modem`.

### Task 5: Stage 1, start the modem

**Files:** Modify `tools/dev/check-modem.sh`, and the driver where the phone shows it wrong.

Before each new step number, tell the owner that the phone may reset. After a reset: ask for fastboot (a full power-off may be needed), read `expdb` before anything else, and write down which step's name came last.

- [ ] **Step 1: Climb one step at a time.** Load with `last_step=1`, write 1 to `power`, expect `partial`, write 0, expect `off`; run `check-modem.sh idle`. Repeat with 2, 3, 4 and 5. Do not go up while a lower step fails.
- [ ] **Step 2: Test the failure path first.** `last_step=6 hs1_timeout_ms=1`: the write fails with `ETIMEDOUT`, state `failed`, and `idle` passes after writing 0.
- [ ] **Step 3: Start the modem.** Defaults: the write returns 0, `power` reads `handshake1`, `status` shows a count for channel 15. If it times out, record the boot status words (the expected value is 0x54430007), the interrupt counts and RCHNUM before changing anything.
- [ ] **Step 4: Write and run** `check-modem.sh cycle 10`: ten starts and stops, each reaching `handshake1` and then `off`, no watchdog interrupt, no new kernel warning, the same boot (`/proc/sys/kernel/random/boot_id` unchanged). It prints the shortest and longest start time. Expected: PASS.
- [ ] **Step 5: Misuse** (`check-modem.sh misuse`): writing 1 twice gives `EBUSY` the second time and the modem stays up; writing 0 twice succeeds; `rmmod` while running leaves `md1` off and the module loads again; suspend while running is refused, and works after stopping. Expected: PASS, no kernel warning.
- [ ] **Step 6: Check the rest of the phone** with the modem stopped: `check-wifi.sh`, `check-bluetooth.sh`, `check-suspend.sh`. Expected: PASS, as before.
- [ ] **Step 7: Commit** any fixes, and record in the spec: stage 0 and 1 results, start time, the modem's feature list as mask and version numbers.

**Stage 1 is done here, and it is the go/no-go point.** Report to the owner. If it works, stage 2 gets its own plan, with the answers chosen from the feature list the modem sent.
