# Wi-Fi on mt76: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `wlan0` comes from mainline's mt76 driver, with no Motorola module, and scans, connects, browses, reconnects, sleeps and shares the radio with Bluetooth audio as well as today.

**Architecture:** A new platform driver for MT6768 next to `mt7622-wmac` in mt76's mt7615 driver, treated as an MT7663 with a short list of differences. It switches the Wi-Fi function on through the chip driver (`mtk-consys`) and is told by it when the chip fails. Work goes in the order of risk: receive, then connect, then the firmware's own scanning and power saving.

**Tech Stack:** Linux kernel C (mt76, mac80211, cfg80211, platform driver, device tree), KUnit, `iw`, `wpa_supplicant`, shell.

**Spec:** `docs/superpowers/specs/2026-12-26-mainline-wifi-bluetooth-design.md`, stage 3.

## Global Constraints

- Kernel work: branch `lagos-connsys-wifi` from `lagos-connsys-bt` in `linux-lagos/`. The package stays pinned to `a41abf341`; the installed Nura keeps its current stack until stage 4.
- `lagos-connsys-wifi-probe` (`56bb0ba64`) is for reading only. Nothing is merged from it.
- A test kernel contains no Motorola connectivity module.
- Test from RAM only (`fastboot boot`), after a full power-off. Give every fastboot call a timeout. Leave the phone in the test kernel. Do not leave it charging unattended.
- **Radio rules: SK.** The phone does not transmit on a kernel whose power limits have not been read back from the firmware (Task 3, step 4). Until then: passive scans only. The one exception is that step's own fallback: probe requests on channel 1, with the limit set to 10 dBm and then to 0 dBm, both far below the legal 20.
- The address must be the same as today: `/etc/lagos-wifi-mac` if present, else `02:` plus the first 10 hex digits of `sha256("lagos-wifi-" + machine-id)`. The kernel does not derive it; userspace sets it.
- Never print, log or commit network names, access point addresses, passwords, this phone's addresses or calibration data. Scripts print counts and yes/no only.
- Kernel commits use `git -c user.name=julieff -c user.email=julieff@users.noreply.github.com` and end with `Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>`. Main-repo commits and any push need julieff's yes.
- Each check in a script finishes in about a minute, except the one 3-minute sleep. Independent checks on the computer run at the same time.
- Existing mt76 chips must behave as before: every change to shared code is behind a check for this chip or is a pure move.
- Out of scope: hotspot, Wi-Fi Direct, monitor mode, waking from sleep by Wi-Fi, roaming inside the firmware, GPS, FM.

## Review Focus

1. The chip fails, or Bluetooth's failure takes it down, during a transfer: Wi-Fi comes back by itself, without a reboot and without use after free (Task 5).
2. Wi-Fi is unbound or switched off during a scan, a connection attempt or a transfer (Tasks 2 and 5).
3. The firmware file is missing, cut short or names a region outside the shared memory: a clear error, Bluetooth still works, nothing is written outside (Task 2).
4. The phone sleeps while connected, or while connecting, and the network is gone when it wakes (Task 5).
5. Wrong password, and networks with WPA2, WPA3 or both: a normal error or a connection, no hang (Task 4).

## What was found while planning

Read in mt76, Motorola's driver and the text inside the firmware. "Shown" means by code or an earlier phone test; the rest is a guess that the named task tests.

