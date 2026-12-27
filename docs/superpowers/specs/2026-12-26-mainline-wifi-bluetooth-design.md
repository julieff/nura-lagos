# Mainline-style Wi-Fi and Bluetooth for lagos

Status: approach and stages approved 2026-12-26. Stages 1, 1b, 2 and 3 are
done (battery and the comparison with the old stack were left out); stage 4 is not planned yet.

## Intent

Wi-Fi and Bluetooth work today through Motorola's drivers plus userspace programs that
boot the chip. Replace that with drivers shaped like the ones in mainline Linux: the
kernel powers the chip, loads its firmware and offers `hci0` and `wlan0` itself.

I take the goal to be a clean, maintainable port, not immediate upstream submission.

## Goals

- No userspace program or service takes part in starting the chip.
- Scanning, connecting, browsing and Bluetooth audio work as well as they do now.
- Wi-Fi and Bluetooth addresses stay the same as today; the Slovak (SK) radio rules stay.
- Hardware is described with ordinary bindings: regulators, resets, pinctrl, syscon,
  power domain, reserved memory.

## Non-goals

- GPS and FM.
- Firmware core dumps, Motorola's debug interfaces, Android's factory-test commands.
- Submitting anything to postmarketOS/Nura.

## Constraints

- The Motorola stack stays in the package until the new one does everything above.
- The two stacks drive the same hardware, so a test image contains only one of them.
- Every stage is tested from RAM before anything is packaged.
- Calibration and other phone-unique data stay out of the repositories and logs.

## Approaches

1. **Mainline drivers plus one small new one (chosen).** Reuse mt76 and mainline's
   MediaTek Bluetooth code; write only the chip driver. Least code to own. Depends on
   the phone's Wi-Fi firmware understanding mt76's commands.
2. **Clean up Motorola's drivers and move the boot steps into the kernel.** Safest
   functionally, but keeps a very large vendor Wi-Fi driver and is not mainline-like.
3. **Write a new Wi-Fi driver.** Full control, by far the most work, and duplicates mt76.

## What the working stack does

Read from `platform/mt6768.c`, `mtk_wcn_consys_hw.c` and `wmt_ic_soc.c`:

1. VCN18 and VCN33 on; pins to the radio chip switched to their function; 150 us wait.
   VCN28 on too: the chip's ROM reads the radio's fuses through it, and it goes off
   again after calibration.
2. Hold the chip's processor in reset (watchdog block 0x18, bit 12), then turn on the
   CONN power domain.
3. Poll the version register until it reads 0x10020501. Copy the BT, Wi-Fi and MCU RAM
   images, minus their 48-byte headers, into reserved memory.
4. Set clock-stable times, EMI control, restore flag and PLL value; release the reset;
   poll 0x18002600 for 0x1d1e.
5. Over the serial link: download the MCU patch, reset, negotiate full STP mode, set the
   chip id, query the radio chip, send the LTE-coexistence flag and the Bluetooth power
   reference, run RF calibration, send the coexistence tuning. (The clock-type and
   antenna-mode commands exist in the source but are never sent on this chip.)
6. Bluetooth and Wi-Fi are then each switched on by a command over that same link.

## Design

### Chip driver (`mt6768-consys`)

A serdev driver bound to a child node of the BTIF serial port. It is the only owner of
the link, because power-on, calibration, Bluetooth data and the Wi-Fi switch all use it.

- Performs the sequence above with regulator, reset, pinctrl, syscon and runtime-PM calls.
- Loads its files with `request_firmware`.
- Carries STP framing with acknowledgements, sequence numbers and checksums. Mainline's
  `btmtkuart` has the framing but not this chip's full mode, which is negotiated in step 5.
- Reference-counts its two users: first user powers the chip on, last one powers it off.

BTIF itself uses mainline's `mediatek,mtk-btif` support in the 8250 driver, without DMA.

### Bluetooth

Registered by the chip driver as an ordinary HCI device, sharing `btmtk` helpers where
they fit. Address set with the vendor command. The controller claims Sync Train support
but rejects the command, so those feature bits are masked.

### Wi-Fi

A new chip variant in mt76's mt7615 driver, alongside `mt7622-wmac`, using the connac
register map already used for MT7663 where it matches. It finds the chip driver through a
phandle and calls a small exported on/off pair. That was chosen over modelling the switch
as a power domain because the switch needs the serial link, which is itself suspended
during system sleep.

### Addresses and radio rules

Today both addresses are derived from the machine id in userspace, with override files.
The kernel must not read those, so the last step stays outside it and uses standard
interfaces only (NetworkManager/`ip link` and the Bluetooth management interface). This
is configuration, not chip start-up. SK stays a cfg80211 regulatory setting.

## Stages and exit tests

| Stage | Done when |
|---|---|
| 1. Chip driver | Chip boots from RAM image with no helper program; version, patch, STP mode and calibration all acknowledged; off/on repeats 10 times |
| 1b. Wi-Fi command check | mt76 loads the RAM firmware and gets a valid answer to a capability query |
| 2. Bluetooth | `hci0` appears, pairs, plays audio, survives suspend |
| 3. Wi-Fi | Scan, connect, browse, reconnect, suspend, and coexist with Bluetooth audio |
| 4. Clean-up | Motorola modules, helpers and services removed; package builds; checks pass |

## Risks

