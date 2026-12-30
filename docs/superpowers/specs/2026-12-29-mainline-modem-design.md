# Mainline modem driver for lagos (MT6768)

Status: approved 2026-12-29. Nothing is built yet, and nothing here has run on a phone.

## Intent

Write a mainline driver for the modem built into the MT6768, so that mobile data, SMS and,
if possible, calls work on Linux 7.4 without Android's kernel or programs.

## Goals

- A new driver on `lagos-7.4`, written to mainline's rules: standard bindings, standard
  subsystems, no Android interfaces, only the code this modem needs.
- The modem appears as a normal WWAN device: AT ports `/dev/wwan0at*` and network
  interfaces, which ModemManager can use.
- A free program serves the modem its settings and calibration files.
- A modem crash is detected and recovered without restarting the phone.

## Non-goals

- Other MediaTek modem generations, dual-SIM data, VoLTE/IMS, modem logging, GPS.
- Compatibility with MediaTek's device nodes or ioctls.
- Porting MediaTek's `eccci` driver, or running Android's kernel.
- Submitting upstream now. The code is written so that this stays possible.

## Constraints

- The modem's image and its data stay out of the repositories. The bootloader (LK) loads
  the image from the phone's own `modem` partition.
- `nvram`, `nvdata`, `nvcfg`, `protect1`, `protect2`, `persist` and `proinfo` are never
  written. The file service works on a copy.
- IMEI, IMSI, phone numbers and calibration never go into logs, commits or messages.
- Only the first phone is used for tests: it has a full backup of those partitions. The
  second has none.
- Every stage is tested from RAM before anything is packaged.

## Approaches

1. **New driver, MediaTek's GPL source as the hardware reference (chosen by the owner).**
   Small and mainline-like. There is no working baseline on this kernel if it gets stuck.
2. **Port `eccci` first, replace it later.** Gives a baseline, but `eccci` is a very large
   driver covering many chips, and the port would be thrown away.
3. **Keep `eccci` and the closed programs.** Not mainline.

Extending mainline's `t7xx` driver was also considered. It has the same layers (DMA queues,
port table, handshake), so its structure is the model. It is built around PCIe and another
modem generation, so sharing its code is not planned.

## What is known

From MediaTek's source, the stock device tree and our boot logs:

