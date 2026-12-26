# Connectivity Chip Driver and Wi-Fi Command Check Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The kernel boots the MT6768 connectivity chip with no userspace help, and we learn whether its Wi-Fi firmware answers mt76's commands.

**Architecture:** A serdev driver on the BTIF port owns the chip: power, firmware, STP framing and the function switch. Framing is a hardware-free file with KUnit tests. mt76 gets a minimal lagos variant that uses the driver's exported Wi-Fi switch, only far enough to ask one question.

**Tech Stack:** Linux kernel C (serdev, regulator, reset, pinctrl, syscon, genpd, request_firmware), KUnit, mt76/mt7615, device tree.

**Spec:** `docs/superpowers/specs/2026-12-26-mainline-wifi-bluetooth-design.md`

This plan covers stages 1 and 1b. Bluetooth, Wi-Fi and clean-up get their own plans, because stage 1b decides what the Wi-Fi one contains.

## Global Constraints

- Kernel work happens in `linux-lagos/` on a new branch `lagos-connsys` from `lagos`. The kernel package stays pinned to `a41abf341`, so the shipped Wi-Fi/Bluetooth is untouched.
- A test image contains no Motorola connectivity module.
- Test from RAM only (`fastboot boot`), after a full power-off. Give every fastboot call a timeout. Leave the phone in the test kernel.
- Kernel commits use `git -c user.name=julieff -c user.email=julieff@users.noreply.github.com` and end with `Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>`. Main-repo commits and any push need julieff's yes.
- Never log or commit addresses, calibration data, SSIDs or passwords.
- GPS and FM stay out.
- All multi-byte protocol fields are little-endian unless stated.

## Review Focus

1. A firmware file is missing or shorter than its header: power-on fails with a clear message, everything is switched off again, no hang (Task 3).
2. The chip stops answering mid-command: the caller gets `-ETIMEDOUT` in bounded time and the next power-on starts clean (Task 4).
3. Serial bytes arrive split, merged or corrupted: frames are reassembled, bad ones dropped, sync regained (Task 1).
4. Bluetooth and Wi-Fi switch on or off at the same moment: one power-on, and power-off only after the last user (Task 4).
5. The phone suspends with the chip off or on: it resumes and the chip still answers (Task 4).

## Files

| File | Responsibility |
|---|---|
| `drivers/soc/mediatek/mtk-consys-stp.{c,h}` | STP framing, sequence numbers, window, retransmit decisions. No I/O. |
| `drivers/soc/mediatek/mtk-consys-stp-test.c` | KUnit tests for it |
| `drivers/soc/mediatek/mtk-consys-hw.c` | Rails, pins, reset, power domain, registers, RAM images |
| `drivers/soc/mediatek/mtk-consys.c` | serdev glue, WMT commands, boot order, reference counts, exported API |
| `drivers/soc/mediatek/mtk-consys.h` | Shared private structure |
| `include/linux/soc/mediatek/mtk-consys.h` | API for the Bluetooth and Wi-Fi drivers |
| `Documentation/devicetree/bindings/soc/mediatek/mediatek,mt6768-connectivity.yaml` | Binding |
| `arch/arm64/boot/dts/mediatek/mt6768.dtsi`, `mt6768-motorola-lagos.dts` | Nodes |
| `drivers/net/wireless/mediatek/mt76/mt7615/` | Stage 1b variant |

---

### Task 1: STP framing with tests

**Files:** Create `mtk-consys-stp.c`, `mtk-consys-stp.h`, `mtk-consys-stp-test.c`, `drivers/soc/mediatek/.kunitconfig`; modify `drivers/soc/mediatek/{Kconfig,Makefile}` (`MTK_CONSYS`, `MTK_CONSYS_KUNIT_TEST`).

**Interfaces — produces:**

