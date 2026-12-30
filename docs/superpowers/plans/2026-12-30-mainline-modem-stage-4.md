# Mainline modem, stage 4: mobile data, SMS and sleep

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A small web page loads over mobile data with Wi-Fi off, an SMS goes each way, and the phone sleeps while it stays registered.

**Architecture:** The driver gets its second transport, the DMA engine CLDMA, and a network interface `wwan0` on top of it. `lagos-modem-at` learns to switch the data connection on and off and hands over the addresses. A separate program handles SMS, which only the owner runs. Sleep keeps the modem on and lets its messages wake the phone.

**Tech Stack:** Linux 7.4 (`linux-lagos`, branch `lagos-modem`), KUnit, WWAN and network core, C, POSIX shell, Python.

**Spec:** `docs/superpowers/specs/2026-12-29-mainline-modem-design.md`. References for behaviour: `work/stock-dm/drivers/misc/mediatek/eccci/hif/ccci_hif_cldma.c`, `cldma_reg.h`; mainline's driver for a relative: `linux-lagos/drivers/net/wwan/t7xx/`.

## Global Constraints

- All limits of the plans for stages 2 and 3 stay.
- **Data: 100 MB in total, given by the owner. This stage uses at most 20.** Each test counts the bytes on `wwan0`, adds them to `data-used` in the ledger's folder, and does not start above 15 MB. While data is on, a watcher on the phone switches it off at 5 MB per run. No speed test, no update, no download.
- **Nothing else uses the connection:** no default route, IPv6 off on `wwan0`, only host routes to the addresses under test. The checks prove that.
- **SMS: the owner executes every sending.** The agent never runs the sending program against the phone, not even "to test". Number and text are typed in the owner's terminal and are never on a command line, in a file, a log or this session. The same for received texts: checks count messages, only the owner's own command shows them.
- No calls. Roaming stays off.
- Never shown: the phone's IP addresses, the operator's name servers, access point name and user name, besides everything in stage 3's list.
- Three disproved explanations for one failure: stop and collect evidence.

## Review Focus

1. The modem crashes, or the interface goes down, while packets are on their way: no use of freed memory, no lost buffer, and data works after a new start (Task 2).
2. A descriptor or packet header from the modem is damaged: wrong length, wrong interface, processed twice. The packet is dropped and counted (Tasks 1 and 2).
3. Something on the phone uses mobile data without being asked to (Task 3).
4. An SMS is sent twice, to a wrong number, or without the owner's yes (Task 4).
5. The phone does not wake up, wakes up all the time, or loses the network in its sleep (Task 5).

---

### Task 1: Descriptors and packets

**Files:** Create `mtk_ccci_dma.{c,h}`; modify `mtk_ccci_test.c`, `Makefile` (in `linux-lagos/drivers/net/wwan/mtk_ccci/`).

**Interfaces:** Produces: `struct mtk_ccci_dma_ring` over an array of 16-byte descriptors in coherent memory, linked in a circle; `mtk_ccci_dma_tx_put(ring, addr, len, link)`, `mtk_ccci_dma_tx_done(ring)`, `mtk_ccci_dma_rx_put(ring, addr, size)`, `mtk_ccci_dma_rx_take(ring, &len)`; `int mtk_ccci_packet_check(const void *data, size_t len, unsigned int *link)`.

A descriptor belongs to the engine while bit 0 of its first byte is set. That bit is written last, after `dma_wmb()`, and read first, before `dma_rmb()`. One descriptor always stays free. Packets start with the 16-byte header; the link number is in it.

- [ ] **Step 1: Read the exact fields** (flags, high address bits, sequence number, header of received packets) from the reference into `work/modem-notes/data-path.md`.
- [ ] **Step 2: Write the failing tests:** layout of a sent and a received descriptor, byte by byte; full and empty ring; round trip over the end; a descriptor that is not ours yet; a length of 0, below the header, or above the buffer; a link that does not exist; addresses above 4 GiB.
- [ ] **Step 3: Run.** Expected: failure. **Step 4: Implement, run again.** Expected: pass.
- [ ] **Step 5: Commit** `net: wwan: mtk_ccci: descriptors of the data engine`.

### Task 2: The engine and the interface

**Files:** Create `mtk_ccci_net.c`; modify `mtk_ccci_{main,power}.c`, `mtk_ccci.h`, `mt6768.dtsi`, the binding, `tools/dev/check-kernel.sh`, `tools/dev/check-modem.sh`.

**Interfaces:** Produces: `wwan0` through `wwan_register_ops()`, link 0, MTU 1500, no Ethernet header. Registers `0x10014000` (always on) and `0x1021b000`, interrupt SPI 180, low level as the modem's others, clock `infra_cldmabclk`, the two CLDMA resets. One sending queue (0) and the receiving queue; NAPI for both; `BQL`; 256 descriptors to send, 512 to receive. The engine is set up after handshake 2 and stopped, with all buffers returned, before the modem's power goes.

