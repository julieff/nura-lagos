# Nura (ex-postmarketOS) on Moto G06 (lagos), near-mainline kernel

## Status after phases 0-2 (2026-12-19) — read this first
What the phone showed overrides the slot, flashing and safety statements further down.

- **U-Boot lives in `boot_b`** and Android stays on slot B. Slot A is not used: its preloader and firmware are stale.
- **Installs and restores go through MediaTek download mode** (`tools/flash-boot.sh`, hands-free). Stock fastboot (kaeru/LK) refuses these images and has no `fastboot boot`. Our U-Boot has no eMMC write commands.
- **Allowed writes:** `boot_b` (and `boot_a` if phase 3 needs it). `preloader*`, `lk*`, `seccfg`, calibration partitions and the other `_b` partitions stay untouched. `userdata` only at install, after asking.
- **Open, phase 4:** how to put the system on `userdata`. Neither bootloader's fastboot can do it. Options: a download-mode write (the tool reached about 30 MiB/s), or `dd` from the phase 3 Linux shell over USB networking.
- **Done, phase 3 (2026-12-19):** mainline 7.4-rc7 boots from RAM (`fastboot boot` in U-Boot) to a shell over USB NCM, with 3.5 GB RAM, the eMMC, the bootloader's framebuffer, watchdog and ramoops. Debug loop in `docs/recovery.md`. The initramfs is a small busybox one, not Nura's, which arrives with the phase 4 packages.

## Phase 4 decisions (2026-12-19)

- The result is a real Nura install made of packages, from our own aports repository that the phone later updates from. Model: Catcrafts' `fp6-img`.
- Nothing goes upstream: Nura's AI policy forbids it. Codeberg is out too, as it bans mostly AI-written repositories.
- Hosting: GitHub, with the apk repository on GitHub Pages.
- The user runs the build steps that need `sudo`.
- First installed interface: console only. A phone interface comes with phase 5.

## Context
Port Nura to the connected, rooted, bootloader-unlocked Moto G06. The kernel is to be close to mainline, not the stock Android GKI kernel.

**Decided with you:** Android data may be erased; round one is a usable basic system (boots from internal storage, screen, touch, GUI, login over USB); boot chain is stock LK/kaeru → U-Boot → Linux.

**Not in round one:** WiFi, Bluetooth, modem, camera, audio. Battery, charging and GPU come after.

## What this unit is (read from the phone)
| Item | Value |
|---|---|
| SoC / RAM / eMMC | MT6769V/CB (mt6768), 4 GB, 64 GB; XT2535-14 |
| Running slot | `_b`. `super` holds only `_b` logical partitions, so **slot A is free for experiments** |
| Panel | CSOT NT36528A 720x1640 (the only panel module in use) |
| Touch | Novatek, `spi2.0`, firmware `csot_novatek_ts_fw.bin` |
| Other chips seen | MT6358 PMIC, ocp2131 LCD bias, sgm4154x charger, aw35615/aw35616 Type-C |
| LK framebuffer | `0x781b0000`, size `0x1050000` |
| ramoops | `0x4d010000`, size `0xe0000` |