```c
enum mtk_stp_type { MTK_STP_BT = 0, MTK_STP_WMT = 4 };
#define MTK_STP_WINDOW 7
#define MTK_STP_TIMEOUT_MS 180
#define MTK_STP_RETRIES 10
#define MTK_STP_MAX_PAYLOAD 2048

struct mtk_stp_ops {
	void (*xmit)(void *priv, const u8 *data, size_t len);
	void (*recv)(void *priv, u8 type, const u8 *data, size_t len);
};
void mtk_stp_init(struct mtk_stp *stp, const struct mtk_stp_ops *ops, void *priv);
void mtk_stp_reset(struct mtk_stp *stp);
int  mtk_stp_send(struct mtk_stp *stp, u8 type, const u8 *data, size_t len); /* -EAGAIN: window full; -EMSGSIZE */
void mtk_stp_rx(struct mtk_stp *stp, const u8 *data, size_t len);
int  mtk_stp_timeout(struct mtk_stp *stp); /* resend all unacked; -EIO after MTK_STP_RETRIES */
bool mtk_stp_pending(const struct mtk_stp *stp);
```

The caller serialises calls; the file takes no locks.

Frame: byte 0 `0x80 | seq << 3 | ack`; byte 1 `type << 4 | len[11:8]`; byte 2 `len[7:0]`; byte 3 is the low byte of the sum of bytes 0–2; payload; CRC of the payload, low byte first, from the kernel's `crc16(0, …)`. A pure acknowledgement is a header with length 0 and no CRC; its seq field is 0 and is ignored. `ack` is the last sequence number received. Start values: tx seq 0, last received 7, last acknowledged 7, expected 0. Sequence numbers are modulo 8. No `55 55` delimiter.

- [ ] **Step 1: Write the failing tests** with fake `xmit`/`recv` that record bytes:
  - `stp_first_frame`: sending `01 04 01 00 04` as WMT produces header `87 40 05 cc`, the payload, then its crc16.
  - `stp_ack_on_receive`: receiving a valid frame with seq 0 delivers the payload once and transmits `80 00 00 80`.
  - `stp_window`: seven sends succeed, the eighth returns `-EAGAIN`; an ack for seq 2 allows exactly three more.
  - `stp_split_and_merged`: the same two frames fed one byte at a time, and in one buffer, each give two deliveries.
  - `stp_bad_header_resync`: junk plus a header with a wrong checksum, then a good frame: one delivery.
  - `stp_bad_crc`: not delivered and not acknowledged as new; a good repeat is delivered.
  - `stp_duplicate`: a repeated seq is delivered once and the previous ack is sent again.
  - `stp_retransmit`: timeout resends all unacked frames in order; the eleventh timeout in a row returns `-EIO`; an ack resets the count.
  - `stp_oversize`: 2049 bytes returns `-EMSGSIZE`.
- [ ] **Step 2: Run** `tools/in-docker.sh bash -c 'cd linux-lagos && ./tools/testing/kunit/kunit.py run --build_dir=/src/work/kunit --kunitconfig=drivers/soc/mediatek'` from the main repo. Expected: build failure, functions undefined. If the container lacks a tool kunit needs, run it on the host instead. `MTK_CONSYS_KUNIT_TEST` must build under UML, so it may depend only on `KUNIT` and select `CRC16`.
- [ ] **Step 3: Implement** `mtk-consys-stp.c`.
- [ ] **Step 4: Run again.** Expected: 9 tests pass.
- [ ] **Step 5: Commit** `soc: mediatek: add STP framing for the MT6768 connectivity chip`.

### Task 2: Binding and device tree

**Files:** the binding, `mt6768.dtsi`, `mt6768-motorola-lagos.dts`; modify `tools/dev/check-kernel.sh`, `tools/dev/build-initramfs.sh` in the main repo.

**Interfaces — produces** these nodes for Task 3:

- `btif`: `compatible = "mediatek,mt6768-btif", "mediatek,mtk-btif"`, first reg only, SPI 133 level-low, `reg-shift = <2>`, `reg-io-width = <4>`, clocks `CLK_INFRA_BTIF` as `"main"`. Add the compatible to the 8250 binding.
- Child `connectivity`: `compatible = "mediatek,mt6768-connectivity"`; `mediatek,consys = <&consys>`; `mediatek,infracfg = <&infracfg_ao>`; `resets = <&watchdog MT6768_TOPRGU_CONN_MCU_RST>`; `power-domains = <&spm MT6768_POWER_DOMAIN_CONN>`; `interrupts` SPI 284 level-low; `vcn18-supply`, `vcn28-supply`, `vcn33-supply`; `memory-region = <&consys_mem>`; `pinctrl-names = "default", "sleep"`.
- `consys` becomes a register-only node, `"mediatek,mt6768-consys"`, with `reg-names` `mcu` (0x18002000), `hif` (0x18007000), `misc-off` (0x180b1000), `afe` (0x180b3000), `misc-on` (0x180c1000). No interrupts, no power domain.
- Pins GPIO113–121 function 1 in `default`, function 0 in `sleep`. Drive strengths must reproduce register 0x10002c00 `(old & 0xf81c0fff) | 0x01209000`; take the field layout from `pinctrl-mt6768.c`.

`wifi` is disabled until Task 5. `pmic_consys` and the old consys properties go away.

- [ ] **Step 1: Make the checks fail first.** `check-kernel.sh`: with `CONNSYS=mainline`, require the `mediatek,mt6768-connectivity` child under the BTIF node, `CONFIG_MTK_CONSYS=y`, and no `mediatek,btif` compatible. `build-initramfs.sh`: with `CONNSYS=mainline`, copy no `*.ko` and no `work/connsys/bin`. Run `CONNSYS=mainline tools/dev/check-kernel.sh`; expected: FAIL.
- [ ] **Step 2: Write** the binding and nodes; set `CONFIG_MTK_CONSYS=y` through a new fragment `linux/connsys-mainline.config`, merged by `build-kernel.sh` only with `CONNSYS=mainline` and built into `work/build-connsys`, so the existing build directory keeps matching the packaged kernel.
- [ ] **Step 3: Verify.** `make dt_binding_check` and `dtbs_check` limited with `DT_SCHEMA_FILES` to the new binding report nothing new; the kernel builds; the check passes; and without `CONNSYS`, all three existing checks still pass.
- [ ] **Step 4: Commit** the kernel part: `arm64: dts: mediatek: mt6768: describe the connectivity chip`.

### Task 3: Power, registers and RAM images

**Files:** Create `mtk-consys-hw.c`, `mtk-consys.h`, a probe-only `mtk-consys.c`.

**Interfaces — produces:**

```c
int  mtk_consys_hw_probe(struct mtk_consys *cs);
int  mtk_consys_hw_on(struct mtk_consys *cs);   /* chip's own ROM running, RAM images in place */
void mtk_consys_hw_off(struct mtk_consys *cs);  /* safe after a partial hw_on */
```

serdev attaches the power domain switched on before probe, while the chip's processor is not yet held in reset. `mtk_consys_hw_probe` therefore asserts the reset and lets the domain go off, so each `hw_on` starts from a known state.

`hw_on` order, every failure unwinding what came before it:

1. vcn18 1.8 V on, vcn33 3.3 V on, pins `default`, wait 150 us. The working driver also writes the PMIC "OP_EN" set registers 0x1c5c and 0x1d20 and switches vcn28 out of hardware control (0x1d8a and 0x1d90, bit 1 cleared). Read the four back in the first test; if the regulator driver already leaves them so, write nothing, otherwise fix it in the regulator driver.
2. Assert the reset; `pm_runtime_resume_and_get`; wait 10 us.
3. infracfg 0x380 bits 11:0 = memory base >> 24; 0x388 bits 27:16 = 0x10.
4. Up to 10 polls, 20 ms apart, for `misc-off` + 0x10 = 0x10020501.
5. Copy `mediatek/mt6768/soc1_0_ram_{bt,wifi,mcu}_1a_1_hdr.bin`, without the 48-byte header, to memory offset `le32(header + 0x18) & 0xffff00`. Reject a file of 48 bytes or less, or one that would end beyond the region.
6. `misc-on` + 0x200: low 16 bits = 0x708. `misc-on` + 0x204: `(old & 0xffff00fe) | 0x600`. `mcu` + 0x150: clear bit 21. `misc-on` + 0x600: set bit 23. `afe` + 0x34: `(old & 0xffe7ffff) | 0x80000`.
7. Release the reset; poll `mcu` + 0x600 for 0x1d1e, up to 10 times, 20 ms apart; then wait 20 ms. The working driver carries on if this times out; here it is an error.

