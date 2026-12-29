# nura-lagos: Nura on the Motorola Moto G06

Packages, bootloader patches and tools that run [Nura](https://postmarketos.org) (formerly postmarketOS) on the Motorola Moto G06 (codename `lagos`, MediaTek MT6768) with a near-mainline Linux kernel: Linus' release 7.4 plus patches, in [linux-lagos](https://github.com/julieff/linux-lagos).

**This port was written by an AI (Claude), directed and tested on one phone by `julieff`. It is not affiliated with, endorsed by or supported by Nura, and it is not submitted there, because Nura does not accept AI-written contributions. Please do not ask the Nura project for help with it.**

**Installing it erases Android's data and can leave the phone unable to start. There is no warranty. Read [docs/recovery.md](docs/recovery.md) first.**

## State

Tested on an XT2535-14 (4 GB RAM, 64 GB storage, CSOT screen).

| Works | Does not work yet |
|---|---|
| Boot from internal storage | Mobile network, calls |
| Phosh, with GPU acceleration (Mali-G52, Panfrost) | Camera |
| Screen at 60 Hz, brightness, screen off and on | Deep suspend (suspend to idle is used) |
| Touch | Rear light sensor (for the camera) |
| Vibration, suspend to idle (wakes by power key or alarm) | |
| microSD card (up to UHS SDR104; FAT and exFAT) | GPS, FM radio |
| Charging (within 0 to 45 C) and battery status | NFC (only in some models) |
| CPU speed scaling, idle states and temperature limits | Hardware video decoding |
| SSH over USB, systemd, hardware watchdog | Fast charging |
| Wi-Fi, Bluetooth (with audio) | Headset buttons, call audio over Bluetooth |
| Loudspeaker, headphones | Boot splash (Plymouth is switched off) |
| Flashlight (tested from a RAM test kernel) | |
| Rotation, light and proximity sensors (tested from a RAM test kernel) | |
| Fingerprint reader: unlocks the screen once a finger is saved in Settings, System, Users (tested from a RAM test kernel, with the finger saved by `fprintd-enroll`) | |
| USB devices plugged into the phone (USB 2.0; a USB stick was tested, from a RAM test kernel) | |

The microphone, the earpiece, and updating an installed phone with `apk` are set up but **not tested yet**.

The touchscreen firmware is Motorola's, copied from the phone, and ships in the `firmware-motorola-lagos` package.

## How it boots

The stock bootloader starts U-Boot from `boot_b`. U-Boot finds the Nura image inside `userdata` and boots it. Hold **volume up** while U-Boot says so to stay in its fastboot mode instead.

## What you need

- A Moto G06 with an unlocked bootloader. Unlocking is not covered here.
- A backup of your phone's partitions, above all your own `boot_b`. `tools/backup.sh` makes one from rooted Android.
- The MediaTek download-mode files listed with their checksums in [docs/recovery.md](docs/recovery.md). They are not in this repository.
- A Linux computer with Docker, Python 3, `git`, `curl`, `openssl`, `adb` and `fastboot`. The scripts were run on Ubuntu.

## Building

    git clone --filter=blob:none -b lagos-7.4 https://github.com/julieff/linux-lagos.git
    tools/fetch-sources.sh        # U-Boot at a pinned commit, latest pmaports

The kernel clone is a big download, even without old file versions.

Then U-Boot, built in Docker and packed as `work/uboot-boot.img`:

    tools/in-docker.sh sh -c 'm="make -C work/u-boot O=../build-lagos CROSS_COMPILE=aarch64-linux-gnu-"; $m lagos_defconfig && $m -j$(nproc)'
    gzip -n9c work/build-lagos/u-boot.bin > work/u-boot.bin.gz
    tools/in-docker.sh mkbootimg --header_version 4 --kernel work/u-boot.bin.gz -o work/uboot-boot.img

U-Boot is the part that can write the phone's storage, so check a build you changed with `tools/dev/check-uboot.sh` before you flash it.

The packages are signed. The committed public key is ours, and only we have the private half. To build your own, delete `aports/motorola-lagos-repo/nura-lagos.rsa.pub`, change the address in `motorola-lagos.list` to your own repository (or one that does not exist), then:

    tools/nura-key.sh             # your signing key, in work/keys: keep a copy;
                                  # also updates the APKBUILD checksums
    mkdir -p work/ssh && ssh-keygen -t ed25519 -f work/ssh/id_ed25519
    tools/nura-setup.sh           # once; uses sudo
    tools/nura-build.sh           # uses sudo; asks for the phone's login password

`tools/nura-packages.sh` builds and signs only the packages, into `work/nura/packages`; `nura-build.sh` runs it first.

If you change the repository address, also raise `pkgrel` in `aports/motorola-lagos-repo/APKBUILD`, and change the address that `tools/dev/check-image.sh` and `tools/dev/check-nura.sh` expect.

The kernel source is packed from `linux-lagos` with `git archive`, and checked against the checksum in its APKBUILD. If your `git` or `gzip` packs it differently, the build stops on that checksum; update that line.

## Installing

Once, U-Boot goes into `boot_b` through MediaTek's download mode (the stock bootloader's fastboot refuses unsigned images):

    tools/flash-boot.sh work/uboot-boot.img               # U-Boot into boot_b

From then on an image is flashed with plain fastboot. Power on holding **volume up**, so U-Boot stays in fastboot, then:

    fastboot flash userdata motorola-lagos.img            # ERASES userdata
    fastboot reboot

U-Boot's fastboot writes only `boot_b` and `userdata`; it refuses every other partition.

The first boot shows the Phosh login. After it boots, you can also connect the USB cable and log in:

    ssh user@172.16.42.1

Going back to Android, and getting out of a phone that does not start, are described in [docs/recovery.md](docs/recovery.md).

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
| `docs/` | Recovery notes, [power and clocks](docs/power-and-clocks.md) |

## Licence

Copyright (C) 2026 julieff

Packaging and tools are free software under the GNU General Public License, version 3 only ([LICENSE](LICENSE)). They come without any warranty. Not covered by it:

- The kernel (GPL-2.0-only) and the U-Boot patches (`patches/u-boot/`) keep the licences of the files they change.
- The kernel test modules in `tools/connsys/spm-probe/` are GPL-2.0-only, like the kernel they are built for.
- `aports/motorola-lagos-fingerprint/` is LGPL-2.1-or-later, like libfprint, which it extends.
- The firmware files in `aports/firmware-motorola-lagos/` are proprietary and belong to their manufacturers.
