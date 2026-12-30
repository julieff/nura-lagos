# Mainline modem, stage 3: SIM and network

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The modem finds the SIM, takes its PIN, and registers on the mobile network.

**Architecture:** One small program on the phone, `lagos-modem-at`, speaks AT through the WWAN port: it waits until the modem has finished starting, switches SIM and radio on, enters the PIN once, and waits for the network. It prints states only. The kernel needs one change: Linux must leave the SIM and radio supplies to the modem.

**Tech Stack:** Linux 7.4 (`linux-lagos`, branch `lagos-modem`), C, POSIX shell.

**Spec:** `docs/superpowers/specs/2026-12-29-mainline-modem-design.md`. Reference for the order of commands: `work/pmos-moto-g06-lagos/pmaports/device-motorola-lagos/lagos-modem-init` (behaviour only).

## Global Constraints

- All limits of the stage 2 plan stay: partitions are only read and never mounted, the modem works on a copy in RAM, first phone only, RAM boot only, no `set_active`.
- **Never shown, logged, saved or committed:** PIN, PUK, IMEI, IMSI, ICCID, phone number, cell and area codes, operator name, message texts, network names. `lagos-modem-at` prints from a fixed list of words; an answer it does not know is shown as its command name and length.
- **Never sent:** `AT+CIMI`, `AT+CCID`, `AT+CGSN`, `AT+CNUM`, `ATD` (no calls, no emergency calls), SMS commands, `AT+CLCK`, `AT+CPWD`, `AT+EGMR`, SIM lock commands. The program has a list of allowed commands and refuses all others.
- **PIN:** typed by the owner on the PC, in their own terminal, without echo. It goes over the USB cable to the program's input, never on a command line, in a file or in this session. One attempt per run, and none if fewer than 3 are left.
- No mobile data is used: there is no data path before stage 4. Test with a SIM whose plan the owner knows; roaming stays off.
- Three disproved explanations for one failure: stop and collect evidence.
- Kernel commits as in stage 2. Main-repo commits need the owner's yes.

## Review Focus

1. A wrong PIN, a SIM with few attempts left, or one that asks for the PUK: no further attempt, a clear message (Task 2).
2. The modem crashes while SIM or radio starts: the program ends with an error, the modem starts again (Task 3).
3. No SIM, or one that is taken out while running: said clearly, no endless wait (Tasks 2 and 3).
4. Personal data in an unexpected answer or an error message: never printed (Task 2).
5. The modem runs before the 30-second mark after boot: SIM and radio keep their power (Task 1).

---

### Task 1: Leave the SIM and radio supplies to the modem

**Files:** Modify `linux-lagos/arch/arm64/boot/dts/mediatek/mt6768-motorola-lagos.dts`, `tools/dev/check-kernel.sh`.

**Interfaces:** Produces: `vsim1`, `vsim2`, `vrf12`, `vrf18` and `vfe28` are readable in Linux but cannot be switched by it.

30 s after boot `regulator_late_cleanup()` switches off each supply that is on and that no driver has claimed. The modem switches these five itself, through its own way to the power chip.

- [ ] **Step 1: Make the check fail first.** `check-kernel.sh`, for every variant: none of the five nodes is in the finished device tree. Expected: FAIL.
- [ ] **Step 2: Delete the five nodes** in the board file (`/delete-node/`), with the reason as a comment. A regulator without a node has no permission to change its state, so the cleanup skips it.
- [ ] **Step 3: Build, run `check-kernel.sh`, pack the image.** Expected: PASS. The phone test is in Task 3.
- [ ] **Step 4: Commit** `arm64: dts: mediatek: mt6768-motorola-lagos: leave SIM and radio power to the modem`.

### Task 2: The AT program

**Files:** Create `aports/motorola-lagos-modem/{modem-at.c,modem-at.h,lagos-modem-at.c,test-modem-at.c}`; modify its `Makefile`, `tools/dev/push-modem.sh`.

