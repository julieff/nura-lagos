# Bluetooth on the Mainline Chip Driver: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `hci0` comes from the kernel, with no bridge program, and pairs, plays audio and survives suspend as well as today.

**Architecture:** The chip driver (`mtk-consys`) keeps sole ownership of the serial link and gains a small Bluetooth data path. It creates an auxiliary device; a new HCI driver in `drivers/bluetooth/` binds to that. The address stays a userspace setting, given through the standard Bluetooth management socket. Nura is tested by booting its own system with our kernel from RAM.

**Tech Stack:** Linux kernel C (auxiliary bus, serdev, Bluetooth HCI, `h4_recv_buf`, `btmtk`), KUnit, a small C program, systemd/udev, shell.

**Spec:** `docs/superpowers/specs/2026-12-26-mainline-wifi-bluetooth-design.md`, stage 2.

## Global Constraints

- Kernel work: branch `lagos-connsys-bt` from `lagos-connsys` in `linux-lagos/`. The package stays pinned to `a41abf341`; Nura on the phone keeps its current stack until stage 4.
- A test kernel contains no Motorola connectivity module.
- Test from RAM only (`fastboot boot`), after a full power-off. Give every fastboot call a timeout. Leave the phone in the test kernel. Do not leave it charging unattended.
- Kernel commits use `git -c user.name=julieff -c user.email=julieff@users.noreply.github.com` and end with `Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>`. Main-repo commits and any push need julieff's yes.
- Never print, log or commit Bluetooth addresses, device names, link keys or calibration data. No `btmon` captures in the repository.
- The Bluetooth address must be the same as today: `/etc/lagos-bt-addr` if present, else `02:` plus the first 10 hex digits of `sha256("lagos-bt-" + machine-id)`.
- Out of scope: call audio (SCO; it does not work today either), waking the phone from sleep by Bluetooth, GPS, FM, Wi-Fi.

## Review Focus

1. Wi-Fi is switched on or off while music plays: no data lost, no deadlock (Tasks 1 and 4).
2. The chip stops answering with Bluetooth up: `hci0` recovers without a reboot, and a stuck chip does not hang `bluetoothd` (Tasks 1 and 3).
3. Bluetooth is switched off, or the driver unbound, while data flows in both directions: no use after free (Tasks 2 and 3).
4. One HCI packet is spread over several STP frames, or several share one: all are delivered intact (Task 2).
5. The phone sleeps for minutes with Bluetooth on: it wakes, and Bluetooth works (Tasks 3 and 5).

## Decisions

- **Separate driver, not HCI code inside the chip driver.** The spec says "registered by the chip driver"; an auxiliary device keeps that, while Bluetooth code sits where mainline keeps it and can be unloaded alone.
- **`btmtkuart` is not extended.** It owns its serial port and sends plain frames; here the port is shared and frames are acknowledged. Only `btmtk_set_bdaddr` is reused.
- **One frame of the window is reserved for chip commands,** so Bluetooth data can never make one fail with `-EAGAIN`, which the driver treats as a dead chip.
- **The controller has no valid address** until userspace sets one (`HCI_QUIRK_INVALID_BDADDR`). BlueZ then never sees the chip's shared default address.
- **The chip is off while Bluetooth is off:** `open` switches the function on, `close` off.
- **No DMA yet.** Task 3 measures; DMA is added only if the numbers in Task 3 are missed, as its own plan.

## Files

| File | Responsibility |
|---|---|
| `include/linux/soc/mediatek/mtk-consys.h` | Extended API |
| `drivers/soc/mediatek/mtk-consys.{c,h}`, `mtk-consys-stp.{c,h}`, `-stp-test.c` | Data path, failure notice, auxiliary device |
| `drivers/bluetooth/btmtkconsys.c`, `Kconfig`, `Makefile` | HCI driver |
| `tools/connsys/lagos-btaddr.c` | Sets the address through the management socket; packaged in stage 4 |
| `tools/connsys/bt-loop-test.c` | Echoes data through the controller and measures it |
| `tools/dev/check-bluetooth.sh` | Phone test, in the style of `check-connsys-boot.sh` |
| `tools/dev/mkboot-nura.sh`, `linux/connsys-nura.config` | RAM image: installed Nura with our kernel |