- **Image:** LK loads and verifies it at `0xa2000000` on a normal boot.
- **Memory:** U-Boot copies LK's reservations into Linux's device tree. Our kernel already
  keeps these free: `md_mem_usage` (`0xa2000000`, 256 MB), `ap_md_nc_smem` (`0x72000000`),
  `ap_md_c_smem` (`0x70000000`) and `ccci_tag_mem` (`0x9fff0000`, LK's description).
- **Not handed over:** the property `ccci,modem_info_v2`, which tells MediaTek's driver
  where LK's description is. We can find it through the reserved area instead.
- **Transport** (corrected 2026-12-29 while planning): CCIF, a mailbox with a 512-byte SRAM
  (`0x10209000`), carries control, AT, file and RPC messages through ring buffers in shared
  memory. Handshake 1 arrives in the SRAM itself. CLDMA, a DMA engine (`0x10014000` always
  on, `0x1021b000` switched), carries only mobile data.
- **Already in our kernel:** the MD1 power domain, the CLDMA and CCIF clocks, `vmodem`.
- **Interrupts:** CLDMA SPI 180, CCIF SPI 164 and 165, modem watchdog SPI 75. The stock tree
  gives the polarity inverted compared with mainline, as it did for Wi-Fi.

Another port of this phone, on Android's kernel, registers on the network and receives SMS.
That shows what the modem expects after start-up. Its code is not a base for this driver.

### Start sequence, as MediaTek's driver does it

1. Ask the secure firmware for the CCIF clock; request the highest core voltage.
2. Set `vmodem` to 0.75 V; open the modem's 26 MHz and 32 kHz clocks; set its clock request
   bits in infracfg.
3. Tell the secure firmware that flight mode is off; switch on the MD1 power domain.
4. Block modem-to-AP bus traffic, set up the modem's PLLs from the AP, disable its watchdog.
5. Release the modem's processor (`0x20000024`), then swap the bus protection: AP-to-modem
   blocked, modem-to-AP open.
6. **Handshake 1:** the modem sends a list of features it wants. The AP writes its answers
   (shared memory addresses, boot information, time) into shared memory and sends a message.
7. The modem reads its files through the file channel and asks questions over the RPC channel.
8. **Handshake 2:** the modem reports ready.

## Design

### Kernel: `drivers/net/wwan/mtk_ccci/`

One module, with these parts:

| Part | Job |
|---|---|
| Platform | Power, clocks, regulators, secure calls, reset, the start sequence |
| Shared memory | Finds LK's areas, checks its description, hands out regions |
| CCIF | Mailbox, interrupts and message rings: everything except mobile data |
| CLDMA | DMA rings for mobile data; not needed before stage 4 |
| Core | State machine, handshakes, crash and watchdog handling |
| Ports | Routes messages by channel number |

Rules for all parts:

- Every wait has a time limit. MediaTek's code has several endless loops here.
- LK's description is checked for bounds before use. If it is missing or wrong, the driver
  refuses to start the modem.
- Messages from the modem are untrusted: lengths and channel numbers are checked.
- Modem registers are only touched while its power domain is on.

### Channels

| Channel | Where it goes |
|---|---|
| Control, system messages | Inside the driver |
| RPC (pin numbers, clocks, ADC values) | Inside the driver; unknown requests get an error reply and are logged by number only |
| AT commands | WWAN AT ports |
| Data | WWAN network interfaces |
| Files | One character device for the file service, readable by root only |
| Audio | Left closed until the calls stage |
| Everything else | Dropped and counted |

### File service

A small daemon, packaged like our other services. It answers the modem's file requests
(open, read, write, seek, find, rename, delete and similar).

- On first start it copies the modem's directories from `nvdata`, `nvcfg`, `protect1` and
  `protect2` to `/var/lib/lagos-modem`, readable by root only. The partitions are not
  mounted: they have unfinished journal entries. A copy of each is mounted instead.
- All reads and writes stay inside that directory. Paths that leave it are refused.
- Its log shows operation and result, never file contents.

The message format is only in the closed `ccci_mdinit`. Its layout and 38 operations were
read from that program on 2026-12-30. The closed program may be
examined and used for comparison during tests, but is never packaged.

### Start-up and ModemManager

The kernel powers the modem on when the file service opens its device, because the modem
cannot finish starting without its files. Closing the device stops the modem.

MediaTek's SIM power-up and data commands are not standard. They belong in a ModemManager
plugin. The other port has one that works with Android's device names; whether to adapt it
or write our own is decided in stage 5 with the packages. Its licence (GPL, version 2 or
later) allows it.

## Stages and exit tests

| Stage | Done when |
|---|---|
| 0. Look only | On a RAM kernel, LK's description and the memory layout are read and make sense; the modem stays off |
| 1. Power | The modem's processor runs and handshake 1 arrives; power off and on works 10 times without a reset |
| 2. Handshake | File service answers; handshake 2 arrives; `AT` returns `OK` |
| 3. SIM and network | SIM detected, PIN accepted, registered on the network |
| 4. SMS and data | An SMS each way; a web page over mobile data with Wi-Fi off; survives suspend |
| 5. Package | Kernel and service packages build; a clean install brings up mobile data |
| 6. Calls | Separate design. Audio between modem and sound hardware is unexplored |

Stage 1 is the go/no-go point. Three disproved explanations for one failure mean stopping to
collect more evidence, not trying a fourth fix.

## Results of stages 0 and 1

Measured on the first phone on 2026-12-30, with our kernel booted from RAM:

- **Stage 0:** LK's description has 20 entries, and all four memory areas are where the
  design expected them. The modem firmware is `MOLY.LR12A.R3.MP.V367.4.P25`.
- **Stage 1:** the modem runs and sends handshake 1 about 70 ms after the start (68 to 71 ms
  in ten starts). Boot status `0x54430007 0x53320000`. No restart, no kernel warning.
- **Feature list:** 35 of the 64 entries are in use, all at version 0. Entry 0, the
  boot information, must be answered (mask 2); entries 1 to 34 are optional (mask 3).
- **Secure firmware:** the requests for the CCIF clock and flight mode (call `0x505`) return
  "not supported". This phone's secure firmware does not contain that call. MediaTek's driver
  only logs the result, and the modem starts without it.
- **Memory protection:** the early bootloader lists the seven areas in the saved logs of all
  boots but one. On that one it shows all seven as `0x40000000` before it clears them.

## Results of stage 2

Measured on the first phone on 2026-12-30, without a SIM, with our kernel booted from RAM:

- **Handshake 2:** the modem is ready about 0.3 s after the start and stays ready. It asks 34
  questions about the board and Android, then makes about 800 file requests.
- **Files:** no unknown operation. The checksums of `nvdata`, `nvcfg`, `protect1`, `protect2`
  and `nvram` are the same before and after. The modem works on a copy.
- **AT:** `AT` returns `OK`, ten times out of ten.
- **Crashes:** a crash or a damaged queue switches the modem off, readers are told, and it
  starts again. The kernel log names the file and line where the modem stopped.
- **Memory of the DSPs:** bit 8 of `MD1_PWR_CON` (`0x10006320`) keeps it off. Mainline did not
  clear it, so the DSP firmware was copied into nothing and the modem stopped right after it
  was ready (`md32_boot.c`, line 2080). Fixed in `mt6768-pm-domains.h`.
- **First start after a boot:** the bootloader leaves the domain off with its reset released
  (`0x113`). The driver switches it on, off and on once.
- **Positions in the rings:** the modem changes them in several steps, so an impossible value
  means "look again".

Left for later stages:

- Limit what waits for an AT program that never reads; make a blocking writer wait.
- Keep one busy queue from holding up the others.
- Before the copy is kept on the disk (stage 5): sync files that are emptied, renamed or
  deleted, and end cleanly on SIGTERM.
- Move the board's wiring (SIM detection, pins, ADC) from `mtk_ccci_rpc.c` to the device tree
  (stage 5).
- Give the modem the hardware SKU that Android reports, if a network needs it (stage 3).

## Results of stage 3

Measured on the first phone on 2026-12-30, with one SIM that needs no PIN:

- **SIM:** found and ready each time (four starts). Without a SIM the modem says so and stays
  up.
- **Network:** registered in the home network on 2G/3G after 14 s, then on LTE by itself. No
  access point name was needed. Still registered after 10 minutes, checked every minute; no
  crash and no unknown file operation.
- **Wi-Fi and Bluetooth** work while the phone is registered.
- **Order:** the SIM may only be switched on (`AT+EFUN=1`) after the modem has been quiet for
  3 s, and nothing may be sent until that has been answered.
- **Supplies:** the modem switches those of SIM and radio itself. Linux would have switched
  them off as unused 30 s after a boot; their nodes are gone from the device tree. With
  the SIM on from 19 s after a boot, it kept its power, and the phone registered.
- **Not measured:** the current of the radio. On USB the charger hides it; measure it on
  battery in stage 4.
- **Not tested on the phone:** entering a PIN (only against an imitation of the modem), a
  second SIM, taking the SIM out while it is in use.

## Results of stage 4

On the phone, 2026-12-30, in the test image:

- **Mobile data:** a page, a name lookup, 100 of 100 big pings (25 to 70 ms), on and off 12
  times with a ping each, a crash of the modem during pings and data again after it. In 5
  minutes with nothing running the phone sent no packet.
- **Access point:** its name has to be set before the SIM is switched on
  (`lagos-modem-at apn`). Without it LTE was refused at first, and data did not come on; with
  it LTE is there after 2 s. The test takes the name from the public list of providers.
- **Links:** the modem changes between link 0 and 1 from one connection to the next, so
  `data-on` makes the network interface that belongs to the link. When the modem takes a link
  down and gets no confirmation, that link is lost until the modem restarts.
- **SMS:** one received and shown, one sent, once. By itself the modem does not store new
  messages; `sim` and `pin` tell it to. `delete` removes those already read.
  An unclear error counts as "may have been sent".
- **Sleep (suspend to idle):** registered after 10 minutes without a single wake-up. A packet
  wakes the phone, a crash too. Deeper sleep is refused while the modem is on.
- **An SMS** that arrived during sleep woke the phone and was stored; it then slept on.
- **Battery** (3 minutes each, exact to about 4 mA, test image with all clocks on): asleep
  35 mA, with the modem registered as with the modem off; awake and registered 87 mA. What
  the modem itself draws is below what this can show.
- **Interrupt:** the one of the data engine is active high, unlike the modem's others.
- **Not tested:** umlauts in an SMS, two connections at the same time, roaming.

## Results of stage 5

In the installed Nura on the first phone, 2026-12-30, from our packages:

- **From the user interface:** mobile data off and on, flight mode, an SMS each way with data
  off. Wi-Fi, Bluetooth, sound and the fingerprint reader still work.
- **Measured:** 100 of 100 big pings, 12 connections, data again 20 s after a crash of the
  modem and 1 s after waking up. In 5 minutes with nothing running no packet was sent.
- **First start of the modem:** the bootloader leaves its power domain off, but without the
  reset set. Switching it on like that failed; the power domain driver now sets the reset
  first. Switching it off and on again, as in stage 2, could jam its bus until a restart.
- **The copy is a service of its own.** systemd's rules for devices also hold for an
  `ExecStartPre=+`, so the locked-down file service could not read the partitions. The files
  must belong to root, because that service may not open those of other users.
- **SMS:** the modem refuses their setup until about 5 s after the SIM is ready. ModemManager
  does not repeat it, and then stops when an SMS is sent and does not store new ones. The
  plugin waits until the modem answers.
- **Access point:** after a new name the plugin switches the radio off and on once.
- **Sleep:** NetworkManager ends mobile data before the phone sleeps, with any modem, and
  starts it again afterwards. We keep that.
- **Clean install:** the first start copied the modem's files in 2.2 s, and a new access
  point name connected at the first try.
- **Without use:** 10 minutes connected in the fresh system, with Wi-Fi off, cost 0 bytes.
- **The phone's partitions:** `nvram` is as in the backup. The four others are not, because the
  backup was made while Android used them and Android ran again afterwards. No date in them is
  later than 2026-12-20, before this work. Compare with a copy made after Android's last start.
- **A login for the access point** is ignored, with a warning in the log.
- **Not tested:** a SIM with a PIN, a second SIM, roaming, taking the SIM out.

## Risks

- **The secure firmware or bus protection may reject our start sequence**, which can reset
  the phone. LK saves the crash log to `expdb`, so each reset leaves evidence. A reset may
  need a full power-off before the next test.
- **The modem may reject the handshake answers.** Its feature list says which are required.
- **The file messages are not documented.** The layout is known since 2026-12-30; error
  numbers and some operations still have to be read from the closed program.
- **The modem's memory protection** appears to be set before Linux starts: after a warm
  restart the early bootloader finds seven protected areas inside the modem's memory
  (`check_emi_mpu_addr` in `expdb`), and MediaTek's modem driver has no call that sets them.
  Stage 0 confirms this for a boot of our own kernel.
- **The copied files drift from the partitions.** Going back to Android uses the untouched
  originals, which is what we want.
- **Power use and suspend** may get worse. Measured in stage 4 against today's numbers.
- **Emergency calls will not work** until stage 6 is done. The README must say so.

## What is needed from the owner

- The first phone in U-Boot's fastboot for each new test kernel; sometimes a full power-off.
- From stage 3: a SIM that is allowed to be used for tests. The test image has no keyboard, so
  its PIN is typed on the PC without echo and goes to the phone over USB. In Nura it is typed
  on the phone.

## Left to the builder

File split and names, binding details, ring sizes, timeouts, the daemon's language, and the
number of AT ports.