**Interfaces:**
- `lagos-modem-at [-d DEVICE] sim|pin|net|off`. Exit codes: 0 done, 1 failed, 3 no SIM, 4 PIN needed, 5 PIN refused or too few attempts, 6 PUK needed, 7 network refused.
- `int at_allowed(const char *cmd)`; `enum at_kind at_parse(const char *line, struct at_event *e)`; `const char *at_public(const struct at_event *e)` (the only source of printed text).

Order for `sim`: `ATE0`, `AT`; read until 3 s pass without a message (at most 20 s); `AT+EFUN=1`, then send **nothing** until its answer (at most 60 s); `AT+CPIN?` every 2 s (at most 60 s). Any byte sent during `EFUN` stops it, and `EFUN` before the modem is quiet makes the modem crash.

`pin`: `AT+EPINC` for the attempts left, then `AT+CPIN="…"` once, from standard input. `net`: `AT+CEREG=1`, `AT+CREG=1`, then the states (not registered, searching, registered, refused, roaming) and `AT+CSQ` as 0 to 4 bars, at most 3 minutes. `off`: `AT+EFUN=0`.

- [ ] **Step 1: Write the failing tests** (on the PC, with address and undefined-behaviour checks): each answer to `+CPIN`, `+EPINC`, `+CREG`, `+CEREG` (also with area and cell codes), `+CSQ`, `+CME ERROR`; lines in pieces, without end, 10000 characters long; allowed and forbidden commands, also with a second command behind `;` or a line end; a list of answers with a made-up IMSI, ICCID, number, cell code and operator, of which `at_public()` shows nothing.
- [ ] **Step 2: Test the order** against a small imitation of the modem on a pseudo terminal: messages for 5 s first, `EFUN` that takes 10 s, wrong PIN, 2 attempts left, PUK, no SIM, a modem that never answers, one that disappears. The imitation fails the test if a byte arrives during `EFUN` or a second PIN is sent.
- [ ] **Step 3: Run** `make test`. Expected: failure.
- [ ] **Step 4: Implement, run again**, and 60 s of random input to the parser. Expected: pass.
- [ ] **Step 5: Create `tools/dev/modem-pin.sh`:** asks for the PIN with `read -s` and hands it to `lagos-modem-at pin` on the phone through standard input. Test it with the imitation: the PIN is in no process list, file or output.

### Task 3: The SIM

**Files:** Modify `tools/dev/check-modem.sh` (checks `nosim`, `sim`).

- [ ] **Step 1: Without a SIM**, fresh boot with Task 1's kernel: `check-modem.sh nosim`. `sim` ends with code 3, the modem stays `ready` for 60 s after that, no crash. Record which supplies the modem switches on.
- [ ] **Step 2: The owner puts the SIM in** (phone off), then boots into fastboot.
- [ ] **Step 3: Early start:** the modem and `sim` start before the 30-second mark. Expected: code 0 or 4; the supplies are on at 25 s and still on at 40 s.
- [ ] **Step 4: PIN**, if the SIM has one: the owner runs `tools/dev/modem-pin.sh`. Expected: code 0.
- [ ] **Step 5: Stop, start, `sim` again,** three times. Expected: the same result, no crash.

If the SIM is not found: compare the answers to 0x4005 and 0x4002 with the stock device tree, then the SIM pins' function in the pin controller against `work/stock/gpio-modes-lk.txt`.

### Task 4: The network

**Files:** Modify `tools/dev/check-modem.sh` (check `net`), the spec.

- [ ] **Step 1: `check-modem.sh net`:** registered (home) within 3 minutes. Expected: PASS. If the network refuses LTE: set the operator's access point name with `AT+CGDCONT` and `AT+EIAAPN` before `EFUN`. The owner supplies it in `work/modem-apn` (not in git, never printed).
- [ ] **Step 2: Stay:** registered for 10 minutes, no crash, no unknown file operation. Note which message channels are used and how many messages they get; numbers only.
- [ ] **Step 3: Everything else still works:** all modem checks, Wi-Fi scan and Bluetooth loop while registered, battery current with the radio on and off.
- [ ] **Step 4: Record in the spec:** time to SIM and network, supplies, channels, current. Commits in the main repo after the owner agrees.

**Stage 3 is done here.** SMS, mobile data, sleep with the modem on and ModemManager are stage 4.
