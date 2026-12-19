# Lagos phase 4: Nura installed, from our own package repository

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The phone powers on into Nura from internal storage, built from our own packages, and updates itself from our own repository.

**Architecture:** This repository holds only our packages (`aports/`) and a build script that lays them over a fresh upstream `pmaports` clone, as Catcrafts does in `fp6-img`. `pmbootstrap` builds an image that is written to `userdata`. U-Boot (`boot_b`) maps `userdata` with `blkmap` and boots the image's `extlinux.conf`. Built packages are published, signed with our key, as a static apk repository on GitHub Pages; a package on the phone adds that repository.

**Tech Stack:** pmbootstrap 3.11.1 (pip, in a venv), pmaports `main` (edge), Alpine abuild, `mt6768-mainline/linux` at `57216bc21fc5ca27a1331335909f17218b1054a7`, U-Boot + `patches/u-boot`, antumbra, GitHub Pages.

**Spec:** `docs/superpowers/specs/2026-12-19-nura-lagos-port-design.md` (read "Status after phases 0-2" and "Phase 4 decisions"), and `docs/recovery.md`.

## Global Constraints

- Nothing is ever submitted upstream to Nura/postmarketOS (their AI policy). Not Codeberg either (it bans mostly AI-written repositories).
- eMMC writes: `boot_b` with `tools/flash-boot.sh`, and `userdata` with `tools/flash-userdata.sh`. **Ask the user immediately before the first `userdata` write**: it destroys Android's data. Nothing else is written.
- Never run `tanuki.sh`; never write `preloader*`, `lk*`, `seccfg` or calibration partitions.
- `pmbootstrap` needs root: **the user runs every command that calls `sudo`**. Never use a privileged container or `--privileged` Docker.
- **Ask before creating the GitHub repository or pushing anything** (account `julieff`, proposed name `nura-lagos`). Before the first push, check the history for private data; `backup*/`, `work/`, `tanuki-lagos-v1.1.0/` stay out.
- The package signing private key stays in `work/keys/`, is never committed or published, and the user keeps a copy.
- No package or published file contains the user's email: maintainer is `julieff <julieff@users.noreply.github.com>`.
- Device name `motorola-lagos`. UI: none (console). init: systemd.
- Kernel command line: no `root=`, no `panic=`.
- Kernel `image_size` at most 64 MiB (U-Boot's buffer).
- Packaging and tools are MIT; kernel and U-Boot patches keep their upstream licences.

## Review Focus

- Nura hangs or panics at boot: the watchdog resets, and holding volume down gets U-Boot's fastboot instead of a boot loop with no way out.
- `userdata` holds no bootable image (fresh, half-written, or Android reinstalled): U-Boot falls back to fastboot.
- A kernel update arrives through `apk upgrade`: `/boot` is regenerated and the new kernel boots; if it is over 64 MiB the build fails before it can be published.
- The signing key is lost or the build runs on a fresh checkout: the build stops and says so, instead of signing with a new key the phone rejects.
- Upstream pmaports gains a package with one of our names, or moves: the build fails loudly rather than installing theirs.

---

### Task 1: The packages

**Files:**
- Create: `aports/linux-motorola-lagos/{APKBUILD,config-motorola-lagos.aarch64}`, `aports/device-motorola-lagos/{APKBUILD,deviceinfo,kernel-cmdline.conf,watchdog.conf}`, `linux/pmos.config`, `tools/gen-kernel-config.sh`, `tools/check-aports.sh`, `LICENSE`
- Move: `patches/linux/*.patch` → `aports/linux-motorola-lagos/`
- Modify: `tools/fetch-sources.sh` (patch directory), `tools/build-kernel.sh` (nothing else changes for the RAM-boot kernel)

**Interfaces:**
- Produces: packages `linux-motorola-lagos` and `device-motorola-lagos`; `tools/check-aports.sh` (no root, no network beyond fetching pinned sources).

- [ ] **Step 1:** `check-aports.sh`, asserting: every local file in each `source=` matches its `sha512sums`; `_commit` equals the pin in `fetch-sources.sh`; `gen-kernel-config.sh` reproduces the committed config; the config has the `check-kernel.sh` options and no built-in gadget driver; `deviceinfo` has `deviceinfo_arch="aarch64"`, `deviceinfo_dtb="mediatek/mt6768-motorola-lagos"`, `deviceinfo_generate_extlinux_config="true"`, `deviceinfo_flash_method="none"`; the command line contains `clk_ignore_unused pd_ignore_unused console=tty0 watchdog.handle_boot_enabled=1 watchdog.open_timeout=180` and neither `root=` nor `panic=`; no `@mailbox` address anywhere under `aports/`.
- [ ] **Step 2:** Run. Expected: FAIL.
- [ ] **Step 3:** Kernel aport, starting from `work/pmaports/device/archived/linux-postmarketos-mediatek-mt6768/APKBUILD`: `pkgver=7.4_rc7`, source = GitHub archive of the pin + the two patches + the config; `package()` installs **gzip `Image.gz` as `/boot/vmlinuz`** (U-Boot has no EFI loader), dtbs and modules. `gen-kernel-config.sh` = `mt6768_defconfig` + `linux/lagos.config` + `linux/pmos.config`. `pmos.config` starts with what systemd and the pmOS initramfs require (cgroups, devtmpfs, ext4, loop, dm, configfs NCM); `pmbootstrap kconfig check` in Task 2 completes it.
- [ ] **Step 4:** Device aport from the archived `device-xiaomi-merlin`: `depends` = `linux-motorola-lagos postmarketos-base mkinitfs openssh-server`; `watchdog.conf` installs to `/usr/lib/systemd/system.conf.d/` with `RuntimeWatchdogSec=30`.
- [ ] **Step 5:** `check-aports.sh`, then `fetch-sources.sh` and `build-kernel.sh && check-kernel.sh`. Expected: all PASS.
- [ ] **Step 6:** Commit.

### Task 2: Build the image

**Files:**
- Create: `tools/nura-setup.sh`, `tools/nura-build.sh`, `tools/check-image.sh`, `aports/motorola-lagos-repo/{APKBUILD,motorola-lagos-repo.post-install,motorola-lagos-repo.post-upgrade,*.rsa.pub}`

**Interfaces:**
- Consumes: Task 1.
- Produces: `work/nura/motorola-lagos.img`; `work/nura/packages/edge/aarch64/{*.apk,APKINDEX.tar.gz}` signed by `work/keys/nura-lagos.rsa`; `work/ssh/id_ed25519` (test login).

- [ ] **Step 1:** `check-image.sh <img>` (no root: `sfdisk -J`, `dd` out partition 1, `debugfs`), asserting: two partitions, the first labelled `pmOS_boot`; it holds `extlinux/extlinux.conf`, `vmlinuz` (gzip magic, unpacked `image_size` ≤ 64 MiB), `initramfs` and the lagos dtb; the `append` line has no `root=`/`panic=`. Run. Expected: FAIL (no image).
- [ ] **Step 2:** `motorola-lagos-repo`: installs the public key to `/etc/apk/keys/` and adds `https://julieff.github.io/nura-lagos/edge` to `/etc/apk/repositories` once (idempotent). Added to the device package's `depends`. Generate the key pair with `openssl` if `work/keys/` is empty **and** no public key is committed yet; if a public key is committed and its private half is missing, stop with a message.
- [ ] **Step 3:** `nura-setup.sh` (user runs once): `sudo apt install qemu-user-binfmt kpartx`; venv in `work/pmbootstrap-venv` with pmbootstrap 3.11.1.
- [ ] **Step 4:** `nura-build.sh` (user runs; refuses root): fresh shallow pmaports clone in `work/nura/pmaports`; fail if any of our `pkgname`s already exists there; copy `aports/*` into `device/testing/`; write a pmbootstrap config (device `motorola-lagos`, ui `none`, systemd `always`, ssh keys = `work/ssh/*.pub`); put our key in the work dir's `config_abuild`; `pmbootstrap kconfig check linux-motorola-lagos`, `build`, `install` (pmbootstrap asks for the login password), `export`; copy image and packages to `work/nura/`; tee everything to `work/nura/build.log`.
- [ ] **Step 5:** Ask the user to run `nura-setup.sh` and `nura-build.sh`. Fix failures from the log and ask again; missing kernel options go in `linux/pmos.config` (then redo Task 1's checks).
- [ ] **Step 6:** `check-image.sh work/nura/motorola-lagos.img`. Expected: PASS. Commit.

### Task 3: U-Boot boots from `userdata`

**Files:**
- Create: `patches/u-boot/0005-*.patch`
- Modify: `tools/check-uboot.sh`, `tools/check-uboot-live.sh`, `docs/recovery.md`

**Interfaces:**
- Consumes: the image layout of Task 2.
- Produces: `boot_b` U-Boot that boots `userdata`, or stays in fastboot.

- [ ] **Step 1:** `check-uboot.sh` asserts `CONFIG_BLKMAP`, `CONFIG_CMD_BLKMAP`; the env has `fdt_addr_r=0x64000000`, `ramdisk_addr_r=0x66000000`, `kernel_comp_addr_r=0x6c000000`, `kernel_comp_size=0x4000000` (all above the fastboot buffer, which ends at `0x60000000`), and a `bootcmd` whose last resort is the fastboot loop. Run. Expected: FAIL.
- [ ] **Step 2:** `lagos.env`: `bootcmd` = if volume down is held, fastboot; else `boot_nura`; then the fastboot loop. `boot_nura` = `part start/size mmc 0 userdata` → `blkmap create nura` → `blkmap map nura 0 <size> linear mmc 0 <start>` → `sysboot blkmap 0:1 any ${scriptaddr} /extlinux/extlinux.conf`. No command writes the eMMC (`check-uboot-live.sh` still proves it). Find the volume-down button's name with `button list` on the phone before writing the test for it.
- [ ] **Step 3:** Build, `check-uboot.sh`: PASS. Flash `boot_b`. With `userdata` still Android's, the phone must end up in fastboot: `check-uboot-live.sh` PASS. Over `oem run`, `bdinfo` shows the four addresses outside reserved regions.
- [ ] **Step 4:** Ask the user to restart holding volume down. Expected: fastboot.
- [ ] **Step 5:** Commit.

### Task 4: Install and first boot

**Files:**
- Create: `tools/flash-userdata.sh`, `tools/check-nura.sh`
- Modify: `docs/recovery.md`

**Interfaces:**
- Consumes: Tasks 2 and 3.
- Produces: a running Nura at `172.16.42.1`; `tools/check-nura.sh` (over ssh with `work/ssh/id_ed25519`).

- [ ] **Step 1:** `check-nura.sh`: `uname -r` starts `7.4`; `/etc/os-release` says postmarketOS/Nura; `/` is on `mmcblk0`; `systemctl is-system-running` is `running` (on `degraded`, print the failed units); `apk info -e linux-motorola-lagos device-motorola-lagos motorola-lagos-repo`; the watchdog is being fed (uptime past 5 minutes with no reset). Run. Expected: FAIL.
- [ ] **Step 2:** `flash-userdata.sh <img>`: runs `check-image.sh` first, then `download_mode` with `download ... userdata <img>`, checks `Download complete`, restarts. Test against the fake antumbra as in `test-download-mode.sh`: a failing check writes nothing.
- [ ] **Step 3:** **Ask the user before running it** (Android's data is destroyed). Run.
- [ ] **Step 4:** `check-nura.sh`. Expected: PASS. If it does not boot: `read-part.sh expdb` + `extract-pstore.py`, then superpowers:systematic-debugging.
- [ ] **Step 5:** `reboot`, `check-nura.sh` again; power off and on once. Expected: PASS. Record install and restore (including that Android needs a factory reset after `boot_b` is restored) in `docs/recovery.md`. Commit.

### Task 5: Publish, and update from the repository

**Files:**
- Create: `tools/publish-repo.sh`, `README.md`

**Interfaces:**
- Consumes: the signed packages of Task 2 and the phone of Task 4.

- [ ] **Step 1:** `publish-repo.sh`: copies `work/nura/packages/edge/` to an orphan `gh-pages` branch (force-pushed, so binaries do not pile up in history); refuses if `APKINDEX.tar.gz` is not signed by our key, if a file is over 100 MB, or if anything matches `*.rsa` without `.pub`. Test each refusal with a temporary repository first.
- [ ] **Step 2:** `README.md`: what works, how to build, install and restore, and that it is AI-written and not affiliated with or supported by Nura.
- [ ] **Step 3:** List what would become public (files, commit authors and their email), **ask the user**, then `gh repo create julieff/nura-lagos --public`, push `main`, publish, enable Pages.
- [ ] **Step 4:** On the phone: `apk update`. Expected: our repository fetched with no signature error.
- [ ] **Step 5:** Bump the kernel `pkgrel`, the user rebuilds, publish, `apk upgrade` on the phone, reboot. Expected: `uname -v` shows the new build and `check-nura.sh` passes. This proves the update path.
- [ ] **Step 6:** Commit and, with the user's agreement, push.

**Done when:** the phone powers on into Nura from storage, SSH over USB works, and an `apk upgrade` from our repository has delivered a kernel that booted.

## Not in this phase

Panel driver, touch, a phone interface, charging, GPU, WiFi, Bluetooth, modem, audio, cameras; CI builds; following newer kernel commits.