- [ ] **Step 1: Extend the checks first:** `check-kernel.sh` wants the new registers, interrupt, clock and resets; `check-modem.sh net-idle`: with data off `wwan0` exists while the modem is ready, 10 starts and stops leave no buffer behind (`/proc/net/sockstat`, driver counters) and no warning. Expected: FAIL.
- [ ] **Step 2: Implement.** A stop: queue off, engine stopped (with a time limit), interrupt off, NAPI off, buffers unmapped and freed, clock off.
- [ ] **Step 3: Offline:** KUnit, `W=1`, sparse, `dt_binding_check`, kernel build. **Step 4: On the phone** (new kernel, fastboot): `net-idle`, and all earlier modem checks. Expected: PASS.
- [ ] **Step 5: Commit** binding, device tree and driver separately.

### Task 3: The data connection

**Files:** Modify `modem-at.{c,h}`, `lagos-modem-at.c`, `test-modem-at.c`, `check-modem.sh`; create `tools/dev/modem-data.sh`.

**Interfaces:** `lagos-modem-at data-on|data-off`. The access point name comes from standard input or is left to the modem. `data-on` writes the address and name servers to `/run/lagos-modem/data` (mode 0600) and prints only "data on" and whether it has IPv4 or IPv6. Commands: `AT+EDALLOW=1`, `AT+EAPNACT=1,…`, `AT+CGCONTRDP`, `AT+EPDN=<id>,"addr"`, `AT+EIF=…`, `AT+EAPNACT=0,…`, each with its own entry in the list of allowed commands.

`modem-data.sh` counts, routes and watches as the constraints say, and refuses to start above the limit.

- [ ] **Step 1: Write the failing tests** against the imitation: a normal connection, refused, taken down by the network, an answer with several contexts, an access point name with characters that do not belong there; no address in the output.
- [ ] **Step 2: Implement; run again.** Expected: pass.
- [ ] **Step 3: On the phone, smallest first,** Wi-Fi off: 5 pings to the operator's name server; pings of 1472 bytes; one name; `http://example.com` (about 1 KB). Then 100 pings of 1400 bytes, 10 starts and stops, a modem crash while pinging. Expected: PASS, `data-used` below 2 MB.
- [ ] **Step 4: Prove Review Focus 3:** 5 minutes with data on and nothing running: under 20 KB, and no packet to an address that was not asked for.
- [ ] **Step 5: Commit** the kernel's fixes.

### Task 4: SMS

**Files:** Create `aports/motorola-lagos-modem/{modem-sms.c,modem-sms.h,lagos-modem-sms.c,test-modem-sms.c}`, `tools/dev/modem-sms.{sh,py}`, `tools/dev/test-modem-sms.py`.

**Interfaces:** `lagos-modem-sms count|read|send`. `send` takes number and text from standard input. Texts are packed as PDUs: 7-bit alphabet, or UCS-2 when needed, one part only (160 or 70 characters). Exit codes: 0 sent, 1 failed, 2 refused by the network, 8 state unknown.

`modem-sms.sh send` asks for number and text, shows both in the owner's terminal with the length, and sends only after `yes` is typed. It never tries again by itself: with no answer it says that the SMS may have been sent.

- [ ] **Step 1: Write the failing tests:** PDUs against known examples; umlauts, emoji, 160 and 161 characters, numbers with and without `+`; received PDUs with wrong lengths, and random input; against the imitation: sent once only, no answer, refused; neither number nor text in any process list, file or log; without `yes` nothing is sent.
- [ ] **Step 2: Implement; run again.** Expected: pass.
- [ ] **Step 3: Receiving:** the owner sends an SMS to this phone from another one. `count` goes up by one; the owner looks at it with `tools/dev/modem-sms.sh read`.
- [ ] **Step 4: Sending: the owner runs `tools/dev/modem-sms.sh send`** in their terminal and says whether it arrived, once and complete. The agent waits.
- [ ] **Step 5: Umlauts,** the same way, only if the owner wants to.

### Task 5: Sleep

**Files:** Modify `mtk_ccci_{main,ccif,net,power}.c`, `check-modem.sh`.

**Interfaces:** Sleep (`s2idle`) is allowed while the modem is ready. Its mailbox and data interrupts can wake the phone, if `/sys/.../power/wakeup` says so. On waking the driver sets the mailbox's mode register again (`CCIF_CON` = 1) and looks into all rings.

- [ ] **Step 1: Extend the check first:** `check-modem.sh nap`: registered, 60 s asleep, then still ready and registered, AT answers. Expected: FAIL, the driver refuses to sleep.
- [ ] **Step 2: Implement.** Refuse only during a start, stop or crash.
- [ ] **Step 3: On the phone:** `nap` five times; 10 minutes with the number of wake-ups and their causes; data on, asleep, then a ping; an SMS from the owner wakes the phone.
- [ ] **Step 4: Consumption on battery,** cable out, screen off, 10 minutes each: modem off and asleep; registered and asleep; registered and awake. The phone logs its battery current itself; the owner pulls the cable and puts it back.
- [ ] **Step 5: Commit** `net: wwan: mtk_ccci: sleep with the modem on`.

**Stage 4 is done here:** all checks, Wi-Fi and Bluetooth once more, one independent review, results in the spec.

ModemManager moves to stage 5: it needs an installed Nura, and the packages come in that stage anyway. The plugin of the other port is under the GPL (version 2 or later), so it may be adapted.