## Sources to build on
- Kernel: [mt6768-mainline/linux](https://github.com/mt6768-mainline/linux) `cleanup` (7.4-rc7), pinned at `57216bc21fc5ca27a1331335909f17218b1054a7`. It has `mt6768.dtsi`, merlin and monet boards, eMMC, USB, display pipeline, PMIC, Novatek SPI touch.
- U-Boot: [mt6768-mainline/u-boot](https://github.com/mt6768-mainline/u-boot): `configs/merlin_defconfig`, `board/mediatek/mt6768/merlin.env`, `arch/arm/dts/mt6768*`.
- LK/boot.img facts and pstore recovery: [NikuzoKO/pmos-moto-g06-lagos](https://github.com/NikuzoKO/pmos-moto-g06-lagos) (`deviceinfo`, `tools/extract_pstore.py`). Its panel, touch and slot use do **not** match this unit.

## Safety rules
- Flash only `boot_a`, `vendor_boot_a`, `init_boot_a` and, at install time, `userdata`.
- Never write `preloader*`, `lk*`, `seccfg`, `nv*`, `protect*`, `persist`, `proinfo` or any `_b` partition.
- **Never run `tanuki.sh` again**: it erases the preloader.
- `backup/` holds IMEI and calibration data; it is git-ignored and never leaves this machine.
- I ask before each new kind of flash, and before erasing `userdata`.

## Phases

### 0. Backup and recovery drill (no custom code on the phone)
1. `dd` every partition except `userdata` (including both preloader boot areas) over `adb` as root into `backup/`, with SHA-256 checked against the phone.
2. Find the key combo into kaeru fastboot; round-trip `set_active a` / `b`; learn what LK does when slot A fails to boot.
3. Test whether `fastboot boot` works under this kaeru.
4. Confirm `antumbra` can still read in download mode, as the last-resort recovery.

### 1. Workspace
- Install `pmbootstrap`, `dtc` and an aarch64 cross compiler (you run the `sudo` steps).
- Clone pmaports, kernel and U-Boot. Read the current mt6768 packages there; the raw-file fetch returned 404 and a search result says the merlin port is archived, so reuse versus new package is decided from the clone.
- Repo layout: `docs/`, `pmaports/` (our two device packages), `patches/linux/`, `patches/u-boot/`, `tools/`.

### 2. U-Boot on lagos (slot A)
- New `lagos_defconfig` and `mt6768-motorola-lagos.dts`, derived from merlin.
- Draw on LK's framebuffer (`CONFIG_VIDEO_DT_SIMPLEFB`); no panel driver yet.
- Remove merlin's `CONFIG_ENV_MMC_SW_PARTITION="dtbo"` so U-Boot never writes a partition LK needs.
- Package as a gzip "kernel" in a header-v4 `boot.img` at the stock load addresses; keep the stock DTB table in `vendor_boot_a`; flash an empty `init_boot_a`.
- **Done when:** the U-Boot menu shows on screen and `fastboot` over USB responds.

### 3. Mainline kernel to a USB shell
- Lagos kernel DTS: memory, stock reserved regions, `simple-framebuffer`, ramoops, eMMC, USB gadget, PMIC keys, watchdog. First boots use `clk_ignore_unused pd_ignore_unused`.
- Load from U-Boot over USB (RAM boot), Nura initramfs with `pmos.debug-shell`.
- Debug without UART: screen console, then ramoops → LK copies it to `expdb` → read and decode with `extract_pstore.py`.
- **Done when:** shell at `172.16.42.1` and `/dev/mmcblk0` is visible.

### 4. Install to internal storage (erases Android data)
- `device-motorola-lagos` and kernel package; `pmbootstrap install`; image to `userdata`.
- Open question to settle here: how U-Boot finds `/boot` inside an image written to `userdata` (follow the merlin/monet method; otherwise map the sub-partition with `blkmap`).
- **Done when:** the phone powers on into Nura from storage and SSH works.

### 5. Screen, touch, GUI
- Write a CSOT NT36528A DRM panel driver (init sequence from the GPL vendor source if published, otherwise extracted from the stock module), with ocp2131 bias and backlight.
- Adapt the tree's `novatek-nvt-ts` SPI driver to this chip; firmware is pulled from this phone and not committed.
- Install a phone UI using software rendering.
- **Done when:** the GUI is visible, touch is accurate, and both survive screen off/on.

## Main risks
| Risk | Fallback |
|---|---|
| U-Boot gives a black screen with no UART | Boot a minimal mainline kernel directly from LK to check addresses and framebuffer first |
| USB gadget differs on this board (Type-C chip is not merlin's) | Force peripheral mode in the DTS |
| Panel driver will not light up | Stay on the LK framebuffer: picture works, but no screen-off or brightness |
| `cleanup` branch is rebased under us | Pinned commit and our own patch files |

## Verification
Each phase's "Done when" is checked on the real phone, with the log or command output shown. After any slot A flash, confirm `set_active b` still boots Android (until phase 4 erases its data). At the end: cold boot three times into the GUI, SSH over USB, and rebuild from a clean checkout.

## First step after approval
Save this as the design doc in `docs/superpowers/specs/`, then write a detailed task plan for phases 0–2. Later phases get their own plans once their results are known.

## Approaches considered
| Boot chain | Trade-off |
|---|---|
| **LK → U-Boot → Linux (chosen)** | Needs a U-Boot board port first; then kernels load over USB without reflashing. Matches the other MT6768 ports. |
| LK → Linux directly | Less to port, but every attempt is a reflash and LK may alter or reject a mainline device tree. |

The kernel is the near-mainline MT6768 tree. The existing lagos port on the stock Android kernel was ruled out because it is not close to mainline.

Storage: internal (Android data erased, chosen) rather than a microSD card.