---

### Task 1: Bluetooth data path in the chip driver

**Files:** modify `mtk-consys.{c,h}`, `mtk-consys-stp.{c,h}`, `mtk-consys-stp-test.c`, `include/linux/soc/mediatek/mtk-consys.h`.

**Interfaces, produces:**

```c
/*
 * Called from the moment a function is being switched on until
 * mtk_consys_func_off() returns. They must not call back into the chip driver.
 */
struct mtk_consys_ops {
	void (*failed)(void *priv);	/* the chip is gone; at most once per func_on */
	void (*bt_recv)(void *priv, const u8 *data, size_t len);
	void (*bt_tx_ready)(void *priv);	/* after an -EAGAIN */
};
int mtk_consys_func_on(struct mtk_consys *cs, enum mtk_consys_func func,
		       const struct mtk_consys_ops *ops, void *priv);
/* One STP payload, starting with the H4 type byte. May sleep briefly.
 * -EAGAIN: wait for bt_tx_ready(). -ENODEV: function off or chip gone. */
int mtk_consys_bt_send(struct mtk_consys *cs, const u8 *data, size_t len);

/* mtk-consys-stp.h */
unsigned int mtk_stp_room(const struct mtk_stp *stp);	/* frames that may still be sent */
```

- [ ] **Step 1: Failing KUnit tests.** `stp_room`: 7 after reset, 1 after six sends, 0 after seven, 7 again after all are acknowledged. Also the three gaps from the last review: `stp_lost_payload` (a frame missing 3 payload bytes, then the same frame resent: delivered exactly once), `stp_ack_never_sent` (an acknowledgement for an unused number leaves `mtk_stp_room` unchanged), `stp_header_too_long` (lengths 2049 and 4095 are skipped and the next good frame is delivered).
- [ ] **Step 2: Run** `kunit.sh`. Expected: does not build, `mtk_stp_room` is undeclared. With a stub returning 0: `stp_room` fails; the three gap tests may pass at once, and if so say that in the ledger.
- [ ] **Step 3: Implement `mtk_stp_room`.** Rerun. Expected: 15 of 15 pass.
- [ ] **Step 4: Implement the data path.**
  - `mtk_consys_bt_send` takes only `link_lock`, never `cs->lock`, so Bluetooth keeps running while a Wi-Fi command waits for its answer. It returns `-EAGAIN` when `mtk_stp_room() < 2`.
  - Frames of type `MTK_STP_BT` go to `bt_recv`; `bt_tx_ready` is called when room returns to 2 or more after an `-EAGAIN`.
  - The wake pulse is needed before a Bluetooth frame too, under the present rule (nothing in flight). Serialise pulses with a mutex of their own: setting RTS takes the tty's port mutex, so it must not happen under `link_lock`.
  - `failed` is called when the ack timer gives up and when `consys_stop()` runs with functions still on, except for the function whose own call caused the stop; that caller gets the error.
  - `mtk_consys_func_on` returns `-EBUSY` if the function is on with other ops. debugfs passes NULL ops.
  - Replace the deprecated `system_wq` with `system_percpu_wq`.
  - Add debugfs `fail` (write-only): marks the link failed as the ack timer would.
- [ ] **Step 5: Auxiliary device.** `mtk_consys_probe` adds an auxiliary device named `bt` (module name `mtk_consys`) whose parent is the chip; `mtk_consys_remove` deletes it first. `MTK_CONSYS` selects `AUXILIARY_BUS`. Export `struct mtk_consys *mtk_consys_from_aux(struct auxiliary_device *adev)`.
- [ ] **Step 6: Verify.** `work/consys-m.sh` passes; `CONNSYS=mainline tools/dev/build-kernel.sh` builds without warnings; checkpatch has nothing new.
- [ ] **Step 7: Commit** (framing with tests; data path; auxiliary device: three commits).

### Task 2: HCI driver

**Files:** create `drivers/bluetooth/btmtkconsys.c`; modify `drivers/bluetooth/{Kconfig,Makefile}`, `linux/connsys-mainline.config` (`CONFIG_BT_MTKCONSYS=y`).

