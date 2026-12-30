# Installing Nura on a Moto G06, from locked phone to login


**This erases everything on the phone, voids the warranty and can brick it for good.**

## Will it work on my phone?

| Model | Unlock tool (says its author) | This port |
|---|---|---|
| Moto G06 XT2535-14 | yes | tested, on two phones |
| Moto G06 XT2535-1, -2, -3 | yes | not tested |
| Moto G06 Power XT2535-9, -10, -13 | yes | **not tested, do not install**: the battery is different, and the charging limits here were set for the G06 |

The model number is in Android under Settings, About phone.

## Before you start

You need:

- A computer running Linux. The unlock tool does not work on Windows.
- A USB-C data cable, plugged into the computer.
- The phone charged to at least half.
- **The img files:** `uboot-boot.img` and `motorola-lagos.img`. Follow [Building](../README.md#building) or download them from releases.

Then:


1. Install the tools (Ubuntu or Debian):

       sudo apt update
       sudo apt install adb fastboot libudev1 libusb-1.0-0

5. Allow access to the phone in download mode without `sudo`:

       echo 'SUBSYSTEM=="usb", ATTR{idVendor}=="0e8d", MODE="0660", GROUP="plugdev"' | sudo tee /etc/udev/rules.d/52-mediatek.rules
       sudo udevadm control --reload

   `groups` must list `plugdev`. If it does not, run `sudo usermod -aG plugdev $USER`, then log out and in.

## Stage 1: unlock the bootloader

The tool used is **tanuki** for lagos, by r0rt1z2 and shomy. Get it only from the authors own [post](https://xdaforums.com/t/unlock-bootloader-motorola-motorola-g06-g06-power-lagos.4780825/). It is not in this repository. It is built on [Penumbra](https://github.com/shomykohai/penumbra) and [kaeru](https://github.com/R0rt1z2/kaeru).

### What it does

1. Saves the phone's preloader and its backup copy to the computer.
2. Erases both, which makes the phone start in the chip's built-in download mode.
3. Marks the bootloader as unlocked and writes kaeru, a patched bootloader, to `lk_a` and `lk_b`.
4. Writes the saved preloader back and restarts into the bootloader.

**Do not unplug the cable, close the terminal or let the computer sleep between steps 2 and 4.**

### Run it

1. Unpack the ZIP here, so that `tanuki-lagos-v1.1.0/tanuki.sh` exists. The scripts in this repository look for exactly that folder name. They were tested with version 1.1.0; its checksums are in [recovery.md](recovery.md#once-on-the-computer).
2. Stop the service that grabs the phone's USB port:

       sudo systemctl stop ModemManager

3. Switch the phone fully off and leave it unplugged.
4. Start the tool:

       cd tanuki-lagos-v1.1.0
       sudo ./tanuki.sh

5. Read the warning and press ENTER. When it asks for the powered-off phone, press ENTER again and **then** plug in the cable, with no buttons held.
6. Wait for `Unlock completed successfully!`. The phone restarts into the bootloader.

### Check it

The tool prints its success message even if its last check fails, so look for yourself. The phone must show the **kaeru logo**, and this must print a version, for example `kaeru v2.0.0`:

    fastboot oem kaeru-version



If `fastboot` finds no phone, try `sudo fastboot`.

Then save the two preloader files. They come from your own phone.


    cd ..
    mkdir -p backup
    sudo cp -n tanuki-lagos-v1.1.0/preloader*.bin backup/
    sudo chown -R "$USER": backup

### If it stops with an error

**First copy `preloader.bin` and `preloader_backup.bin` somewhere else, if they exist.** The tool saves them again at every start. If the preloader was already erased, the second run replaces your good files with empty ones, and the tool then has to use the preloader it ships with.

Then, as the tool itself says for `Device is stuck`:

1. Unplug the phone.
2. Hold all three buttons for 10 seconds, then release.
3. Start the tool again, and plug the phone in when it asks.

A black screen at this point does not mean the phone is dead.

### From now on

- **Do not run `tanuki.sh` again once the phone is unlocked.** It would erase the preloader again.
- Do not flash the stock bootloader (`lk`). That removes kaeru and locks the phone again.
- Do not install Android system updates: they may replace the bootloader.

## Find the slot and save the boot partition

The phone has two sets of system partitions, slots `a` and `b`, and runs from one of them. U-Boot must go into the boot partition of that slot: `boot_a` or `boot_b`. In the bootloader, ask which one it is:

    fastboot getvar current-slot

Write the letter down. Later you cannot ask any more: U-Boot's own fastboot always answers `a`, even when that is wrong. **Do not change the slot** with `fastboot set_active`: the other one may hold old or incomplete firmware.

Now start Android with `fastboot reboot`. If it asks for a factory reset, accept. Go through the setup without adding an account, then switch on USB debugging: tap the build number in About phone seven times, then Settings, System, Developer options. Plug in the cable, run `adb devices` and accept the question on the phone.

Save the boot partition. **It is your only way back to Android.** The commands below are for slot `a`; on slot `b`, write `boot_b` everywhere. Read it twice and compare:

    tools/dev/read-part.sh boot_a backup/boot_a.img
    tools/dev/read-part.sh boot_a backup/boot_a-again.img
    cmp backup/boot_a.img backup/boot_a-again.img && echo same

For each command, **start with the phone switched off and unplugged**, and plug it in with no buttons held when the script says `Phone not found`. Afterwards the phone starts by itself: let it, then switch it off again. Continue only if the last command prints `same`.

It is also wise to save the partitions that hold the phone's identity and radio calibration, which nobody can replace. Do the same for each of `nvram`, `nvdata`, `nvcfg`, `persist`, `protect1`, `protect2` and `proinfo`:

    tools/dev/read-part.sh nvram backup/nvram.img

These files contain your IMEI: never share them. If Android is rooted, `tools/backup.sh` saves every partition except your data in one go, and `tools/verify-backup.sh` checks the result.

## Install U-Boot

The bootloader's own fastboot refuses unsigned images, even when unlocked, so U-Boot is written in download mode.

Leave the phone on and connected, in Android with USB debugging or in the bootloader's fastboot, so that the script can ask it for its slot:

    tools/flash-boot.sh work/uboot-boot.img

Then do what the script says:

1. Switch the phone fully off.
2. Unplug the cable.
3. When it says so, plug the cable in with no buttons held.

It writes `boot_a` or `boot_b`, starts the phone and ends with `boot_a written from ...` or `boot_b written from ...`. If the phone starts Android instead, the script says so and keeps waiting: unplug it, switch it off and plug it in again. Ctrl+C stops it.

If the phone is already off, or in U-Boot's fastboot, the script cannot ask. Add the letter you wrote down: `tools/flash-boot.sh work/uboot-boot.img a`.

Android no longer starts now. The phone shows U-Boot's text and stays in **U-Boot's fastboot**, because there is no Nura to start yet. Check that the computer sees it:

    fastboot devices

## Flash Nura

**This erases Android's data partition.** With the phone in U-Boot's fastboot:

    fastboot flash userdata work/nura/motorola-lagos.img
    fastboot reboot

The image is about 3 GB and is sent in pieces. Leave the cable in until `fastboot` says it is finished.

To get back into U-Boot's fastboot later, for example to flash a newer image, hold **volume up** while the phone switches on, until the text says fastboot. There are two different fastboots:

| | Opened with | Use it for |
|---|---|---|
| U-Boot | volume **up** at power-on | flashing Nura |
| Bootloader (kaeru) | volume **down** + power, from off | checking the unlock and the slot |

U-Boot's fastboot can write only `boot_a`, `boot_b` and `userdata`, so a mistyped name cannot damage the bootloader.

## First start

After a few seconds of U-Boot text, Nura starts and shows the login screen. The password is the one you typed while building the image. Over the USB cable you can also use:

    ssh user@172.16.42.1

What works and what does not is listed in the [README](../README.md#state). Do not leave it charging unattended ([why](recovery.md#battery-and-charging)).

You can start the service from stage 1 again: `sudo systemctl start ModemManager`.

## Mobile network

**There are no calls, and no emergency calls, in either direction.** SMS and mobile data work.

1. Put the SIM in while the phone is off. If it has a PIN, Nura asks for it.
2. SMS work once the phone shows the network, about half a minute after the start.
3. For mobile data, open the mobile network page in Settings and add an access point. Its name comes from your operator; look for "APN settings" on their website. A user name and password are **not supported yet**: they are ignored. Many operators name some but do not check them; with one that does, mobile data will not start.
4. Switch mobile data on. When the name is new, the phone leaves the network for a moment. If the first try shows an error, switch it off and on once.

Without the right name the phone may stay on 2G, and mobile data does not start. Roaming is off until you allow it.

The first start copies the modem's settings and calibration from the phone's own partitions into `/var/lib/lagos-modem`. The partitions themselves are only read. Android and Nura therefore each keep their own copy, and flashing Nura again makes a new one. That folder holds your phone's IMEI and calibration: do not share it.

## When something goes wrong

| What you see | What to do |
|---|---|
| Phone is black or hangs | Unplug it, hold all three buttons for 10 seconds, release, switch it on |
| `flash-boot.sh` finds no phone | Check the `plugdev` step above. Unplug, hold all three buttons for 10 seconds, run the script, plug in with no buttons held |
| `cannot ask the phone for its slot` | Add the slot letter at the end of the command |
| Android still starts after stage 2 | U-Boot went into the wrong slot. Ask the bootloader for the slot again |
| `flash-boot.sh` says `write failed` | Read `work/flash/download.log`, then run it again. The preloader is not touched, so you can repeat it |
| `unknown reason` when flashing | You are in the bootloader's fastboot. Restart holding volume **up** |
| Always ends in U-Boot's fastboot | It finds no Nura to start: flash the image again |
| Storage is full, `df -h /` shows about 2 GB | The root filesystem did not grow at the first start. On the phone: `sudo resize2fs /dev/loop0p2`. It erases nothing. Images built with the current `tools/nura-build.sh` do not have this fault |
| No mobile network | On the phone: `systemctl status lagos-modem lagos-modem-copy`. If `lagos-modem` says `failed`, the modem crashed several times in a row and stays off until the next start. If `lagos-modem-copy` says `failed`, its files could not be copied, for example because the storage is full; the next start tries again |
| Still no mobile network after a restart | The copy of the modem's files may be damaged. `sudo systemctl stop lagos-modem`, `sudo mv /var/lib/lagos-modem/files /var/lib/lagos-modem/files.old`, then restart the phone: it makes a new copy |
| SMS work, mobile data does not | Check the access point's name, then switch mobile data off and on |
| Phone restarts every 3 minutes | The image was built without a user interface; see [recovery.md](recovery.md#installing-nura) |

**Back to Android:** run `tools/flash-boot.sh backup/boot_a.img a` (slot `b`: `backup/boot_b.img b`), then do a factory reset, because Android's data is gone. Leave the bootloader unlocked. Details, and the way out when nothing starts, are in [recovery.md](recovery.md).
