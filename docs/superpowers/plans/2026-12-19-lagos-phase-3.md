# Lagos phase 3: mainline kernel to a USB shell — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The near-mainline kernel boots on the phone from RAM and gives a shell over USB, with the eMMC visible and a way to read its log when it does not.

**Architecture:** U-Boot (in `boot_b`) receives a header-v2 `boot.img` (kernel, initramfs, device tree) through `fastboot boot` and runs it, so nothing is flashed per attempt. A small busybox initramfs sets up USB networking and a shell. A hung or panicked kernel is reset by the watchdog, and LK copies its log to `expdb`, which is read in download mode.

**Tech Stack:** `mt6768-mainline/linux` at `57216bc21fc5ca27a1331335909f17218b1054a7` (cloned in `work/linux`), U-Boot + `patches/u-boot`, busybox-static 1.37.0 (Alpine aarch64), Docker build image, `mkbootimg`, antumbra.

**Spec:** `docs/superpowers/specs/2026-12-19-nura-lagos-port-design.md` (read its "Status after phases 0-2" first), and `docs/recovery.md`.

**Deviation from the spec, for the user to accept:** the spec names the Nura initramfs for this phase. This plan uses a small busybox one, because `pmbootstrap` needs `sudo` and adds unknowns to a first boot. The Nura initramfs arrives with the phase 4 packages.

## Global Constraints

