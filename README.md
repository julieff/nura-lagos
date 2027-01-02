# Nura on the Motorola Moto G06

Packages, bootloader patches and tools that run [Nura](https://postmarketos.org) (formerly postmarketOS) on the Motorola Moto G06 (codename `lagos`, MediaTek MT6768) with a near-mainline Linux kernel: Linus' release 7.4 plus patches, in [linux-lagos](https://github.com/julieff/linux-lagos).

**This port was written by an AI (Claude), directed and tested on one phone by `julieff`. It is not affiliated with, endorsed by or supported by Nura, and it is not submitted there, because Nura does not accept AI-written contributions. Please do not ask the Nura project for help with it.**

**This phone cannot make or take calls with Nura, and that includes emergency calls.** Keep another phone for them.

**Installing it erases Android's data and can leave the phone unable to start. There is no warranty. Read [docs/recovery.md](docs/recovery.md) first.**

## State

Tested on an XT2535-14 (4 GB RAM, 64 GB storage, CSOT screen).

| Works | Does not work yet |
|---|---|
| Boot from internal storage | **Calls, also emergency calls** |
| Phosh, with GPU acceleration (Mali-G52, Panfrost) | Camera |
| Screen at 120 Hz (also 90 and 60), notch, brightness, screen off and on | Deep suspend (suspend to idle is used) |
| Touch | Rear light sensor (for the camera) |
| Vibration, suspend to idle (wakes by power key or alarm) | |
| microSD card (up to UHS SDR104; FAT and exFAT) | GPS, FM radio |
| Charging (within 0 to 45 C) and battery status | NFC (only in some models) |
| CPU speed scaling, idle states and temperature limits | Hardware video decoding |
| SSH over USB, systemd, hardware watchdog | Fast charging |
| Mobile data and SMS (see below) | MMS (not tested) |
| Wi-Fi, Bluetooth (with audio) | Headset buttons, call audio over Bluetooth |
| Loudspeaker, headphones | Boot splash (Plymouth is switched off) |
| Flashlight (tested from a RAM test kernel) | |
| Rotation, light and proximity sensors (tested from a RAM test kernel) | |
| Fingerprint reader: unlocks the screen once a finger is saved in Settings, System, Users (tested from a RAM test kernel, with the finger saved by `fprintd-enroll`) | |
| USB devices plugged into the phone (USB 2.0; a USB stick was tested, from a RAM test kernel) | |

**Mobile network:** 2G, 3G and LTE, tested with one SIM of one operator, without a PIN. An access point that needs a user name and password is not supported. Not tested: a second SIM, roaming, a SIM with a PIN, and taking the SIM out while the phone is on. Mobile data pauses while the phone sleeps and comes back when it wakes; an SMS wakes the phone (seen with a RAM test kernel). How to set it up is in [docs/install.md](docs/install.md#mobile-network).

The microphone, the earpiece, and updating an installed phone with `apk` are set up but **not tested yet**.

The touchscreen firmware is Motorola's, copied from the phone, and ships in the `firmware-motorola-lagos` package.

## How it boots

The stock bootloader starts U-Boot from the boot partition of the slot the phone runs from (`boot_a` or `boot_b`). U-Boot finds the Nura image inside `userdata` and boots it. Hold **volume up** while U-Boot says so to stay in its fastboot mode instead.

## What you need

- A Moto G06 with an unlocked bootloader. [docs/install.md](docs/install.md) explains unlocking and the whole installation step by step.
- A backup of your phone's partitions, above all your own `boot_a` and `boot_b`. `tools/backup.sh` makes one from rooted Android.
- The MediaTek download-mode files listed with their checksums in [docs/recovery.md](docs/recovery.md). They are not in this repository.
- A Linux computer with Docker, Python 3, `git`, `curl`, `openssl`, `adb` and `fastboot`. The scripts were run on Ubuntu.

## Building

    tools/fetch-sources.sh        # U-Boot at a pinned commit, latest pmaports

The kernel clone is a big download, even without old file versions.

Then U-Boot, built in Docker and packed as `work/uboot-boot.img`:

    tools/in-docker.sh sh -c 'm="make -C work/u-boot O=../build-lagos CROSS_COMPILE=aarch64-linux-gnu-"; $m lagos_defconfig && $m -j$(nproc)'
    gzip -n9c work/build-lagos/u-boot.bin > work/u-boot.bin.gz
    tools/in-docker.sh mkbootimg --header_version 4 --kernel work/u-boot.bin.gz -o work/uboot-boot.img



## Installing

This is the short version, for a phone that is already unlocked and backed up. The full guide is [docs/install.md](docs/install.md).

Once, U-Boot goes into the boot partition of the running slot through MediaTek's download mode (the stock bootloader's fastboot refuses unsigned images):

    tools/flash-boot.sh work/uboot-boot.img               # then follow what it says

From then on an image is flashed with plain fastboot. Power on holding **volume up**, so U-Boot stays in fastboot, then:

    fastboot flash userdata motorola-lagos.img            # ERASES userdata
    fastboot reboot

## Updating

An installed phone already knows this package repository, so updating is (not tested yet):

    sudo apk update && sudo apk upgrade

## Layout

| Path | Contents |
|---|---|
| `aports/` | Our packages: kernel, device, repository |
| `patches/u-boot/` | U-Boot changes for this phone |
| `linux/` | Kernel configuration fragments |
| `tools/` | Backup, build and flash scripts |
| `tools/dev/` | For working on the port: test kernels from RAM, hardware and package checks |
| `docs/` | [Installation guide](docs/install.md), [recovery notes](docs/recovery.md), [power and clocks](docs/power-and-clocks.md), [hardware and drivers](docs/hardware.md) |

## Licence

Copyright (C) 2026 julieff

Packaging and tools are free software under the GNU General Public License, version 3 only ([LICENSE](LICENSE)). They come without any warranty. Not covered by it:

- The kernel (GPL-2.0-only) and the U-Boot patches (`patches/u-boot/`) keep the licences of the files they change.
- The kernel test modules in `tools/connsys/spm-probe/` are GPL-2.0-only, like the kernel they are built for.
- `aports/motorola-lagos-fingerprint/` is LGPL-2.1-or-later, like libfprint, which it extends.
- The firmware files in `aports/firmware-motorola-lagos/` are proprietary and belong to their manufacturers.