The memory region must hold no stale state: zero 0x68000–0x68400 (the control block) before step 7.

- [ ] **Step 1: Write the phone test** `tools/dev/check-connsys-boot.sh`: boots the image, then checks through a debugfs directory `mtk-consys` (`power`: write 1/0; `state`: read) that power 1 reports `rom-running`, version 0x10020501, and that ten off/on cycles all succeed. With one RAM image renamed in the initramfs (`BREAK=firmware`), it requires an error naming the file, all three supplies back at their earlier use counts, and a live shell. A missing answer counts as a failure.
- [ ] **Step 2: Run it** on the Task 2 image. Expected: FAIL, no debugfs directory.
- [ ] **Step 3: Implement.** Install the firmware under `mediatek/mt6768/` in the test initramfs.
- [ ] **Step 4: Run it, both ways.** Expected: PASS. Record the four PMIC readings.
- [ ] **Step 5: Commit** `soc: mediatek: power up the MT6768 connectivity chip`.

### Task 4: Firmware handshake and the function switch

**Files:** Modify `mtk-consys.c`; create `include/linux/soc/mediatek/mtk-consys.h`; extend the phone test.

**Interfaces — consumes** Tasks 1 and 3. **Produces:**

```c
enum mtk_consys_func { MTK_CONSYS_BT = 0, MTK_CONSYS_WIFI = 3 };
struct mtk_consys *devm_mtk_consys_get(struct device *dev);  /* "mediatek,connectivity" phandle; -EPROBE_DEFER */
int  mtk_consys_func_on(struct mtk_consys *cs, enum mtk_consys_func func);
void mtk_consys_func_off(struct mtk_consys *cs, enum mtk_consys_func func);
phys_addr_t mtk_consys_mem(struct mtk_consys *cs, size_t *size);
```

A WMT command is `01 op len16 data`; its event is `02 op len16 data`. Compare events in full unless marked. Each command has a 2 s limit, calibration 10 s. One mutex covers commands and the reference counts.

Boot order after `hw_on`. Commands 1–3 go **raw**, without STP framing:

| # | Send | Expect |
|---|---|---|
| 1 | `01 01 11 00 00`, addr32, size32, `00 00 00 00`, `2f 02 02 00` | `02 01 01 00 00` |
| 1b | 12-byte header: size + 12 as le32, then 8 zero bytes; then the patch in 1000-byte pieces | no reply |
| 2 | `01 07 01 00 04` (reset) | `02 07 01 00 00` |
| 3 | `01 04 01 00 04` (query STP) | `02 04 06 00 00 04 11 00 00 00` |
| 4 | `01 04 05 00 03 db 0e 68 01` (raw), then `mtk_stp_reset`, framing on, wait 10 ms | `02 04 02 00 00 03` |
| 5 | `01 04 01 00 04` | `02 04 06 00 00 04 db 0e 68 01` |
| 6 | `01 02 05 00 11 68 67 00 00` (chip id) | `02 02 01 00 00` |
| 7 | `01 02 01 00 12` (radio chip) | starts `02 02 05 00 00` |
| 8 | wait 5 ms, `01 10 02 00 15 01` (LTE coexistence) | `02 10 01 00 00` |
| 9 | `01 02 04 00 10 03 c0 0e` (Bluetooth power reference) | `02 02 01 00 00` |
| 10 | `01 14 01 00 01` (calibration) | `02 14 02 00 00 01` |
| 11 | `01 10 04 00 1e`, `1f`, `20`, each + `00 00 00` | `02 10 01 00 00` |

The patch is `soc1_0_patch_mcu_1a_1_hdr.bin`: body from byte 30 (28-byte header and a 2-byte checksum), address `le32(header + 0x18) & 0xffffff00`, which is 0x0001c000 for the shipped file. The working driver treats failures of 6, 8, 9 and 11 as warnings; do the same.