| Finding | Consequence |
|---|---|
| Motorola's driver connects with commands 0x07, 0x11, 0x12 and 0x13, which mt76 does not have (shown) | mt76 has two command sets of its own; the firmware must accept one of them |
| The firmware contains `staRecUpdateExtCmd`, `ExtCmdChannelSwitch` and a dispatcher for extended commands; no trace of the newer "unified" set | Use mt76's older set (`sta_update_ops`). Whether it is enough to connect: **the main risk, Task 4** |
| The scan request, channel list, power save, channel reservation and per-rate power commands have the same numbers in both; the scan request has the same layout (shown) | The firmware's scanning and power saving can probably be used too (Task 5) |
| The station table has 32 entries; mt76 assumes 128 with the older command set (shown) | Must be 32, or mt76 writes past the table (Task 2) |
| Motorola uses one data queue and one page group; mt76 reserves pages for seven groups | The chip may have too few pages. Read the free page count first (Task 2) |
| Today's stack runs without this phone's calibration file; the chip reads its own fuses (shown) | Read and upload no calibration. Nothing private is needed |
| mt76 computes transmit power from that calibration, which would be empty: 0 dBm (shown) | Use the regulatory limit; the firmware applies its own calibration below it (Task 2) |
| The chip driver has claimed 0x18002000, 0x180b1000, 0x180b3000 and 0x180c1000, and mt76 needs registers in the last one too (0x180c1140) (shown) | The spec's "split the range" cannot work. The chip driver must share its registers (Task 1) |
| mt76's memory-mapped code can only be built with PCI, which this kernel lacks (shown) | Move the common part into a module of its own (Task 1) |

## Decisions

- **Act as MT7663.** `mdev->rev` is set to 0x7663 from the device tree match, because the register map and frame formats are the same and about 25 checks then need no change. The differences are behind one helper, `is_mt6768(dev)`, true when `dev->consys` is set.
- **mt76's older command set first; Motorola's only if that fails.** If Task 4 shows the firmware ignores it, write a third `struct mt7615_mcu_ops` with commands 0x11, 0x12 and 0x13. That is a table of functions mt76 already allows to be swapped, not a new driver.
- **The Wi-Fi function is on while the driver is bound,** like other mt76 chips, not only while `wlan0` is up. The firmware sleeps when idle. Task 6 measures what that costs.
- **No waking by Wi-Fi during sleep.** mac80211 disconnects before sleep and NetworkManager reconnects after it.
- **DMA buffers in ordinary memory,** as in stage 1b, with a 32-bit mask. The reserved region is the fallback if Task 4's transfers show damage.

## Files

All in `linux-lagos/drivers/net/wireless/mediatek/mt76/mt7615/` unless a path is given.

| File | Responsibility |
|---|---|
| `mmio.c`, `pci.c`, `Kconfig`, `Makefile` | Common memory-mapped code split from the PCI driver |
| `mt6768.c` (new) | Platform driver: chip on/off, firmware load, sleep, recovery |
| `mt6768_fw.c`, `mt6768_fw.h`, `mt6768_fw_test.c` (new) | Reads the firmware file's region table; KUnit test |
| `mcu.c`, `init.c`, `eeprom.c`, `dma.c`, `main.c`, `mt7615.h` | The differences, behind `is_mt6768()` |
| `drivers/soc/mediatek/mtk-consys-hw.c`, `mt6768.dtsi`, `mt6768-motorola-lagos.dts`, two bindings | Shared registers, Wi-Fi node |
| `tools/dev/check-wifi.sh`, `tools/dev/wifi-join.sh` (new, main repo) | Phone test; entering a password without recording it |

---

### Task 1: Shared registers, device tree, and mt76 without PCI

**Interfaces, produces:** `CONFIG_MT7615_MMIO_COMMON` (hidden tristate, module `mt7615-mmio-common` from `mmio.o dma.o pci_init.o pci_mac.o`), selected by `MT7615E`. Exported: `mt7615_mmio_probe`, `mt7615_unregister_device`, `mt7615e_reg_map`, `mt7663e_reg_map`, `mt7615_dma_reset`, `mt7615_wait_pdma_busy`. The Wi-Fi node:

```dts
wifi: wifi@18000000 {
	compatible = "mediatek,mt6768-wmac";
	reg = <0 0x18000000 0 0x100000>;
	interrupts = <GIC_SPI 285 IRQ_TYPE_LEVEL_LOW>;
	mediatek,connectivity = <&connectivity>;
	status = "disabled";
};
```

