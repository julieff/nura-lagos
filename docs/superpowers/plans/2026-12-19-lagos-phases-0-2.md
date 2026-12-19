# Lagos phases 0–2: backup, recovery drill, U-Boot — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A verified backup of the phone, a proven way back from a bad boot, and U-Boot running from slot A with screen output and USB fastboot.

**Architecture:** Stock preloader → kaeru LK (both untouched) loads `boot_a`, whose "kernel" is gzipped U-Boot with its own device tree. U-Boot takes the RAM layout from the device tree LK passes and draws on the framebuffer LK left running.

**Tech Stack:** bash, adb/fastboot, Docker (cross compile without sudo), U-Boot `906bc22b59a1de4d53a83e6d5c88c2919aad8c06` of `mt6768-mainline/u-boot`, `mkbootimg`.

**Spec:** `docs/superpowers/specs/2026-12-19-nura-lagos-port-design.md`

## Global Constraints

- Flash only `boot_a`, `vendor_boot_a`, `init_boot_a` (and `userdata`, not in this plan).
- Never write `preloader*`, `lk*`, `seccfg`, `nv*`, `protect*`, `persist`, `proinfo` or any `_b` partition.
- Never run `tanuki-lagos-v1.1.0/tanuki.sh`.
- Recovery exception: `misc` may be written (after its backup) with the `boot-bootloader.bin` blob to force fastboot.
- `backup/` holds IMEI and calibration data: git-ignored, never leaves this machine.
- Ask the user before each new kind of flash and before each `set_active`.
- Boot image: header v4; stock load addresses base `0x40000000`, kernel `+0x00080000`; the kernel must be gzip.
- Framebuffer: `0x781b0000`, size `0x01050000`, 720×1640, stride 2944 bytes, BGRA8888 (confirmed by LK's log in `expdb` on this phone; ignore the `atag,videolfb-*` values in `/proc/device-tree/chosen`).

## Review Focus

- Slot A firmware (`tee_a`, `gz_a`, `dtbo_a`, …) is stale after OTAs: it should be compared with slot B **before** the first `set_active a` (Task 2, step 1).
- Backup interrupted or phone unplugged: a short file must fail verification, never pass silently (Task 1).
- U-Boot hangs before drawing anything: the user must still get back to fastboot with buttons (Task 2, step 4).
- U-Boot left alone at its menu: it must wait in fastboot, never scan and boot Android or write eMMC (Task 4).
- U-Boot saving its environment: it must have nowhere to write (Task 4).

---

### Task 1: Verified full backup

**Files:**
- Create: `tools/backup.sh`, `tools/verify-backup.sh`

**Interfaces:**
- Produces: `backup/<partname>.img` for every entry in `/dev/block/by-name` except `userdata` and the whole-disk node `mmcblk0` (plus `mmcblk0boot0`, `mmcblk0boot1`, and `gpt.img` = first 34 sectors of `mmcblk0`), and `backup/SHA256SUMS` computed **on the phone**.

- [ ] **Step 1:** Write `tools/verify-backup.sh`: runs `sha256sum -c SHA256SUMS` inside `backup/` and additionally fails if any expected image is missing. Expected list comes from `backup/partitions.txt` written by `backup.sh`.
- [ ] **Step 2:** Run it. Expected: non-zero exit, "no backup".
- [ ] **Step 3:** Write `tools/backup.sh` (`set -euo pipefail`; per partition `adb exec-out su -c 'cat /dev/block/…'` for the data, `adb shell su -c 'sha256sum …'` for the sum; resolve each entry with `readlink -f`, skip entries that do not resolve (`bootloader1`/`2` dangle) and duplicates of one device).
- [ ] **Step 4:** Run `tools/backup.sh && tools/verify-backup.sh`. Expected: every line `OK`, exit 0. If `md_udc`, `metadata` or another live partition mismatches, re-read that one and record it as volatile.
- [ ] **Step 5:** Truncate a copy of one image in a scratch copy of the folder and run verify on it. Expected: fails.
- [ ] **Step 6:** Commit the two scripts.

### Task 2: Recovery drill and slot A check

**Files:**
- Create: `docs/recovery.md`

**Interfaces:**
- Consumes: `backup/` from Task 1.
- Produces: the button combo into fastboot, whether `fastboot boot` works, and a yes/no on "slot A can start a kernel". Task 5 depends on all three. If `fastboot boot` works, slot A is not needed for Task 5.

- [ ] **Step 1:** Compare each `_a`/`_b` pair in `backup/SHA256SUMS`, plus `mmcblk0boot0` against `mmcblk0boot1` (preloader A/B); record which differ.
- [ ] **Step 2:** `adb reboot bootloader`; record `fastboot getvar all` (current slot, slot retry counts, unlocked).
- [ ] **Step 3:** Try `fastboot boot backup/boot_b.img`. Record whether it is accepted.
- [ ] **Step 4:** With the user at the phone, find the combo that reaches fastboot from powered off (candidates: Power+Vol-Down). Do it twice.
- [ ] **Step 5:** Check that `antumbra` (in `tanuki-lagos-v1.1.0/bin`) can read one small partition in download mode, using an `upload` command only. Record success or failure.
- [ ] **Step 6 (only if step 3 failed; ask first):** Slot switching is the last resort. If step 5 failed, or any of preloader, `lk`, `tee`, `gz`, `scp`, `sspm`, `spmfw`, `dtbo` differ between slots, **stop and ask**, naming the risk of download-mode-only recovery. Otherwise flash `boot_b.img`, `vendor_boot_b.img`, `init_boot_b.img` to slot A, `fastboot set_active a`, reboot. Expected: the kernel starts and Android fails later (no `system_a`), or LK falls back. Record which, then `set_active b` and confirm Android boots.
- [ ] **Step 7:** Write `docs/recovery.md`: results, exact restore commands per slot-A partition, and the `misc` route (a failed boot can leave `misc` at boot-recovery). Commit.

### Task 3: Build environment

**Files:**
- Create: `tools/Dockerfile`, `tools/in-docker.sh`, `tools/fetch-sources.sh`

**Interfaces:**
- Produces: `tools/in-docker.sh <command…>` runs a command in the build image with the repo mounted at `/src` as the current user. `tools/fetch-sources.sh` leaves U-Boot at the pinned commit in `work/u-boot`.

- [ ] **Step 1:** Dockerfile from `ubuntu:26.04` with `gcc-aarch64-linux-gnu make bison flex libssl-dev bc python3 python3-setuptools swig python3-dev device-tree-compiler mkbootimg libgnutls28-dev uuid-dev`.
- [ ] **Step 2:** Write the two scripts.
- [ ] **Step 3:** Build upstream unchanged: `tools/in-docker.sh make -C work/u-boot O=../build-merlin merlin_defconfig all CROSS_COMPILE=aarch64-linux-gnu-`. Expected: `work/build-merlin/u-boot.bin` exists.
- [ ] **Step 4:** Commit.

### Task 4: Lagos board in U-Boot

**Files (in `work/u-boot`, exported to `patches/u-boot/0001-*.patch`):**
- Create: `arch/arm/dts/mt6768-motorola-lagos.dts`, `configs/lagos_defconfig`, `board/mediatek/mt6768/lagos.env`
- Modify: `arch/arm/dts/Makefile`, `arch/arm/mach-mediatek/mt6768/board.c`
- Create in repo: `tools/check-uboot.sh`, `tools/build-uboot.sh`

**Interfaces:**
- Consumes: `tools/in-docker.sh`.
- Produces: `work/build-lagos/u-boot.bin` (device tree appended).

- [ ] **Step 1:** Write `tools/check-uboot.sh`. It asserts on `work/build-lagos/.config` and the decompiled `u-boot.dtb`:
  - no `CONFIG_FASTBOOT_CMD_OEM_FORMAT=y`, no `CONFIG_FASTBOOT_MMC_BOOT_SUPPORT=y` (they would let USB rewrite the partition table or preloader)
  - `CONFIG_LINUX_KERNEL_IMAGE_HEADER=y`
  - `CONFIG_ENV_IS_NOWHERE=y`; no `CONFIG_ENV_IS_IN_MMC=y`
  - `CONFIG_DEFAULT_DEVICE_TREE="mt6768-motorola-lagos"`, `CONFIG_VIDEO_DT_SIMPLEFB=y`, no `CONFIG_VIDEO_LCD_NOVATEK_NT36672A=y`
  - a `simple-framebuffer` node with `reg` 0x781b0000/0x01050000, `width` 720, `height` 1640, `stride` 2944, `format` "a8r8g8b8"
  - the built-in default environment has `bootcmd_normal=run do_fastboot` and contains no `saveenv`
- [ ] **Step 2:** Run it. Expected: FAIL (no build).
- [ ] **Step 3:** Device tree: from `mt6768-xiaomi-merlin.dts`, keeping only `mt6768.dtsi` + `mt6358.dtsi`, `serial0`, `memory@40000000` (zero size), `&mmc0` with its two pin groups, `&pwrap`, `&pmic`, `&keyboard`, `&mt6358keys`, `&u2phy`, `&uart0`, and `&usb` with `dr_mode = "peripheral"` and no Type-C port; plus the framebuffer node under `/chosen`. `compatible = "motorola,lagos", "mediatek,mt6768"`.
- [ ] **Step 4:** Defconfig: copy `merlin_defconfig`, apply the values from step 1, drop `CONFIG_ENV_MMC_USE_SW_PARTITION`, `CONFIG_ENV_MMC_SW_PARTITION`, `CONFIG_VIDEO_MTK`, `CONFIG_BACKLIGHT_KTD3137`, `CONFIG_FASTBOOT_CMD_OEM_FORMAT`, `CONFIG_FASTBOOT_MMC_BOOT_SUPPORT`; keep `OEM_RUN` for debugging. In `board_init`, log a missing USB gadget and continue, so video still comes up. Env: copy `merlin.env`, remove `set_dev`/`set_normal` and their menu entries, set `bootcmd_normal=run do_fastboot`.
- [ ] **Step 5:** `tools/build-uboot.sh && tools/check-uboot.sh`. Expected: PASS.
- [ ] **Step 6:** Export the patch with `git -C work/u-boot format-patch`; commit patch and scripts.

### Task 5: Boot it on the phone

**Files:**
- Create: `tools/mkboot-uboot.sh`
- Modify: `docs/recovery.md`

**Interfaces:**
- Consumes: `work/build-lagos/u-boot.bin`; Task 2 results.
- Produces: `work/uboot-boot.img`; a U-Boot that accepts `fastboot boot <image>` for phase 3.

- [ ] **Step 1:** Write `tools/mkboot-uboot.sh`: `gzip -n9` the binary, `mkbootimg --header_version 4 --kernel …`. It fails if the image exceeds 64 MiB.
- [ ] **Step 2:** Run it, then `unpack_bootimg` the result. Expected: header version 4; the kernel starts with `1f8b` and decompresses to a file identical to `u-boot.bin`, which has `ARMd` at offset 0x38.
- [ ] **Step 3 (ask first):** If `fastboot boot` worked in Task 2, try `fastboot boot work/uboot-boot.img`. Otherwise, with the Task 2 step 6 conditions met, flash `boot_a` and `set_active a`.
- [ ] **Step 4:** Expected: U-Boot menu text on screen, and on the host `fastboot getvar version` answers with U-Boot's version. If the screen stays black, use superpowers:systematic-debugging: check `expdb` for LK's log of the jump, then paint a marker to the framebuffer from `mach_cpu_init` to locate how far execution gets.
- [ ] **Step 5:** Return to Android: fastboot combo, `set_active b`, reboot. Expected: Android boots.
- [ ] **Step 6:** Record the result in `docs/recovery.md`; commit. Then write the phase 3 plan.