- The only eMMC write in this phase is U-Boot to `boot_b` with `tools/flash-boot.sh`. Anything else (including a `boot_a` fallback) needs the user's approval first.
- The initramfs mounts, formats and writes nothing on the eMMC.
- The kernel command line never contains `root=` (the tree's default names `mmcblk0p45`, which is `vendor_boot_b` here).
- Never run `tanuki.sh`; never write `preloader*`, `lk*`, `seccfg` or calibration partitions.
- Framebuffer: `0x781b0000`, 720×1640, stride 2944. ramoops: `0x4d010000`, size `0xe0000`.
- Phone address `172.16.42.1`, host gets an address by DHCP.

## Review Focus

- The kernel hangs silently: the phone should come back to U-Boot without anyone pressing buttons (Task 4, step 5).
- `/init` fails part-way: there should still be a shell or a reboot, never a dead end (Task 3).
- The kernel unpacks to more than U-Boot's 64 MiB buffer: the build should fail, not the boot (Task 4).
- The log reader is started when the phone is not restarting: it should time out with a clear message and write nothing (Task 1).
- An old `work/linux` checkout without our patch: the build should not silently produce a tree without the lagos device tree (Task 2).

---

### Task 1: Read the crash log without touching the phone

**Files:**
- Create: `tools/read-part.sh`, `tools/extract-pstore.py`, `tools/test-extract-pstore.py`
- Modify: `tools/flash-boot.sh` (move the shared "start antumbra, restart phone" part to `tools/download-mode.sh`, sourced by both)

**Interfaces:**
- Produces: `tools/read-part.sh <partition> <outfile>` (download-mode `upload`, restarts the phone from U-Boot or Android, then reboots it to normal); `tools/extract-pstore.py <expdb.img>` prints the console zones.

- [ ] **Step 1:** Write `test-extract-pstore.py`: build a synthetic dump with the pstore region at file offset `0x2740`, a console zone at region offset `0x20000` made of `b"DBGC"`, `u32 start`, `u32 size`, ring data. Assert the output contains the text in order for an unwrapped ring and for a wrapped one (`start` in the middle), and that a dump with no zones exits non-zero with "no console log".
- [ ] **Step 2:** Run it. Expected: FAIL (no extractor).
- [ ] **Step 3:** Write `extract-pstore.py` (stdlib only).
- [ ] **Step 4:** Run the test. Expected: PASS.
- [ ] **Step 5:** Write `download-mode.sh` and `read-part.sh`; run `tools/read-part.sh expdb work/expdb.img` with U-Boot running. Expected: 20 MiB file, and `strings` shows `jump to K64`. Then `tools/check-uboot-live.sh` passes.
- [ ] **Step 6:** Commit.

### Task 2: Build the kernel with a lagos device tree

**Files:**
- Create: `linux/lagos.config`, `patches/linux/0001-*.patch`, `tools/build-kernel.sh`, `tools/check-kernel.sh`
- Modify: `tools/fetch-sources.sh` (add `linux` at the pinned commit, apply `patches/linux`), `tools/Dockerfile` (add `libelf-dev cpio kmod lz4 xz-utils`)

**Interfaces:**
- Produces: `work/build-linux/arch/arm64/boot/Image.gz` and `.../dts/mediatek/mt6768-motorola-lagos.dtb`.

- [ ] **Step 1:** Write `check-kernel.sh`. Asserts:
  - built in: `MMC_MTK`, `USB_MUSB_MEDIATEK`, `PHY_MTK_TPHY`, `USB_CONFIGFS_NCM`, `DRM_SIMPLEDRM`, `FRAMEBUFFER_CONSOLE`, `PSTORE_RAM`, `PSTORE_CONSOLE`, `MEDIATEK_WATCHDOG`, `DEVTMPFS`, `BLK_DEV_INITRD`
  - `CONFIG_WATCHDOG_HANDLE_BOOT_ENABLED` is off; `CONFIG_CMDLINE=""`
  - the dtb has a `ramoops` node with `reg` 0x4d010000/0xe0000, `record-size` 0x10000, `console-size` 0x40000, `pmsg-size` 0x80000; the `/chosen` framebuffer node with the values above; `mmc@11230000` `okay`; `usb@11200000` `dr_mode` "peripheral"
  - `image_size` (u64 at offset 16 of `Image`) ≤ 64 MiB
- [ ] **Step 2:** Run it. Expected: FAIL (no build).
- [ ] **Step 3:** Device tree `mt6768-motorola-lagos.dts`, from the tree's `mt6768-xiaomi-merlin.dts`, keeping: memory, `&mmc0` and its pins, `&pwrap`, `&pmic`, `&mt6358regulator`, the always-on PMIC rails, `&cci`/`&cpu0..7` supplies, `&keyboard`, `&mt6358keys`, `&uart0`, `&u2phy`, `&usb` (peripheral, no port). Add the ramoops and framebuffer nodes. Add it to the dts `Makefile`.
- [ ] **Step 4:** `lagos.config`: a fragment merged over `mt6768_defconfig` with `scripts/kconfig/merge_config.sh`, holding the values from step 1.
- [ ] **Step 5:** `tools/build-kernel.sh && tools/check-kernel.sh`. Expected: PASS. If the image is over 64 MiB, turn options off in `lagos.config` (sound, camera, unused drivers).
- [ ] **Step 6:** Commit the config, the patch and the scripts.

### Task 3: Initramfs with USB networking and a shell

**Files:**
- Create: `initramfs/init`, `tools/build-initramfs.sh`, `tools/check-initramfs.sh`, `tools/phone-sh.py`
- Modify: `tools/fetch-sources.sh` (busybox-static apk, pinned by SHA-256)

**Interfaces:**
- Produces: `work/initramfs.cpio.gz`; `tools/phone-sh.py "<command>"` runs it on `172.16.42.1:23`, prints the output, exits with the command's status.

- [ ] **Step 1:** Write `check-initramfs.sh`: the cpio holds `/init` (mode 0755) and an aarch64 static `/bin/busybox`; `busybox sh -n init` passes; `init` contains no `mount` of an `mmcblk` device.
- [ ] **Step 2:** Run it. Expected: FAIL.
- [ ] **Step 3:** `init`, in this order: mount `proc`, `sysfs`, `devtmpfs`, `configfs`, `pstore`; start `watchdog -T 60 -t 10 /dev/watchdog`; NCM gadget via configfs (vendor `0x1d6b`, product `0x0104`) bound to the first UDC, waiting up to 10 s for one; `usb0` = `172.16.42.1/24`, `udhcpd`; `telnetd -l /bin/sh`; write a marker line per step to `/dev/kmsg` and `tty0`. No `set -e`: a failed step is logged and the rest still runs. End with `exec sh` on `tty0` in a loop.
- [ ] **Step 4:** `build-initramfs.sh && check-initramfs.sh`. Expected: PASS.
- [ ] **Step 5:** `phone-sh.py`: a minimal telnet client (refuse all options), with a test against a local fake server. Run, see it fail, implement, see it pass.
- [ ] **Step 6:** Commit.

### Task 4: Boot it from RAM

**Files:**
- Create: `tools/mkboot-linux.sh`, `tools/boot-linux.sh`, `tools/check-linux.sh`, `patches/u-boot/0004-*.patch`
- Modify: `docs/recovery.md`, `tools/check-uboot.sh`

**Interfaces:**
- Consumes: Tasks 1–3.
- Produces: `work/linux-boot.img`; `tools/boot-linux.sh` (runs `fastboot boot`, waits for `172.16.42.1`).

- [ ] **Step 1:** U-Boot patch: in `mt6768_setup_simplefb` (`arch/arm/mach-mediatek/mt6768/init.c:64`) use `uc_priv->line_length` for `stride`. Rebuild, run `check-uboot.sh`, install with `tools/flash-boot.sh`, run `check-uboot-live.sh`.
- [ ] **Step 2:** `mkboot-linux.sh`: `mkbootimg --header_version 2 --pagesize 2048 --base 0x40078000 --kernel_offset 0x8000 --ramdisk_offset 0x07c08000 --tags_offset 0x0bc08000 --dtb_offset 0x0bc08000 --cmdline "clk_ignore_unused pd_ignore_unused console=tty0 panic=10"` with `Image.gz`, the initramfs and the dtb. It runs both checks first and fails on `root=`.
- [ ] **Step 3:** Write `check-linux.sh` using `phone-sh.py`: `uname -r` starts `7.4`; `/proc/meminfo` MemTotal > 3.5 GB; `/dev/mmcblk0` exists; `/proc/partitions` lists `mmcblk0p52`; the device tree's `/chosen` framebuffer `stride` is 2944; `/sys/class/watchdog/watchdog0` exists. Run it now. Expected: FAIL (no phone shell).
- [ ] **Step 4:** `tools/boot-linux.sh`. Expected: kernel messages on screen, then the shell; `check-linux.sh` passes. Then `tools/phone-sh.py "reboot -f"` returns the phone to U-Boot.
- [ ] **Step 5:** Prove the hands-free way back: boot again, run `phone-sh.py "killall -9 watchdog"` (a plain `killall` makes busybox switch the watchdog off). Expected: within about 70 s the phone is back in U-Boot; `read-part.sh expdb` + `extract-pstore.py` show this kernel's `Linux version` line. If it does not come back by itself, record that and use the three-button hold.
- [ ] **Step 6:** Record the results and the debug loop in `docs/recovery.md`; commit.

**If step 4 fails**, use superpowers:systematic-debugging, in this order:
1. Phone back in U-Boot at once: `bootm` rejected the image. Read `fastboot oem console`, or set `fastboot_bootcmd` to load without starting and inspect.
2. Screen stuck or black, then back after 60 s: read the log (Task 1).
3. No log at all: the kernel died before ramoops. Paint progress markers into the framebuffer from early kernel code, or ask the user to approve the `boot_a` + `mmc read` + `booti` fallback.
4. Shell on screen but no USB: read `dmesg` from the log; check the UDC name and `dr_mode`.

**Done when:** `check-linux.sh` passes on the phone.