- [ ] **Step 1: Chip driver shares its registers.** `consys_map()` maps with `devm_ioremap` on the translated address, without claiming; a comment says why: the Wi-Fi driver owns the block these registers lie in. Drop the unused `hif` range from the `consys` node.
- [ ] **Step 2: Split the module.** `module_init`/`module_exit` move from `mmio.c` to `pci.c`; the rest is unchanged apart from `EXPORT_SYMBOL_GPL`. A pure move, in a commit of its own.
- [ ] **Step 3: Device tree and bindings.** The node above, enabled on lagos. Add `mediatek,mt6768-wmac` and `mediatek,connectivity` to `mediatek,mt76.yaml`. Write the missing binding for `mediatek,mt6768-consys`.
- [ ] **Step 4: Verify.** `CONNSYS=mainline` kernel builds without warnings; an arm64 build with `PCI=y MT7615E=m MT7622_WMAC=y` and one with `MT7663U=m` build too; `dt_binding_check` and `dtbs_check` report nothing new for the touched files; both existing KUnit suites pass (15 and 7).
- [ ] **Step 5: Commit** (chip driver; module split; device tree and bindings).

### Task 2: The driver starts the chip and registers `wlan0`

**Interfaces, produces:**

```c
/* mt6768_fw.h: no mt76 types, so that KUnit can build it alone */
struct mt6768_fw_region {
	const u8 *data;
	u32 len, addr;
	u8 flags;
	bool shared;	/* copy to shared memory at offset addr, not by DMA */
};
/* Number of regions, or -EINVAL if any part of the file does not add up. */
int mt6768_fw_parse(const u8 *file, size_t size, size_t shared_size,
		    struct mt6768_fw_region *regions, unsigned int max);

/* mt7615.h */
static inline bool is_mt6768(struct mt7615_dev *dev);	/* dev->consys != NULL */
```

- [ ] **Step 1: Failing KUnit tests** for `mt6768_fw_parse`, on files built in the test: `fw_five_regions` (three by DMA, two with flag 0x80 at 0xf0177000 and 0xf01fe000, which become offsets 0x177000 and 0x1fe000; data pointers follow each other); `fw_too_short` (shorter than the trailer, and 0 bytes); `fw_too_many_regions` (count above `max`, and a table larger than the file); `fw_region_past_file` (a length beyond the data, and lengths whose sum overflows 32 bits); `fw_shared_outside` (starts below 0xf0000000, ends one byte past the shared memory: rejected; ends exactly at its end: accepted).
- [ ] **Step 2: Run them.** Expected: does not build; with a stub returning 0, all fail except where the stub's value happens to fit.
- [ ] **Step 3: Implement `mt6768_fw_parse`.** Expected: 5 of 5 pass. On the computer, the real file gives five regions; print only the count, lengths and flags.
- [ ] **Step 4: Write `mt6768.c`.** Probe: get the chip (`devm_mtk_consys_get`), map the block, switch the function on, `mt7615_mmio_probe()` with `mt7663e_reg_map`. Remove: unregister, tell the firmware to power down (command 0x04, mode 1), wait up to 1 s for the ready bits to clear, function off. Any probe error switches the function off again. The firmware is `mediatek/mt6768/WIFI_RAM_CODE_soc1_0_1a_1.bin`.
- [ ] **Step 5: The differences, behind `is_mt6768()`.**
  - `mcu.c`: no patch download; regions from `mt6768_fw_parse`; ready means bits 1 and 2 of 0xc1140, within 1.5 s; no PCIe doorbell when taking ownership; `mcu_ops = &sta_update_ops`; firmware version `MT7615_FIRMWARE_V2`; command timeout 3 s.
  - `mmio.c`: chip id set, not read; interrupt enable at 0x7008 bit 0 instead of the PCIe register. `dma.c`: bit 4 of 0x4160 as Motorola sets it.
  - `eeprom.c`, `mcu.c`: read no fuses, upload nothing; 2.4 and 5 GHz; one antenna. `init.c`: a channel's power is the regulatory limit.
  - `mt7615_wtbl_size()` returns 32; the indices for stations, broadcast and management follow from it. The loop in `mt7615_mac_init()` that clears all entries uses the fixed 128 and must use `mt7615_wtbl_size()` for this chip.
