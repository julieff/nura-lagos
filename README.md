# nura-lagos: Nura on the Motorola Moto G06

Packages, bootloader patches and tools that run [Nura](https://postmarketos.org) (formerly postmarketOS) on the Motorola Moto G06 (codename `lagos`, MediaTek MT6768) with a near-mainline Linux kernel.

**This port was written by an AI (Claude), directed and tested on one phone by `julieff`. It is not affiliated with, endorsed by or supported by Nura, and it is not submitted there, because Nura does not accept AI-written contributions. Please do not ask the Nura project for help with it.**

**Installing it erases Android's data and can leave the phone unable to start. There is no warranty. Read [docs/recovery.md](docs/recovery.md) first.**

## State

Tested on an XT2535-14 (4 GB RAM, 64 GB storage, CSOT screen).

| Works | Does not work yet |
|---|---|
| Boot from internal storage | Phone user interface |
| Text console on screen | Touch, screen off, brightness |
| SSH over USB | Charging and battery status |
| 46 GB root filesystem | Wi-Fi, Bluetooth, mobile network |
| systemd, hardware watchdog | Camera, audio |
| | GPU acceleration |

Updating an installed phone with `apk` is set up but **not tested yet**: the package repository has not been published.

Linux cannot charge the battery yet, so expect it to run down.

The screen is driven by the framebuffer the bootloader set up; there is no display driver of our own yet.

## How it boots

The stock bootloader starts U-Boot from `boot_b`. U-Boot finds the Nura image inside `userdata` and boots it. Hold **volume up** while U-Boot says so to stay in its fastboot mode instead.

## What you need

- A Moto G06 with an unlocked bootloader. Unlocking is not covered here.
- A backup of your phone's partitions, above all your own `boot_b`. `tools/backup.sh` makes one from rooted Android.
- The MediaTek download-mode files listed with their checksums in [docs/recovery.md](docs/recovery.md). They are not in this repository.
- A Linux computer with Docker, Python 3, `git`, `curl`, `openssl`, `adb` and `fastboot`. The scripts were run on Ubuntu.

## Building

    tools/fetch-sources.sh        # kernel and U-Boot at pinned commits, latest pmaports
    tools/build-uboot.sh          # in Docker
    tools/mkboot-uboot.sh         # work/uboot-boot.img

The packages are signed. The committed public key is ours, and only we have the private half. To build your own, delete `aports/motorola-lagos-repo/nura-lagos.rsa.pub`, change the address in `motorola-lagos.list` to your own repository (or one that does not exist), then:

    tools/nura-key.sh             # your signing key, in work/keys: keep a copy;
                                  # also updates the APKBUILD checksums
    mkdir -p work/ssh && ssh-keygen -t ed25519 -f work/ssh/id_ed25519
    tools/nura-setup.sh           # once; uses sudo
    tools/nura-build.sh           # uses sudo; asks for the phone's login password

If you change the repository address, also raise `pkgrel` in `aports/motorola-lagos-repo/APKBUILD`, and change the address that `tools/check-image.sh` and `tools/check-nura.sh` expect.

The kernel source is packed from the fetched tree with `git archive`, and checked against the checksum in its APKBUILD. If your `git` or `gzip` packs it differently, the build stops on that checksum; update that line.

## Installing

    tools/flash-boot.sh work/uboot-boot.img               # U-Boot into boot_b
    tools/flash-userdata.sh work/nura/motorola-lagos.img  # ERASES userdata

After it boots, connect the USB cable and log in:

    ssh user@172.16.42.1

Going back to Android, and getting out of a phone that does not start, are described in [docs/recovery.md](docs/recovery.md).

## Updating

An installed phone already knows this package repository. Once it is published, updating will be:

    sudo apk update && sudo apk upgrade

## Layout

| Path | Contents |
|---|---|
| `aports/` | Our packages: kernel, device, repository |
| `patches/u-boot/` | U-Boot changes for this phone |
| `linux/` | Kernel configuration fragments |
| `tools/` | Build, flash and check scripts |
| `docs/` | Recovery notes, design and plans |

## Licence

Packaging and tools are MIT ([LICENSE](LICENSE)). The kernel and U-Boot patches keep the licences of the files they change.
