# Screen Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** Nura drives the panel itself: picture, brightness, screen off and on.

**Architecture:** A DRM panel driver with the values of the stock module, behind the MT6768 display pipeline already in the kernel tree (`mt6768.dtsi`, `dsi0` disabled). Brightness is a DCS command to the panel. Everything is proven on a kernel run from RAM before it is packaged.

**Tech Stack:** Linux DRM panel + mediatek-drm, device tree, `i2c-gpio`, bash checks.

**Spec:** `docs/superpowers/specs/2026-12-19-nura-lagos-port-design.md` (phase 5, screen part)

## Global Constraints

- eMMC writes: `boot_b` (`tools/flash-boot.sh`) and `userdata` (ask first). Tell the user before each `boot_b` swap; restore `work/uboot-boot.img` afterwards.
- The user runs every command that calls `sudo`. Nothing is published or pushed.
- No I2C write before the chip at that address is identified. Leave `strobe@63` alone.
- Panel commands, packet types (generic or DCS) and delays are exactly the stock module's.
- Bias registers 0x00 and 0x01 end at 0x14, stock's value.
- Maximum brightness 1555: stock's limit outside its sunlight boost, which this phase leaves out.

## From the stock module (`work/stock/`, `work/stock/panel-csot-init.txt`)

| Item | Value |
|---|---|
| Link | 4 lanes, RGB888, video mode with sync pulses |
| Mode (ship this one) | 186919 kHz; h 720/748/752/780; v 1640/3968/3970/3994 (60 Hz). 90 and 120 Hz differ only in front porch |
| Size | 70 x 160 mm |
| Reset | GPIO45; before init: high 5 ms, low 5, high 5, low 5, high 10 |
| Touch reset | GPIO23; stock toggles it around power-on. Left as the bootloader set it |
| Bias | enables GPIO169 (+) then GPIO165 (-); 0x3e on i2c0 gets 0x00=0x14, 0x01=0x14 |
| Power on | 10 ms, reset low 5 ms, + enable, reg 0, 2 ms, reg 1, 5 ms, - enable, 10 ms, init (82 writes, 100 ms after 0x11, 40 ms after 0x29) |
| Power off | brightness 0, 0x28, 1 ms, 0x10, 60 ms, - off, 3 ms, + off |
| Brightness | `0x51`, high nibble then low byte of a 12-bit value |
| Panel ID | read 0x04, 3 bytes; second byte 0x80 |

## Review Focus

- Another of the three stock panels (TXD, TM) fitted: the driver must not send this sequence blindly; record the ID and refuse a mismatch.
- The display driver fails: USB login still works and the failure is in `dmesg`.
- Off and on repeatedly: the picture comes back every time.
- First light: brightness is not left at 0 by the init sequence.
- simple-framebuffer hand-over: one screen device, and the console moves to it.

---

### Task 1: The bias chip and the panel, read only

**Files:** Create `tools/check-display.sh`; modify `work/linux/.../mt6768-motorola-lagos.dts`.

- [ ] Confirm the i2c0 pins (expected GPIO83 SCL, 82 SDA) from `/sys/kernel/debug/pinctrl` on the RAM kernel.
- [ ] Write `tools/check-display.sh bias` (bus found by node; 0x3e answers; prints 0x00, 0x01, 0x03). Run: FAIL, no bus.
- [ ] Add the `i2c-gpio` node. Run: PASS. Record what the bootloader left.
- [ ] Commit.

### Task 2: Panel driver and first light

**Files:** Create `drivers/gpu/drm/panel/panel-csot-nt36528a.c` (+Kconfig, Makefile); modify the lagos DTS, `linux/lagos.config`, `tools/check-display.sh`.

**Produces:** compatible `"csot,nt36528a-lagos"`; a backlight device with `max_brightness` 1555, default 484.

- [ ] Write `check-display.sh panel`: DSI connector connected and enabled at 720x1640; one DRM card; no DSI timeout in `dmesg`; ID read logged with second byte 0x80; brightness 1..1555. Run: FAIL.
- [ ] Write the driver (init in `prepare`, low-power mode, `prepare_prev_first`), enable `dsi0` and `mipi_tx0`, keep the framebuffer node until the new card takes over.
- [ ] RAM boot. Run: PASS. The user confirms a colour pattern and straight text. Debug with `dmesg` over USB if dark.
- [ ] Commit.

### Task 3: Brightness, off and on

- [ ] Write `check-display.sh cycle`: set 100 and 1555 and read back; blank and unblank twice; panel check still passes; bias registers still as required. Run it.
- [ ] The user confirms dim/bright and that the picture returns.
- [ ] If the bias registers revert after a power cycle, use `ti,tps65132` regulators; if they survive, fixed regulators stay.
- [ ] Commit.

### Task 4: Install

- [ ] `check-nura.sh` asserts the panel's card and backlight (FAIL on the installed system).
- [ ] Export patches, `pkgrel=3`, `check-aports.sh`. The user runs `tools/nura-build.sh`, then `apk add` of the package on the phone, as for r2.
- [ ] `check-nura.sh` passes; record in `docs/recovery.md`; commit.

**Not in this phase:** touch, graphical interface, 90/120 Hz, sunlight boost, GPU.