- [ ] **Step 6: Verify on the computer.** Builds as `=y` and `=m`; KUnit passes; checkpatch has nothing new.
- [ ] **Step 7: Phone boot 1** (julieff: fastboot). Add `cfg80211.ieee80211_regdom=SK` to the test command line and `regulatory.db` with its signature to the initramfs. Expected:
  - `wlan0` exists and stays down; `iw phy` shows both bands, one antenna, 80 MHz; `iw reg get` says SK; no channel that is allowed shows 0 dBm.
  - The free page count of the queue scheduler (0x6000 block) is above the sum of mt76's minimums (6 x 0x40 + 0x20 = 0x1a0). If not, use Motorola's values: one group, minimum 3, maximum 0xfff.
  - Unbind and bind the Wi-Fi driver five times: supplies and power domain return to idle each time.
  - With the firmware file removed: a clear error, and `check-bluetooth.sh address scan` still passes.
- [ ] **Step 8: Commit** (region table with test; driver; each group of differences).

### Task 3: Receive, and prove the power limits

- [ ] **Step 1: Write `check-wifi.sh`** on `connsys-lib.sh`, one function per check, with `register` (step 7 above) and `scan`: three passive scans in a row, each at least one network; both bands heard if the computer hears both. Output is counts per band only.
- [ ] **Step 2: Run `scan`** with mt76's software scan (channel changes through the extended command). Expected: networks on both bands. If nothing is heard, check in this order: does the channel command return success, does the receive counter move, does the interrupt fire, are frames dropped by the filter.
- [ ] **Step 3: Send the channel list and per-rate limits** (`mt76_connac_mcu_set_channel_domain`, `mt76_connac_mcu_set_rate_txpower`) at start and on every regulatory change, for this chip too.
- [ ] **Step 4: Read the limits back** with the firmware's power query (0xd0), on channels 1, 6, 13, 36 and 100. Expected: no rate above the SK limit of that channel. Change the region to one with lower limits, and back: the values follow. **If the firmware does not answer the query,** show the effect instead: the level at which the computer receives the phone's probe requests on channel 1 drops by 8 to 12 dB when the limit goes from 10 to 0 dBm. If the computer's Wi-Fi cannot listen like that, or neither works, stop and report; do not go on to Task 4.
- [ ] **Step 5: Active scan.** Expected: at least as many networks as the passive scan, minus two.
- [ ] **Step 6: Commit.**

### Task 4: Connect (the gate)

**Files:** `wifi-join.sh`: julieff runs it on the computer, types name and password without echo; they go over USB into a file in the phone's RAM, never to the computer's disk. Needed once per boot of the test kernel.

- [ ] **Step 1: Extend `check-wifi.sh`** with `join` (associated and an address by DHCP within 20 s), `traffic` (100 pings to the router, at most 2 lost; 20 s of download and 20 s of upload over the local network, checksums equal), `rejoin` (off and on five times, connected within 15 s each time), `badpass` (a wrong password gives a failure within 30 s, then `join` works).
- [ ] **Step 2: Join a WPA2 network on 2.4 GHz, then on 5 GHz.** Expected: `join` passes on both.
- [ ] **Step 3: If it does not associate,** find out which step fails, with the firmware's own log (`fw_debug`) and mt76's trace: address and network set up, authentication sent, answer received, station added, keys set. Fix at that step, within mt76's command set.
- [ ] **Step 4: Gate.** If the firmware ignores or rejects the older set's network or station command, although the bytes match what mt76 sends to an MT7663: implement `mt6768_mcu_ops` with commands 0x11 (`CMD_BSS_ACTIVATE_CTRL`), 0x12 (`CMD_SET_BSS_INFO`) and 0x13 (`CMD_UPDATE_STA_RECORD`), written fresh from the layouts in `wsys_cmd_handler_fw.h` and `nic_cmd_event.h`, with a KUnit test of each structure's size and offsets. Keys stay as they are, unless the firmware removes them. **Tell julieff when this happens:** it is the largest possible addition to this plan. If that fails too, stop and report: the approach itself is then in question.
- [ ] **Step 5: `traffic`, `rejoin`, `badpass`.** Then WPA3, and WPA2/WPA3 mixed, if julieff's router offers them; otherwise record them as untested.
- [ ] **Step 6: Speed.** Local network, 5 GHz, same spot, three runs of 20 s each way: mt76 against the installed stack. **Pass:** at least 80 % of today's median. Below that, look at aggregation and the rate table first.
- [ ] **Step 7: Commit.**