**Interfaces:** consumes Task 1's API. Produces `hci0`, and `CONFIG_BT_MTKCONSYS` (tristate, `depends on MTK_CONSYS && BT_HCIUART`, `select BT_HCIUART_H4`, `select BT_MTK`, plus `BT_MTKUART`'s USB dependency line).

- [ ] **Step 1: Failing KUnit test** for `void btmtkconsys_fix_event(struct sk_buff *skb)`: in a Command Complete for opcode 0x1004, status 0, page 2, bits 0x05 of features byte 0 are cleared and every other byte is unchanged. Untouched: page 1, another opcode, status not 0, and an event cut short after the page byte.
- [ ] **Step 2: Run it.** Expected: does not build; then, with an empty function, the page 2 case fails.
- [ ] **Step 3: Implement the driver.**
  - `open`: `mtk_consys_func_on(MTK_CONSYS_BT)`. `close`: `func_off`, then stop the send work, drop the queue and the half-received packet, in that order.
  - `send`: put the type byte in front, queue, schedule a work item that calls `mtk_consys_bt_send`. On `-EAGAIN` the packet goes back to the head of the queue.
  - `bt_recv`: `h4_recv_buf` with ACL, SCO, event and ISO; an unknown type byte is logged once per open and counted in `stat.err_rx`.
  - `failed`, and `hdev->reset` (which the core calls after a command timeout): `hci_reset_dev()`, which makes the core close and open the device.
  - `set_bdaddr = btmtk_set_bdaddr`; quirks `INVALID_BDADDR` and `NON_PERSISTENT_SETUP`, because the chip forgets its address when switched off; `manufacturer = 70`; bus `HCI_UART`.
  - No mainline `tci_sleep` command: today's stack does not send it.
- [ ] **Step 4: Verify.** The KUnit test passes; the driver builds as `=y` and `=m`.
- [ ] **Step 5: Commit.**

### Task 3: Phone test without Nura

**Files:** create `tools/connsys/lagos-btaddr.c`, `tools/connsys/bt-loop-test.c`, `tools/dev/check-bluetooth.sh`; modify `tools/dev/build-initramfs.sh`, `check-initramfs.sh`, `build-connsys-helpers.sh`.

**Interfaces, produces:** `lagos-btaddr [-i index] [aa:bb:cc:dd:ee:ff]`: waits up to 20 s for the controller to be offered as unconfigured, sets the address with `MGMT_OP_SET_PUBLIC_ADDRESS`, waits until it is configured. Without an address it derives today's. Exit 0 also if the address is already set. It never prints the address. `bt-loop-test SECONDS`: see step 3.

- [ ] **Step 1: Check the derivation on the computer.** For a made-up machine id, `lagos-btaddr -n` (print only, for this test) equals the output of the shell lines in `aports/motorola-lagos-connsys/bt-bridge`.
- [ ] **Step 2: Write `check-bluetooth.sh`,** one function per line below; every probe that gets no answer is a failure:
  - `address`: `hci0` starts unconfigured with the chip off; after `lagos-btaddr 02:00:00:00:00:01` it is configured.
  - `scan`: `bt-scan-test 6` hears at least one report.
  - `cycles`: ten times down and up; each time the chip is off after down, and a scan works at the end.
  - `loop`: the numbers of step 3.
  - `wifi`: during `bt-loop-test`, Wi-Fi is switched on and off five times through debugfs: no loss, no kernel warning.
  - `fail`: with `hci0` up, write to debugfs `fail`: within 20 s `hci0` is up again by itself and scans.
  - `mute`: with `hci0` up and the chip muted, a down returns within 15 s; unmuted, an up works.
  - `unbind`: five times, unbind the chip driver during `bt-loop-test`, bind it, set the address, scan.
  - `suspend`: with `hci0` up: 5 s, then once 3 minutes; afterwards the same `hci0` scans and the chip was not restarted.
  - At the end: no `WARNING`, `BUG` or `Oops` in the kernel log.