- **Wi-Fi firmware may not speak mt76's command set.** Tested in stage 1b on 2026-12-26:
  **it does**, in four runs out of four, with mt76's mt7663 code and its older ("legacy")
  command format. Scanning and connecting are still untested.
  - (a) Ownership: accepted at 0x7000. The PCIe doorbell is not needed.
  - (b) Download: three regions sent by DMA and acknowledged. Two regions (flag 0x80,
    addresses 0xf0177000 and 0xf01fe000) are copied into the chip's shared memory instead.
  - (c) Ready: bits 1 and 2 of 0xc1140, at once. mt76 checks bit 2 of the same register.
  - (d) Capability query: 436 bytes, 18 elements, nothing left over. It reports 802.11n/ac,
    2.4 and 5 GHz, one antenna, 80 MHz, one radio. The address in it is empty, so the
    driver must take the address from elsewhere.
- **Register differences** found or still open:
  - The chip id register reads 0x6632, revision 0x8a00, not 0x6768. Set the id from the
    device tree match.
  - The `wifi` node covers registers the chip driver has claimed (0x18002000), so it cannot
    claim the whole range. Splitting it does not work: the Wi-Fi driver also needs
    0x180c1140, in another range the chip driver uses. The chip driver must share its
    registers instead of claiming them.
  - The firmware's DMA reached ordinary memory in both directions. Motorola keeps all
    buffers in the reserved region; heavy traffic is untested without it.
  - The PCIe remap register and the PHY block at 0x10000 are still unverified.
- **Interrupt-driven serial may be too slow or drop data** under Bluetooth audio. Then
  add DMA to the port.
- **Regressions in sleep.** Compare suspend results with the current stack.

## Stage 2 results (2026-12-26)

Bluetooth works through the kernel's own driver (`btmtkconsys`), in the test image and in
the installed Nura with this kernel booted from RAM. Phone tests on kernel `bf5b8f6869d4`,
Nura on `21bb74eb9f3e`, one fix earlier.

- `tools/dev/check-bluetooth.sh` passes: address, scan, ten times off and on, chip failure,
  silent chip, unbinding during a transfer, 5 s and 3 minutes asleep without a chip restart.
- Loopback: 6.6 Mbit/s in both directions at once, nothing lost or damaged, also while
  Wi-Fi is switched on and off. The port lost no byte. **DMA is not needed.**
- In Nura: headphones paired with the old stack reconnected with the same address and keys.
  Two minutes of audio (SBC XQ, 552 kbit/s) without a gap; no overrun, no resend; about 280
  serial interrupts per second. They came back after a minute asleep.
- Idle Bluetooth costs about 6 mA more than Bluetooth off (three pairs of 22 s, uncertain by
  several mA). **No sleep command for now.** Compare with Motorola's stack in stage 4.
- Not tested: pairing a new device; longer listening; reconnecting after switching Bluetooth
  off and on, compared with the old stack (here it needed a tap).

**Stage 4 must settle:** if the chip does not start when the driver first finds it, or right
after the address is set, the Bluetooth core never offers `hci0` again until the driver is
bound anew. A driver built into the kernel looks for the firmware before the root filesystem
is there, so build it as a module or put the firmware into the initramfs, and let the address
service bind the driver again if no controller appears. The test images hide this.

## Stage 3 results (2026-12-27)

Wi-Fi works through mainline's mt76 (`mt6768-wmac`, treated as an MT7663), in the test image
and in the installed Nura with this kernel booted from RAM. Phone tests on `854653e6dcd0`.

- `tools/dev/check-wifi.sh` passes in all parts: SK power limits read back from the firmware,
  scanning, connecting on both bands, wrong password, traffic with matching checksums, power
  save (95 % of idle time asleep), sleep of 5 s and 3 minutes, chip failure, stalled and silent
  firmware, giving up after three failures, unbinding during a transfer and a scan. After a
  failure Wi-Fi is back in 3 to 7 s, with Bluetooth on.
- A kernel with memory and lock checking (KASAN, PROVE_LOCKING) reports nothing in the
  failure, unbinding and sleep checks.
- In Nura: joins the saved network by itself with the usual address; websites; off and on;
  230 to 253 Mbit/s down, 136 to 226 up at 5 GHz. Back 3.6 s after 3 minutes asleep, headphones
  too. Headphones play without a gap during a download at 5 GHz (205 Mbit/s) and at 2.4 GHz
  (31 Mbit/s).
- **Commands:** mt76's older set is not enough. This firmware needs Motorola's layouts for the
  interface, network and station records (0x11 to 0x14) and for the power limits (0x49). It
  chooses the rates and runs the aggregation sessions itself. LDPC is off: frames were lost with it.
- **Not measured, left out by decision:** battery use, and speed and 2.4 GHz with Bluetooth
  against Motorola's stack. So "at least 80 % of today's speed" and "at most 10 mA more" are
  **not shown**.
- Not tested: WPA3 (the network here is WPA2), a second network, walking out of range and back.
- One kernel warning in the first half second of each start, before any of these drivers; its
  text is not known yet.

**Stage 4 must settle, for Wi-Fi:** who sets the address before NetworkManager starts, and where
SK is set. `cfg80211` is built into the package's kernel, so a module option does not reach it.
The region then follows the router (here DE, with the same limits). In the test, a script loaded
the driver, checked the limits and set the address before NetworkManager got `wlan0`; loading at
boot has not been tested.

## Left to the builder

File split, names, binding details, STP window and timeouts, and how firmware crashes are
recovered, provided a crash never needs a reboot to clear.