### Task 5: Firmware scan, power saving, sleep and recovery

- [ ] **Step 1: Firmware scan and power saving.** `mt7615_firmware_offload()` becomes true for this chip, except where that means the unified command set: address filter, key renewal, waking by Wi-Fi, and the bus suspend command. Expected: `scan` passes, a scan while connected loses no more than 5 of 100 pings, and `iw` reports power save on. If the firmware's scan fails, keep the software scan and record it.
- [ ] **Step 2: Let the firmware sleep** (`pm.enable`; ownership goes back when idle). Expected: ownership returns within 1 s of the last packet; 100 pings 1 s apart, at most 2 lost; no "driver own failed".
- [ ] **Step 3: Sleep.** `mt6768.c` gets suspend and resume in the manner of `mt7615_pci_suspend`/`_resume`, without PCI and without the unified command. New check `suspend`: connected, 5 s asleep, then once 3 minutes: reconnected within 20 s of waking, chip not restarted, `hci0` still working. Also one sleep started one second after `join` begins.
- [ ] **Step 4: Recovery.** The chip driver's `failed` callback, and a command timeout, queue one work item: stop the queues, release all DMA buffers, function off and on, load the firmware, `ieee80211_restart_hw()`. Three failures within a minute: give up with an error, and leave Bluetooth alone. New checks: `fail` (debugfs `fail` during a download: connected again within 30 s; `hci0` back too), `mute` (silent chip: `wlan0` down returns within 15 s, up works afterwards), `unbind` (five times during a transfer and once during a scan, then `join`).
- [ ] **Step 5: Run everything on one boot:** `check-connsys-boot.sh`, `check-bluetooth.sh`, `check-wifi.sh`. Expected: three times PASS, and no `WARNING`, `BUG` or `Oops`. One extra kernel with `KASAN` and `PROVE_LOCKING` runs `fail`, `unbind` and `suspend` only.
- [ ] **Step 6: Commit** (scan and power saving; sleep; recovery).

### Task 6: Real use in Nura, with julieff

- [ ] **Step 1: Boot Nura from RAM with this kernel.** Add `MT76` settings and the regulatory database to `linux/connsys-nura.config`. The old Wi-Fi service fails and stays harmless. Set today's address with `ip link` before NetworkManager connects; compare with the installed stack by hash only, on the phone. Expected: NetworkManager joins the saved network by itself.
- [ ] **Step 2: Everyday use:** browse; Wi-Fi off and on in Phosh; walk out of range and back; join a second network if there is one.
- [ ] **Step 3: With Bluetooth audio.** Two minutes of the generated tune on the headphones: first idle, then with a download on 2.4 GHz, then on 5 GHz. Expected: no gaps julieff can hear on 5 GHz; on 2.4 GHz no worse than the installed stack with the same test. Record both speeds.
- [ ] **Step 4: Sleep** for 3 minutes, connected, with headphones. Expected: both come back.
- [ ] **Step 5: Battery,** unplugged, screen off, three pairs of runs shorter than a minute: Wi-Fi off, connected and idle, and the same on the installed stack. **More than 10 mA above today** means: find out why before stage 4, and report it.
- [ ] **Step 6: Write the results** into the spec: stage 3's status, the numbers, which command set was needed, what was not tested. Add to "Stage 4 must settle": who sets the address before NetworkManager starts, and where SK is set (`cfg80211` is built into the package's kernel, so a module option does not reach it).
- [ ] **Step 7: Final whole-branch review** by a fresh reviewer, fixes, then report to julieff. Next: stage 4, removing the Motorola stack.

## Phone boots needed

Five if all goes well: Task 2, Tasks 3 and 4 together, Task 5, its debug kernel, and Nura; plus ordinary restarts into the installed Nura for the comparisons in Tasks 4 and 6. Expect more: each fix to a built-in driver needs one, and Task 4 is where most of them will go.