- [ ] **Step 3: Write `bt-loop-test`.** Puts the controller in local loopback (`Write Loopback Mode`, 0x1802), sends numbered ACL packets of the size the controller allows and checks what returns. Prints kbit/s, lost, damaged. **Pass:** nothing lost or damaged, and at least 1000 kbit/s in both directions at once (about three times the best SBC stream); the port's overrun count (`oe` in `/proc/tty/driver/serial`) does not rise. If the controller refuses loopback, record that; the test then sends commands back to back (`Read BD_ADDR`) and checks only for loss, and Task 5's audio decides about speed.
- [ ] **Step 4: Run it on an image without Task 2's driver.** Expected: `address` fails because there is no `hci0`. This run needs no new phone boot: the current test kernel has none.
- [ ] **Step 5: Build, ask julieff for fastboot, run** `check-connsys-boot.sh` and `check-bluetooth.sh`. Expected: both pass. The run takes about 8 minutes, 3 of them asleep.
- [ ] **Step 6: Commit** kernel fixes. Main-repo files wait for julieff's yes.

### Task 4: Nura with our kernel, from RAM

**Files:** create `tools/dev/mkboot-nura.sh`, `linux/connsys-nura.config`; modify `tools/dev/variant.sh`.

- [ ] **Step 1: `linux/connsys-nura.config`:** `BT_RFCOMM`, `BT_BNEP`, `BT_HIDP` built in, since Nura has no modules for this kernel; and `EXTRA_FIRMWARE` with the five `mediatek/mt6768/` files, since Nura has them at another path. This image is for testing only.
- [ ] **Step 2: `mkboot-nura.sh`:** from the running RAM test kernel, copy the boot partition of the *installed* Nura (first partition inside `userdata`) to `work/`, read-only (`dd` from the phone, never a mount). Take its initramfs and command line, and pack them with our kernel and device tree. Fail if the partition label is not `pmOS_boot` or the command line lacks `pmos_root_uuid`.
- [ ] **Step 3: Boot it** (julieff: fastboot). Nura starts from the phone's storage as usual and writes its normal logs there; nothing is installed. Expected: SSH works, `uname -r` is our kernel, no Motorola module is loaded, `lagos-connsys.service` and `lagos-bluetooth.service` have failed and stay harmless, `hci0` is unconfigured.
- [ ] **Step 4: Set the address.** Copy `lagos-btaddr` to `/tmp`; julieff runs it there with `sudo`. Expected: Phosh shows Bluetooth. Compare the address with the one the installed stack uses by hash only, on the phone.

### Task 5: Real use, with julieff

- [ ] **Step 1: Pairing.** Headphones paired earlier reconnect without pairing again (same address and keys). Then one new pairing.
- [ ] **Step 2: Audio,** 10 minutes of music. Expected: no drop-outs julieff can hear; `oe` and STP resends (count them in debugfs `state`) do not grow; note the CPU use of the serial interrupt. During it, switch Wi-Fi's function on and off once through debugfs.
- [ ] **Step 3: Range of everyday events:** Bluetooth off and on in Phosh; headphones switched off and on; screen off for 5 minutes while playing.
- [ ] **Step 4: Suspend** for 3 minutes with headphones connected, then wake. Expected: Bluetooth works and the headphones reconnect, by themselves or on tapping them. Compare with the same test on the installed Nura.
- [ ] **Step 5: Battery.** Unplugged, screen off, Bluetooth on and idle: log the battery current on the phone for 10 minutes, here and on the installed Nura. Motorola's driver puts the idle chip to sleep with a command ours never sends, so ours may use more. **More than 10 mA extra** means: add that sleep command before stage 4, and report it.
- [ ] **Step 6: Write the results** into the spec: stage 2's status, the measured numbers, and whether DMA or the sleep command is needed.
- [ ] **Step 7: Final whole-branch review** by a fresh reviewer, fixes, then report to julieff. Next: the Wi-Fi plan. Packaging `lagos-btaddr` with a udev rule and service belongs to stage 4, together with removing the Motorola stack.

## Phone boots needed

Three if all goes well: Task 3, Task 4 (Nura on our kernel), and one ordinary restart into the installed Nura for the comparisons in Task 5. Each fix to a built-in driver may add one.