The working driver next sends `01 05 02 00 02 02` (FM routing). Leave it out; add it only if a later command fails without it. Function switch: `01 06 02 00 <func> <1|0>`, expect `02 06 01 00 00`.

- [ ] **Step 1: Extend the phone test.** `state` reads `ready` after `func-on wifi`, and lists users. Check: ten on/off cycles; BT and Wi-Fi switched on at once from two shells give one boot in the log, and switching one off keeps the chip on; a debugfs `mute` flag that discards received bytes makes `func-on` return a timeout within 15 s, and after clearing it the next `func-on` works; `rtcwake -m mem -s 10` works with the chip off and with Wi-Fi on, followed by a successful STP query each time.
- [ ] **Step 2: Run it.** Expected: FAIL at `func-on`.
- [ ] **Step 3: Implement.** On any timeout or `-EIO` from STP, mark the chip failed, call `hw_off`, and boot afresh at the next `func_on`. Before sending on an idle link in framed mode, pulse BTIF register 0x64 bit 0 low for 128 us (the chip's wake line); add that to the 8250 BTIF port as a small port hook, since this driver does not own those registers.
- [ ] **Step 4: Run it.** Expected: PASS. Then run the Task 1 tests again.
- [ ] **Step 5: Commit** `soc: mediatek: boot the MT6768 connectivity firmware`.

**Stage 1 exit:** the full phone test passes, with no helper program or Motorola module in the image.

### Task 5: Does the Wi-Fi firmware answer mt76?

An experiment on a branch `lagos-connsys-wifi-probe` from `lagos-connsys`. It may be rough and is not merged; its result is the deliverable.

**Files:** `mt76/mt7615/{Kconfig,soc.c,mmio.c,mcu.c}`, `mt76_connac.h`, the `wifi` node.

- Allow the built-in-chip variant without PCI, which the lagos kernel does not enable: split the platform part from `MT7615E`.
- `wifi`: `compatible = "mediatek,mt6768-wmac"`, `mediatek,connectivity = <&connectivity>`, SPI 285 level-low, `memory-region = <&wifi_mem>`.
- Probe: `mtk_consys_func_on(WIFI)`, reserved memory, then a register map copied from `mt7663e_reg_map` under a new name. The chip id register may not read 0x6768; Motorola's driver uses 0x0001. Log it, then set the id from the device tree match.
- Firmware: no ROM patch, since Task 4 loaded it. Load `WIFI_RAM_CODE_soc1_0_1a_1.bin` as `mt7663_load_n9` does. Check each region's feature flags against `DOWNLOAD_CONFIG_EMI` in Motorola's `fw_dl.c`; copy such regions to `mtk_consys_mem()` rather than sending them.

- [ ] **Step 1: Fix the questions and the verdict before running**, in order: (a) is the ownership handshake accepted; (b) does the firmware acknowledge a download; (c) does it report ready (`MT_TOP_MISC2_FW_N9_RDY`) within 1.5 s; (d) does the capability query (`MCU_CE_CMD_GET_NIC_CAPAB`, 0x8a; this tree defines the command but has no helper, so send it directly) return a well-formed answer. **Yes** needs all four, with the reported address or band count plausible. **No** needs (c) to pass and (d) to fail with both the legacy and the unified command formats. Anything else is **unknown**, not no.
- [ ] **Step 2: Build and boot** with mt76 dynamic debug on. Log raw reply headers, never addresses.
- [ ] **Step 3: On a failure at (a)–(c)**, boot the current image with the Motorola driver and compare the same registers. It is a known-good reference for this chip. Fix our side before judging.
- [ ] **Step 4: Write the result** into the spec's Risks section: the verdict, the evidence for each question, and the register differences found.
- [ ] **Step 5: Stop and report to julieff.** Yes: plan Bluetooth, then Wi-Fi on mt76. No: plan Bluetooth and put the Wi-Fi choice to julieff. Unknown: say what would settle it.
