# Lagos phase 5: charger and battery level

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans (the user's method so far) to implement this plan task by task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** Nura on lagos charges from USB within safe limits and reports battery level, current and charger state.

**Architecture:** Both drivers are already in the kernel tree (`sgm41542_charger.c`, `mt6358-gauge.c`); the work is device tree, configuration and at most a small charger patch. Read the hardware before writing to it. Iterate with a RAM kernel over U-Boot fastboot, then ship through our packages.

**Tech Stack:** as phase 4.

**Spec:** `docs/superpowers/specs/2026-12-19-nura-lagos-port-design.md`. Order chosen by the user on 2026-12-19: power, then screen, touch, GUI.

## Global Constraints

- eMMC writes: `boot_b` (`tools/flash-boot.sh`) and `userdata` (`tools/flash-userdata.sh`, ask first). Nothing else.
- The user runs every command that calls `sudo`, on the computer and on the phone.
- Nothing is published or pushed.
- No I2C register write before the chip at that address is identified.
- Charge limits for this phase, all below stock's: charge voltage at most **4.40 V** (stock 4.50), charge current at most **1.0 A** (stock 2.4), input current **500 mA** (stock's limit for a computer's USB port).
- Gauge shunt is **5000 µΩ** (stock `R_FG_VALUE = 5`), not merlin's 10000.
- A kernel with the charger driver is not left charging unattended until the temperature item below is closed.

## Known from the stock device tree (`work/stock/`)

| Item | Value |
|---|---|
| Charger | SGM41512SD at **0x1a** on the `i2c7` pins (Task 1; the device tree's 0x6b entry is not fitted). IRQ GPIO20, enable GPIO166 per the 0x6b entry, unconfirmed |
| Also listed on `i2c7` | husb320 0x21, aw35616 0x60 (alternatives; not all fitted) |
| Battery | about 5280 mAh; OCV table `battery0_profile_t2` (25 °C) in `dtbo_b` |
| Stock JEITA | 4.50 V from 15 to 45 °C, 4.20 V outside it, 4.04 V below 0 °C; stops below 0 and above 60 °C |

## Review Focus

- Battery hot or cold: the mainline driver switches the charger's JEITA protection **off** and has no software replacement. Expected: charging is reduced or stopped, or the limitation is stated to the user.
- The chip is not register-compatible (SC89602D): the driver only warns on an ID mismatch and would write anyway. Expected: identified first, never bound blind.
- Battery description missing or wrong: the driver falls back to its own defaults (2.04 A). Expected: a check fails on any limit above the constraints.
- Kernel without these drivers booted later, or a reboot: the charger keeps the last limits written. Expected: they are within the constraints.
- Low battery at power-on: U-Boot and Linux still start, and the phone does not drain while plugged in under idle load.

---

### Task 1: Hands-free debug loop, and identify the charger (reads only)

**Files:** Modify `linux/lagos.config` (I2C, `I2C_CHARDEV`); `work/linux` DTS (`&i2c7` with `i2c7_pins`, no child nodes); create `tools/check-power.sh`.

**Produces:** `tools/check-power.sh chip|gauge|charger`, run against the RAM kernel through `tools/phone-sh.py`.

- [ ] **Step 1:** The user puts the phone in fastboot once (`sudo reboot` on the phone, hold volume up). Then `tools/flash-boot.sh work/known-good/uboot-boot-phase2.img`: that U-Boot stays in fastboot, so test kernels need no buttons. Nura does not start until Task 4 restores the current U-Boot.
- [ ] **Step 2:** Confirm in stock's pinctrl that GPIO175/176 are `i2c7`. Write `check-power.sh chip`: the bus exists and 0x6b answers. Run it on the current kernel. Expected: FAIL, no bus.
- [ ] **Step 3:** Enable `i2c7`, build, RAM boot (`build-kernel.sh`, `mkboot-linux.sh`, `boot-linux.sh`). Expected: `check-power.sh chip` passes.
- [ ] **Step 4:** With `i2cdetect -r`, `i2cget`, `i2cdump` only: record which `i2c7` addresses answer, register 0x0b (part number), 0x08 (USB and charge status), and the charge voltage, current, input limit, watchdog and JEITA settings the bootloader left. Ledger whether it is charging now.
- [ ] **Step 5:** Rule: ID matches SGM41542 → use the driver as is; differs → compare the SC89602D registers with stock's module and patch the driver, or stop and report. Commit.

### Task 2: Battery description and gauge (measures only)

**Files:** `work/linux` DTS (`battery` as `simple-battery`, `&mt6358gauge`, thermistor if stock's channel is found); `linux/lagos.config` (`BATTERY_MT6358`, the auxadc it needs).

**Consumes:** the debug loop of Task 1.

- [ ] **Step 1:** `check-power.sh gauge`: `/sys/class/power_supply` has a battery with voltage 3.0–4.55 V, capacity 0–100, and, if a thermistor is wired, temperature 5–50 °C. Expected: FAIL.
- [ ] **Step 2:** Fill the battery node from stock: capacity and OCV table from `battery0_profile_t2`, limits from Global Constraints. Shunt 5000; settle `car-tune-value` from how `mt6358-gauge.c` applies it and stock's `CAR_TUNE_VALUE = 100`.
- [ ] **Step 3:** Find the battery thermistor channel in the stock tree. Without one, ledger that temperature is unreadable.
- [ ] **Step 4:** Build, RAM boot. Expected: `check-power.sh gauge` passes; the voltage agrees with the charger's and with the OCV curve within reason. Commit.

### Task 3: Charger

**Files:** `work/linux` DTS (charger node, `charger_pins` with GPIO166 output-low, `monitored-battery`); `linux/lagos.config` (`CHARGER_SGM41542`, `REGULATOR`); possibly a driver patch.

- [ ] **Step 1:** `check-power.sh charger`: the charger supply is online; its registers read back within Global Constraints; gauge current is positive (charging) or the battery is full. Expected: FAIL.
- [ ] **Step 2:** Temperature protection: if Task 1 shows the chip reading a plausible NTC, patch the driver to leave JEITA on; otherwise ledger it as an open safety item and tell the user.
- [ ] **Step 3:** Build, RAM boot. Expected: the check passes.
- [ ] **Step 4:** The user unplugs for a minute. A log written on the phone shows current turning negative, then positive again after replugging. Commit.

### Task 4: Ship it

**Files:** `aports/linux-julieff-lagos/` (new patch, `pkgrel`, config, checksums); `tools/check-nura.sh`; `docs/recovery.md`.

- [ ] **Step 1:** `check-nura.sh` asserts the battery and charger supplies exist and charge voltage is at most 4.40 V. Run against the installed system. Expected: FAIL.
- [ ] **Step 2:** Export the kernel commits as patches (noreply `From:`), regenerate the config, `check-aports.sh` passes.
- [ ] **Step 3:** The user runs `tools/nura-build.sh`. This is also the first build of the renamed packages.
- [ ] **Step 4:** Restore the current U-Boot (`tools/flash-boot.sh work/uboot-boot.img`), then, **after asking**, `tools/flash-userdata.sh`. Expected: `check-nura.sh` passes.
- [ ] **Step 5:** Record in `docs/recovery.md` what charges, what the limits are, and the debug loop with the fastboot U-Boot. Commit.

**Done when:** installed Nura shows a believable battery percentage, charges from the computer within the limits, and the temperature question is closed or stated.

## Not in this phase

Type-C and USB power delivery, fast charging, OTG, suspend, a low-battery shutdown, screen, touch.
